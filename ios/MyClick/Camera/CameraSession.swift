import AVFoundation
import CoreImage
import CoreGraphics
import ImageIO
import os
import QuartzCore
import UIKit

/// Why a video-input attach failed, so the owner can surface the RIGHT loud state instead of one
/// catch-all alert. A `permissionDenied` failure has a fix the user can take (grant access in
/// Settings); a `noInput` failure (genuinely no usable camera for the requested position) does not.
/// Collapsing both into one message left a denied user with no path forward — see #299.
enum CameraInputFailure: Equatable {
    /// Camera permission is denied or restricted: offer an Open-Settings affordance.
    case permissionDenied
    /// Permission is fine, but no usable video input could be attached (no camera / hardware busy).
    case noInput
}

protocol CameraSessionDelegate: AnyObject {
    /// Throttled live frames for the viewfinder loop (delivered on a background queue).
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage)
    /// The session failed to attach a video input. `reason` distinguishes a permission denial (which the
    /// user can fix in Settings) from a generic no-camera failure (which they cannot) — see #299. The
    /// owner should surface a loud error state rather than waiting on frames that will never arrive.
    /// Delivered on a background queue. Default bridges to the legacy `cameraSessionDidFailInput` so
    /// non-overriding callers keep working; only callers that want the distinction implement this.
    func cameraSession(_ s: CameraSession, didFailInputWith reason: CameraInputFailure)
    /// Legacy fail-loud signal (no reason). Retained so probes / older callers compile unchanged. New
    /// code should implement `cameraSession(_:didFailInputWith:)` instead. Default no-op.
    func cameraSessionDidFailInput(_ s: CameraSession)
    /// A video recording finished writing to `url` (video/Live-Photo spine, Stage B). Delivered on
    /// AVFoundation's background queue. `error` is non-nil on a failed/interrupted recording — the owner
    /// then discards the (unusable) file rather than sealing it. Default no-op so non-video callers are
    /// unchanged. On the simulator this never fires (recording is a device-only no-op).
    func cameraSession(_ s: CameraSession, didFinishRecordingTo url: URL, error: Error?)
}

extension CameraSessionDelegate {
    func cameraSession(_ s: CameraSession, didFailInputWith reason: CameraInputFailure) {
        // Default: fold the reason away and call the legacy hook, so a delegate that only implements
        // the old method still gets notified. A delegate that wants the permission-denied distinction
        // overrides THIS method (and typically leaves the legacy one to the no-op default).
        cameraSessionDidFailInput(s)
    }
    func cameraSessionDidFailInput(_ s: CameraSession) {}
    func cameraSession(_ s: CameraSession, didFinishRecordingTo url: URL, error: Error?) {}
}

/// True when the process is hosting an XCTest bundle. The unit-test target uses the app as its
/// TEST_HOST, so launching the suite mounts the SwiftUI viewfinder, which calls `configure()` and
/// tries to open a camera. On a Simulator there is no camera, so input attachment legitimately fails;
/// the runtime handling for that (the loud `.noInput` delegate + UI state) is correct and stays. What
/// must NOT happen under test is the *developer* `assertionFailure` trap — it would crash the host app
/// during test bootstrap and take the whole suite down. This flag suppresses ONLY that debug trap when
/// running tests; the delegate fail-loud path is untouched.
///
/// This is one of THREE trap-suppression inputs, not the whole policy — a camera-less host (this flag or
/// `SimRig.active`) suppresses it, and so does a `.permissionDenied` reason on a real device. See
/// `CameraSession.shouldTrapOnInputFailure` for the single place that decides.
private let isRunningUnderXCTest = NSClassFromString("XCTestCase") != nil

/// THE PROVEN BUILD-412 CAMERA TOPOLOGY (issue #153 item 55 REVERT). This file was reverted to the pre-item-55
/// reference (commit 481976a) because the item-55 "silent shutter" rework WEDGED the camera on a real iPhone 17
/// Pro and broke the front/back FLIP (a flip wedged the camera, reboot required). Item 55 had:
///   - switched the session from `.photo` to `.inputPriority`,
///   - hand-pinned the device video format to its highest-resolution STREAMABLE format (and re-pinned on every
///     flip/recovery),
///   - read the saved still from the live `AVCaptureVideoDataOutput` frame (a cache) instead of
///     `AVCapturePhotoOutput.capturePhoto`, to make the still SILENT,
///   - and added a `runtimeErrorNotification` observer + a `formatPinDisabled` guard to stop the self-heal loop
///     re-pinning a rejected format and hammering mediaserverd.
/// That whole format/preset/video-frame-still path is INVISIBLE to the simulator (the real `AVCaptureSession`
/// path early-returns under `SimRig.active`), so no sim or unit test caught it — it only reproduced on device.
/// Carl decided: REVERT to the proven path. So this file is back to `.photo` preset, NO format pinning, NO
/// self-healing runtime-error observer (a MINIMAL surface-only observer returned for #553 — it logs and notifies
/// the delegate, never re-pins a format or restarts the session; see `sessionRuntimeError`), and the still comes
/// from `AVCapturePhotoOutput.capturePhoto` again (full-resolution by design). The flip path here is the proven
/// 481976a one (which worked) with no per-flip format re-pin.
///
/// THE ONE GOOD OUTCOME OF ITEM 55 IS KEPT, DIFFERENTLY (see `ViewfinderModel.shutter`): the shutter cue is
/// synchronous with the press and does not trail the burst. The trailing sound came from item 55's #232 async
/// pipeline DEFERRING the `capturePhoto` call, so iOS's system shutter sound landed after the finger lifted. The
/// fix is to invoke `capturePhoto` SYNCHRONOUSLY at the press (on the press handler), with the obscure pipeline
/// running async on the RETURNED still — not to make the capture silent. iOS's own `capturePhoto` shutter sound
/// is now the single audible cue at the press; the app's press feedback is HAPTIC-ONLY to avoid a double sound.
final class CameraSession: NSObject {
    /// True only when the process is hosting XCTest (the XCTest bundle is loaded). A unit-test host runs
    /// on a Simulator with NO camera, so `CameraSession` stays DORMANT — no real `AVCaptureSession`
    /// attach (which would trip the camera-less "input failed to attach" failure), and no `SimRig`
    /// seeding either: the model tests drive the detection delegate directly, so the camera need not emit
    /// anything. Like `SimRig.active`, this is a RUNTIME gate, never a `#if`, so the device/app build is
    /// byte-identical — the branch is simply never taken outside a test run. Checked AFTER `SimRig.active`
    /// so rig harnesses (which may also run under XCTest) keep their seeded path. (Refs #270: the CI
    /// un-quarantine assumed these tests were fully headless; the camera session was the last hardware leak.)
    static let isHostedTest: Bool = NSClassFromString("XCTestCase") != nil

    weak var delegate: CameraSessionDelegate?
    let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    /// The MIC sample stream for video-with-sound (workline AN4). Added to the session graph ONCE in `configure()`
    /// and left there for the session's life; the mic *input* is what actually claims the microphone hardware, and
    /// that is attached only while `microphoneEnabled` is true (see `syncAudioCaptureGraph`). So a muted camera
    /// holds no mic input and other apps' audio keeps playing — the polite default the product promises, which is
    /// a posture about the GRAPH, not just about the audio-session category.
    ///
    /// IT HAS ITS OWN SERIAL QUEUE (`audioQueue`), and that is the AN4 A21 fix rather than a tidy-up. It used to
    /// share `queue` with `videoOutput` on the argument that `append` and `appendAudio` would then land on the ONE
    /// serial queue the recorder's writer state was confined to, so the two tracks needed no locking between them.
    /// The argument was sound; the price was the sound. A serial queue serves one callback at a time, and that queue
    /// also runs a per-frame CoreImage render and a 4 Hz Vision detect -> embed -> match, so a mic buffer arriving
    /// mid-pass waited behind it. Build 2235 measured an 871 ms block of the delegate queue in one 11.6 s clip;
    /// build 2234 lost ~40% of its mic buffers outright. Raising QoS would not have helped — a serial queue is still
    /// serial, and the number would have moved without the mechanism changing.
    ///
    /// So the microphone gets its own lane, and the locking the shared queue used to make unnecessary is now
    /// explicit and small: see `VideoSampleRecorder`'s THREADING CONTRACT for exactly what is shared and how, and
    /// `audioDiagLock` for the delegate-side counters.
    private let audioOutput = AVCaptureAudioDataOutput()
    /// The live mic input, present ONLY while the mic toggle is on. Nil when muted (the default). Attached and
    /// detached by `syncAudioCaptureGraph()` on the camera `queue` — never inline from `setMicrophoneEnabled`,
    /// which runs on main.
    private var audioInput: AVCaptureDeviceInput?
    /// One-shot latch for the "what did AVFoundation actually recommend for this mic?" log line. The recommended
    /// settings dictionary is resolved per recording; logging it EVERY clip would flood the console, and logging
    /// it never leaves us unable to confirm on device that it is non-nil at the moment a recording starts.
    /// Camera-`queue`-confined (only `startVideoRecording`'s queue block touches it).
    private var didLogRecommendedAudioSettings = false
    /// The VIDEO recorder for the video/Live-Photo spine (Stage B — the TEMP recording trigger). It writes an
    /// `AVAssetWriter` fed by the EXISTING `videoOutput` sample-buffer stream (the same `CMSampleBuffer`s already
    /// delivered to the capture delegate for preview + recognition). This REPLACES `AVCaptureMovieFileOutput`,
    /// which cannot coexist with an `AVCaptureVideoDataOutput` on a single-camera iOS session — `canAddOutput`
    /// refused it, so the movie output had no connection and `startVideoRecording` silently no-oped. `start`,
    /// `append` and `finish` are called on the sample-buffer `queue`; `appendAudio` alone is called on `audioQueue`
    /// (AN4 A21), and the small explicit lock that pair now needs is documented on the recorder itself.
    /// DEVICE-ONLY: on the Simulator / under XCTest recording is a no-op (no camera, no buffers).
    private let recorder = VideoSampleRecorder()
    /// The PREVIEW queue. Carries the throttled video-data-output delegate frames (`setSampleBufferDelegate(self,
    /// queue:)` -> `captureOutput` decode) and the session-graph reconfiguration work (configure / swap / recover).
    /// It must NOT also carry `capturePhoto` dispatch — see `captureQueue` below.
    private let queue = DispatchQueue(label: "camera.myclick.session")
    /// THE CAPTURE QUEUE (rapid-fire shutter jam fix). A SEPARATE serial queue used ONLY to dispatch
    /// `capturePhoto`'s trigger work. Before this split, a single `queue` BOTH delivered the preview frames AND
    /// dispatched the photo capture, so a press could sit behind a preview-frame decode (and a decode could sit
    /// behind a capture dispatch). Under rapid fire the captures backed up and drained LATE — firing after the
    /// user had moved, while the preview hitched. Putting the capture trigger on its own serial queue means a
    /// press can never wait on preview-frame work and a preview frame can never wait on a capture dispatch. The
    /// video-data-output delegate stays on `queue` (frame delivery is unchanged); only the `capturePhoto` trigger
    /// moves here. AVFoundation still delivers the capture COMPLETION on its own internal queue — the delegate hops
    /// it onto `captureQueue` before touching `photoCompletions`; the lock stays for the off-queue flush path (see
    /// `photoCompletions`).
    private let captureQueue = DispatchQueue(label: "camera.myclick.capture")
    /// THE AUDIO QUEUE (AN4 A21 — the microphone starvation fix). A SEPARATE serial queue carrying ONLY the
    /// `AVCaptureAudioDataOutput` delegate callback. It exists for the same reason `captureQueue` does, one lane
    /// further along: the mic delivers ~48 buffers a second and every one of them used to queue behind whatever
    /// preview work `queue` happened to be doing — a CoreImage render per frame, and a 4 Hz Vision detect -> embed
    /// -> match. Measured on a real phone (build 2235, one 11.6 s clip): the delegate queue was blocked for 871 ms
    /// in a single stretch, and build 2234 lost roughly two of every five mic buffers to the same contention.
    ///
    /// A DEDICATED QUEUE, NOT A HIGHER QoS. Raising `queue`'s priority would have made the blocking work finish
    /// sooner without making it stop blocking — a serial queue is still serial, and the measurement would have
    /// improved while the mechanism stayed exactly where it was. Phase 1 (suspending recognition while recording)
    /// removes the biggest item from `queue`; this removes the microphone's dependence on `queue` altogether, so a
    /// future heavy addition to the preview lane cannot silently cost the sound again.
    private let audioQueue = DispatchQueue(label: "camera.myclick.audio")
    /// The PREVIEW decode CIContext (`cgImage(from buffer:)` renders through it on the preview `queue`). The
    /// photo-capture decode no longer happens in `CameraSession` (compressed-hold fix): the 12MP decode is
    /// deferred to the consumer via `CapturedFrame.decode()`, which uses its OWN dedicated CIContext — so a
    /// captured-photo decode still never serialises against a preview-frame decode at CoreImage's per-context
    /// render lock, and this context carries the preview lane alone.
    // `.cacheIntermediates: false` (burst CoreImage leak fix): the live-preview lane renders a fresh frame
    // each tick and reuses no intermediates, so CoreImage's default cache only accumulates while the camera
    // runs — part of the ~2 GB "CoreImage" pile the device VM breakdown named. Disable it on this context too.
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    /// uniqueID -> completion map for in-flight captures. Inserted in `capturePhoto` and removed in the
    /// photo-finished delegate — which AVFoundation delivers on its own internal queue but which hops onto
    /// `captureQueue` before touching the map, so insert and remove are serialised on one queue today.
    /// `photoCompletionsLock` still guards EVERY access: `flushPendingCaptures` drains the map from
    /// `stop()`/`deinit` on the caller's thread, and the lock is defence-in-depth against any future off-queue path.
    ///
    /// COMPRESSED-HOLD (rapid-fire burst MEMORY fix): the completion now receives a `CapturedFrame` — the
    /// COMPRESSED capture bytes + the upright orientation — NOT a pre-decoded 12MP `CGImage`. The heavy decode
    /// is deferred to the consumer (obscure-time), so the waiting line holds ~5MB blobs, not ~48MB decodes.
    private var photoCompletions: [Int64: (CapturedFrame?) -> Void] = [:]
    /// Guards EVERY read/insert/remove of `photoCompletions`. The capture trigger inserts on `captureQueue`; the
    /// photo-finished delegate removes on AVFoundation's internal queue; without this lock that pair is an
    /// unsynchronised dictionary mutation across two queues (a crash, not just a stale read). A careless queue
    /// split trades a freeze for a corruption — this lock is the fix's load-bearing safety.
    private let photoCompletionsLock = NSLock()
    private let log = Logger(subsystem: "camera.myclick", category: "session")

    private(set) var position: AVCaptureDevice.Position
    private var videoInput: AVCaptureDeviceInput?

    /// One-time session-graph setup guard (camera-flip jam fix, issue #99). `configure()` is called from
    /// EVERY `ViewfinderView.onAppear`, and `stop()` only `stopRunning()`s — it never removes inputs or
    /// outputs. So returning from Settings (a second onAppear) would call `configure()` again and re-add
    /// the already-attached input: `canAddInput` returns false, `addInput`'s failure path nils
    /// `videoInput`/`hasInput` while the real input stays attached (orphaned), and the next flip can
    /// neither add the new camera (orphan still attached) nor remove the orphan (`previous == nil`) — it
    /// ends input-less. The session graph (preset/inputs/outputs) survives a `stop()`, so it must be built
    /// exactly ONCE; the orientation observers are re-registered on every `configure()` because `stop()`
    /// removes them.
    private var isConfigured = false

    /// DIAGNOSTIC (camera-flip/mirror, issue #4 readout): the orientation value last passed to
    /// `.oriented(...)` in `cgImage(from buffer:)`. Observability only — it records what the existing
    /// pipeline already computes; it changes nothing about what is computed or applied.
    private(set) var lastOrientation: CGImagePropertyOrientation = .up

    /// DIAGNOSTIC (front/selfie attach failure, issue #67 readout): the EXACT outcome of the last
    /// flip/select swap, recorded at the precise step that decided it. Observability only — it records
    /// what the existing swap path already does; it changes NO switching behaviour. Surfaced via
    /// `debugCameraState` so the viewfinder `cam` line shows why a flip-to-front stayed on back, and read
    /// by the `-CameraFlipProbe` device harness (issue #153 item 55 revert) so a real-device flip can be
    /// verified numbers-only. Candidate values (set by `makeInput` and `swap`):
    ///   - `"<pos>: device-nil"`            — `AVCaptureDevice.default(...)` returned nil for that position.
    ///   - `"<pos>: input-throw: <desc>"`   — `AVCaptureDeviceInput(device:)` threw.
    ///   - `"flip-><pos>: ABORT (<reason>)"`— acquire failed; the prior makeInput reason is folded in.
    ///   - `"flip-><pos>: canAddInput=FALSE (session rejected; reAdd previous) | preset=<p>"`
    ///   - `"flip-><pos>: OK"`              — new input added successfully.
    ///   - `"flip-><pos>: input-less (neither added)"` — recovery outcome (left for the self-heal).
    private(set) var lastSwapReason: String = ""

    /// DIAGNOSTIC readout string for the gated developer panel: the CACHED `position`, the ACTUAL
    /// attached input device's position (to catch a desync between the two), and the orientation enum
    /// last applied. Example: `back/back right` or `back/front leftMirrored`. Read-only — no side effects.
    var debugCameraState: String {
        let cached = (position == .front) ? "front" : "back"
        let device: String
        switch videoInput?.device.position {
        case .some(.front): device = "front"
        case .some(.back):  device = "back"
        case .some(.unspecified): device = "unspecified"
        case .some: device = "other"
        case .none: device = "none"
        }
        let base = "\(cached)/\(device) \(String(describing: lastOrientation))"
        // DIAGNOSTIC (issue #67): append the last swap outcome so a failed flip-to-front is visible on
        // the live `cam` line, e.g. `cam back/back right | flip->front: canAddInput=FALSE ...`. One short
        // line (it can wrap). Observability only — appending a recorded string changes no behaviour.
        return lastSwapReason.isEmpty ? base : "\(base) | \(lastSwapReason)"
    }

    /// The camera position ACTUALLY producing pixels right now (the attached input device's position), falling
    /// back to the cached `position` when no input is attached. Originally added read-only for the
    /// `-CameraFlipProbe` device harness (issue #153 item 55 revert), which reads it to confirm a flip to front
    /// really attached the front camera — numbers only, no pixels.
    ///
    /// NOT observability-only any more: `ViewfinderModel`'s frame callback reads this every frame for the
    /// fail-closed position-change guard (a flip clears the cached live blur boxes and forces a fresh detection),
    /// and the `-CameraFlipProbe` harness reads it to confirm a flip attached. It tracks
    /// the LIVE input, so read it AT THE MOMENT THE FRAME IS TAKEN and freeze the answer — a flip mid-recording
    /// changes what it returns and a later read would describe the wrong lens (the cached-position-drift class
    /// commit 71242f28 fixed).
    var resolvedPosition: AVCaptureDevice.Position { videoInput?.device.position ?? position }

    /// Whether the underlying capture session is currently running. Read by the `-CameraFlipProbe` device harness
    /// (issue #153 item 55 revert) to confirm the session stayed alive across a flip. Observability only.
    var isSessionRunning: Bool { session.isRunning }

    /// True once a video input has successfully attached. Read by the owner so a session that came up
    /// with no input is observable (fail loud) rather than sitting on an eternal spinner.
    private(set) var hasInput: Bool = false

    /// Self-heal attempt counter (camera-flip robustness, issue #4). `recoverInputIfNeeded()` re-acquires
    /// SOME camera whenever the session is left input-less, retrying up to a small cap so it can never
    /// spin forever if the hardware is genuinely unavailable. Reset to 0 the moment an input is attached.
    private var inputRecoveryAttempts = 0

    /// True WHILE a camera switch/select is reconfiguring the session (camera-flip jam fix, issue #4).
    /// `switchCamera`/`select` early-out if a switch is already in flight, so a rapid double-tap can't
    /// reconfigure the session mid-reconfiguration (the timing-dependent path that left the session
    /// input-less and "stuck on selfie"). `CameraSession` is a plain `NSObject` (not an
    /// `ObservableObject`), so this is a lock-guarded flag rather than `@Published`; the owning
    /// `ObservableObject` (viewfinder / enrolment) mirrors it into its own `@Published` via
    /// `onSwitchingChanged` so SwiftUI can disable the flip button while it is set.
    private let switchingLock = NSLock()
    private var _isSwitching: Bool = false
    var isSwitching: Bool {
        switchingLock.lock(); defer { switchingLock.unlock() }; return _isSwitching
    }
    /// Notified (on the MAIN thread) whenever `isSwitching` flips, so the owning model can mirror it
    /// into a `@Published` for the flip button's `.disabled(...)`. Set by the owner.
    var onSwitchingChanged: ((Bool) -> Void)?

    /// Notified (on the MAIN thread) with ONE plain-English sentence whenever the microphone was asked for and did
    /// not deliver, so the owner can surface it with no silent fallback. Mirrors `onSwitchingChanged`'s shape.
    ///
    /// WHY THIS EXISTS AT ALL: `setMicrophoneEnabled`'s `Bool` return used to cover the whole operation, because the
    /// whole operation was one synchronous `setCategory`. It no longer does — the capture-graph attach is hopped onto
    /// the camera `queue` (it must be; see `syncAudioCaptureGraph`), so it finishes after the return value has already
    /// been handed back. This callback carries what the return value can no longer reach.
    ///
    /// It carries BOTH microphone failure shapes, because to the photographer they are one fact ("the mic was on and
    /// it didn't work"): a graph attach that was refused, and a clip that sealed WITHOUT the sound the user asked for
    /// (workline AN4 — Carl's decision is keep the footage and say so, so this is a warning about a clip that DID
    /// save, not a lost capture). The message is already user-ready copy; the owner shows it verbatim.
    var onMicrophoneGraphFailed: ((String) -> Void)?

    /// Variant G zoom: notified on the MAIN thread whenever the attached video device (and thus optical
    /// stops / zoom range) changes — cold start, flip, recovery. `deviceFactor` is the hardware's live
    /// `videoZoomFactor` (1 when unknown / camera-less). SimRig / XCTest publish
    /// `ZoomCapabilities.singleLensFallback`.
    var onZoomHardwareChanged: ((ZoomCapabilities, CGFloat) -> Void)?

    /// Set the switching flag under the lock and notify the owner on the main thread. Called on the
    /// camera `queue` at the start (true) and end (false) of a switch/select reconfiguration.
    private func setSwitching(_ value: Bool) {
        switchingLock.lock(); _isSwitching = value; switchingLock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onSwitchingChanged?(value) }
    }

    /// Whether the microphone is claimed. Default false (MUTED): the audio session uses a mixing
    /// category that claims no microphone, so other apps' audio (music, YouTube, podcasts) keeps
    /// playing while the camera is open. This is the whole point of the mute default — see
    /// `applyAudioSession()`.
    private(set) var microphoneEnabled = false

    // MARK: - Audio-session posture mirror (the guard the shutter could not otherwise make)

    /// What the shared audio session was last known to be doing about the MICROPHONE demand, in a shape the
    /// camera `queue` can read.
    ///
    /// WHY A MIRROR AND NOT A DIRECT READ. `AppAudioSession` is `@MainActor`; `startVideoRecording`'s body runs
    /// on the camera sample-buffer `queue`. Asking the owner directly from there means either a main-actor hop
    /// inside the queue block (which would either deadlock the shutter or trap, depending on how it is spelled)
    /// or a `MainActor.assumeIsolated` that is simply a lie on that queue. So the two facts are SNAPSHOTTED on
    /// main every time this session touches the audio posture, and the shutter reads the snapshot under a lock.
    ///
    /// Staleness is bounded by the resolver's own priority order: `.microphone` wins outright
    /// (`AppAudioSessionPlan.resolve` step 1), so no other demand arriving later can demote a raised microphone
    /// out from under this snapshot. The only things that can change it are this session's own
    /// `applyAudioSession()` and `stop()`, and both refresh it.
    private struct AudioSessionPosture {
        /// Is anyone holding the `.microphone` demand?
        let demandRaised: Bool
        /// Did a record-capable posture actually LAND on the shared session? (A raised demand whose category
        /// change was refused is exactly the state that produces a silent clip with the mic UI lit.)
        let recordCapable: Bool
    }

    private let audioPostureLock = NSLock()
    private var _audioPosture = AudioSessionPosture(demandRaised: false, recordCapable: false)

    /// The posture snapshot, readable from any thread (the camera `queue` is the caller that matters).
    private var audioPosture: AudioSessionPosture {
        audioPostureLock.lock(); defer { audioPostureLock.unlock() }; return _audioPosture
    }

    /// Re-read the shared audio session's microphone posture into the mirror. MAIN THREAD ONLY —
    /// `AppAudioSession` is `@MainActor`, exactly like `applyAudioSession()`, and for the same reason.
    private func snapshotAudioPosture() {
        let posture = MainActor.assumeIsolated { () -> AudioSessionPosture in
            AudioSessionPosture(
                demandRaised: AppAudioSession.shared.isRaised(.microphone),
                recordCapable: AppAudioSession.shared.appliedPlan?.isRecordCapable ?? false)
        }
        audioPostureLock.lock(); _audioPosture = posture; audioPostureLock.unlock()
    }

    /// WHICH ENTRY PATH last applied a microphone decision. Diagnostics only — nothing branches on it — but it
    /// is the field that turns "a clip came out silent" into "a clip came out silent AFTER a Light Table round
    /// trip", which is the difference between a report and a repro. Set by `ViewfinderModel` at each of the six
    /// places that can move the mic posture; `unattributed` means a caller that never said (the probes, a test).
    enum MicApplyRoute: String {
        /// `ViewfinderView.onAppear` — the camera screen mounting and honouring the persisted setting.
        case onAppear
        /// The scene returning to `.active` (AN4 A18's foreground re-claim).
        case scenePhase
        /// A tap on the mic tile — the only route that may prompt for permission.
        case toggle
        /// The sign-in gate suspending / resuming the camera (`setSuspendedByAuthGate`).
        case gate
        /// The Light Table taking the camera down on open and handing it back on return.
        case lightTable
        /// The scene leaving / re-entering the foreground, driving `stop()` / `start()`.
        case scene
        /// No caller claimed a route.
        case unattributed
    }

    private let micRouteLock = NSLock()
    private var _lastMicApplyRoute: MicApplyRoute = .unattributed

    /// Record the entry path about to move (or re-apply) the microphone posture. Safe from any thread.
    func noteMicApplyRoute(_ route: MicApplyRoute) {
        micRouteLock.lock(); _lastMicApplyRoute = route; micRouteLock.unlock()
    }

    /// The last recorded entry path (see `noteMicApplyRoute`). Safe from any thread.
    var lastMicApplyRoute: MicApplyRoute {
        micRouteLock.lock(); defer { micRouteLock.unlock() }; return _lastMicApplyRoute
    }

    /// Guards the three delegate-side audio diagnostics below, which are now written on ONE queue and read on
    /// ANOTHER (AN4 A21). They used to be camera-`queue`-confined and needed no lock, because the audio delegate
    /// callback and the shutter's reset both ran there; moving the microphone onto `audioQueue` is exactly what
    /// took that away. The lock is held around three integer/double operations and one clock comparison — no
    /// allocation, no string, no I/O — in a path that fires ~48 times a second, and the only other holders are the
    /// shutter and the stop, so contention is effectively nil.
    private let audioDiagLock = NSLock()

    /// Mic sample buffers HANDED to the recorder since the current recording started, counted whether or not the
    /// recorder accepted them. Written on `audioQueue` (the delegate) and read/reset on the camera `queue` (the
    /// shutter and the stop), both under `audioDiagLock`.
    ///
    /// It exists to separate the two failures the sealed-clip warning cannot tell apart: NO BUFFERS ARRIVED (the
    /// session was never record-capable, or no input was attached) versus BUFFERS ARRIVED AND WERE REFUSED (the
    /// writer input was not ready, or they landed before the writer session opened).
    private var audioBuffersDelivered = 0

    /// WALL-CLOCK ARRIVAL SPACING of the mic buffers (AN4 A20): the previous buffer's arrival time, and the widest
    /// gap ever seen between two consecutive arrivals during the current recording. Guarded by `audioDiagLock`
    /// alongside `audioBuffersDelivered` and reset with it at the shutter. `lastAudioArrival == 0` is the
    /// "nothing has arrived yet" sentinel, so the first buffer of a clip never invents a gap out of the idle time
    /// before it.
    ///
    /// It answers the question `audioDelivered` cannot: buffers that never arrived were lost SOMEWHERE, and a
    /// starved delegate and a stopped microphone lose them with the same silence. A mic delivering normally spaces
    /// arrivals ~21 ms apart. A single wide gap says delivery STOPPED and restarted.
    ///
    /// READ IT DIFFERENTLY FROM A21 ONWARD. Before the split, a gap near 250 ms named the 4 Hz detect/embed/match
    /// pass on the shared serial queue, and 871 ms named that pass compounding with a background render. The
    /// microphone no longer sits behind either, so a large value can no longer mean preview contention — it now
    /// points at the audio session or the hardware route. Tens of milliseconds is the healthy reading.
    private var lastAudioArrival: CFTimeInterval = 0
    private var maxAudioArrivalGap: CFTimeInterval = 0

    /// The audio-side facts captured at the instant a recording started, held until `stopVideoRecording` can
    /// write them out with the recorder's own totals. Camera-`queue`-confined. Nil before the first recording.
    private var captureAudioDiagStart: CaptureAudioDiagStart?

    /// DROPPED VIDEO FRAMES, and WHY (AN4 A21 phase 3b). `alwaysDiscardsLateVideoFrames` is left at its default
    /// `true`, so when the delegate cannot keep up AVFoundation throws frames away for us. Until A21
    /// `captureOutput(_:didDrop:from:)` was not implemented at all, so those frames left NO record anywhere: the
    /// only evidence was `videoFrames / videoSpan` coming out below the target and the loss being INFERRED from
    /// it. Inference is what made build 2234's investigation take three builds. Now the drops are counted, and
    /// counted BY REASON, because the reasons point in opposite directions:
    ///
    ///   * `OutOfBuffers`   — the pool is exhausted because WE are holding buffers too long. Downstream is too
    ///                        slow: this is the starvation signature, and the number A21 is meant to drive to 0.
    ///   * `Discontinuity`  — the CAPTURE side stalled and the stream broke. Not our delegate's fault; look at
    ///                        the session, the format, or an interruption.
    ///   * `FrameWasLate`   — a frame arrived too late to be delivered. Reported when the delegate is slow but
    ///                        the pool is not yet exhausted; the milder cousin of `OutOfBuffers`.
    ///   * `other`          — the attachment was absent or is a reason AVFoundation added later. Bucketed rather
    ///                        than dropped, so an unrecognised reason can never make the total disagree with the
    ///                        breakdown. (Never instrument one arm of a branch — the A12 scar.)
    ///
    /// ALL FIVE ARE CAMERA-`queue`-CONFINED, and stay lock-free: `didDrop` is delivered on the same queue as
    /// `didOutput` for the SAME output, and `videoOutput` still uses `queue`. Only the AUDIO output moved to its
    /// own queue in A21, and `AVCaptureAudioDataOutputSampleBufferDelegate` declares no drop callback at all —
    /// which is precisely why the audio side has to account for its losses by hand.
    private var videoFramesDropped = 0
    private var videoDropsLate = 0
    private var videoDropsOutOfBuffers = 0
    private var videoDropsDiscontinuity = 0
    private var videoDropsOther = 0

    /// WHERE THE PREVIEW LANE'S SHARE OF THE FRAME BUDGET GOES (AN4 A22). The drop counters above bound how OFTEN
    /// we overrun the ~33.3 ms slot a 30 fps camera gives us — build 2238 lost 57 of 216 arrivals, 26% — but a
    /// 1 ms overrun and a 30 ms overrun produce the identical drop count, so they say nothing about how BADLY.
    /// These say how badly, for the half of the work that belongs to the preview:
    ///
    ///   * `previewFramesTimed`   — frames that cleared the ~18 fps gate and therefore did any preview work at all.
    ///   * `previewRenderSeconds` — total time inside `cgImage(from:)` (the CoreImage decode + orient + rasterise).
    ///   * `previewDeliverSeconds`— total time inside the delegate call, which is where the viewfinder's
    ///                              obscure/recognition work runs. Split from the render because the two have
    ///                              entirely different owners and entirely different fixes.
    ///
    /// ACCUMULATED UNCONDITIONALLY, not gated on `isRecording`. They are zeroed at the shutter and snapshotted at
    /// the stop, both on THIS queue, so the window they describe is already exactly the clip — and a new
    /// `isRecording` branch in the hottest path in the app would be a capture-path change to buy nothing.
    ///
    /// CAMERA-`queue`-CONFINED and lock-free, for the same reason the five drop counters above are: the video
    /// `didOutput` branch, the shutter and the stop all run on `queue`. Only the AUDIO output moved off it in A21.
    private var previewFramesTimed = 0
    private var previewRenderSeconds: CFTimeInterval = 0
    private var previewDeliverSeconds: CFTimeInterval = 0

    // MARK: - Camera Format (aspect + quality)

    /// Frozen Format snapshot applied to photo prioritization / video preset / recording crop.
    /// Written from `applyCaptureFormat` (camera `queue`) and read from capture + recording paths.
    private let formatLock = NSLock()
    private var formatConfig = CaptureFormatSessionConfig(
        mode: .photo,
        aspect: CaptureFormatSettings.defaultPhotoAspect,
        photoQuality: CaptureFormatSettings.defaultPhotoQuality,
        videoQuality: CaptureFormatSettings.defaultVideoQuality)
    /// Device capability flags — Better (1080p60) / Best (4K30). No silent downgrade: UI disables chips.
    private var _videoBetterAvailable = true
    private var _videoBestAvailable = true
    /// Main-thread mirror of Better/Best availability for `CaptureFormatSettings` / Format sheet.
    var onVideoQualityAvailabilityChanged: ((_ better: Bool, _ best: Bool) -> Void)?
    /// Main-thread max still pixel count (width × height) for photo quality MB labels.
    var onPhotoQualityPixelCountChanged: ((_ pixelCount: Int?) -> Void)?

    var isVideoBetterAvailable: Bool {
        formatLock.lock(); defer { formatLock.unlock() }; return _videoBetterAvailable
    }
    var isVideoBestAvailable: Bool {
        formatLock.lock(); defer { formatLock.unlock() }; return _videoBestAvailable
    }

    /// Current Format config (copy). Safe to call from any queue.
    func currentCaptureFormat() -> CaptureFormatSessionConfig {
        formatLock.lock(); defer { formatLock.unlock() }
        return formatConfig
    }

    /// Cached window-scene interface orientation, used to choose the upright
    /// `CGImagePropertyOrientation`. Updated on the MAIN thread (configure + device-orientation
    /// notifications) and read on the camera background `queue`, so all access goes through the lock.
    private let orientationLock = NSLock()
    private var cachedInterfaceOrientation: UIInterfaceOrientation = .portrait

    // MARK: - Orientation diagnosis harness (DEV-GATED, item 5 — instrument, do not blind-fix)
    //
    // The LIVE PREVIEW orientation regressed once before (the RotationCoordinator rework rotated portrait
    // 90deg CCW), so the landscape mapping is being fixed FROM EVIDENCE, not guessed. This harness is the
    // evidence collector. It is OPT-IN and changes NOTHING about the default preview path: with diagnostics
    // off and no override set, `uprightOrientation()` returns exactly the proven device-orientation value.
    //
    // (a) READOUT: while `orientationDiagnosticsEnabled` is true a SEPARATE `RotationCoordinator` is stood up
    //     PURELY to read `videoRotationAngleForHorizonLevelPreview` — it does NOT drive the preview. The frame
    //     path logs the live angle alongside the `CGImagePropertyOrientation` it actually applied, continuously
    //     as the phone rotates, via `os_log`. So we can SEE, on device, which angle pairs with which orientation.
    // (b) PROBE: `previewOrientationOverride` lets a dev pin the live preview to one of the 4 candidate
    //     orientations and CYCLE through them, so the correct landscape mapping can be read off in ONE build.
    //
    // All three are guarded by `orientationLock` (written on main from the dev controls / KVO, read on the camera
    // queue in `uprightOrientation`). RUNTIME state, never a `#if` — the device build is byte-identical and just
    // never enters the harness unless a dev turns it on.
    private var orientationDiagnosticsEnabled = false
    /// When non-nil, the LIVE PREVIEW is forced to this orientation instead of the resolved device value — the
    /// dev probe that cycles the 4 candidates. nil (default) = no override, proven path stands.
    private var previewOrientationOverride: CGImagePropertyOrientation?
    /// A DIAGNOSTIC-ONLY `RotationCoordinator`, stood up only while diagnostics are on, to READ the preview
    /// angle for the log. It never feeds the preview orientation (that is the device-orientation path). Bound to
    /// the attached `AVCaptureDevice`, so it is rebuilt on a flip; torn down with `diagPreviewAngleObservation`.
    private var diagRotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var diagPreviewAngleObservation: NSKeyValueObservation?
    /// The latest angle the diagnostic coordinator reported (degrees clockwise), for the frame-path log line.
    /// Written on the KVO callback (main), read on the camera queue — both under `orientationLock`.
    private var diagCoordinatorPreviewAngle: CGFloat?
    /// Throttle for the per-frame orientation log so it doesn't flood the device console at ~18fps. Logs at most
    /// ~4x/sec and only when the (angle, applied-orientation) pair changes. Confined to the camera queue.
    private var lastDiagLogTime: CFTimeInterval = 0
    private var lastDiagLoggedOrientation: CGImagePropertyOrientation?
    private var lastDiagLoggedAngle: CGFloat?
    /// Notified (on the MAIN thread) with a short human-readable readout of the live orientation diagnosis —
    /// the coordinator preview angle, the device orientation, the `CGImagePropertyOrientation` actually applied,
    /// and the probe override — so the owning `ObservableObject` can mirror it into a `@Published` for the
    /// VIEWFINDER overlay (item 5). Fed from the same throttled change path that writes the `os_log` line, so it
    /// updates ~4x/sec at most and only when the pairing changes. Set by the owner; nil unless diagnostics are on.
    var onOrientationDiagnostic: ((String) -> Void)?
    /// The four candidate LIVE-PREVIEW orientations the probe cycles through, in a fixed order so the dev can
    /// step deterministically: the proven portrait value first, then the two landscapes, then upside-down. The
    /// front camera's mirror is applied on top in `uprightOrientation()`, so these are the REAR (un-mirrored)
    /// candidates — cycling them on the front camera maps through the same mirror the proven table uses.
    static let previewOrientationCandidates: [CGImagePropertyOrientation] = [.right, .up, .down, .left]

    // Throttle detection to ~18fps regardless of camera frame rate.
    private var lastFrameTime: CFTimeInterval = 0
    private let minFrameInterval: CFTimeInterval = 1.0 / 18.0

    /// CAMERA-LESS SIMULATOR RIG still seed (issue #153 item 55 revert). The Simulator has no camera, so the real
    /// `AVCaptureSession` path would fail to attach an input and fire the loud `.noInput` path. When a rig is active
    /// (`SimRig.active`) `configure()` SKIPS the real session entirely and seeds a device-shaped `CGImage` here, and
    /// `capturePhoto` hands it straight back — so the viewfinder rigs (`-ShutterFeedbackRig` etc.) drive the real
    /// press path end to end with no hardware and no `AVCapturePhotoOutput`. Nil off the rig. Guarded by
    /// `seededStillLock`. RUNTIME-gated via `SimRig.active`, never a `#if simulator` — identical, dormant code on a
    /// real device, so what the rig drives is what ships.
    private let seededStillLock = NSLock()
    private var seededStill: CGImage?
    /// The device-shaped frame the SimRig pushes once to the detection delegate on `start()`, so the preview renders
    /// under the shutter button (mirroring a real frame delivery). Set on the main thread in `configureSimRig`,
    /// which completes before `start()` dispatches the queue read. Nil off the rig.
    private var simRigSeedFrame: CGImage?

    init(position: AVCaptureDevice.Position = .back) {
        self.position = position
        super.init()
    }

    func configure() {
        // configure() is called from SwiftUI .onAppear on the main thread. The orientation observers are
        // removed in stop() (onDisappear), so (re)register them on EVERY appear and seed the cache with
        // the current interface orientation. This part must run each time.
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(interfaceOrientationDidChange),
            name: UIDevice.orientationDidChangeNotification,
            object: nil)
        refreshInterfaceOrientation()

        // RUNTIME-ERROR OBSERVER (#553). After startRunning() the session can still emit a runtime error for
        // a live hardware fault — another app (a call, FaceTime, Control Center) seizing the camera, a hardware
        // interrupt, or mediaserverd crashing. Without an observer that fault is INVISIBLE: the viewfinder
        // freezes on its last frame, no delegate fires, and the only escape is a force-quit. The item-55 REVERT
        // (see the top-of-file note) removed the OLD observer because the SELF-HEAL loop inside it (re-pinning a
        // rejected 48MP format) wedged mediaserverd — the observer itself was never the problem. This one is
        // MINIMAL: it only SURFACES the error (log + delegate). No self-heal, no format re-pin, no session
        // restart — so it cannot reintroduce the wedge. Registered alongside the orientation observer (both
        // re-registered on every configure() and removed in stop()); scoped to `session` so only this session's
        // faults fire it. Harmless when the session never runs (SimRig / XCTest host): no runtime error is ever
        // posted for a session that isn't started.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionRuntimeError(_:)),
            name: .AVCaptureSessionRuntimeError,
            object: session)

        // Inputs/outputs survive a stop() (only stopRunning() is called), so configuring them again on a
        // re-appear (e.g. returning from Settings) double-adds the input: canAddInput becomes false, the
        // failure path nils videoInput, and the live input is orphaned -> the flip then jams. Set up the
        // session graph ONCE. (#99)
        //
        // Exception: a first attach that FAILED (permission denied at cold start, then granted in
        // Settings) leaves `isConfigured == true` with `hasInput == false`. Re-running the full graph
        // would still be wrong (outputs must not double-add), but retrying ONLY the input is required
        // or `start()` can never recover after the user fixes access.
        if isConfigured {
            if !hasInput && !SimRig.active && !CameraSession.isHostedTest {
                session.beginConfiguration()
                addInput(for: position)
                pinConnectionMirroringOff()
                session.commitConfiguration()
                rebuildDiagnosticCoordinatorIfEnabled()
                publishZoomHardware()
            }
            return
        }
        isConfigured = true

        // CAMERA-LESS SIMULATOR RIG (issue #153 item 55 revert). On a Simulator there is no camera, so the real
        // session graph below would fail to attach an input and fire the loud `.noInput` path. When a rig is
        // active (`SimRig.active`) we SKIP the real `AVCaptureSession` entirely and seed a device-shaped still, so
        // the real press path (`capturePhoto` -> the obscure pipeline -> review) runs end to end with no hardware.
        // Runtime-gated, so this is identical, dormant code on a real device — never a `#if simulator` that compiles
        // out and so can't be trusted. (The item-55 video-frame still cache is gone; the rig now seeds a ready-made
        // `CGImage` that `capturePhoto` returns directly, since the proven path has no live-frame still.)
        if SimRig.active {
            configureSimRig()
            // Single-lens fallback: sim has no virtual multi-cam / switch-over factors.
            publishZoomHardware()
            return
        }
        // XCTEST HOST: a unit-test run has no camera and no rig seeding — leave the session dormant so the
        // real attach below never fires the camera-less "input failed to attach" failure. The model tests
        // feed frames straight to the detection delegate, so a dormant camera changes nothing they assert.
        if CameraSession.isHostedTest {
            publishZoomHardware()
            return
        }

        session.beginConfiguration()
        // PROVEN: the `.photo` preset (build 412). It hands the still output a full-resolution still and the data
        // output a sane preview-sized frame, and — crucially — it lets the front/back FLIP add a second video input
        // reliably. Item 55's `.inputPriority` + hand-pinned 48MP-class video format is what wedged the camera and
        // broke the flip on the iPhone 17 Pro (issue #153 item 55); we do NOT pin a device format here.
        session.sessionPreset = .photo
        // Manage the audio session OURSELVES (do not let the capture session auto-configure it). With
        // this left true (the default), starting an AVCaptureSession seizes the app's audio session and
        // interrupts whatever else is playing — even though we capture NO audio — which is exactly why
        // opening the camera stops YouTube. False here + the explicit mixing category in
        // applyAudioSession() = polite by default: other audio keeps playing.
        session.automaticallyConfiguresApplicationAudioSession = false
        addInput(for: position)
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        // THE MIC SAMPLE STREAM (workline AN4), on ITS OWN serial queue (A21). It shared `queue` with `videoOutput`
        // until the shared queue was measured starving one stream or the other on a real phone — see `audioOutput`
        // and `audioQueue` for the numbers and for why a dedicated queue rather than a QoS bump. The output alone
        // claims NO microphone — with no audio INPUT attached it has no connection — so adding it here does not
        // break the mute default.
        audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        // DELIBERATELY NOT the silently-conditional `if canAddOutput { addOutput }` the two adds above use. Two
        // reasons. First, this is a NEW output on a session with a scar history: whether an
        // `AVCaptureAudioDataOutput` can coexist with BOTH the photo output and the video data output on this
        // `.photo`-preset single-camera session is an OPEN EMPIRICAL QUESTION, and one the simulator cannot answer
        // (it never builds a real session at all — `configure` returns early above). Item 55's invisible wedge is
        // the standing reminder that this session's topology only tells the truth on device, so the result is
        // LOGGED either way and the device build is how we find out. Second, a refusal here means every mic-on
        // clip would come out silent, which is a failure, not a shrug — so it is an error, not a dropped `if`.
        let canAddAudioOutput = session.canAddOutput(audioOutput)
        log.info("camera: audio data output canAddOutput=\(canAddAudioOutput, privacy: .public) (preset=\(self.session.sessionPreset.rawValue, privacy: .public))")
        if canAddAudioOutput {
            session.addOutput(audioOutput)
        } else {
            log.error("camera: session REFUSED the audio data output — video cannot record sound on this session")
        }
        // No separate movie output (video/Live-Photo spine, Stage B): `AVCaptureMovieFileOutput` cannot coexist
        // with `videoOutput` (an `AVCaptureVideoDataOutput`) on a single-camera session, so recording is done by
        // `recorder` (an `AVAssetWriter`) fed from the SAME `videoOutput` sample-buffer stream — see `captureOutput`.
        configureResponsiveCapture()
        pinConnectionMirroringOff()
        session.commitConfiguration()
        // Seed the polite (muted) audio session so other audio keeps playing the moment the camera
        // appears. microphoneEnabled is false by default, so this lands on the ambient/mixing branch.
        //
        // THIS LINE SURVIVES; the `syncAudioCaptureGraph` hop that used to follow it does NOT — see the note at
        // the end of this method. Everything from here down runs EXACTLY ONCE per process (the `isConfigured`
        // early return above is the whole point of this method), so nothing here may be load-bearing for a
        // RE-open. This call is not: it seeds the genuinely-first posture, and `start()` re-applies it on every
        // open after that.
        applyAudioSession()
        // Variant G: optical stops / range from the attached (preferably virtual multi-cam) device.
        publishZoomHardware()
        // Format: probe Better/Best on the cold-start camera (no silent downgrade in the sheet).
        publishVideoQualityAvailability()
        // THE GRAPH SYNC THAT USED TO SIT HERE IS GONE (AN4 A19), and its absence is the fix, not a tidy-up.
        //
        // It was added to honour a mic-on toggle that arrived BEFORE the session graph existed
        // (`ViewfinderView.onAppear` applies the persisted setting, and that can land ahead of this method, at
        // which point `syncAudioCaptureGraph` bailed on `isConfigured == false` and the attach was lost). It did
        // that correctly — ONCE. Sitting below the `isConfigured` early return, it ran exactly once per process,
        // on the first open. Meanwhile `stop()` detaches the audio input and drops the `.microphone` demand on
        // EVERY close. So every stop -> start cycle after the first left the mic torn down while
        // `microphoneEnabled` was still true and the tile still read ON: a silent clip with the mic UI lit, on
        // device, from either a cold-launch sign-in gate cycle or a Light Table round trip.
        //
        // `start()` now owns the restore — it runs on every open, which is where a per-open concern belongs —
        // and it covers this early-toggle case too, because every `configure()` call site in the app calls
        // `start()` immediately after it.
    }

    /// A LIVE-session runtime fault (#553): AVFoundation posted `AVCaptureSessionRuntimeError` for a hardware
    /// interruption after the session was running — the camera was seized, mediaserverd crashed, etc. SURFACE it
    /// loudly, do NOT try to self-heal (the item-55 revert removed the self-heal that wedged the camera; this
    /// observer deliberately does no format re-pin, no session restart). Log the error, then notify the delegate
    /// via the existing `.noInput` fail path. The viewfinder renders a loud "camera isn't available" message
    /// for `.noInput` (`ViewfinderModel.cameraState` -> `LivePreviewLayer`) AND drops the last published frame,
    /// so a seized camera leaves an honest message rather than a frozen last frame — exactly the failure this
    /// observer exists to catch. (Until the inline-message change this sentence described an intent the code
    /// did not have: `.noInput` raised a dismissable "Capture failed" alert with the stale frame still under it.)
    /// AVFoundation posts this on an internal queue; the delegate contract is "background queue", so no hop is
    /// needed here (the delegate already hops to main for its @Published writes).
    @objc private func sessionRuntimeError(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
        log.error("AVCaptureSession runtime error: \(error?.localizedDescription ?? "unknown", privacy: .public)")
        delegate?.cameraSession(self, didFailInputWith: .noInput)
    }

    // MARK: - Audio session (the mute default that lets other audio keep playing)

    /// Switch the microphone on/off. MUTED (the default) keeps a polite, mixing audio session so
    /// music / YouTube / podcasts keep playing while the camera is open; ON claims a record-capable
    /// session AND attaches the mic to the capture graph, so the next video or Live Photo records an
    /// audio track (workline AN4). Call on the main thread.
    ///
    /// RETURN VALUE: the ON direction's audio-session result, which is synchronous and therefore reportable.
    /// The OFF direction always returns true — its category change now happens AFTER the graph detach, on the
    /// camera queue, so it has not been attempted yet when this returns. An OFF refusal arrives on
    /// `onMicrophoneGraphFailed`, the same funnel the attach uses. No silent fallback either way.
    ///
    /// PERMISSION is the CALLER's job (`ViewfinderModel.applyMicrophone`), not this method's: only the caller knows
    /// whether the flip was user-initiated (a toggle tap, which may prompt) or incidental (a camera open honouring a
    /// persisted setting, which must never prompt).
    @discardableResult
    func setMicrophoneEnabled(_ enabled: Bool) -> Bool {
        microphoneEnabled = enabled
        // ORDER IS LOAD-BEARING, AND IT IS THE OPPOSITE ORDER IN EACH DIRECTION (A10). The category change and the
        // graph mutation each have to come second in one direction and first in the other, for the same underlying
        // reason: iOS will not let the session posture and the attached inputs disagree, in either arrangement.
        //
        //   ON  — SESSION FIRST, GRAPH SECOND. The audio session must already be record-capable and ACTIVE before
        //         the mic input joins the capture graph: attach onto a still-`.ambient` session and the input
        //         connects happily and then never delivers a single buffer — a silent clip with the mic UI lit,
        //         which is the exact failure mode this workline exists to avoid.
        //
        //   OFF — GRAPH FIRST, SESSION SECOND. The mirror image, and the bug this comment used to hide: it argued
        //         the ON case and applied that order to BOTH, with no direction check. Downgrading the category to
        //         `.ambient` while a mic input is STILL attached to a RUNNING capture session is a change iOS
        //         refuses, and `try session.setCategory(...)` in `AppAudioSession.apply` is the only statement that
        //         can throw for the OFF plan (the deactivate is already `try?`). That refusal came straight back
        //         here as `false` and popped "myClick couldn't update the microphone setting" on every single mute,
        //         while the mute itself worked perfectly. Detach the input first and the downgrade is accepted.
        //
        // The graph mutation CANNOT run inline on main either way. Every other session-graph mutation in this file —
        // `configure()`'s input retry, `swap(to:)`, `recoverInputIfNeeded()`, `applyCaptureFormat` — runs on the
        // camera sample-buffer `queue`, and that single-queue serialisation is what keeps a reconfigure from racing
        // a recording start. So the OFF direction's category change has to hop BACK to main after the detach:
        // `applyAudioSession` is `MainActor.assumeIsolated` over a `@MainActor` type, and running it on the camera
        // queue would TRAP at runtime, not warn.
        guard enabled else {
            queue.async { [weak self] in
                guard let self else { return }
                self.detachAudioInput()
                DispatchQueue.main.async {
                    guard !self.applyAudioSession() else { return }
                    self.announceMicrophoneFailure(Self.microphoneHandBackFailedMessage)
                }
            }
            return true
        }
        let ok = applyAudioSession()
        queue.async { self.syncAudioCaptureGraph() }
        return ok
    }

    /// The one sentence for "we could not give the audio channel back". Shared by the mute path and `stop()`,
    /// because to the photographer they are the same fact: the mic is off, or the camera is closed, and their
    /// music is still not playing. Founder voice — says what is true and what it means, does not scold, and does
    /// not pretend the clip or the setting was harmed, because neither was.
    static let microphoneHandBackFailedMessage =
        "myClick couldn't hand the sound back to your other apps. Music may stay paused until you close the camera."

    /// The one sentence for "the mic tile said ON, and the phone's audio was never set up to record it" (AN4 A19).
    /// Founder voice: states the fact, does not blame the photographer for a posture they never touched, offers the
    /// two things that actually work from where they are standing. It says NOTHING was recorded, because nothing
    /// was — a recording that never started must never look like one that did.
    static let microphoneSessionNotRecordCapableMessage =
        "The mic was on, but myClick didn't have the phone's audio set up to record. Nothing was recorded — switch the mic off and on again, or leave it off to record without sound."

    /// WOULD A MIC-ON RECORDING STARTED RIGHT NOW COME OUT SILENT? Pure, so the decision the shutter makes can be
    /// pinned by a test on a machine with no microphone (AN4 A19).
    ///
    /// WHY THIS EXISTS AT ALL — the two guards that were already on the shutter path could not, structurally, fire
    /// on the A19 defect:
    ///
    ///   * `audioInput != nil` — defeated by the `syncAudioCaptureGraph()` call one line above it. That re-sync is
    ///     right and closes a real toggle-versus-shutter race, but in the broken state it CREATES the input on the
    ///     spot, so the guard sees a freshly attached input and passes.
    ///   * `recommendedAudioSettingsForAssetWriter` — needs only a live capture CONNECTION and is indifferent to
    ///     the `AVAudioSession` category, so it returns a real dictionary and that guard passes too.
    ///
    /// Both ask the capture GRAPH. Neither asks the SESSION. This asks the session.
    ///
    /// - Parameters:
    ///   - microphoneEnabled: the photographer's toggle. False means nothing was promised, so nothing is wrong.
    ///   - demandRaised: is anyone holding `AppAudioSession.Demand.microphone`?
    ///   - recordCapable: did a record-capable posture actually LAND on the shared session? A raised demand whose
    ///     category change was REFUSED is still silent, which is why both facts are required rather than either.
    static func audioInputWouldRecordSilently(microphoneEnabled: Bool,
                                              demandRaised: Bool,
                                              recordCapable: Bool) -> Bool {
        guard microphoneEnabled else { return false }
        return !(demandRaised && recordCapable)
    }

    // MARK: - The mic-on shortfall verdict

    /// "The microphone was on, but no sound was recorded." Nothing at all came through.
    static let microphoneRecordedNoSoundMessage =
        "The microphone was on, but no sound was recorded. The video was saved without audio."

    /// Under HALF the clip has sound. "Most" is literally true in this band and nowhere else.
    static let microphoneRecordedLittleSoundMessage =
        "The microphone was on, but most of the sound didn't record. The video was saved with only part of its audio."

    /// The band A19 could not report (AN4 A20): materially short, but more than half there. Founder voice, and
    /// deliberately NOT the "most of the sound" sentence — a clip that kept two-thirds of its audio has not lost
    /// most of it, and a warning that overstates what happened teaches the photographer to disregard the next one.
    static let microphoneRecordedShortSoundMessage =
        "The microphone was on, but some of the sound didn't record. The video was saved with a shorter soundtrack than its picture."

    /// HOW SHORT OF THE PICTURE THE SOUND MAY FALL before myClick says so, as a fraction of the video's span.
    ///
    /// A19 set this at 0.5 and build 2234 proved the blind band real: two clips came back at 61.9% and 57.1% —
    /// missing roughly two of every five mic buffers — and both sat just ABOVE the line, so the photographer was
    /// told nothing about footage whose sound dies well before the picture does. A threshold that a real,
    /// reproducible, 40%-loss defect passes cleanly is not a threshold.
    ///
    /// WHY 0.8 AND NOT TIGHTER. The floor has to clear every shortfall a HEALTHY clip can show, because a false
    /// alarm about sound that is actually fine is its own harm — it trains the photographer to ignore the warning
    /// that matters. On the shortest clip that gets this far (the `videoSpan > 0.5` gate below), the known-healthy
    /// losses are the deliberate head-drop of one or two buffers before the writer session opens (~43 ms, see
    /// `appendAudio`) plus about one buffer of tail rounding — near 10% of a 0.6 s clip, and proportionally less on
    /// anything longer. 0.8 sits at twice that worst case while still catching both 2234 runs with room to spare,
    /// and would catch a milder future variant of the same defect that 0.5 would wave through.
    static let audioShortfallReportingFloor = 0.8

    /// The photographer-facing sentence for a mic-on clip whose audio did not come out, or nil when there is
    /// nothing to say. Pure, so the BANDS can be pinned by a test — which is the point: the defect above lived
    /// precisely in the band nothing asserted on.
    ///
    /// - Parameters:
    ///   - audioSpan: seconds of sound actually appended (the SUM of the appended buffers' durations).
    ///   - videoSpan: seconds of picture actually appended.
    static func audioShortfallMessage(audioSpan: Double, videoSpan: Double) -> String? {
        // A non-finite span is a broken measurement, not a verdict about the clip. Say nothing rather than accuse
        // the photographer's footage on the strength of a NaN.
        guard audioSpan.isFinite, videoSpan.isFinite else { return nil }
        // Checked BEFORE the short-clip gate: no sound at all is worth saying however brief the clip was.
        if audioSpan <= 0 { return microphoneRecordedNoSoundMessage }
        // Below half a second there is not enough clip for the ratio to mean anything — the head-drop alone is a
        // large fraction of it.
        guard videoSpan > 0.5 else { return nil }
        if audioSpan < videoSpan * 0.5 { return microphoneRecordedLittleSoundMessage }
        if audioSpan < videoSpan * audioShortfallReportingFloor { return microphoneRecordedShortSoundMessage }
        return nil
    }

    /// Attach or detach the mic INPUT so the capture graph matches `microphoneEnabled`. The audio *output* stays in
    /// the graph from `configure()` onward; the INPUT is the thing that claims the microphone hardware, so the input
    /// is what goes away when the toggle is muted. Nothing else makes the polite default true at the hardware level.
    ///
    /// MUST run on the camera sample-buffer `queue`. It owns its own `beginConfiguration`/`commitConfiguration`
    /// pair, and that queue is where every other graph mutation in this file runs — serialising here is the whole
    /// reason a reconfigure cannot land mid-clip.
    ///
    /// MID-RECORDING IS INERT, deliberately (workline AN4 decision 6): a toggle flipped while a clip is rolling
    /// changes nothing until the NEXT clip. `beginConfiguration` on a running session mid-write is precisely the
    /// wedge `applyCaptureFormat` refuses for the same stated reason ("never beginConfiguration mid-clip"), and
    /// splicing an audio track into or out of a half-written movie is not a behaviour worth having.
    private func syncAudioCaptureGraph() {
        guard isConfigured, !SimRig.active, !CameraSession.isHostedTest else { return }
        guard !recorder.isRecording else {
            log.info("camera: mic toggle deferred — recording lock (it takes effect on the next clip)")
            return
        }
        guard microphoneEnabled else {
            detachAudioInput()
            return
        }
        guard audioInput == nil else { return }
        guard let device = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device) else {
            announceMicrophoneFailure("myClick couldn't reach the microphone. Videos will record without sound.")
            return
        }
        session.beginConfiguration()
        let added = session.canAddInput(input)
        if added {
            session.addInput(input)
            audioInput = input
        }
        session.commitConfiguration()
        if !added {
            announceMicrophoneFailure("myClick couldn't switch the microphone on. Videos will record without sound.")
        }
    }

    /// Drop the mic input from the graph whatever the toggle says. Camera `queue` only (it configures the session).
    /// Safe with nothing attached.
    private func detachAudioInput() {
        guard let input = audioInput else { return }
        session.beginConfiguration()
        session.removeInput(input)
        audioInput = nil
        session.commitConfiguration()
    }

    /// Log a microphone failure and hand its already-user-ready sentence to the owner on the MAIN thread. One
    /// funnel so the log line and the on-screen line can never describe different failures.
    private func announceMicrophoneFailure(_ message: String) {
        log.error("camera: microphone failure — \(message, privacy: .public)")
        DispatchQueue.main.async { [weak self] in self?.onMicrophoneGraphFailed?(message) }
    }

    /// Raise or drop the camera's MICROPHONE demand on the app-wide audio-session owner, matching the current
    /// `microphoneEnabled` state. Returns false (no silent fallback) if the session could not be configured, so
    /// the UI can revert + tell the user.
    ///
    /// AN4 Part 2 — this method used to set the category on `AVAudioSession.sharedInstance()` itself, and it was
    /// one of FOUR places in the app that did. Once a playback surface could also want sound, whoever ran last
    /// won SILENTLY: the Light Table is reachable while the camera is alive, so unmuting a clip there could drop
    /// this record-capable session out from under a mic-on capture, and the capture would seal a silent track
    /// with the mic UI lit. `AppAudioSession` now takes the UNION of the demands and derives one category, so
    /// the camera states what it NEEDS rather than what the session should BE. Both the record posture and the
    /// polite mixing default are unchanged — they moved to `AppAudioSessionPlan.resolve`, which spells out why
    /// `.mixWithOthers` is absent from the record branch (Carl's decision 8) and why `.ambient` is the default.
    ///
    /// MAIN THREAD ONLY — `AppAudioSession` is `@MainActor`, and all three callers (`configure()`, `start()` and
    /// `setMicrophoneEnabled`) already document that they run on main. `start()` asserts it rather than only
    /// saying it.
    @discardableResult
    private func applyAudioSession() -> Bool {
        let ok = MainActor.assumeIsolated { () -> Bool in
            if microphoneEnabled {
                return AppAudioSession.shared.raise(.microphone, owner: self)
            }
            return AppAudioSession.shared.drop(.microphone, owner: self)
        }
        // Refresh the queue-readable mirror from what ACTUALLY landed, not from what we asked for — a refused
        // category change leaves the demand raised and the session unable to record, which is precisely the
        // state the shutter's posture guard exists to catch (see `AudioSessionPosture`).
        snapshotAudioPosture()
        return ok
    }

    /// Configure the camera-less SimRig path (issue #153 item 55 revert): no `AVCaptureSession`, just a device-shaped
    /// still seeded for `capturePhoto`. `hasInput` is set true so the owner's fail-loud `.noInput` UI never shows; the
    /// still seed is set immediately so a press the instant the rig loads already has a frame to grab. `start()` then
    /// pushes the same frame once to the detection delegate so the live preview renders (the shutter button sits over
    /// it). DEBUG-rig only at the call site (gated by `SimRig.active`), but plain runtime code so the device build is
    /// byte-identical and just never enters it.
    private func configureSimRig() {
        hasInput = true
        let frame = DeviceShapedImage.portrait()
        seededStillLock.lock(); seededStill = frame; seededStillLock.unlock()
        simRigSeedFrame = frame
    }

    /// Belt-and-suspenders for the camera-flip/mirror bug (issue #4): pin AVFoundation's own mirroring
    /// OFF on the video-data-output connection so it never adds a mirror on top of the deterministic
    /// `.oriented(...)` transform we already apply in `cgImage(from:)`.
    ///
    /// SCOPE + EVIDENCE. This covers `videoOutput` ALONE — the sample-buffer stream feeding the preview and the
    /// recorder. `photoOutput`'s connection is deliberately left alone. The documented cause behind issue #4 was
    /// CACHED-POSITION DRIFT after a flip (`automaticallyAdjustsVideoMirroring` re-resolving against a stale
    /// position), not AVFoundation spontaneously mirroring a connection we never asked it to; there is no
    /// `AVCaptureVideoPreviewLayer` in this app, which is where the auto-mirror default usually bites. Keeping
    /// the pin is still right — it makes the mirror state deterministic across flips — but do not read it as a
    /// pipeline-wide "nothing is ever mirrored" guarantee. Capability-gated (`isVideoMirroringSupported`) —
    /// older paths simply skip it, never a crash. Must be called inside a session configuration block.
    private func pinConnectionMirroringOff() {
        guard let connection = videoOutput.connection(with: .video),
              connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = false
    }

    /// Zero-shutter-lag + responsive capture (issue #40). These make the GRAB instant: the frame that
    /// lands is the one from the press instant (pulled from the rolling buffer), not whatever the
    /// sensor produces after the tap round-trip, and the next shot can fire while a previous one is
    /// still finishing. Each is capability-gated (`isXxxSupported`) — older devices simply don't get
    /// the optimisation, never a crash. Must be set INSIDE the session configuration block AND after
    /// the output is added (these are properties of the configured `AVCapturePhotoOutput`).
    ///
    /// FAIL-CLOSED is unaffected: this only changes WHICH frame the output hands back and how quickly,
    /// never the obscure pass. The frame is still processed in-memory and the obscured result written;
    /// the raw frame never touches disk.
    private func configureResponsiveCapture() {
        // Photo quality ceiling follows Format Standard/High. Standard keeps the rapid-fire `.speed`
        // ceiling (shutter-jam fix); High raises it to `.quality` for full detail. Must be set BEFORE
        // per-capture `photoQualityPrioritization`. ZSL / responsive / fast-capture stay as proven.
        formatLock.lock(); let photoQ = formatConfig.photoQuality; formatLock.unlock()
        applyPhotoQualityCeiling(photoQ)
        // Zero-shutter-lag: return the buffered frame from the moment of the press.
        if photoOutput.isZeroShutterLagSupported {
            photoOutput.isZeroShutterLagEnabled = true
        }
        // Responsive capture: let the next capture begin before the previous one's processing finishes
        // (so rapid-fire presses don't serialise on the output).
        if photoOutput.isResponsiveCaptureSupported {
            photoOutput.isResponsiveCaptureEnabled = true
            // Fast-capture prioritisation can only be enabled while responsive capture is on; it trades
            // a touch of quality under rapid fire for not dropping shots.
            if photoOutput.isFastCapturePrioritizationSupported {
                photoOutput.isFastCapturePrioritizationEnabled = true
            }
        }
        // Mode A depth-guided DoF: enable depth delivery when the active photo format supports it.
        // Absence is normal (single-camera / unsupported format) — shutter still works; DoF falls back
        // to segmentation. Never blocks configure.
        if photoOutput.isDepthDataDeliverySupported {
            photoOutput.isDepthDataDeliveryEnabled = true
        }
    }

    /// Set the photo-output quality ceiling from Format Standard / High. Call inside a session
    /// configuration block when possible; safe after the output is attached.
    private func applyPhotoQualityCeiling(_ quality: PhotoCaptureQuality) {
        photoOutput.maxPhotoQualityPrioritization =
            CaptureFormatPipeline.maxPhotoQualityPrioritization(quality)
    }

    /// Apply Format settings to the live session. **No mid-recording reconfigure** — returns `false` and
    /// leaves the session graph untouched when a clip is rolling (or `allowReconfigure` is false). The
    /// desired config is still stashed so the next idle apply / recording start sees it. Session work
    /// runs on the camera `queue` (fire-and-forget, never blocks the caller).
    @discardableResult
    func applyCaptureFormat(_ config: CaptureFormatSessionConfig, allowReconfigure: Bool = true) -> Bool {
        if SimRig.active || CameraSession.isHostedTest {
            formatLock.lock()
            formatConfig = config
            _videoBetterAvailable = true
            _videoBestAvailable = true
            formatLock.unlock()
            DispatchQueue.main.async { [weak self] in
                self?.onVideoQualityAvailabilityChanged?(true, true)
                self?.onPhotoQualityPixelCountChanged?(PhotoCaptureQuality.defaultEstimatePixelCount)
            }
            return true
        }
        // Synchronous recording lock — never beginConfiguration mid-clip.
        if recorder.isRecording || !allowReconfigure {
            formatLock.lock()
            formatConfig = config
            formatLock.unlock()
            log.error("camera: Format apply deferred — recording lock (no mid-clip reconfigure)")
            return false
        }
        formatLock.lock()
        formatConfig = config
        formatLock.unlock()
        queue.async {
            // Re-check on the camera queue: recording may have started since the sync gate.
            guard !self.recorder.isRecording else {
                self.log.error("camera: Format apply aborted on queue — recording started")
                return
            }
            self.publishVideoQualityAvailability()
            guard self.isConfigured else { return }
            self.session.beginConfiguration()
            let preferred = CaptureFormatPipeline.preferredSessionPreset(
                mode: config.mode, videoQuality: config.videoQuality)
            if self.session.canSetSessionPreset(preferred) {
                self.session.sessionPreset = preferred
            } else if preferred != .photo {
                // Fail loud: do not silently land on a different labeled preset.
                self.log.error(
                    "camera: cannot set Format preset \(preferred.rawValue, privacy: .public) for \(config.videoQuality.rawValue, privacy: .public) — leaving prior preset")
            }
            self.applyPhotoQualityCeiling(config.photoQuality)
            self.pinConnectionMirroringOff()
            self.session.commitConfiguration()
            if config.mode == .video {
                self.applyVideoFrameRate(config.videoQuality)
            }
        }
        return true
    }

    /// Pin the active device's frame rate to the Format video quality. Fail loud (log) when the
    /// active format cannot deliver — never silently set a different fps under the same label.
    private func applyVideoFrameRate(_ quality: VideoCaptureQuality) {
        guard let device = videoInput?.device else { return }
        let fps = Int32(quality.targetFrameRate)
        let duration = CMTime(value: 1, timescale: fps)
        let supports = device.activeFormat.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= Double(fps) + 0.01 && $0.maxFrameRate >= Double(fps) - 0.01
        }
        guard supports else {
            log.error("camera: active format cannot deliver \(fps) fps for \(quality.rawValue, privacy: .public)")
            return
        }
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            log.error("camera: failed to set Format frame rate: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Re-probe Better/Best on the attached device and notify the owner on the main thread.
    private func publishVideoQualityAvailability() {
        let device = videoInput?.device
        let avail = CaptureFormatPipeline.videoAvailability(on: device)
        formatLock.lock()
        _videoBetterAvailable = avail.better
        _videoBestAvailable = avail.best
        formatLock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.onVideoQualityAvailabilityChanged?(avail.better, avail.best)
        }
        publishPhotoQualityPixelCount()
    }

    /// Publish max still pixel count for Format photo quality MB brackets.
    private func publishPhotoQualityPixelCount() {
        let count = CaptureFormatPipeline.maxStillPixelCount(
            from: photoOutput, device: videoInput?.device)
        DispatchQueue.main.async { [weak self] in
            self?.onPhotoQualityPixelCountChanged?(count)
        }
    }

    /// Notification handler for device-orientation changes. Posted on the main thread.
    @objc private func interfaceOrientationDidChange() { refreshInterfaceOrientation() }

    /// Resolves the orientation to drive the upright-capture transform and stores it under the lock.
    /// The scene read touches `UIApplication`, which is main-thread-only — hop to main if we're not
    /// already there.
    ///
    /// LANDSCAPE-CAPTURE FIX (issue #167). We SOURCE orientation from the PHYSICAL device, not the window
    /// scene. `UISupportedInterfaceOrientations` (project.yml) allows Portrait + LandscapeLeft +
    /// LandscapeRight, so the interface DOES rotate — but the window scene's `interfaceOrientation` can lag
    /// the physical turn, and the capture path needs the upright axis the instant a frame is taken.
    /// Sourcing the capture orientation from the window scene risked picking a stale branch of
    /// `captureOrientation(for:position:)`, so a photo shot mid-rotation could be rotated into the wrong
    /// frame (saved 90deg-wrong) with the obscure boxes — computed in that same wrong upright space —
    /// following the wrong axis (the leak Carl's screenshot showed). The PHYSICAL device orientation is
    /// what we actually want, and the app already watches it (for the glyph counter-rotation). So prefer
    /// the device orientation here, mapping it to the equivalent interface orientation through the
    /// device<->interface inversion in `interfaceOrientation(forDevice:)`, and fall back to the window
    /// scene only when the device orientation is flat/unknown (face-up/-down on a table, where there is no
    /// meaningful capture orientation and the last good value should stand).
    private func refreshInterfaceOrientation() {
        if Thread.isMainThread {
            let device = UIDevice.current.orientation
            let io: UIInterfaceOrientation
            if let mapped = Self.interfaceOrientation(forDevice: device) {
                io = mapped
            } else {
                // Device orientation is flat/unknown (faceUp/faceDown/unknown) or upside-down (not an
                // allowed UI orientation). Fall back to the window scene — the last settled UI orientation,
                // the correct neutral default when the phone is laid flat (no meaningful upright).
                io = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .first?.interfaceOrientation ?? .portrait
            }
            orientationLock.lock()
            cachedInterfaceOrientation = io
            orientationLock.unlock()
        } else {
            DispatchQueue.main.async { [weak self] in self?.refreshInterfaceOrientation() }
        }
    }

    /// Resolve the interface orientation to drive a frame's upright transform RIGHT NOW, sourced from the
    /// PHYSICAL device orientation (issue #167, live-preview arm). Reads `UIDevice.current.orientation`
    /// directly — the same source `refreshInterfaceOrientation()` uses for the cache — and maps it through
    /// `interfaceOrientation(forDevice:)`. When the device is flat/unknown/upside-down (no meaningful
    /// upright) it returns the last-good `cachedInterfaceOrientation` instead of an undefined turn.
    ///
    /// WHY READ DEVICE-LIVE HERE, NOT JUST THE CACHE: the cache is only refreshed when
    /// `UIDevice.orientationDidChangeNotification` fires (and that handler hops to main). #167 fixed the
    /// SAVED still by sourcing the cache from the device, but the LIVE viewfinder renders a frame on the
    /// camera `queue` every ~18fps and could read the cache before the notification had settled — so a
    /// frame shown in physical landscape was still rotated by the frozen-portrait value while the saved
    /// output (computed later) came out correct. Resolving the live device orientation per frame here
    /// feeds the preview the SAME device-orientation correction the save path uses, so the viewfinder
    /// matches what gets saved. `UIDevice.current.orientation` is a cheap cached property (safe off-main).
    /// PORTRAIT IS UNCHANGED: a portrait device maps to `.portrait`, the proven value.
    private func liveInterfaceOrientation() -> UIInterfaceOrientation {
        if let mapped = Self.interfaceOrientation(forDevice: UIDevice.current.orientation) {
            return mapped
        }
        orientationLock.lock()
        let cached = cachedInterfaceOrientation
        orientationLock.unlock()
        return cached
    }

    /// Map the PHYSICAL device orientation to the `UIInterfaceOrientation` that makes a capture upright
    /// (issue #167). Pure (no device state) so it is unit-testable alongside the orientation table.
    ///
    /// THE DEVICE<->INTERFACE LANDSCAPE INVERSION (the trap): UIKit defines `landscapeLeft`/
    /// `landscapeRight` on OPPOSITE conventions for device vs interface. When the device's HOME button /
    /// bottom edge points to the user's right (`UIDeviceOrientation.landscapeLeft`), the UI is in
    /// `UIInterfaceOrientation.landscapeRight`, and vice versa. Getting this backwards flips a landscape
    /// capture 180deg (upside-down), so the cross-over here is deliberate and load-bearing — it is the
    /// exact inverse Apple's own `UIInterfaceOrientation(deviceOrientation:)` used before deprecation.
    ///
    /// Returns nil for orientations that carry no meaningful capture upright (`faceUp`, `faceDown`,
    /// `unknown`) and for `portraitUpsideDown` (not in `UISupportedInterfaceOrientations` — Portrait +
    /// LandscapeLeft + LandscapeRight only), so the caller keeps the window-scene fallback rather than
    /// honouring an undefined turn.
    static func interfaceOrientation(forDevice device: UIDeviceOrientation) -> UIInterfaceOrientation? {
        switch device {
        case .portrait:       return .portrait
        case .landscapeLeft:  return .landscapeRight   // device left-edge-down == interface landscapeRight
        case .landscapeRight: return .landscapeLeft    // device right-edge-down == interface landscapeLeft
        default:              return nil               // faceUp/faceDown/unknown/portraitUpsideDown: caller falls back
        }
    }

    /// Flip between the rear (photograph others) and front (selfie) cameras. Routes through the shared
    /// `swap(to:)` so the flip can never end with NO camera attached (camera-flip robustness, issue #4).
    func switchCamera() {
        let target: AVCaptureDevice.Position = (position == .back) ? .front : .back
        swap(to: target)
    }

    /// Point the running session at a specific camera position. A no-op if it is already there, so
    /// re-selecting the current camera doesn't churn the session. Routes through the same `swap(to:)`
    /// plumbing as `switchCamera()` (issue #4) so a failed select can never leave the session input-less.
    func select(position target: AVCaptureDevice.Position) {
        guard position != target else { return }
        swap(to: target)
    }

    /// Build a fresh video `AVCaptureDeviceInput` for `position` WITHOUT touching the session.
    /// Prefers a virtual multi-cam (triple / dual-wide / dual) on the back so Variant G can read real
    /// optical switch-over stops; falls back to wide-angle (single-lens — optical = 1× only).
    /// Returns `nil` on any failure (no such camera, or the input can't be constructed). Pure
    /// acquisition — no side effects — so `swap`/recovery can acquire the new camera BEFORE removing the
    /// old one and abort cleanly if it can't be had.
    private func makeInput(for position: AVCaptureDevice.Position) -> AVCaptureDeviceInput? {
        // DIAGNOSTIC (issue #67): a precise position tag for the reason string. Behaviour is unchanged —
        // this still returns the input on success or nil on either failure; we only RECORD which failure.
        let posTag = (position == .front) ? "front" : (position == .back ? "back" : "other")
        guard let device = Self.preferredVideoDevice(for: position) else {
            // The system has no usable camera for this position (or it is unavailable to us right now).
            lastSwapReason = "\(posTag): device-nil"
            log.error("camera: makeInput device-nil for position \(position.rawValue, privacy: .public)")
            return nil
        }
        // try? -> do/catch so the throw reason is no longer swallowed. Return value is identical
        // (the constructed input, or nil on throw) — only the recorded reason + log are added.
        do {
            return try AVCaptureDeviceInput(device: device)
        } catch {
            lastSwapReason = "\(posTag): input-throw: \(error.localizedDescription)"
            log.error("camera: makeInput input-throw for position \(position.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Back: triple → dual-wide → dual → wide. Front: TrueDepth → wide.
    /// Virtual multi-cam devices expose `virtualDeviceSwitchOverVideoZoomFactors` (0.5 / 1 / 2 / 3…).
    /// Simulator / single-lens phones fall through to wide-angle — optical stops collapse to `[1]`.
    static func preferredVideoDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType]
        switch position {
        case .front:
            types = [.builtInTrueDepthCamera, .builtInWideAngleCamera]
        default:
            types = [
                .builtInTripleCamera,
                .builtInDualWideCamera,
                .builtInDualCamera,
                .builtInWideAngleCamera,
            ]
        }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: types, mediaType: .video, position: position)
        for type in types {
            if let match = discovery.devices.first(where: { $0.deviceType == type }) {
                return match
            }
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    /// Apply a zoom factor to the attached device (instant — no velocity gain).
    /// Cancels any in-flight ramp first so drag/pinch stay distance-true.
    /// Safe from any thread; work runs on the session queue. No-op when camera-less.
    func setVideoZoomFactor(_ factor: CGFloat) {
        if SimRig.active || CameraSession.isHostedTest { return }
        queue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            let clamped = max(device.minAvailableVideoZoomFactor,
                              min(device.maxAvailableVideoZoomFactor, factor))
            do {
                try device.lockForConfiguration()
                if device.isRampingVideoZoom {
                    device.cancelVideoZoomRamp()
                }
                device.videoZoomFactor = clamped
                device.unlockForConfiguration()
            } catch {
                self.log.error("camera: setVideoZoomFactor failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Smooth lens jump (double-tap optical cycle). Rate is AVFoundation's zoom-factor-per-second.
    /// Drag/pinch must keep using `setVideoZoomFactor` (instant) — no velocity-shaped gain.
    /// Safe from any thread; no-op when camera-less / sim / tests.
    func rampVideoZoomFactor(_ factor: CGFloat, rate: Float = 8.0) {
        if SimRig.active || CameraSession.isHostedTest { return }
        queue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            let clamped = max(device.minAvailableVideoZoomFactor,
                              min(device.maxAvailableVideoZoomFactor, factor))
            do {
                try device.lockForConfiguration()
                if abs(device.videoZoomFactor - clamped) < 0.001 {
                    device.unlockForConfiguration()
                    return
                }
                device.ramp(toVideoZoomFactor: clamped, withRate: max(rate, 0.1))
                device.unlockForConfiguration()
            } catch {
                self.log.error("camera: rampVideoZoomFactor failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Focus / exposure (tap-to-focus + EV + AE/AF Lock)

    /// Set focus + exposure points of interest together (Apple pairing). Uses `.autoFocus` /
    /// `.continuousAutoExposure` so a short tap can settle then keep tracking light; lock path
    /// follows with `lockFocusAndExposure()`. No-op when camera-less / unsupported.
    func setFocusAndExposurePointOfInterest(_ devicePoint: CGPoint) {
        if SimRig.active || CameraSession.isHostedTest { return }
        queue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            let nx = min(1, max(0, devicePoint.x))
            let ny = min(1, max(0, devicePoint.y))
            let point = CGPoint(x: nx, y: ny)
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = point
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = point
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    } else if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    }
                }
                device.unlockForConfiguration()
            } catch {
                self.log.error("camera: setFocusAndExposurePointOfInterest failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Exposure target bias (EV). Clamped to the device's supported range.
    func setExposureTargetBias(_ bias: Float) {
        if SimRig.active || CameraSession.isHostedTest { return }
        queue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            let clamped = max(device.minExposureTargetBias,
                              min(device.maxExposureTargetBias, bias))
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                self.log.error("camera: setExposureTargetBias failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Lock focus + exposure at the current POI / bias (AE/AF Lock).
    func lockFocusAndExposure() {
        if SimRig.active || CameraSession.isHostedTest { return }
        queue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusModeSupported(.locked) {
                    device.focusMode = .locked
                }
                if device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                }
                device.unlockForConfiguration()
            } catch {
                self.log.error("camera: lockFocusAndExposure failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Unlock AE/AF Lock — continuous AF/AE + neutral bias. Used on flip / unlocked reticle fade.
    func unlockFocusAndExposureToContinuous() {
        if SimRig.active || CameraSession.isHostedTest { return }
        queue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                let zero = max(device.minExposureTargetBias,
                               min(device.maxExposureTargetBias, 0))
                device.setExposureTargetBias(zero, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                self.log.error("camera: unlockFocusAndExposureToContinuous failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Read current zoom capabilities from the attached device (or single-lens fallback).
    /// Call from the session queue, or accept a brief race on flip (owner re-queries via callback).
    func currentZoomCapabilities() -> ZoomCapabilities {
        guard let device = videoInput?.device else {
            return .singleLensFallback
        }
        return Self.zoomCapabilities(for: device)
    }

    static func zoomCapabilities(for device: AVCaptureDevice) -> ZoomCapabilities {
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map {
            CGFloat(truncating: $0)
        }
        // On `AVCaptureDevice.Format` (iOS 16+), not the device — e.g. 2× / 8× display stops on 17 Pro.
        let secondaryNative: [CGFloat]
        if #available(iOS 16.0, *) {
            secondaryNative = device.activeFormat.secondaryNativeResolutionZoomFactors
        } else {
            secondaryNative = []
        }
        // iPhone 17 Pro triple-cam: hardware min is 1.0 (ultra-wide) while
        // `displayVideoZoomFactorMultiplier` is 0.5 — UI must show 0.5× / 1× / 2× / 4×…
        let displayMultiplier: CGFloat
        if #available(iOS 18.0, *) {
            displayMultiplier = device.displayVideoZoomFactorMultiplier
        } else {
            displayMultiplier = 1
        }
        return ZoomCapabilities.from(
            deviceMin: device.minAvailableVideoZoomFactor,
            deviceMax: device.maxAvailableVideoZoomFactor,
            switchOverFactors: switchOvers,
            secondaryNativeFactors: secondaryNative,
            displayMultiplier: displayMultiplier)
    }

    /// Publish zoom hardware to the owner on the main thread. Call after attach / flip / recovery,
    /// and from SimRig / hosted-test configure so chrome still has a coherent range.
    private func publishZoomHardware() {
        let caps: ZoomCapabilities
        let factor: CGFloat
        if let device = videoInput?.device {
            caps = Self.zoomCapabilities(for: device)
            factor = device.videoZoomFactor
        } else {
            caps = .singleLensFallback
            factor = 1
        }
        DispatchQueue.main.async { [weak self] in
            self?.onZoomHardwareChanged?(caps, factor)
        }
    }

    /// The single, robust camera-swap path shared by `switchCamera()` and `select(position:)`
    /// (camera-flip robustness, issue #4). The invariant it guarantees: a swap NEVER ends with the
    /// session input-less.
    ///
    /// This is the PROVEN 481976a swap (issue #153 item 55 revert): it does NOT re-pin a device video format on the
    /// freshly attached input. Item 55 added a per-flip `selectHighestResolutionVideoFormat()` here under
    /// `.inputPriority`; on the iPhone 17 Pro that re-pin is exactly what wedged the camera on a flip-to-front
    /// (reboot required). With the `.photo` preset and no format pin, the second video input adds reliably.
    ///
    /// 1. DEBOUNCE: a tap while a switch is in flight is dropped (`_isSwitching` guard), so a rapid
    ///    double-tap can't reconfigure the session mid-reconfiguration (the original jam).
    /// 2. ACQUIRE-FIRST: build the NEW input before removing the old one. If the new camera can't be
    ///    acquired, ABORT before any reconfiguration — the current camera stays live, never a jam.
    /// 3. Only then remove the previous input and add the new one. If the add fails, re-attach the
    ///    previous input; if even that fails, leave it input-less and let `recoverInputIfNeeded()`
    ///    self-heal. We never finish a swap stuck on no camera.
    private func swap(to target: AVCaptureDevice.Position) {
        queue.async {
            guard !self._isSwitching else { return }
            self.setSwitching(true)
            defer { self.setSwitching(false) }

            // DIAGNOSTIC (issue #67): a short target tag for the swap-outcome reason string.
            let targetTag = (target == .front) ? "front" : (target == .back ? "back" : "other")

            // ACQUIRE-FIRST: get the new camera before disturbing the live one. If we can't, abort —
            // the current input is untouched and the camera stays live (no jam, no input-less state).
            guard let newInput = self.makeInput(for: target) else {
                // DIAGNOSTIC (issue #67): makeInput already recorded WHY (device-nil / input-throw);
                // fold that into the swap-level ABORT note so the `cam` line names both the step and reason.
                let acquireReason = self.lastSwapReason
                self.lastSwapReason = "flip->\(targetTag): ABORT (\(acquireReason))"
                self.log.error("camera: could not acquire input for target \(target.rawValue, privacy: .public) — keeping current camera (\(acquireReason, privacy: .public))")
                return
            }

            let previous = self.videoInput
            self.session.beginConfiguration()
            if let previous { self.session.removeInput(previous) }

            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.videoInput = newInput
                self.position = target
                self.hasInput = true
                self.inputRecoveryAttempts = 0
                // DIAGNOSTIC (issue #67): the new input attached — the flip succeeded.
                self.lastSwapReason = "flip->\(targetTag): OK"
                // Format Better/Best can differ front vs back — re-probe, never silently relabel.
                self.publishVideoQualityAvailability()
            } else if let previous, self.session.canAddInput(previous) {
                // The new input can't be added (e.g. transient resource contention). Re-attach the
                // previous input so the session is never input-less; leave `position` unchanged. The
                // flip is a no-op with the current camera still live, so we stay quiet (no false error).
                self.session.addInput(previous)
                self.videoInput = previous
                self.hasInput = true
                self.inputRecoveryAttempts = 0
                // DIAGNOSTIC (issue #67): the session REFUSED the new input (`canAddInput=FALSE`) and we
                // re-added the previous camera, so the flip silently stayed put. Capture the preset at this
                // exact moment — with the proven `.photo` preset (no `.inputPriority`, no pinned format) this
                // path should not trigger on the iPhone 17 Pro, which is the whole point of the revert.
                self.lastSwapReason = "flip->\(targetTag): canAddInput=FALSE (session rejected; reAdd previous) | preset=\(self.session.sessionPreset.rawValue)"
                self.log.error("camera: flip->\(targetTag, privacy: .public) canAddInput=FALSE; reAdd previous | preset=\(self.session.sessionPreset.rawValue, privacy: .public)")
            } else {
                // Neither the new nor the previous input could be attached. Mark input-less so the
                // self-heal below re-acquires SOME camera (it never gives up silently, and fails loud
                // via the existing path only after the retry cap).
                self.videoInput = nil
                self.hasInput = false
                // DIAGNOSTIC (issue #67): neither input attached — left input-less for the self-heal.
                self.lastSwapReason = "flip->\(targetTag): input-less (neither added) | preset=\(self.session.sessionPreset.rawValue)"
                self.log.error("camera: flip->\(targetTag, privacy: .public) input-less; neither added | preset=\(self.session.sessionPreset.rawValue, privacy: .public)")
            }

            self.pinConnectionMirroringOff()
            // Re-arm ZSL / responsive / depth for the NEW device. Depth support flips with the lens
            // (back triple often unsupported; front TrueDepth supported) and Apple clears
            // `isDepthDataDeliveryEnabled` when support drops — without this, a post-flip still that
            // only checked `isDepthDataDeliverySupported` would request depth on an unprepared output
            // and crash. Must stay inside the configuration block (Apple: lengthy pipeline rebuild).
            self.configureResponsiveCapture()
            self.session.commitConfiguration()
            // ORIENTATION DIAGNOSIS HARNESS (item 5): the diagnostic coordinator is bound to one device, so a
            // flip needs a fresh one — but only while diagnostics are on (a no-op otherwise).
            self.rebuildDiagnosticCoordinatorIfEnabled()
            // Variant G: re-query optical stops / clamp range after the lens swap (mid-zoom flip).
            self.publishZoomHardware()

            // GUARANTEE: if we ended up without an input, schedule the self-heal so the session
            // re-acquires a camera within a fraction of a second — the flip can never stay stuck.
            self.recoverInputIfNeeded()
        }
    }

    /// Self-heal: never stay input-less (camera-flip robustness, issue #4). If the session has a video
    /// input, this is a no-op (and resets the attempt counter). Otherwise it re-attaches SOME camera —
    /// the current position first, then the other — retrying up to a small cap so it can never spin
    /// forever if the hardware is genuinely unavailable. After the cap it fails LOUD once via the
    /// existing `cameraSessionDidFailInput` path (project rule: no silent fallbacks). Runs on `queue`.
    private func recoverInputIfNeeded() {
        guard videoInput == nil else { inputRecoveryAttempts = 0; return }
        guard inputRecoveryAttempts < 5 else {
            log.error("camera: input recovery gave up after \(self.inputRecoveryAttempts, privacy: .public) attempts")
            announceInputFailure(for: position)
            return
        }
        inputRecoveryAttempts += 1
        queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.videoInput == nil else { self?.inputRecoveryAttempts = 0; return }
            self.session.beginConfiguration()
            for pos in [self.position, self.position == .back ? .front : .back] {
                if let input = self.makeInput(for: pos), self.session.canAddInput(input) {
                    self.session.addInput(input)
                    self.videoInput = input
                    self.position = pos
                    self.hasInput = true
                    break
                }
            }
            self.pinConnectionMirroringOff()
            // Same as `swap(to:)`: re-arm photo-output depth/ZSL for whichever lens the self-heal attached.
            self.configureResponsiveCapture()
            self.session.commitConfiguration()
            // ORIENTATION DIAGNOSIS HARNESS (item 5): re-bind the diagnostic coordinator to whatever input the
            // self-heal just attached, but only while diagnostics are on (a no-op otherwise).
            self.rebuildDiagnosticCoordinatorIfEnabled()
            if self.videoInput != nil {
                self.publishZoomHardware()
            }
            // Keep trying up to the cap (or reset/return now that an input is attached).
            self.recoverInputIfNeeded()
        }
    }

    /// COLD-START input attach used only by `configure()`. Attaches the preferred video device for
    /// `position` (virtual multi-cam when available — Variant G optical stops); returns `true` on success.
    /// On failure it clears `hasInput`/`videoInput`, logs, and (when `announceFailure`) surfaces a loud
    /// error so a session that comes up with no camera shows an error state, never an eternal spinner.
    /// Must be called inside a session configuration block.
    ///
    /// The flip/select path NO LONGER routes through here — it uses `makeInput` + `swap(to:)`, which
    /// acquire the new camera BEFORE removing the old one and self-heal via `recoverInputIfNeeded()` so a
    /// swap can never end input-less (camera-flip robustness, issue #4). `announceFailure` is retained so
    /// the cold-start call keeps its fail-loud default.
    @discardableResult
    private func addInput(for position: AVCaptureDevice.Position, announceFailure: Bool = true) -> Bool {
        guard let device = Self.preferredVideoDevice(for: position),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            hasInput = false
            videoInput = nil
            log.error("camera input failed to attach for position \(position.rawValue, privacy: .public)")
            if announceFailure {
                // Surface it loudly (project rule: no silent fallbacks) so the owner can show an error
                // state instead of waiting forever on frames that never come. The delegate is the
                // load-bearing fail-loud signal (it drives BOTH the `.noInput` and the `.permissionDenied`
                // UI, including the Open-Settings path, #299) and fires for EVERY reason — never suppressed.
                //
                // The assertion is only a DEVELOPER trap, and `shouldTrapOnInputFailure` decides it: not
                // under XCTest, not on an interactive Simulator (both camera-less hosts), and NOT on a
                // permission denial — a denial is a normal user state the app already handles, not a
                // developer error. The reason is computed ONCE and shared with the delegate call, so the
                // trap decision and the reported reason cannot disagree if authorization changes mid-call.
                let reason = currentInputFailureReason()
                if CameraSession.shouldTrapOnInputFailure(reason: reason,
                                                          isUnderXCTest: isRunningUnderXCTest,
                                                          simRigActive: SimRig.active) {
                    assertionFailure("CameraSession could not attach a video input for the requested position")
                }
                delegate?.cameraSession(self, didFailInputWith: reason)
            }
            return false
        }
        session.addInput(input)
        videoInput = input
        hasInput = true
        return true
    }

    /// Announce a genuine input failure loudly (assertion + delegate). Called by `recoverInputIfNeeded()`
    /// only after the self-heal retry cap is exhausted, so the session really is left without a camera and
    /// the hardware is genuinely unavailable. Kept separate so the swap/recovery path stays quiet while it
    /// still has a working camera or is mid-retry (no false `.noInput`).
    private func announceInputFailure(for _: AVCaptureDevice.Position) {
        // The delegate is the load-bearing fail-loud signal (it drives BOTH the `.noInput` and the
        // `.permissionDenied` UI, including the Open-Settings path, #299) and fires for EVERY reason. The
        // assertion is only a developer trap, gated by `shouldTrapOnInputFailure`: not under XCTest, not on
        // an interactive Simulator, and not on a permission denial (a normal user state — see `addInput`).
        // Reason computed ONCE so the trap decision and the reported reason cannot disagree.
        let reason = currentInputFailureReason()
        if CameraSession.shouldTrapOnInputFailure(reason: reason,
                                                  isUnderXCTest: isRunningUnderXCTest,
                                                  simRigActive: SimRig.active) {
            assertionFailure("CameraSession could not attach a video input for the requested position")
        }
        delegate?.cameraSession(self, didFailInputWith: reason)
    }

    /// Should the DEVELOPER `assertionFailure` trap fire for an input failure with `reason`? Pure policy,
    /// factored out of the two announce sites above so they can never drift apart, and so it is unit-testable
    /// without a camera (the real attach path is invisible to both the Simulator and the test host).
    ///
    /// The trap is suppressed in three cases:
    ///   - `isUnderXCTest` and `simRigActive` — camera-less HOSTS. An attach failure there is expected, and
    ///     the trap would crash the app during test bootstrap or on Simulator launch (see `SimRig`).
    ///   - `.permissionDenied` — a NORMAL USER STATE, not a developer error. The user revoked camera access
    ///     in Settings; the app already handles exactly that with the Open-Settings UI (#299). Because
    ///     `assertionFailure` is live under `-Onone`, trapping here crashed the Debug build on EVERY launch
    ///     until access was restored — and the crash landed before any screen was reachable, so the very UI
    ///     built to guide the user back to Settings could never be shown. Release builds (`-O`) compiled the
    ///     assert out and behaved correctly, which is why this was dev-only.
    ///
    /// Only `.noInput` — authorization is fine, yet no camera attached — still indicates something a
    /// developer should look at, so that case keeps the trap. Note the delegate signal is NOT gated by this:
    /// callers always announce the failure, whatever this returns.
    static func shouldTrapOnInputFailure(reason: CameraInputFailure,
                                         isUnderXCTest: Bool,
                                         simRigActive: Bool) -> Bool {
        if isUnderXCTest || simRigActive { return false }
        return reason != .permissionDenied
    }

    /// Classify why the input attach failed, so the owner can offer an Open-Settings path on a denial and
    /// a plain "no camera" message otherwise (#299). A `.denied` / `.restricted` authorization status is
    /// the cause when permission is the blocker — including access revoked mid-session, which drops the
    /// live input and routes back through these failure paths. Any other status (authorized — the camera
    /// is simply absent or busy — or notDetermined) reads as a generic `.noInput`.
    private func currentInputFailureReason() -> CameraInputFailure {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            return .permissionDenied
        default:
            return .noInput
        }
    }

    func start() {
        // CAMERA-LESS SIMULATOR RIG (issue #153 item 55 revert): no real session to run — instead push the seeded
        // device-shaped frame to the detection delegate (so the preview renders under the shutter button). One push
        // is enough for a static rig; `capturePhoto` returns the same seed for the press path.
        if SimRig.active {
            queue.async { [weak self] in
                guard let self, let frame = self.simRigSeedFrame else { return }
                self.delegate?.cameraSession(self, didOutput: frame)
            }
            return
        }
        // XCTEST HOST: nothing to run — there is no real session (configure() returned early) and no rig
        // seed to push. Stay dormant; the model tests drive frames in directly.
        if CameraSession.isHostedTest { return }
        // RESTORE THE AUDIO POSTURE SYMMETRICALLY WITH `stop()`'s TEARDOWN (AN4 A19). `stop()` detaches the mic
        // input and drops the `.microphone` demand on every close; until this block existed, `start()` restored
        // the VIDEO session and nothing whatsoever about audio. The only re-raise in the file sat below
        // `configure()`'s `isConfigured` early return, so it fired exactly once per process — and every
        // subsequent open left the mic torn down with `microphoneEnabled` still true and the tile still reading
        // ON. Two live triggers on device: the cold-launch sign-in gate runs one stop -> start cycle AFTER
        // `ViewfinderView.onAppear` has correctly applied the mic, and a Light Table round trip stops the camera
        // on open and starts it on return. Both undid the mic with nothing on screen to say so.
        //
        // IT BELONGS HERE, not at the call sites. `stop()` is the teardown; `start()` is its mirror. Patching the
        // two known callers (as A18 did for the foreground return) fixes the instances and leaves the mechanism
        // — the next surface that stops the camera reintroduces the same silent clip.
        //
        // ORDER IS THE ON-DIRECTION ORDER (A10): SESSION FIRST, GRAPH SECOND. A mic input attached to a
        // still-`.ambient` session connects happily and never delivers a buffer — see `setMicrophoneEnabled`.
        // `applyAudioSession()` is `MainActor.assumeIsolated` and every caller of this method reaches it on main
        // (`ViewfinderModel.start` / `beginAuthorizedCameraSession`, `EnrolmentModel.beginPreview`, and the three
        // dev probes, all from `onAppear` or a main-queue hop), so ASSERT that rather than merely documenting it:
        // a future off-main caller would otherwise trap inside `AppAudioSession` with a far less obvious message.
        dispatchPrecondition(condition: .onQueue(.main))
        applyAudioSession()
        queue.async { if !self.session.isRunning { self.session.startRunning() } }
        // Graph second, hopped onto the camera queue like every other session-graph mutation in this file. A
        // no-op in the (normal) muted case: `syncAudioCaptureGraph` detaches nothing that is not attached.
        queue.async { self.syncAudioCaptureGraph() }
    }
    func stop()  {
        // DROP THE MICROPHONE DEMAND WITH THE CAMERA (AN4 Part 2 — fixing a Part 1 defect). Part 1 detached the
        // mic INPUT here but never re-applied the audio session, so closing the camera with the mic on left an
        // ACTIVE, INTERRUPTING `.playAndRecord` session behind with no camera running: the user's music stayed
        // dead until something else happened to reset the category. Dropping the demand resolves the union back
        // to the polite `.ambient` default and hands the channel back, so anything we interrupted resumes.
        //
        // ORDER, AND IT IS THE MUTE DIRECTION'S ORDER (A10): GRAPH FIRST, SESSION SECOND. Part 2 dropped the demand
        // here on MAIN, deliberately ahead of the `queue.async` — which is the same defect `setMicrophoneEnabled`
        // had. It asks iOS to downgrade the category to `.ambient` while the mic input is STILL attached to a
        // RUNNING capture session, which iOS refuses; and because the `@discardableResult` was discarded there was
        // not even a log line saying so. The Part 2 fix for "closing the camera leaves the user's music dead" may
        // therefore never have worked on device at all. Stop the session, detach the input, THEN hop back to main
        // and drop the demand — `AppAudioSession` is `@MainActor`, so running it on the camera queue would TRAP.
        //
        // `microphoneEnabled` itself is a persisted user setting and deliberately survives the close, and
        // `start()` restores the whole posture on the next open — the demand AND the graph attach, in the
        // ON-direction order.
        //
        // THIS SENTENCE USED TO SAY "`configure()` re-raises the demand on the next open", and that was FALSE
        // from the moment it was written (AN4 A19). `configure()`'s audio restore sits below its `isConfigured`
        // early return, so it ran once per process, on the first open only; every open after that got the
        // teardown below with no matching setup. The claim is what licensed the asymmetry, so it is corrected
        // here rather than removed: a comment that asserts a symmetry the code does not have will license the
        // same defect again.
        queue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            // Hand the microphone back WITH the camera (workline AN4). Holding a live mic INPUT on a stopped
            // session would leave the app claiming the hardware with nothing to record it into — the impolite
            // posture the mute default exists to avoid, just with the camera shut.
            self.detachAudioInput()
            DispatchQueue.main.async {
                // Dropping the demand resolves the union back to the polite `.ambient` default and hands the
                // channel back, so anything we interrupted resumes. LOUD on refusal: a user whose music stays
                // dead after closing the camera is owed the sentence, not a swallowed Bool.
                let handedBack = MainActor.assumeIsolated {
                    AppAudioSession.shared.drop(.microphone, owner: self)
                }
                // Keep the queue-readable posture mirror in step with a demand this path drops WITHOUT going
                // through `applyAudioSession()` — otherwise a shutter fired between a close and the next open
                // would consult a snapshot describing a session that is no longer record-capable.
                self.snapshotAudioPosture()
                if !handedBack { self.announceMicrophoneFailure(Self.microphoneHandBackFailedMessage) }
            }
        }
        flushPendingCaptures()
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
        // Remove the runtime-error observer (#553) symmetrically with configure()'s registration, so a
        // re-appear (a second configure()) re-registers exactly one observer rather than stacking duplicates.
        NotificationCenter.default.removeObserver(self, name: .AVCaptureSessionRuntimeError, object: session)
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    /// Cancel every in-flight capture on teardown (leaked-closure fix, issue #281). When `stop()` tears the
    /// session down, any capture whose `AVCapturePhotoCaptureDelegate` completion has NOT yet fired will never
    /// fire — AVFoundation won't deliver `didFinishProcessingPhoto` for a stopped session. Those entries would
    /// otherwise sit in `photoCompletions` forever, leaking their closures (and whatever each closure captures)
    /// and leaving the caller hung waiting on a result that can't arrive. We drain the map and call each pending
    /// completion with `nil` — the established fail-closed "couldn't take the photo" signal (`capturedFrame`
    /// already returns `nil` on a capture error), so callers resolve the same way they do for any failed grab.
    /// Take the closures OUT under the lock, then invoke them OUTSIDE it so a slow caller never holds the lock
    /// (mirrors the delegate's remove-then-call discipline). The happy-path capture flow is untouched.
    private func flushPendingCaptures() {
        photoCompletionsLock.lock()
        let pending = photoCompletions
        photoCompletions.removeAll()
        photoCompletionsLock.unlock()
        for completion in pending.values { completion(nil) }
    }

    deinit {
        // Belt-and-braces for the leaked-closure fix (issue #281): if the session is torn down without a
        // preceding `stop()`, any still-pending capture completions are resolved fail-closed here too, so a
        // caller is never left hung. By the time `deinit` runs these closures cannot be retaining `self`
        // strongly (else we wouldn't reach `deinit`), so draining them is safe.
        flushPendingCaptures()
        // ORIENTATION DIAGNOSIS HARNESS (item 5): drop the diagnostic coordinator's KVO observation so it never
        // outlives the session. Safe with nothing installed.
        teardownDiagnosticRotationCoordinator()
        NotificationCenter.default.removeObserver(self)
    }

    /// Full-resolution capture; hands the in-memory frame to the completion as a COMPRESSED `CapturedFrame`.
    /// Never writes to disk. Each capture gets a fresh settings object; its uniqueID keys its completion so
    /// rapid-fire bursts never overwrite or drop each other.
    ///
    /// COMPRESSED-HOLD (rapid-fire burst MEMORY fix): the completion receives a `CapturedFrame` holding the
    /// output's COMPRESSED bytes (`fileDataRepresentation()`, ~3-5MB) plus the upright orientation — NOT a
    /// pre-decoded 12MP `CGImage` (~36-48MB). The caller decodes on demand at obscure-time and frees the decode
    /// immediately, so a rapid-fire burst's waiting line holds compressed blobs, not stacked full-res decodes.
    /// This is privacy-identical: the bytes live ONLY in RAM and are never written to disk; the decoded pixels
    /// and obscure fidelity are byte-for-byte what the old eager decode produced.
    ///
    /// PROVEN PATH (issue #153 item 55 revert): the still comes from `AVCapturePhotoOutput.capturePhoto`, not the
    /// live video-data frame. That is the full-resolution, proven build-412 grab. It DOES make iOS play its own
    /// system shutter sound when the capture commits — and that sound is now the SINGLE audible cue. The trailing-
    /// sound bug item 55 chased is prevented differently: the caller (`ViewfinderModel.shutter`) invokes this
    /// SYNCHRONOUSLY at the press, so each OS shutter sound tracks its press; the obscure pipeline (#232) runs async
    /// on the returned still. The app's own press feedback is HAPTIC-ONLY, so there is no double sound.
    func capturePhoto(_ completion: @escaping (CapturedFrame?) -> Void) {
        // DEDICATED CAPTURE QUEUE (rapid-fire shutter jam fix). The trigger work runs on `captureQueue`, NOT on the
        // preview `queue`. Before the split, dispatching here onto the same serial `queue` that delivers preview
        // frames meant a press sat behind preview-frame decode work (and vice versa); under rapid fire the captures
        // backed up and drained late. On its own queue, triggering a capture can never wait on preview-frame
        // processing, and preview frames can never wait on a capture dispatch.
        captureQueue.async {
            // CAMERA-LESS SIMULATOR RIG (issue #153 item 55 revert): no real `AVCapturePhotoOutput` — hand back the
            // seeded device-shaped still so the rigs' real press path runs end to end without hardware. The rig has
            // no compressed capture data, so it carries the ready-made `CGImage` directly as a `.seeded` frame
            // (compressed-hold fix); `CapturedFrame.decode()` returns it straight back with no decode.
            self.seededStillLock.lock()
            let seeded = self.seededStill
            self.seededStillLock.unlock()
            if let seeded {
                completion(.seeded(cgImage: seeded, depthPayload: nil))
                return
            }
            // FAIL-LOUD, NOT FAIL-CRASH (issue #153 item 55 revert): `AVCapturePhotoOutput.capturePhoto` throws an
            // Objective-C `NSInvalidArgumentException` ("No active and enabled video connection") if it is triggered
            // before the session has a live video connection — e.g. a press the instant the app launches, before
            // `configure()`/`start()` attached an input, or in a unit test where the model's real `CameraSession` is
            // never configured. Since `shutter()` now invokes this SYNCHRONOUSLY at the press (so the OS shutter
            // sound tracks the press), that race is reachable, and an uncaught ObjC exception would crash. Guard on
            // the output's connection and hand back nil instead, so the caller surfaces "Couldn't take the photo"
            // (the same nil path a failed capture already takes) rather than trapping. No exception-driven control
            // flow — we ASK whether a connection is active, never catch the throw.
            guard let connection = self.photoOutput.connection(with: .video),
                  connection.isActive, connection.isEnabled else {
                self.log.error("camera: capturePhoto with no active video connection — returning nil (session not ready)")
                completion(nil)
                return
            }
            let settings = AVCapturePhotoSettings()
            // Format Standard → `.speed` (rapid-fire / smaller files); High → `.quality` (full detail).
            // Ceiling was raised in `applyPhotoQualityCeiling` so High never asks above what the output reserved.
            self.formatLock.lock(); let photoQ = self.formatConfig.photoQuality; self.formatLock.unlock()
            settings.photoQualityPrioritization =
                CaptureFormatPipeline.photoQualityPrioritization(photoQ)
            // Opportunistic depth for Mode A depth-guided DoF. Apple throws NSInvalidArgumentException
            // from `capturePhoto` if settings request depth while the OUTPUT pipeline is not prepared
            // (`isDepthDataDeliveryEnabled == false`) — even when `isDepthDataDeliverySupported` is true.
            // That is the front/TrueDepth crash after Variant G: cold-start configures on the back camera
            // (depth usually unsupported → never enabled), flip to TrueDepth flips support to YES without
            // re-arming the output, and a still/Live shutter then traps. Gate on the prepared pipeline;
            // DoF falls back to segmentation when depth is unavailable.
            if Self.shouldRequestDepthDataDelivery(
                outputSupported: self.photoOutput.isDepthDataDeliverySupported,
                outputEnabled: self.photoOutput.isDepthDataDeliveryEnabled) {
                settings.isDepthDataDeliveryEnabled = true
            }
            // Guard the completions-map INSERT: written on `captureQueue` here, read/removed on AVFoundation's
            // internal delegate queue. The lock makes that cross-queue access safe.
            self.photoCompletionsLock.lock()
            self.photoCompletions[settings.uniqueID] = completion
            self.photoCompletionsLock.unlock()
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    /// Whether a still capture may request depth on `AVCapturePhotoSettings`.
    /// Requires the photo output both to support depth AND to have depth delivery armed —
    /// support alone is not enough (Apple raises if settings ask while the output is unprepared).
    static func shouldRequestDepthDataDelivery(outputSupported: Bool, outputEnabled: Bool) -> Bool {
        outputSupported && outputEnabled
    }

    // MARK: - Video recording (video/Live-Photo spine, Stage B — DEVICE-ONLY trigger)

    /// Whether a video recording is currently in progress. Read by the owner so the background render worker can
    /// suspend while the camera is recording (the worker never runs concurrently with a capture recording).
    /// Reflects the `AVAssetWriter`'s live state (lock-guarded inside the recorder so this is safe to read off the
    /// camera `queue`).
    var isRecording: Bool { recorder.isRecording }

    /// Map the un-mirrored capture orientation (`captureOrientation(for:position:)`) to the `AVAssetWriterInput`
    /// display transform, so a portrait recording is not stored sideways. The sample buffers arrive in the camera's
    /// native landscape orientation; instead of re-rendering each frame we set the writer input's `transform` to the
    /// rotation that makes the movie upright on playback. Portrait -> `.right` -> 90deg CW; the two landscapes map to
    /// `.up`/`.down` (0deg / 180deg). Its only caller feeds it `captureUprightOrientation()`, which resolves
    /// through `captureOrientation(for:position:)` and therefore never yields a `...Mirrored` value — so no
    /// mirrored case arises AT THIS CALL SITE. That is a property of the caller, not a pipeline-wide guarantee;
    /// the `default` below stays as the fail-safe for any future caller that hands one in.
    ///
    /// The Live Photo shutter still shares that property rather than contradicting it: it comes off
    /// `photoOutput` stamped with the SAME `captureUprightOrientation()`, so poster and movie are un-mirrored
    /// together. (It used to be the mirrored PREVIEW frame and did reach the pocket carrying that mirror in its
    /// pixels — see `ViewfinderModel.captureLivePhoto`.)
    static func recordingTransform(for orientation: CGImagePropertyOrientation) -> CGAffineTransform {
        switch orientation {
        case .up:    return .identity
        case .right: return CGAffineTransform(rotationAngle: .pi / 2)
        case .down:  return CGAffineTransform(rotationAngle: .pi)
        case .left:  return CGAffineTransform(rotationAngle: -.pi / 2)
        default:     return .identity   // capture is never mirrored; any mirrored value is treated as upright
        }
    }

    /// Start recording video to `url` (video/Live-Photo spine). SIM-SAFE: on the Simulator (no camera) and under
    /// XCTest this is a NO-OP — exactly like `capturePhoto`'s seeded path — so nothing crashes and no callback
    /// fires. On device it records into `url` (an `NSFileProtectionComplete` temp the owner provides) via an
    /// `AVAssetWriter` fed from the live `videoOutput` sample-buffer stream (see `captureOutput`);
    /// `cameraSession(_:didFinishRecordingTo:error:)` fires when writing completes. Fails loud (a log + no callback)
    /// if there is no active video connection or the writer cannot be created.
    ///
    /// AUDIO (workline AN4): when the mic toggle is on, the clip also gets a microphone track, encoded to the
    /// settings AVFoundation recommends for the attached hardware and fed from `audioOutput` through
    /// `VideoSampleRecorder.appendAudio`. Muted (the default) records video only, so a muted clip has no audio
    /// track at all rather than a silent one — that is what lets other apps' audio keep playing. Runs on the
    /// sample-buffer `queue`, which is where the recorder's VIDEO-lane state is confined and where the orientation
    /// read (`captureUprightOrientation()`) is race-free with a concurrent flip (which also runs there). Since A21
    /// the mic buffers arrive on `audioQueue` instead, so the recorder's audio lane is reached from two queues and
    /// carries its own lock — but `start` still runs here, before `isRecording` opens the door to either.
    ///
    /// `renderInFlight` is a DIAGNOSTIC the caller has to supply, because the background render worker is the
    /// viewfinder's, not the camera's, and nothing here can see it. Nothing is decided from it — see
    /// `CaptureAudioDiagStart.renderInFlight`.
    func startVideoRecording(to url: URL, renderInFlight: Bool) {
        if SimRig.active || CameraSession.isHostedTest { return }   // camera-less host — no-op, like still capture
        queue.async {
            guard !self.recorder.isRecording else { return }
            guard let connection = self.videoOutput.connection(with: .video), connection.isActive else {
                self.log.error("camera: startVideoRecording with no active video connection — ignoring (session not video-capable)")
                return
            }
            // Close the race between a mic toggle and the shutter. `setMicrophoneEnabled` hops the graph attach onto
            // THIS queue, so a flip from a moment ago may still be queued in front of us; running the sync here
            // means `audioInput` describes the live hardware graph rather than a stale nil a few milliseconds old.
            //
            // IT IS ALSO WHY THE GRAPH GUARD BELOW COULD NOT CATCH A19 (see `audioInputWouldRecordSilently`).
            // Straddling it with a before/after reading is what turns that from an argument into evidence on a
            // real phone: `inputBeforeSync=0 inputAfterSync=1` says, in one field, that the SHUTTER attached the
            // input the camera open should already have attached.
            let inputBeforeSync = self.audioInput != nil
            self.syncAudioCaptureGraph()
            let inputAfterSync = self.audioInput != nil
            // The audio-session posture, read from the main-thread mirror (see `AudioSessionPosture`) — never
            // from `AppAudioSession` directly, which is `@MainActor` and unreachable from this queue.
            let posture = self.audioPosture
            let avSession = AVAudioSession.sharedInstance()
            let diagStart = CaptureAudioDiagStart(
                micEnabled: self.microphoneEnabled,
                route: self.lastMicApplyRoute,
                inputBeforeSync: inputBeforeSync,
                inputAfterSync: inputAfterSync,
                demandRaised: posture.demandRaised,
                recordCapable: posture.recordCapable,
                avCategory: avSession.category.rawValue,
                avMode: avSession.mode.rawValue,
                otherAudioPlaying: avSession.isOtherAudioPlaying,
                renderInFlight: renderInFlight)
            self.captureAudioDiagStart = diagStart
            // Under `audioDiagLock` (A21): the delegate that writes these now runs on `audioQueue`, so the reset
            // is a cross-queue write. The arrival-spacing pair resets with the counter it belongs to, so a clip's
            // widest gap is measured from ITS first buffer and never inherits the idle stretch between two
            // recordings.
            self.audioDiagLock.lock()
            self.audioBuffersDelivered = 0
            self.lastAudioArrival = 0
            self.maxAudioArrivalGap = 0
            self.audioDiagLock.unlock()
            // The video drop counters (A21 phase 3b) reset with them, so a clip's drops are ITS drops. No lock:
            // `didDrop` is delivered on THIS queue, the same one `didOutput` uses for `videoOutput`.
            self.videoFramesDropped = 0
            self.videoDropsLate = 0
            self.videoDropsOutOfBuffers = 0
            self.videoDropsDiscontinuity = 0
            self.videoDropsOther = 0
            // The preview-lane frame-budget accumulators (A22) reset with them, and for the same reason: a clip's
            // per-frame cost must be ITS cost. They accumulate whenever the preview runs, so without this the
            // stretch between two recordings would be folded into the next clip's average. Same queue, no lock.
            self.previewFramesTimed = 0
            self.previewRenderSeconds = 0
            self.previewDeliverSeconds = 0
            // AUDIO SETTINGS COME FROM AVFOUNDATION, NEVER FROM US (workline AN4). The stranded prototype
            // hand-derived 44.1 kHz against a built-in mic delivering 48 kHz and sealed a silent track;
            // `recommendedAudioSettingsForAssetWriter` already matches whatever hardware is attached, and follows a
            // Bluetooth swap without us modelling one. It needs a LIVE audio connection, which is exactly why this
            // call sits HERE — on the camera queue, after the graph sync — and not at `configure()` time.
            var audioSettings: [String: Any]?
            if self.microphoneEnabled {
                // THE SESSION-POSTURE GUARD (AN4 A19), and it goes FIRST because it is the more fundamental
                // fact. Both guards below interrogate the capture GRAPH; neither interrogates the audio SESSION,
                // which is the exact failure `setMicrophoneEnabled`'s ON-direction note warns about — an input
                // attached to a still-`.ambient` session "connects happily and then never delivers a single
                // buffer". See `audioInputWouldRecordSilently` for why neither existing guard could ever fire on
                // it. NO SELF-HEAL HERE, deliberately: re-applying the posture at the shutter would paper over
                // the next instance of the same asymmetry and leave the mechanism to be found again on a phone.
                // Fail loud, record nothing, and let `start()` be the one place that owns the restore.
                guard !Self.audioInputWouldRecordSilently(microphoneEnabled: true,
                                                          demandRaised: posture.demandRaised,
                                                          recordCapable: posture.recordCapable) else {
                    self.log.error("""
                        camera: mic is ON but the audio session is not record-capable \
                        (demandRaised=\(posture.demandRaised, privacy: .public) \
                        recordCapable=\(posture.recordCapable, privacy: .public) \
                        category=\(avSession.category.rawValue, privacy: .public) \
                        route=\(diagStart.route.rawValue, privacy: .public)) — not recording
                        """)
                    self.appendCaptureAudioDiag(start: diagStart, delivery: .none, videoDrops: .none,
                                                timings: .none, track: .none,
                                                outcome: "refused-session-not-record-capable")
                    self.announceMicrophoneFailure(Self.microphoneSessionNotRecordCapableMessage)
                    return
                }
                guard self.audioInput != nil else {
                    // Fail LOUD both ways: a log for us, and a plain sentence for the photographer. A mic-on clip
                    // must never be silently mute, and a recording that never started must never look like one
                    // that did.
                    self.log.error("camera: mic is ON but no audio input is attached — not recording")
                    self.appendCaptureAudioDiag(start: diagStart, delivery: .none, videoDrops: .none,
                                                timings: .none, track: .none, outcome: "refused-no-audio-input")
                    self.announceMicrophoneFailure(
                        "myClick couldn't start recording with the microphone on. Nothing was recorded — switch the mic off to record without sound.")
                    return
                }
                guard let recommended = self.audioOutput
                    .recommendedAudioSettingsForAssetWriter(writingTo: .mov) as? [String: Any] else {
                    // Same fail-loud shape as the "no active video connection" guard above: log, tell the user, and
                    // record NOTHING rather than guess an encoder configuration the hardware never agreed to.
                    self.log.error("camera: no recommended audio settings for the attached microphone — not recording")
                    self.appendCaptureAudioDiag(start: diagStart, delivery: .none, videoDrops: .none,
                                                timings: .none, track: .none, outcome: "refused-no-audio-settings")
                    self.announceMicrophoneFailure(
                        "myClick couldn't work out how to record from this microphone. Nothing was recorded — switch the mic off to record without sound.")
                    return
                }
                // Log the resolved dictionary ONCE (see `didLogRecommendedAudioSettings`) so a device build can
                // confirm it is non-nil, and what it actually resolved to, at the moment a mic-on clip starts.
                if !self.didLogRecommendedAudioSettings {
                    self.didLogRecommendedAudioSettings = true
                    self.log.info("camera: recommended audio settings = \(String(describing: recommended), privacy: .public)")
                }
                audioSettings = recommended
            }
            // Freeze Format at recording start — mid-clip Format changes are ignored (recording lock).
            self.formatLock.lock(); let fmt = self.formatConfig; self.formatLock.unlock()
            let upright = self.captureUprightOrientation()
            let recordingFormat = VideoRecordingFormat.make(
                aspect: fmt.aspect, quality: fmt.recordingVideoQuality)
            // Bake upright + aspect crop into pixels (identity transform) so still + movie share
            // CaptureAspectCrop math. Legacy path used `recordingTransform` without crop.
            if !self.recorder.start(to: url, uprightOrientation: upright, format: recordingFormat,
                                    audioSettings: audioSettings) {
                // Fail LOUD (project rule: no silent fallbacks). The recorder logs the specific reason; we do not
                // fire the finished callback, so the owner never seals a non-existent clip.
                self.log.error("camera: video recorder failed to start writing to \(url.lastPathComponent, privacy: .public) — not recording")
            }
        }
    }

    /// Stop the in-flight video recording; `cameraSession(_:didFinishRecordingTo:error:)` then delivers the file.
    /// SIM-SAFE / idempotent: a no-op if nothing is recording. Runs on the sample-buffer `queue` to mirror the start
    /// path. `finish` finalises the `AVAssetWriter` and fires the completion (on AVFoundation's writer queue) with
    /// the url + any writer error, which we forward through the existing delegate contract.
    ///
    /// AUDIO WARNING, NOT AUDIO ERROR (workline AN4 — Carl's decision, which differs from the spec text that said
    /// drop the clip): a mic-on recording that came out with no sound, or materially less sound than video, still
    /// SEALS. The clip is footage the photographer believes they took, and it is worth more than the missing audio.
    /// So the recorder hands back a plain-English warning alongside the url, we announce it loudly, and the delegate
    /// is called with the clip exactly as if nothing were wrong — because as far as the footage goes, nothing is.
    /// That still satisfies "no silent fallbacks": the fallback is announced, not silent.
    func stopVideoRecording() {
        if SimRig.active || CameraSession.isHostedTest { return }
        queue.async {
            guard self.recorder.isRecording else { return }
            // `captureAudioDiagStart` is camera-`queue`-confined and read HERE, on the queue that owns it. The
            // delivery counters are not: A21 moved the audio delegate onto `audioQueue`, so they are snapshotted
            // under `audioDiagLock` instead.
            //
            // THE ACCOUNTING WINDOW IS NO LONGER EXACT TO THE BUFFER, and saying so is better than leaving the
            // old claim standing. It used to close precisely on this line, because the audio delegate ran on this
            // very queue and could not fire while this block held it. Now a mic buffer can arrive between this
            // snapshot and `recorder.finish` clearing `isRecording`, and it will be counted into a window that has
            // already been reported — at ~21 ms spacing that is at most a buffer or two, on a field whose whole
            // use is comparing a delivered COUNT against a span. The counters are reset at the next shutter, so
            // nothing accumulates across clips.
            let diagStart = self.captureAudioDiagStart
            self.audioDiagLock.lock()
            let delivered = self.audioBuffersDelivered
            let maxGap = self.maxAudioArrivalGap
            self.audioDiagLock.unlock()
            let delivery = CaptureAudioDelivery(delivered: delivered, maxGapMs: maxGap * 1000)
            // The video drops ARE exact to the frame here (A21 phase 3b), unlike the audio delivery above:
            // `didDrop` is delivered on this very queue, so none can be recorded while this block holds it.
            let videoDrops = CaptureVideoDropTotals(dropped: self.videoFramesDropped,
                                                    late: self.videoDropsLate,
                                                    outOfBuffers: self.videoDropsOutOfBuffers,
                                                    discontinuity: self.videoDropsDiscontinuity,
                                                    other: self.videoDropsOther)
            // THE FRAME BUDGET (A22), and it must be read HERE rather than from inside the completion. Both halves
            // are camera-`queue`-confined — the recorder's append accumulators and this class's preview ones — and
            // this block owns that queue, so the read is exact to the frame and races nothing. `recorder.finish`
            // ends in `reset()`, which zeroes the recorder's half, and `reset()` fires on the writer's own queue;
            // taking the numbers after that would be a lottery.
            let timings = self.recorder.frameTimings(previewFrames: self.previewFramesTimed,
                                                     previewRenderSeconds: self.previewRenderSeconds,
                                                     previewDeliverSeconds: self.previewDeliverSeconds)
            self.recorder.finish { [weak self] url, error, audioWarning, track in
                guard let self else { return }
                if let diagStart {
                    self.appendCaptureAudioDiag(start: diagStart, delivery: delivery, videoDrops: videoDrops,
                                                timings: timings, track: track, outcome: "sealed")
                }
                if let audioWarning { self.announceMicrophoneFailure(audioWarning) }
                self.delegate?.cameraSession(self, didFinishRecordingTo: url, error: error)
            }
        }
    }

    // MARK: - Capture-side audio diagnostic (AN4 A19, extended A20)

    /// The audio-side facts as they stood at the instant a recording STARTED. Assembled on the camera `queue` in
    /// `startVideoRecording` and held until the clip finishes, because the two halves of the picture are taken at
    /// different moments: what the session and graph looked like going in, and what actually came through.
    struct CaptureAudioDiagStart {
        let micEnabled: Bool
        let route: MicApplyRoute
        /// Was a mic input attached BEFORE the shutter's own `syncAudioCaptureGraph()`…
        let inputBeforeSync: Bool
        /// …and after it. The pair is the single most diagnostic field in the line: `0 -> 1` proves the SHUTTER
        /// attached the input, which means the camera open did not.
        let inputAfterSync: Bool
        let demandRaised: Bool
        let recordCapable: Bool
        let avCategory: String
        let avMode: String
        let otherAudioPlaying: Bool
        /// Was a BACKGROUND VIDEO RENDER of an earlier clip OUTSTANDING when this one started (AN4 A20)? Supplied
        /// by the caller, since the render worker belongs to the viewfinder and this class cannot see it.
        ///
        /// Both mic-loss runs on build 2234 happened immediately after a camera stop/start, which is the moment a
        /// render of the PREVIOUS clip is most likely still in flight — and at the time
        /// `VideoRenderWorker.setRecording(true)` only blocked the NEXT render, leaving one already running to
        /// compete for the whole clip.
        ///
        /// READ IT DIFFERENTLY FROM A21 ONWARD. `setRecording(true)` now also PARKS a running render at its next
        /// frame boundary, so a `1` here means a render was outstanding, not that the phone was rendering during
        /// the clip. It is taken at the shutter, before the parked render has necessarily reached that boundary,
        /// so a `1` with a healthy frame rate beside it is now the expected reading rather than a contradiction.
        /// Still purely observational: nothing on the capture path reads it, and the shutter behaves identically
        /// either way.
        let renderInFlight: Bool
    }

    /// What ARRIVED at the audio delegate, before the recorder had any say (AN4 A20). Distinct from
    /// `CaptureAudioTrackTotals`, which is what the recorder then managed to put in the file — the gap between the
    /// two structs is precisely the gap this whole diagnostic exists to locate.
    struct CaptureAudioDelivery {
        let delivered: Int
        /// The widest wall-clock gap between two consecutive arrivals, in milliseconds. A mic delivering normally
        /// spaces them ~21 ms apart, so anything much larger names the moment delivery faltered.
        ///
        /// WHAT A LARGE VALUE MEANS CHANGED AT A21. While the microphone shared the preview's serial queue, ~250 ms
        /// pointed straight at the 4 Hz recognition pass and 871 ms at that pass compounding with a background
        /// render. The mic now has its own queue and no longer waits on either, so a large value here can no longer
        /// be blamed on preview work — it points at the audio session, the route, or the hardware. Tens of
        /// milliseconds is the reading a healthy clip should now produce.
        let maxGapMs: Double
        /// The all-zero delivery for a recording that never started (a refused shutter).
        static let none = CaptureAudioDelivery(delivered: 0, maxGapMs: 0)
    }

    /// Which bucket a `kCMSampleBufferDroppedFrameReason` attachment falls into (AN4 A21 phase 3b).
    enum VideoDropReason: Equatable {
        /// `FrameWasLate` — delivered too late to be useful; the delegate is slow but the pool has not run dry.
        case late
        /// `OutOfBuffers` — the pool is exhausted because WE held buffers too long. Downstream too slow.
        case outOfBuffers
        /// `Discontinuity` — the capture side stalled and the stream broke.
        case discontinuity
        /// Attachment absent, or a reason a later iOS added. Never discarded — see `videoFramesDropped`.
        case other
    }

    /// Classify a raw dropped-frame reason. PURE, and separated from the delegate for exactly the reason the diag
    /// line's formatter is: the delegate cannot be reached from a unit test (no camera, no session), so a
    /// classification living inside it would be a load-bearing branch that nothing could exercise. The A12 note in
    /// `VideoRenderWorker` puts the general form of the mistake plainly — never instrument one arm of a branch.
    static func videoDropReason(_ raw: String?) -> VideoDropReason {
        guard let raw else { return .other }
        if raw == kCMSampleBufferDroppedFrameReason_OutOfBuffers as String { return .outOfBuffers }
        if raw == kCMSampleBufferDroppedFrameReason_Discontinuity as String { return .discontinuity }
        if raw == kCMSampleBufferDroppedFrameReason_FrameWasLate as String { return .late }
        return .other
    }

    /// VIDEO FRAMES AVFOUNDATION THREW AWAY before the delegate saw them, and why (AN4 A21 phase 3b). The video
    /// counterpart of `CaptureAudioDelivery`: both describe what happened at the DELEGATE, upstream of anything
    /// the recorder did or did not manage to write.
    ///
    /// It exists because until A21 there was no such record at all. `alwaysDiscardsLateVideoFrames` is at its
    /// default `true` and `captureOutput(_:didDrop:from:)` was not implemented, so `videoFrames` against
    /// `videoSpan` was the only evidence a frame had ever been lost — an inference, and one the 2234
    /// investigation had to make repeatedly. These are the direct measurement.
    struct CaptureVideoDropTotals {
        /// Every `didDrop` for the video output during this recording. The headline number: zero is healthy.
        let dropped: Int
        /// `FrameWasLate` — delivered too late to be useful. The delegate is slow; the pool has not run dry yet.
        let late: Int
        /// `OutOfBuffers` — the pool is exhausted because we held buffers too long. DOWNSTREAM TOO SLOW: this is
        /// the starvation signature, and the one A21 exists to drive to zero.
        let outOfBuffers: Int
        /// `Discontinuity` — the CAPTURE stalled and the stream broke. A different problem with a different
        /// owner: the session, the format, or an interruption, not the delegate queue.
        let discontinuity: Int
        /// The attachment was absent, or names a reason a later iOS added. Bucketed so the breakdown always sums
        /// to `dropped`; a line whose parts do not add up cannot be diffed between two device runs.
        let other: Int
        /// The all-zero totals for a recording that never started (a refused shutter), spelled out for the same
        /// reason `CaptureAudioTrackTotals.none` is.
        static let none = CaptureVideoDropTotals(dropped: 0, late: 0, outOfBuffers: 0,
                                                 discontinuity: 0, other: 0)
    }

    /// WHAT ONE FRAME ACTUALLY COSTS US, and what the render was asked to do (AN4 A22).
    ///
    /// `CaptureVideoDropTotals` beside this bounds the FREQUENCY of an overrun and can never bound its SIZE: build
    /// 2238 recorded 159 appended and 57 late-dropped frames — 216 arrivals, a flawless 30.1 fps out of the
    /// hardware — but a 1 ms overrun of the ~33.3 ms slot and a 30 ms overrun produce exactly the same drop count.
    /// The two want completely different fixes (shave a little vs. restructure the lane), and NO amount of code
    /// reading supplies the split. This is the measurement that does.
    ///
    /// EVERY MILLISECOND FIELD IS A TOTAL FOR THE WHOLE CLIP, never a per-frame log line — the path fires 30 times
    /// a second and a per-frame line would cost more than the thing it measures. Divide by the count beside it.
    ///
    /// THE THREE APPEND FIELDS NEST, and reading them as siblings is the one way to misread this struct:
    /// `appendPoolMs` ⊆ `appendRenderMs` ⊆ `appendTotalMs`. So
    ///   * `appendRenderMs - appendPoolMs`  is the GPU/CoreImage rasterise — `ciContext.render`;
    ///   * `appendPoolMs`                   is the pixel-buffer pool fetch alone, which is what stalls when the
    ///                                      pool is exhausted rather than when the GPU is busy;
    ///   * `appendTotalMs - appendRenderMs` is everything else in `append` — the `CIImage` construction, the
    ///                                      orient, the crop, and `adaptor.append` handing the frame to H.264.
    struct CaptureFrameTimings {
        /// `append` calls made while a recording was live — one per video buffer AVFoundation delivered. The
        /// denominator for the three fields below. Deliberately NOT `CaptureAudioTrackTotals.videoFrames`, which
        /// counts only frames that were successfully APPENDED: a clip where the writer input went not-ready would
        /// make those two disagree, and a diagnostic whose numerator and denominator can silently describe
        /// different sets of frames is worse than no diagnostic.
        let appendFrames: Int
        /// Total time inside `VideoSampleRecorder.append`, measured from just after the `isRecording` gate so idle
        /// no-op calls between clips contribute nothing.
        let appendTotalMs: Double
        /// Total time inside `makePixelBuffer` — the pool fetch plus `ciContext.render`. A subset of the above.
        let appendRenderMs: Double
        /// Total time inside `CVPixelBufferPoolCreatePixelBuffer` alone. A subset of `appendRenderMs`, and the
        /// field that makes a POOL stall separable from a GPU stall instead of a guess between them.
        let appendPoolMs: Double
        /// Frames that cleared the preview gate and therefore did preview work. Fewer than `appendFrames` by
        /// design: the recorder is fed at the full capture rate, the preview behind a 1/18 s MINIMUM SPACING.
        /// That is a floor on the interval, not a target rate — against an even 30 fps it admits every OTHER
        /// frame, so expect roughly half of `appendFrames` rather than 18/30 of it, and rather more than half
        /// once dropped frames make delivery irregular enough to open the gate on consecutive arrivals.
        let previewFrames: Int
        /// Total time inside `cgImage(from:)`: the CoreImage decode, orient and rasterise for the viewfinder.
        let previewRenderMs: Double
        /// Total time inside the `delegate?.cameraSession(_:didOutput:)` call — which is where the viewfinder's
        /// obscure/recognition work runs. Separated from the render because they have different owners.
        let previewDeliverMs: Double
        /// The SOURCE pixel format, as `CVPixelBufferGetPixelFormatType` reported it at the first append. Settles
        /// whether the camera hands us YUV (`420v` / `420f`) or BGRA, which materially changes what the render
        /// costs — a YUV source makes `ciContext.render` do a colour conversion on every frame that a BGRA source
        /// would not need. Printed as a FourCC by `fourCCString`.
        let srcPixelFormat: OSType
        let srcWidth: Int
        let srcHeight: Int
        let outWidth: Int
        let outHeight: Int
        /// Would `CaptureAspectCrop.crop` leave the upright frame untouched in this configuration?
        let cropIdentity: Bool
        /// Would `fittedEvenDimensions` leave the cropped frame's dimensions untouched — no scale at all?
        ///
        /// TOGETHER WITH `cropIdentity` AND `srcPixelFormat` these three decide whether a zero-copy fast path is
        /// even AVAILABLE, and they are recorded rather than derived on purpose. The availability of that path has
        /// been argued from the format settings before; measuring it turns the argument into a fact the next
        /// device run either confirms or refutes.
        let fitIdentity: Bool

        /// MEAN CAMERA-QUEUE MILLISECONDS PER DELIVERED VIDEO FRAME — the headline number, and the one the whole
        /// round exists to produce. Against the ~33.3 ms a 30 fps camera allows, this says directly whether we
        /// overrun by a hair or by an order of magnitude.
        ///
        /// The three parts sum honestly: `append` runs to completion before the preview work starts, on the same
        /// serial queue, in the same delegate callback, so nothing is double-counted. Divided by `appendFrames`
        /// rather than `previewFrames` because the budget is per ARRIVAL — every delivered frame costs us an
        /// `append`, and only some of them additionally cost a preview pass.
        ///
        /// A recording with no frames returns NaN, which the diag line's formatter prints as `n/a`. Returning a
        /// zero would read as "each frame was free", which is the opposite of "we never measured one".
        var queueMsPerFrame: Double {
            guard appendFrames > 0 else { return .nan }
            return (appendTotalMs + previewRenderMs + previewDeliverMs) / Double(appendFrames)
        }

        /// The all-zero timings for a recording that never started (a refused shutter). Spelled out per field for
        /// the same reason `CaptureAudioTrackTotals.none` is: a diagnostic ledger whose producer can forget a
        /// field is how `audioDropped=0` came to mean two different things.
        static let none = CaptureFrameTimings(
            appendFrames: 0, appendTotalMs: 0, appendRenderMs: 0, appendPoolMs: 0,
            previewFrames: 0, previewRenderMs: 0, previewDeliverMs: 0,
            srcPixelFormat: 0, srcWidth: 0, srcHeight: 0, outWidth: 0, outHeight: 0,
            cropIdentity: false, fitIdentity: false)
    }

    /// Render a `CVPixelBufferGetPixelFormatType` as its FourCC (`420v`, `420f`, `BGRA`), falling back to the raw
    /// decimal when the four bytes are not all printable. PURE, and separated from the frame path for the same
    /// reason the diag line's formatter and `videoDropReason` are: neither the recorder nor the delegate can be
    /// reached from a unit test, so a formatter living inside one would be unexercisable.
    ///
    /// SPACE IS EXCLUDED FROM "PRINTABLE" DELIBERATELY. Several CoreVideo format codes are space-padded, the diag
    /// line is space-delimited, and one such format would silently split a field in two and make every line after
    /// it unparseable — the exact failure the whole file exists to avoid. Non-FourCC formats (some are small
    /// integers, not packed characters) fall out through the same door.
    static func fourCCString(_ code: OSType) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF),
                     UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        guard bytes.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else { return String(code) }
        return String(bytes: bytes, encoding: .ascii) ?? String(code)
    }

    /// What the recorder actually put through the audio track. Mirrored out of `VideoSampleRecorder` so the diag
    /// line can carry it without the recorder knowing anything about diagnostics.
    struct CaptureAudioTrackTotals {
        /// Mic buffers refused because the writer input was not ready. NAMED `dropped`, and emitted as
        /// `audioDropped`, unchanged from A19 so lines from build 2234 still diff field-for-field against new ones
        /// — the three counters beside it are the paths A19 was silently not counting, not a redefinition of this.
        let dropped: Int
        /// Refused because the writer session had not opened yet — the deliberate head-drop of a buffer or two
        /// documented on `appendAudio`. Expected to be small and non-zero; alarming only if it is large.
        let droppedPreSession: Int
        /// Refused because `CMSampleBufferDataIsReady` was false.
        let droppedDataNotReady: Int
        /// Handed to `AVAssetWriterInput.append` and REFUSED by it. A19 logged this and counted nothing, so a
        /// writer rejecting every sample still reported `audioDropped=0`.
        let droppedAppendFailed: Int
        /// The SUM of the appended buffers' durations — how much sound is actually in the file.
        let audioSpan: Double
        /// FIRST-TO-LAST APPENDED audio presentation timestamp (AN4 A20), against `audioSpan`, which is the SUM of
        /// the appended buffers' durations. Equal-ish means the sound is contiguous and merely ends early —
        /// delivery CEASED. `audioPTSSpan` near `videoSpan` while `audioSpan` falls far short means the buffers
        /// were spread across the whole clip and roughly two in five never arrived — delivery THINNED, and the
        /// sealed track is time-compressed and DESYNCED rather than simply truncated, which is a different and
        /// worse user-facing bug than a clip whose sound stops.
        let audioPTSSpan: Double
        let videoSpan: Double
        /// Video frames actually APPENDED. Divided by `videoSpan` it gives the effective frame rate against the
        /// `.good` target of 30. It used to be the ONLY evidence that frames had been lost at all, because
        /// `alwaysDiscardsLateVideoFrames` is at its default `true` and `captureOutput(_:didDrop:from:)` was not
        /// implemented — so the loss had to be inferred from a rate below target. A21 phase 3b implements that
        /// callback, and `CaptureVideoDropTotals` beside this field is now the direct measurement: this says how
        /// many frames landed, that says how many were thrown away and why.
        let videoFrames: Int
        /// The all-zero totals for a recording that never started (a refused shutter). Spelled out rather than
        /// defaulted per-field: a diagnostic ledger whose producer can forget a field is how `audioDropped=0`
        /// came to mean two different things.
        static let none = CaptureAudioTrackTotals(dropped: 0, droppedPreSession: 0, droppedDataNotReady: 0,
                                                  droppedAppendFailed: 0, audioSpan: 0, audioPTSSpan: 0,
                                                  videoSpan: 0, videoFrames: 0)
    }

    /// Append ONE line per recording ATTEMPT to `<ApplicationSupport>/capture-audio-diag.txt`, so a real-phone run
    /// can be pulled off the device and read (`os_log` is effectively invisible there):
    ///   xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
    ///     --domain-identifier camera.myclick.ios.dev \
    ///     --source "Library/Application Support/capture-audio-diag.txt" --destination <local>
    ///
    /// Modelled exactly on `VideoRenderWorker.appendVideoRenderDiag`, including being UNGATED (no `#if DEBUG`):
    /// the failure this file exists to document only happens on a device, and gating it out of the build that
    /// runs on devices is how the previous instance went undiagnosed for three builds.
    ///
    /// ATTEMPT, not success — a shutter REFUSED by one of the mic guards writes a line too, with `OUTCOME` naming
    /// which guard refused it and zeroes for everything that never happened. A refusal that left no evidence would
    /// be the same hole `appendVideoRenderDiag` closed for renders.
    ///
    /// The full current shape of one line, so two device runs can be diffed field-by-field:
    ///   micEnabled=<0|1> route=<onAppear|scenePhase|toggle|gate|lightTable|scene|unattributed>
    ///   inputBeforeSync=<0|1> inputAfterSync=<0|1> demandRaised=<0|1> recordCapable=<0|1>
    ///   avCategory=<s> avMode=<s> otherAudioPlaying=<0|1> renderInFlight=<0|1>
    ///   audioDelivered=<n> maxAudioGapMs=<n>
    ///   audioDropped=<n> audioDropPreSession=<n> audioDropDataNotReady=<n> audioDropAppendFailed=<n>
    ///   audioSpan=<s.ss> audioPTSSpan=<s.ss> videoSpan=<s.ss> videoFrames=<n>
    ///   videoDropped=<n> videoDropLate=<n> videoDropOutOfBuffers=<n> videoDropDiscontinuity=<n>
    ///   videoDropOther=<n>
    ///   appendFrames=<n> appendTotalMs=<n.n> appendRenderMs=<n.n> appendPoolMs=<n.n>
    ///   previewFrames=<n> previewRenderMs=<n.n> previewDeliverMs=<n.n> queueMsPerFrame=<n.nn>
    ///   srcFmt=<FourCC> srcSize=<WxH> outSize=<WxH> cropIdentity=<0|1> fitIdentity=<0|1>
    ///   OUTCOME=<sealed|refused-session-not-record-capable|refused-no-audio-input|refused-no-audio-settings>
    ///
    /// WHAT A HEALTHY A21 CLIP LOOKS LIKE, so a device run can be read at a glance:
    ///   * `videoFrames / videoSpan` at or near 30 (a `.good` clip's target);
    ///   * `maxAudioGapMs` in the TENS, not the hundreds;
    ///   * `audioSpan` ≈ `audioPTSSpan` ≈ `videoSpan`;
    ///   * every `videoDrop*` at ZERO, and the four `audioDrop*` at zero bar one or two on `preSession`.
    /// Build 2235's failing line, for contrast: `videoFrames=212 videoSpan=11.60` (18.3 fps) with
    /// `maxAudioGapMs=871`.
    ///
    /// HOW TO READ THE A20 FIELDS (build 2234 lost ~40% of its mic buffers with `audioDropped=0`, two runs):
    ///   * `videoFrames / videoSpan` against 30 is the decisive one. Near 30 means the sample-buffer queue kept
    ///     up and something STOPPED the microphone — look to `maxAudioGapMs` and the audio session. Well below,
    ///     losing the same fraction the audio lost, was the shared-queue starvation A21 fixed.
    ///   * `audioPTSSpan` ≈ `audioSpan`, both short of `videoSpan`, means the sound is contiguous and ends early.
    ///     `audioPTSSpan` ≈ `videoSpan` with `audioSpan` far below means it was thinned across the whole clip.
    ///   * The four `audioDrop*` counters must be read together. A19 emitted only the first, so `audioDropped=0`
    ///     said "the writer input was never not-ready" while reading as "nothing was lost" — false comfort this
    ///     very investigation acted on. Zeroes across all four now genuinely mean the buffers never arrived.
    ///   * `maxAudioGapMs` HAS A TRAP IN IT. A gap can only be observed between two arrivals, so delivery that
    ///     stops dead and never resumes leaves this near the healthy ~21 ms — the trailing silence is never
    ///     bracketed. Small here with `audioPTSSpan` ≈ `audioSpan` well short of `videoSpan` is therefore the
    ///     signature of delivery CEASING, not of a healthy clip. A large value means delivery faltered and came
    ///     back. Since A21 the microphone has its own queue, so a large value can no longer be blamed on the
    ///     preview lane — the ~250 ms reading that used to name the 4 Hz pass now points at the audio session.
    ///
    /// HOW TO READ THE A21 FIELDS (they are what says whether the fix worked, rather than implying it):
    ///   * `videoDropOutOfBuffers` > 0 means DOWNSTREAM WAS TOO SLOW — the pool ran dry because we held buffers.
    ///     That is the starvation this workline removed, so a non-zero value here is a regression, not noise.
    ///   * `videoDropDiscontinuity` > 0 means THE CAPTURE STALLED and the stream broke: the session, the format,
    ///     or an interruption. A different problem with a different owner; do not read it as delegate slowness.
    ///   * `videoDropLate` is the milder cousin of `OutOfBuffers` — late delivery before the pool is exhausted.
    ///   * `videoDropped` is the total and always equals the four beside it. Before A21 there was no callback at
    ///     all, so every one of these frames vanished and the loss could only be inferred from the frame rate.
    ///   * `renderInFlight=1` NO LONGER MEANS THE PHONE WAS RENDERING through the clip — since A21 a render is
    ///     PARKED at its next frame boundary. Read it as "a render was outstanding" and judge the contention
    ///     from the frame rate and the drop counters instead.
    ///
    /// HOW TO READ THE A22 FIELDS. The drop counters above say how OFTEN we blew the ~33.3 ms slot; these say by
    /// HOW MUCH, which is the split no code reading can supply and the only thing that names the next fix.
    ///   * `queueMsPerFrame` IS THE HEADLINE. Under ~33 with drops on the line means the mean frame fits and the
    ///     losses are a tail — a jitter/burst problem. Well over ~33 means the mean frame does not fit at all and
    ///     the lane needs restructuring, not shaving.
    ///   * THEN ATTRIBUTE IT. `appendTotalMs` against `previewRenderMs + previewDeliverMs` says which lane owns
    ///     the budget. COMPARE THE TOTALS, never the two per-frame averages: `minFrameInterval` is a 1/18 s
    ///     MINIMUM SPACING, not a rate, so against 30 fps arrivals it passes every OTHER frame — `previewFrames`
    ///     lands near half of `appendFrames` rather than 18/30 of it, and the exact ratio moves with the arrival
    ///     cadence. Both totals are whole-clip sums over the same clip, so they compare directly.
    ///   * INSIDE THE RECORDER, the three append fields NEST: `appendPoolMs` ⊆ `appendRenderMs` ⊆ `appendTotalMs`.
    ///     `appendRenderMs - appendPoolMs` is the GPU rasterise; `appendPoolMs` on its own is a pool stall;
    ///     `appendTotalMs - appendRenderMs` is the CIImage/orient/crop setup plus `adaptor.append`.
    ///   * INSIDE THE PREVIEW, `previewDeliverMs` is the viewfinder's obscure/recognition work and
    ///     `previewRenderMs` is ours. They have different owners, so never report them as one number.
    ///   * `srcFmt`, `cropIdentity` and `fitIdentity` say whether a zero-copy fast path is even AVAILABLE. A YUV
    ///     `srcFmt` means every frame pays a colour conversion a BGRA source would not; `cropIdentity=1` with
    ///     `fitIdentity=1` means the render is doing no geometry at all and is therefore pure format cost.
    private func appendCaptureAudioDiag(start: CaptureAudioDiagStart, delivery: CaptureAudioDelivery,
                                        videoDrops: CaptureVideoDropTotals, timings: CaptureFrameTimings,
                                        track: CaptureAudioTrackTotals, outcome: String) {
        let line = Self.captureAudioDiagLine(start: start, delivery: delivery, videoDrops: videoDrops,
                                             timings: timings, track: track, outcome: outcome)
        log.error("capture-audio-diag: \(line, privacy: .public)")
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("capture-audio-diag.txt")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            if let data = line.data(using: .utf8) { try? handle.write(contentsOf: data) }
        } else {
            try? line.data(using: .utf8)?.write(to: url)
        }
    }

    /// The line itself, as a pure function — separated from the file write so the FORMAT can be pinned by a test.
    /// A diagnostic whose fields come and go cannot be diffed between two device runs, and diffing runs is the
    /// entire use of the file. Trailing newline included: the caller appends it verbatim.
    ///
    /// EVERY NUMBER IS FORMATTED DEFENSIVELY. A `CMTime` read past the end of a track comes back invalid or
    /// indefinite, and `CMTimeGetSeconds` turns those into NaN and infinity — which `%.2f` prints as `nan` and
    /// `inf`. A field that can silently become unparseable garbage defeats the one purpose of the file, so a
    /// non-finite value prints the fixed token `n/a` and says outright that the measurement is missing.
    static func captureAudioDiagLine(start: CaptureAudioDiagStart, delivery: CaptureAudioDelivery,
                                     videoDrops: CaptureVideoDropTotals, timings: CaptureFrameTimings,
                                     track: CaptureAudioTrackTotals, outcome: String) -> String {
        func flag(_ b: Bool) -> String { b ? "1" : "0" }
        func secs(_ s: Double) -> String { s.isFinite ? String(format: "%.2f", s) : "n/a" }
        func millis(_ m: Double) -> String { m.isFinite ? String(format: "%.0f", m) : "n/a" }
        // A22's millisecond fields are CLIP TOTALS that can run to thousands, and a per-frame mean that lives in
        // the single digits. One decimal on the totals and two on the mean keeps both readable without either
        // becoming noise. Same non-finite discipline as every other number here.
        func msTotal(_ m: Double) -> String { m.isFinite ? String(format: "%.1f", m) : "n/a" }
        func msMean(_ m: Double) -> String { m.isFinite ? String(format: "%.2f", m) : "n/a" }
        return "micEnabled=\(flag(start.micEnabled)) route=\(start.route.rawValue) "
            + "inputBeforeSync=\(flag(start.inputBeforeSync)) inputAfterSync=\(flag(start.inputAfterSync)) "
            + "demandRaised=\(flag(start.demandRaised)) recordCapable=\(flag(start.recordCapable)) "
            + "avCategory=\(start.avCategory) avMode=\(start.avMode) "
            + "otherAudioPlaying=\(flag(start.otherAudioPlaying)) "
            + "renderInFlight=\(flag(start.renderInFlight)) "
            + "audioDelivered=\(delivery.delivered) maxAudioGapMs=\(millis(delivery.maxGapMs)) "
            + "audioDropped=\(track.dropped) audioDropPreSession=\(track.droppedPreSession) "
            + "audioDropDataNotReady=\(track.droppedDataNotReady) "
            + "audioDropAppendFailed=\(track.droppedAppendFailed) "
            + "audioSpan=\(secs(track.audioSpan)) audioPTSSpan=\(secs(track.audioPTSSpan)) "
            + "videoSpan=\(secs(track.videoSpan)) videoFrames=\(track.videoFrames) "
            // A21 phase 3b, appended AFTER every A19/A20 field and BEFORE `OUTCOME`, so a line from build 2235
            // still diffs field-for-field against a new one up to this point and the terminator stays where
            // readers expect it.
            + "videoDropped=\(videoDrops.dropped) videoDropLate=\(videoDrops.late) "
            + "videoDropOutOfBuffers=\(videoDrops.outOfBuffers) "
            + "videoDropDiscontinuity=\(videoDrops.discontinuity) videoDropOther=\(videoDrops.other) "
            // A22, appended AFTER every A19/A20/A21 field and BEFORE `OUTCOME` — the same placement rule the video
            // drop fields follow, and for the same reason: a build 2238 line still diffs field-for-field against a
            // new one up to `videoDropOther`, and `OUTCOME` stays the terminator. A test pins it.
            + "appendFrames=\(timings.appendFrames) appendTotalMs=\(msTotal(timings.appendTotalMs)) "
            + "appendRenderMs=\(msTotal(timings.appendRenderMs)) "
            + "appendPoolMs=\(msTotal(timings.appendPoolMs)) "
            + "previewFrames=\(timings.previewFrames) "
            + "previewRenderMs=\(msTotal(timings.previewRenderMs)) "
            + "previewDeliverMs=\(msTotal(timings.previewDeliverMs)) "
            + "queueMsPerFrame=\(msMean(timings.queueMsPerFrame)) "
            + "srcFmt=\(fourCCString(timings.srcPixelFormat)) "
            + "srcSize=\(timings.srcWidth)x\(timings.srcHeight) "
            + "outSize=\(timings.outWidth)x\(timings.outHeight) "
            + "cropIdentity=\(flag(timings.cropIdentity)) fitIdentity=\(flag(timings.fitIdentity)) "
            + "OUTCOME=\(outcome)\n"
    }

    /// Orientation that makes the LIVE PREVIEW frame upright for the CURRENT device orientation.
    /// Setting rotation on the connection proved unreliable for the video-data output, so we rotate
    /// the IMAGE deterministically via `.oriented(...)` and only let the CHOSEN orientation depend on
    /// the physical device orientation, resolved fresh per frame via `liveInterfaceOrientation()` so the
    /// viewfinder tracks the device the same way the saved still does (issue #167, live-preview arm).
    /// Safe to call on the camera `queue` (the sample-buffer delegate / photo callback both run there):
    /// the device read is a cheap cached property and the cache fallback is taken under the lock.
    private func uprightOrientation() -> CGImagePropertyOrientation {
        let io = liveInterfaceOrientation()
        // Derive the front/back determination from the ACTUAL attached input device, not the cached
        // `self.position`. `videoInput?.device.position` is the camera actually producing the pixels, so
        // the mirror can never disagree with the live image even if the cached `self.position` drifts out
        // of sync during a session (the camera-flip/mirror regression, issue #4). When the two are in
        // sync this is identical behaviour — no regression risk. Fall back to the cached position only if
        // no input is attached. Record the value actually applied for the diagnostic readout.
        let actualPosition = videoInput?.device.position ?? position
        // ORIENTATION DIAGNOSIS HARNESS (item 5, DEV-GATED). Read the probe override + diagnostics flag under the
        // lock. When an override is pinned, the PROBE candidate (a rear, un-mirrored value) wins — mirrored on top
        // for the front camera so the cycled preview still reads like a selfie. Off the probe (override nil) this
        // is the proven device-orientation path, byte-for-byte. Logging is fired from `cgImage(from:)` where the
        // chosen value + live angle are both in hand; this method only resolves the value.
        orientationLock.lock()
        let override = previewOrientationOverride
        orientationLock.unlock()
        if let override {
            return (actualPosition == .front) ? Self.mirrored(override) : override
        }
        return Self.orientation(for: io, position: actualPosition)
    }

    /// The horizontal-mirror counterpart of an un-mirrored `CGImagePropertyOrientation` — the inverse of
    /// `unmirrored(_:)`, used by the dev orientation probe to mirror a rear candidate for the front-camera
    /// preview. The mirror pairs follow the same 90deg-rotation-sense rule as `unmirrored`: `.right` mirrors to
    /// `.leftMirrored` (NOT `.rightMirrored`). Pure helper; already-mirrored inputs are returned unchanged.
    static func mirrored(_ o: CGImagePropertyOrientation) -> CGImagePropertyOrientation {
        switch o {
        case .up:    return .upMirrored
        case .down:  return .downMirrored
        case .left:  return .rightMirrored
        case .right: return .leftMirrored
        default:     return o   // already mirrored
        }
    }

    /// Maps the window-scene interface orientation + camera position to the
    /// `CGImagePropertyOrientation` passed to `.oriented(...)` FOR THE LIVE PREVIEW. Pure — no device
    /// state — so it is unit-testable, which is exactly the regression guard build 48 lacked.
    ///
    /// PREVIEW vs CAPTURE (issue #287): this is the PREVIEW orientation. For the front camera it returns a
    /// MIRRORED value on purpose — a selfie preview must read like a mirror or the framing feels wrong. The
    /// CAPTURED/STORED/EMBEDDED image must NOT be mirrored, though (a mirrored crop trains the matcher on a
    /// flipped face and silently halves recall), so use `captureOrientation(for:position:)` everywhere the
    /// pixels are kept. Connection-level mirroring is pinned OFF on `videoOutput` ONLY
    /// (`pinConnectionMirroringOff`), so for the sample-buffer stream — the live preview and the recorder — the
    /// enum here is the only mirror. It is NOT a whole-pipeline guarantee: anything that carries a PREVIEW frame
    /// onward inherits this mirror in its PIXELS. Nothing does, today: the Live Photo shutter still used to and
    /// no longer does (it is the photo-output frame now — `ViewfinderModel.captureLivePhoto`).
    ///
    /// `photoOutput`'s connection is deliberately left alone, and that is the un-mirrored default: every frame
    /// it delivers is stamped with `captureOrientation(for:position:)` in the `didFinishProcessingPhoto`
    /// delegate, so the stored still is straight for both lenses. This is the property #287 fixed and shipped,
    /// and the Live Photo key still now rests on it too.
    static func orientation(for interfaceOrientation: UIInterfaceOrientation,
                            position: AVCaptureDevice.Position) -> CGImagePropertyOrientation {
        let front = (position == .front)
        switch interfaceOrientation {
        // PORTRAIT — PROVEN, correct-by-construction (the original hard-coded values). Do not change.
        case .portrait:
            return front ? .leftMirrored : .right
        // LANDSCAPE — LANDSCAPE-ADAPTIVE PREVIEW (Carl's decision). The UI is NOT locked to portrait:
        // `UISupportedInterfaceOrientations` allows Portrait + LandscapeLeft + LandscapeRight, so when
        // the device turns the interface turns with it. The OLD map resolved both landscapes to the
        // PORTRAIT value (`.right`), which kept the preview frame PORTRAIT-shaped (height > width); in a
        // wide landscape window `scaledToFit` then pillarboxed it into a narrow centred column with black
        // bars left/right. To make the live preview FILL the screen UPRIGHT in landscape we must hand
        // `.oriented(...)` a true LANDSCAPE value (the `.up`/`.down` family — width > height), not a
        // portrait value (the `.left`/`.right` family). The two physical landscapes are 180deg apart, so
        // they take opposite values; front-camera values are the horizontal mirror of the rear values
        // (`.up`<->`.upMirrored`, `.down`<->`.downMirrored`).
        //
        // DEVICE-VERIFIED BINARY: the exact landscapeLeft<->landscapeRight assignment below is the one
        // thing only a real device can confirm. If, on device, EXACTLY ONE physical landscape shows an
        // UPSIDE-DOWN preview, swap the two return values (landscapeLeft<->landscapeRight). If a landscape
        // shows a SIDEWAYS / portrait-shaped (pillarboxed) preview again, the value CLASS is wrong — you
        // need the `.up`/`.down` family here, not `.left`/`.right`. The CAPTURE lane stays DECOUPLED and
        // landscape-preserving (`captureOrientation` below), so changing the preview here does NOT affect
        // saved photos.
        case .landscapeLeft:
            // FRONT landscape fix: the front returns were 180deg off (selfie preview upside-down in landscape).
            // Front is the horizontal mirror of the device-confirmed front CAPTURE, so landscapeLeft -> .upMirrored
            // (mirror of the rear .down stays unchanged). DEVICE-VERIFIED BINARY: if exactly one landscape now
            // shows an upside-down selfie preview, the front up/down sense is the thing to swap.
            return front ? .upMirrored : .down
        case .landscapeRight:
            return front ? .downMirrored : .up
        // Upside-down is not an allowed UI orientation; unknown -> safe portrait fallback.
        case .portraitUpsideDown:
            return front ? .rightMirrored : .left
        default:
            return front ? .leftMirrored : .right
        }
    }

    /// The TRUE (un-mirrored) orientation for what we CAPTURE/STORE/EMBED/SAVE (issue #287). For the FRONT
    /// camera it strips the mirror so the stored frame matches reality; front and rear thus resolve to the
    /// SAME upright value. Pure, so it is unit-testable next to the preview contract.
    ///
    /// SCOPE — this is the orientation ENUM handed to `.oriented(...)`, and it governs only the frames oriented
    /// THROUGH it. It does not make every stored image un-mirrored: a frame that was already materialised in the
    /// PREVIEW orientation carries that mirror in its pixels and must be straightened with a pixel flip
    /// (`CGImage.horizontallyFlipped()`), not by re-picking an enum. `videoOutput`'s connection mirroring is
    /// pinned off (`pinConnectionMirroringOff`), so for frames that DO come through here there is no double-flip.
    ///
    /// CAPTURE vs PREVIEW — DECOUPLED. The capture lane does NOT derive from the preview value, and stays
    /// decoupled now that the preview is landscape-ADAPTIVE. It once derived from the preview
    /// (`rotated180(unmirrored(orientation(for:)))` for landscape); keeping it explicit means the preview's
    /// landscape mapping can change (as it just did — both landscapes now return true landscape `.up`/`.down`
    /// values instead of the portrait `.right`) WITHOUT silently re-rotating the saved photo. Capture is
    /// specified with EXPLICIT landscape-PRESERVING values so a landscape photo saves WIDE and upright. Capture
    /// is NEVER mirrored (a mirrored crop trains the matcher on a flipped face, #287), so the front/rear
    /// distinction collapses — `front == rear` for every capture orientation.
    ///
    /// PORTRAIT is unchanged (`.right`) — verified correct on device (#287), DO NOT CHANGE. The two landscapes
    /// are landscape-preserving and 180deg apart (`landscapeLeft -> .down`, `landscapeRight -> .up` for the REAR
    /// camera); their upright-vs-flipped sense is the one remaining binary Carl confirms on device.
    ///
    /// FRONT-vs-REAR IN LANDSCAPE (selfie-upside-down fix): the rear landscape values above are NOT
    /// position-blind. The TrueDepth (front) sensor is mounted a half-turn (180deg) from the rear sensor, so the
    /// upright landscape value for the front camera is `rotated180(...)` of the rear value — `landscapeLeft/front
    /// -> .up`, `landscapeRight/front -> .down`. The old map returned the REAR value for BOTH positions, which
    /// saved every selfie-landscape still upside-down. PORTRAIT is unaffected (front and rear collapse to the
    /// same upright `.right` there) and the REAR landscape pair is untouched. The value stays UN-mirrored (no
    /// `.*Mirrored`) so the embedded matcher crop is never trained on a flipped face (#287).
    ///
    /// DEVICE-TRUTH: the front returns are `rotated180` of the rear returns, so the relationship is robust
    /// either way. If a future device check shows a REAR landscape itself inverted, swap the REAR pair first
    /// (`landscapeLeft`/`landscapeRight` rear values) and the front follows automatically.
    static func captureOrientation(for interfaceOrientation: UIInterfaceOrientation,
                                   position: AVCaptureDevice.Position) -> CGImagePropertyOrientation {
        // Portrait keeps the proven, un-mirrored value (`.right`). Landscape is assigned landscape-preserving
        // values DIRECTLY by the switch below, so it is independent of whatever `orientation(for:)` returns for
        // landscape (the preview now returns true landscape `.up`/`.down` values, but the switch overrides
        // landscape here regardless — `base` is only ever consumed by the portrait/upside-down `default`).
        // Capture is never mirrored, so `unmirrored` here only normalises the portrait/upside-down fallback
        // (front and rear already collapse to the same upright once the selfie mirror is gone).
        let base = unmirrored(orientation(for: interfaceOrientation, position: position))  // portrait -> .right
        switch interfaceOrientation {
        case .landscapeLeft:  return position == .front ? rotated180(.down) : .down   // front -> .up
        case .landscapeRight: return position == .front ? rotated180(.up)   : .up     // front -> .down
        default:              return base
        }
    }

    /// The `CGImagePropertyOrientation` that is a 180deg (half-turn) rotation of `o`. Pure helper for the
    /// capture lane's landscape correction (saved-still flip fix). A half-turn maps each un-mirrored value to
    /// its opposite (`.up`<->`.down`, `.left`<->`.right`) and likewise for the mirrored set; the operation is
    /// its own inverse. Defined for completeness across all eight EXIF orientations even though the capture
    /// lane only ever feeds it the four un-mirrored values.
    static func rotated180(_ o: CGImagePropertyOrientation) -> CGImagePropertyOrientation {
        switch o {
        case .up:            return .down
        case .down:          return .up
        case .left:          return .right
        case .right:         return .left
        case .upMirrored:    return .downMirrored
        case .downMirrored:  return .upMirrored
        case .leftMirrored:  return .rightMirrored
        case .rightMirrored: return .leftMirrored
        @unknown default:    return o
        }
    }

    /// Return the un-mirrored `CGImagePropertyOrientation` that displays the SAME scene without the horizontal
    /// flip — the EXIF horizontal-mirror counterpart. Pure helper so the preview/capture split has ONE
    /// definition of "the same view, un-mirrored". Non-mirrored inputs are returned unchanged (rear no-op).
    ///
    /// IMPORTANT: this is NOT a naive enum-name strip. The horizontal-mirror pairs are up<->upMirrored,
    /// down<->downMirrored, and (the trap) left<->rightMirrored, right<->leftMirrored — a horizontal flip
    /// swaps the 90-degree rotation sense, so `.leftMirrored` un-mirrors to `.right`, not `.left`. Stripping by
    /// name (`.leftMirrored`->`.left`) is correct for landscape but 180-degrees wrong in portrait.
    static func unmirrored(_ o: CGImagePropertyOrientation) -> CGImagePropertyOrientation {
        switch o {
        case .upMirrored:    return .up
        case .downMirrored:  return .down
        case .leftMirrored:  return .right
        case .rightMirrored: return .left
        default:             return o   // already un-mirrored
        }
    }

    /// The TRUE (un-mirrored) upright orientation for the CURRENT device orientation + attached camera —
    /// the capture-lane sibling of `uprightOrientation()` (issue #287). Resolves the SAME live device
    /// orientation the preview uses (`liveInterfaceOrientation()`), so the saved still and the viewfinder
    /// can never disagree on which way is up; only the front-camera mirror differs (stripped here, kept in
    /// the preview). Sourcing both lanes from one resolver is the whole point of the live-preview fix
    /// (issue #167) — the preview is fed the same device-orientation correction the save path uses.
    private func captureUprightOrientation() -> CGImagePropertyOrientation {
        let io = liveInterfaceOrientation()
        let actualPosition = videoInput?.device.position ?? position
        return Self.captureOrientation(for: io, position: actualPosition)
    }

    private func cgImage(from buffer: CMSampleBuffer) -> CGImage? {
        guard let pb = CMSampleBufferGetImageBuffer(buffer) else { return nil }
        let orientation = uprightOrientation()
        // DIAGNOSTIC: record the orientation actually applied (observability only — same value still
        // passed straight to `.oriented(...)`; nothing about the computation or application changes).
        lastOrientation = orientation
        // ORIENTATION DIAGNOSIS HARNESS (item 5, DEV-GATED): log the live coordinator angle alongside the
        // orientation we just chose, so the correct landscape mapping can be read from device evidence. Cheap
        // and throttled; a complete no-op when diagnostics are off.
        logOrientationDiagnostic(applied: orientation)
        let ci = CIImage(cvPixelBuffer: pb).oriented(orientation)
        return ciContext.createCGImage(ci, from: ci.extent)
    }

    /// ORIENTATION DIAGNOSIS HARNESS (item 5, DEV-GATED). Emit one throttled `os_log` line per change pairing the
    /// live `RotationCoordinator` preview angle with the `CGImagePropertyOrientation` the preview actually applied
    /// — the evidence needed to fix the landscape mapping in one build. No-op unless `orientationDiagnosticsEnabled`.
    /// Runs on the camera queue (called from `cgImage(from:)`); the angle + throttle state are read under the lock.
    private func logOrientationDiagnostic(applied: CGImagePropertyOrientation) {
        orientationLock.lock()
        let enabled = orientationDiagnosticsEnabled
        let angle = diagCoordinatorPreviewAngle
        orientationLock.unlock()
        guard enabled else { return }
        let now = CACurrentMediaTime()
        // Log when the pairing changed, or at most ~4x/sec to confirm it is still streaming — never per-frame.
        let pairingChanged = (applied != lastDiagLoggedOrientation) || (angle != lastDiagLoggedAngle)
        guard pairingChanged || (now - lastDiagLogTime) >= 0.25 else { return }
        lastDiagLogTime = now
        lastDiagLoggedOrientation = applied
        lastDiagLoggedAngle = angle
        let device = String(describing: UIDevice.current.orientation)
        let pos = (videoInput?.device.position == .front) ? "front" : "back"
        let angleStr = angle.map { String(format: "%.0f", Double($0)) } ?? "nil"
        let overrideStr = previewOrientationOverrideDescription()
        log.info("orient-diag: angle=\(angleStr, privacy: .public)deg device=\(device, privacy: .public) pos=\(pos, privacy: .public) applied=\(String(describing: applied), privacy: .public) override=\(overrideStr, privacy: .public)")
        // VIEWFINDER READOUT (item 5): same throttled pairing, surfaced on-screen. The owner mirrors this into a
        // `@Published` the dev overlay renders, so the evidence is visible without a tethered console. Main thread.
        let readout = "angle \(angleStr)deg · \(device) · \(pos) · applied \(String(describing: applied)) · override \(overrideStr)"
        DispatchQueue.main.async { [weak self] in self?.onOrientationDiagnostic?(readout) }
    }

    /// A short description of the current probe override for the diagnostic log line ("none" or the enum name).
    private func previewOrientationOverrideDescription() -> String {
        orientationLock.lock(); let o = previewOrientationOverride; orientationLock.unlock()
        return o.map { String(describing: $0) } ?? "none"
    }

    // MARK: - Orientation diagnosis harness — dev controls (item 5)

    /// Turn the orientation READOUT on/off (the dev "Camera orientation diagnosis" toggle). When ON, a
    /// diagnostic-only `RotationCoordinator` is stood up to read the live preview angle, and the frame path logs
    /// the (angle, applied-orientation) pair via `os_log`. When OFF, the coordinator is torn down and the log
    /// goes quiet. Drives NOTHING about the preview orientation — the override (below) is the only thing that does.
    /// Call on the main thread (from the dev toggle).
    func setOrientationDiagnosticsEnabled(_ enabled: Bool) {
        orientationLock.lock(); orientationDiagnosticsEnabled = enabled; orientationLock.unlock()
        // Clear the viewfinder readout the moment diagnostics are switched OFF so the overlay never lingers on a
        // stale line (item 5). When switched ON it stays empty until the first frame logs a pairing.
        if !enabled { DispatchQueue.main.async { [weak self] in self?.onOrientationDiagnostic?("") } }
        // Build/tear the diagnostic coordinator on the camera queue, where `videoInput` mutates, so the device
        // read is race-free with a concurrent flip.
        queue.async { [weak self] in
            guard let self else { return }
            if enabled { self.installDiagnosticRotationCoordinator() } else { self.teardownDiagnosticRotationCoordinator() }
        }
    }

    /// Pin the LIVE PREVIEW to a specific candidate orientation (the dev probe). `index` selects from
    /// `previewOrientationCandidates` (rear, un-mirrored; the front mirror is applied in `uprightOrientation`);
    /// passing `nil` clears the override and restores the proven device-orientation path. Returns a short label
    /// of what is now pinned, so the dev control can show it. Call on the main thread.
    @discardableResult
    func setPreviewOrientationOverride(candidateIndex index: Int?) -> String {
        let candidate: CGImagePropertyOrientation?
        if let index, Self.previewOrientationCandidates.indices.contains(index) {
            candidate = Self.previewOrientationCandidates[index]
        } else {
            candidate = nil
        }
        orientationLock.lock(); previewOrientationOverride = candidate; orientationLock.unlock()
        return candidate.map { String(describing: $0) } ?? "off (device orientation)"
    }

    /// Advance the probe override to the NEXT candidate, wrapping around, so a single dev control can cycle the
    /// preview through all four orientations and the correct landscape mapping can be read off in one build. The
    /// cycle order is: off -> candidate 0 -> 1 -> 2 -> 3 -> off. Returns the new probe label. Main thread.
    @discardableResult
    func cyclePreviewOrientationOverride() -> String {
        orientationLock.lock()
        let current = previewOrientationOverride
        orientationLock.unlock()
        let candidates = Self.previewOrientationCandidates
        let nextIndex: Int?
        if let current, let i = candidates.firstIndex(of: current) {
            nextIndex = (i + 1 < candidates.count) ? i + 1 : nil   // last candidate -> back to off
        } else {
            nextIndex = 0   // off -> first candidate
        }
        return setPreviewOrientationOverride(candidateIndex: nextIndex)
    }

    /// Stand up the diagnostic-only `RotationCoordinator` for the attached device and observe its preview angle
    /// (item 5 readout). Bound to one `AVCaptureDevice`, so it is rebuilt on a flip while diagnostics are on.
    /// `previewLayer: nil` — there is no preview layer in this app, and the horizon-level angle is layer-free.
    /// Runs on the camera `queue`. This coordinator FEEDS THE LOG ONLY; it never drives the preview orientation.
    private func installDiagnosticRotationCoordinator() {
        teardownDiagnosticRotationCoordinator()
        guard let device = videoInput?.device else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        diagRotationCoordinator = coordinator
        let seed = coordinator.videoRotationAngleForHorizonLevelPreview
        orientationLock.lock(); diagCoordinatorPreviewAngle = seed; orientationLock.unlock()
        diagPreviewAngleObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview, options: [.new]
        ) { [weak self] _, change in
            guard let self, let angle = change.newValue else { return }
            self.orientationLock.lock(); self.diagCoordinatorPreviewAngle = angle; self.orientationLock.unlock()
        }
    }

    /// Tear down the diagnostic coordinator + its KVO observation and clear the cached angle. Safe to call with
    /// nothing installed. Runs on the camera `queue` (or `deinit`).
    private func teardownDiagnosticRotationCoordinator() {
        diagPreviewAngleObservation?.invalidate()
        diagPreviewAngleObservation = nil
        diagRotationCoordinator = nil
        orientationLock.lock(); diagCoordinatorPreviewAngle = nil; orientationLock.unlock()
    }

    /// Rebuild the diagnostic coordinator for the now-attached device, but ONLY while diagnostics are on (a flip
    /// rebinds the device the coordinator is bound to). A no-op when diagnostics are off. Runs on the camera `queue`.
    private func rebuildDiagnosticCoordinatorIfEnabled() {
        orientationLock.lock(); let enabled = orientationDiagnosticsEnabled; orientationLock.unlock()
        guard enabled else { return }
        installDiagnosticRotationCoordinator()
    }
}

extension CameraSession: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    /// ONE selector, TWO outputs, TWO QUEUES (AN4 A21). `AVCaptureAudioDataOutputSampleBufferDelegate` declares the
    /// same `captureOutput(_:didOutput:from:)` as the video delegate, so the two streams arrive here together and
    /// are told apart by identity on `output` — not by inspecting the buffer's media type, which would be a guess
    /// about which output sent it.
    ///
    /// THEY NO LONGER ARRIVE ON THE SAME QUEUE. The video branch runs on the sample-buffer `queue`; the audio
    /// branch runs on `audioQueue`, and the two can therefore run CONCURRENTLY. Everything either branch touches
    /// across that boundary is explicitly guarded — the delegate counters by `audioDiagLock`, the recorder's audio
    /// lane by its own lock (see `VideoSampleRecorder`'s THREADING CONTRACT). Nothing here may assume the other
    /// branch is idle.
    func captureOutput(_ o: AVCaptureOutput, didOutput buffer: CMSampleBuffer,
                       from c: AVCaptureConnection) {
        // MIC SAMPLES (workline AN4): straight to the recorder's audio track and nothing else. No preview work, no
        // detection, no throttle — the audio track's cadence is the mic's, and the ~18fps preview gate below has
        // nothing to say about it. A no-op unless a mic-on recording is active (guarded inside `appendAudio`).
        if o === audioOutput {
            // ARRIVAL SPACING (AN4 A20). Take the clock BEFORE the lock so the hold covers only the arithmetic.
            // Measured HERE, at the delegate, and deliberately BEFORE `appendAudio`: the question is when the
            // buffer reached us, not what the writer then did with it, and those are different failures with
            // opposite fixes.
            let arrival = CACurrentMediaTime()
            // Count what ARRIVED, before the recorder gets a say (AN4 A19 diagnostic). The counter separates "no
            // mic buffers ever arrived" from "they arrived and the writer refused them", the one distinction the
            // sealed-clip warning cannot make. This used to be a bare increment because the counter was confined
            // to the queue it was written on; A21 moved this callback to `audioQueue` while the shutter and the
            // stop still read it from the camera `queue`, so it takes `audioDiagLock` now. Still no allocation,
            // no string and no I/O in a path that fires ~48 times a second.
            audioDiagLock.lock()
            audioBuffersDelivered += 1
            if lastAudioArrival > 0 {
                let gap = arrival - lastAudioArrival
                if gap > maxAudioArrivalGap { maxAudioArrivalGap = gap }
            }
            lastAudioArrival = arrival
            audioDiagLock.unlock()
            recorder.appendAudio(buffer)
            return
        }
        // VIDEO from here down. Anything that is neither output is not ours to interpret.
        // VIDEO SPINE (Stage B): feed the recorder the FULL-RATE sample buffers, BEFORE the ~18fps preview
        // throttle, so a recording is smooth rather than capped to the preview cadence. A no-op unless a recording
        // is active (guarded inside `append`). This runs on the sample-buffer `queue`, the same queue
        // `startVideoRecording`/`stopVideoRecording` route the recorder's start/finish onto, so its writer state is
        // never touched from two queues. It does NOT block the preview: `append` only hands the buffer to the
        // writer input when it is ready, otherwise drops it.
        recorder.append(buffer)
        let now = CACurrentMediaTime()
        guard now - lastFrameTime >= minFrameInterval else { return }
        lastFrameTime = now
        // FRAME-BUDGET INSTRUMENTATION (AN4 A22) — measurement only, nothing below is gated on it. `now` doubles
        // as the render's start instant rather than taking a third clock reading: it was sampled two stores ago
        // and the difference is tens of nanoseconds against a budget of 33.3 MILLISECONDS, so a fresh read would
        // add noise and buy nothing. Two `CACurrentMediaTime()` calls per preview frame, ~40 ns.
        previewFramesTimed += 1
        // Split out of the `if let` it used to be so the render and the delivery can be timed separately — the
        // delegate call is where the viewfinder's obscure/recognition work runs, and folding it into the render
        // would hide the one attribution this round exists to make. Identical behaviour: same call, same order,
        // same nil handling.
        let img = cgImage(from: buffer)
        let delivering = CACurrentMediaTime()
        previewRenderSeconds += delivering - now
        if let img { delegate?.cameraSession(self, didOutput: img) }
        // A nil image contributes ~0 here, which is honest — no delegate call happened on that frame.
        previewDeliverSeconds += CACurrentMediaTime() - delivering
    }

    /// A VIDEO FRAME WAS DISCARDED BEFORE IT REACHED US (AN4 A21 phase 3b). This method did not exist before
    /// A21, and its absence is why the starvation took three builds to name: `alwaysDiscardsLateVideoFrames` is
    /// at its default `true`, so a delegate that cannot keep up simply loses frames, silently, with the only
    /// trace being an effective frame rate below target that had to be INFERRED from `videoFrames / videoSpan`.
    ///
    /// THIS IS THE MEASUREMENT THAT PROVES THE FIX. `OutOfBuffers` means downstream — us — was too slow and the
    /// pool ran dry; `Discontinuity` means the capture side stalled and the stream broke, which is a different
    /// problem with a different owner. A healthy clip after A21 should report zero of both. See
    /// `videoFramesDropped` for the full reading.
    ///
    /// Delivered on the SAME queue as `didOutput` for the same output — the camera sample-buffer `queue` — so
    /// the counters need no lock. Cheap on purpose: four integer compares and one increment, no allocation
    /// beyond the attachment read, because a badly starved session can fire this at capture rate.
    func captureOutput(_ o: AVCaptureOutput, didDrop buffer: CMSampleBuffer,
                       from c: AVCaptureConnection) {
        // Identity, not media type — the same rule `didOutput` follows. `AVCaptureAudioDataOutput` declares no
        // drop callback, so in practice only `videoOutput` can land here; the guard says so rather than
        // assuming it, and keeps a future third output from being silently counted as video.
        guard o === videoOutput else { return }
        videoFramesDropped += 1
        // `kCMSampleBufferDroppedFrameReason` is the WHOLE point of implementing this. A bare count would say
        // frames were lost without saying whether we were too slow or the capture broke, and those two have
        // opposite fixes.
        let raw = CMGetAttachment(buffer,
                                  key: kCMSampleBufferAttachmentKey_DroppedFrameReason,
                                  attachmentModeOut: nil) as? String
        switch Self.videoDropReason(raw) {
        case .late:          videoDropsLate += 1
        case .outOfBuffers:  videoDropsOutOfBuffers += 1
        case .discontinuity: videoDropsDiscontinuity += 1
        case .other:         videoDropsOther += 1
        }
    }
}

extension CameraSession: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ o: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        // Log AVFoundation's capture error so failures (insufficient storage, hardware error,
        // session interruption, orientation mismatch) leave a diagnostic trace instead of
        // collapsing to a nil image the caller can only read as "pipeline rejected this frame".
        // .error, not .fault — a failed capture is recoverable. localizedDescription only, marked
        // public: it carries no biometrics or PII. Never log error.userInfo (may carry file paths).
        if let error = error {
            log.error("photo capture error: \(error.localizedDescription, privacy: .public)")
        }
        // Read the upright orientation on the preview `queue` — the ONE place `videoInput`/`position` are mutated
        // (by swap), so the read is race-free there. It is microseconds (two reads under a lock) and never
        // meaningfully stalls preview-frame delivery.
        //
        // COMPRESSED-HOLD (rapid-fire burst MEMORY fix): we NO LONGER decode the 12MP still here. We grab the
        // output's COMPRESSED bytes (`fileDataRepresentation()`, ~3-5MB) and hand back a `CapturedFrame` that
        // carries those bytes + the upright orientation. The heavy decode is deferred to the consumer (the
        // obscure pass), which calls `CapturedFrame.decode()` once and frees the decode immediately — so the
        // burst's waiting line holds compressed blobs, not stacked full-res decodes. Building the frame is light
        // (no CoreImage render), so it runs on `captureQueue` purely to keep the completions-map access serialised.
        queue.async {
            // TRUE (un-mirrored) orientation for the STORED still (issue #287): the obscured photo saved to
            // Apple Photos and the recognition decision run on the still must both be the real-world image,
            // not the mirrored selfie preview. The front camera's preview stays mirrored (`cgImage(from:)`);
            // only the captured/stored frame is straightened here. Read on the preview `queue` — the ONE
            // place `videoInput`/`position` mutate — so it is race-free.
            let orientation = self.captureUprightOrientation()
            self.captureQueue.async {
                let frame = self.capturedFrame(from: photo, error: error, orientation: orientation)
                // Take the completion OUT under the lock, then call it OUTSIDE the lock so a slow caller never holds
                // it. The insert (in `capturePhoto`) and this remove both run on the serial `captureQueue`, so the
                // map is already serialised; `photoCompletionsLock` is kept as defence-in-depth against any future
                // off-queue access path.
                self.photoCompletionsLock.lock()
                let completion = self.photoCompletions.removeValue(forKey: photo.resolvedSettings.uniqueID)
                self.photoCompletionsLock.unlock()
                completion?(frame)
            }
        }
    }

    /// Build a COMPRESSED-HOLD `CapturedFrame` from the finished photo — the output's `fileDataRepresentation()`
    /// bytes (JPEG/HEIC, ~3-5MB) plus the upright orientation to apply at decode-time. NO 12MP decode happens
    /// here (rapid-fire burst MEMORY fix): the bytes are held until the consumer decodes on demand and frees the
    /// decode immediately. When `photo.depthData` is present, converts it to a `CaptureDepthMap` envelope
    /// (RAM-only until pocket seal). Depth conversion failure is loud-logged and non-fatal — the still still
    /// lands; DoF falls back to segmentation. Returns nil on a capture error or a missing data representation.
    /// Privacy: the bytes live ONLY in RAM and are never written to disk in the clear.
    private func capturedFrame(from photo: AVCapturePhoto, error: Error?,
                               orientation: CGImagePropertyOrientation) -> CapturedFrame? {
        guard error == nil else { return nil }
        guard let data = photo.fileDataRepresentation() else {
            log.error("camera: capturePhoto produced no fileDataRepresentation — returning nil")
            return nil
        }
        var depthPayload: Data? = nil
        if let depth = photo.depthData {
            if let map = CaptureDepthMap.from(depthData: depth, orientation: orientation) {
                depthPayload = map.encode()
            } else {
                log.error("camera: AVDepthData present but CaptureDepthMap conversion failed — continuing without depth")
            }
        }
        return .compressed(data: data, orientation: orientation, depthPayload: depthPayload)
    }
}

/// The VIDEO recorder for the video/Live-Photo spine (Stage B). It writes an `AVAssetWriter` fed by the EXISTING
/// `AVCaptureVideoDataOutput` sample-buffer stream — the same `CMSampleBuffer`s `CameraSession` already delivers to
/// the capture delegate for preview + recognition. This replaces `AVCaptureMovieFileOutput`, which cannot coexist
/// with an `AVCaptureVideoDataOutput` on a single-camera iOS session (the movie output could not be added, so it had
/// no connection and recording silently no-oped).
///
/// FORMAT (workline AR): each frame is oriented upright (ADR-0002 capture orientation), center-cropped to the
/// active aspect, then scaled into the selected video-quality ceiling. The writer uses an identity transform so
/// still + movie share `CaptureAspectCrop` math. Distribution (§11.2.1) remains a publish-time concern — capture
/// follows Format quality, not `StreamDistributionCap`.
///
/// AUDIO (workline AN4): a clip records a microphone track when — and only when — `start` is handed non-nil
/// `audioSettings`, which `CameraSession` supplies from `recommendedAudioSettingsForAssetWriter` while the mic
/// toggle is on. Muted stays truly video-only: no audio track at all, not a silent one. The audio input must be
/// added inside `start` rather than lazily like the video input, because `AVAssetWriter` refuses any input added
/// after `startWriting()` and `startWriting()` is deferred to the first video buffer. The obscure render remuxes
/// whatever audio track it finds, unchanged (PROTOCOL §8.18 — faces are obscured, sound is not).
///
/// THREADING CONTRACT (rewritten for AN4 A21 — READ THIS BEFORE TOUCHING THE AUDIO LANE).
///
/// It used to say: every method here is called on the camera sample-buffer `queue`, the ONE queue both sample-buffer
/// delegates fire on, so the writer and both its inputs are only ever touched from a single queue and need no
/// internal locking. That was true, and it was the reason the microphone lost buffers — a serial queue serves one
/// callback at a time, and the queue in question also ran a per-frame CoreImage render and a 4 Hz Vision pass. A21
/// gave `AVCaptureAudioDataOutput` its own queue, which means the single-queue argument is GONE and something
/// explicit has to stand in its place. That something is `audioLock`, and it is deliberately small.
///
/// TWO QUEUES, AND EXACTLY WHERE THE LINE FALLS:
///
///   * VIDEO LANE — `start`, `append`, `finish`, `reset`, `audioTrackTotals` and `frameTimings` run on the camera
///     sample-buffer `queue`. `writer`, `input`, `adaptor`, `outputURL`, `uprightOrientation`, `format`,
///     `outputWidth/Height`, `firstVideoPTS`, `lastVideoPTS`, `appendedVideoFrames` and the A22 frame-budget
///     accumulators (`appendCalls`, the three `append*Seconds`, and the five `src*`/`*IsIdentity` source facts)
///     are confined to it and stay lock-free.
///     (`reset` is additionally reached from the writer's own completion queue — see its note.)
///   * AUDIO LANE — `appendAudio` runs on `CameraSession.audioQueue`, concurrently with anything on the video
///     lane. Everything it touches that the video lane also touches is guarded by `audioLock`: `audioWriterInput`,
///     `audioWriterRef`, `sessionStarted`, `appendedAudioDuration`, `firstAudioPTS`, `lastAudioPTS` and the four
///     `droppedAudio*` counters.
///   * `isRecording` keeps its own `stateLock`, unchanged: the owner reads it from arbitrary threads and it is the
///     first gate both `append` and `appendAudio` pass.
///
/// THE THREE SHARP EDGES, and how each is held:
///
///   1. `sessionStarted` IS WRITTEN ON THE VIDEO QUEUE AND READ ON THE AUDIO QUEUE. `append` opens the writer
///      session at the first VIDEO buffer's PTS and sets the flag; `appendAudio` must not append a millisecond
///      before that. It is written and read under `audioLock`, which is the only reason `appendAudio`'s
///      `guard sessionStarted` means anything now.
///   2. `finish` MUST NOT RACE AN IN-FLIGHT `appendAudio`. Appending to an input after `markAsFinished()` raises an
///      uncatchable Obj-C exception — the same class of trap `finishAudioInput`'s once-only flag exists for in
///      `VideoRenderWorker`. So `finish` DETACHES the input under `audioLock` (reads it, nils the stored
///      reference) and only then calls `markAsFinished()` on the detached object. `appendAudio` holds `audioLock`
///      across its whole body including the `append` call, so it either got there first — and `finish` waits — or
///      it finds nil and returns. There is no window between them.
///   3. `start` AND `reset` CLEAR THE LANE AT CLIP BOUNDARIES. Both run with `isRecording` false (start sets it
///      true last; finish sets it false first), so no append can be in flight, but both still take `audioLock`
///      for the audio-lane fields — memory visibility across queues is not something to leave to argument.
///
/// The diag counters are consequently read from both queues too, and `audioTrackTotals` snapshots them under the
/// lock. `finish`'s completion fires on the writer's own queue.
private final class VideoSampleRecorder {
    private let log = Logger(subsystem: "camera.myclick", category: "recorder")

    /// Pinned H.264 average bitrate for capture. Bounded so short clips stay publish-friendly under §11.2.1
    /// when the free-tier wire cap applies; clip LENGTH is never capped here.
    private static let pinnedVideoBitrate = 10_000_000

    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    /// The microphone track's writer input, present only for a mic-on recording. Created in `start` (it cannot be
    /// created later — see the class note) and nil for a muted, video-only clip. GUARDED BY `audioLock` (A21):
    /// written on the video queue by `start`/`finish`/`reset`, read on the audio queue by `appendAudio`. `finish`
    /// nils it BEFORE marking it finished, which is what makes an in-flight append impossible rather than unlikely.
    private var audioWriterInput: AVAssetWriterInput?
    /// The writer, as the AUDIO lane is allowed to see it — the same object as `writer`, captured under `audioLock`
    /// in `start` and cleared with the rest of the lane. It exists for exactly one line: the append-failure log in
    /// `appendAudio` wants the writer's error text, and reading the video lane's `writer` from the audio queue
    /// would be the race this whole contract is built to remove. A diagnostic must never be the thing that
    /// introduces one.
    private var audioWriterRef: AVAssetWriter?
    private var outputURL: URL?
    private var uprightOrientation: CGImagePropertyOrientation = .right
    private var format = VideoRecordingFormat.make(aspect: .sixteenByNine, quality: .good)
    private var outputWidth = 0
    private var outputHeight = 0
    /// Whether the writer session has been started (at the first VIDEO buffer's PTS). The video input is lazily
    /// configured from the first sample buffer, so the session start is deferred to that first `append` — and mic
    /// buffers that arrive before it are dropped (see `appendAudio`).
    ///
    /// THE SHARP EDGE (A21). This is written on the VIDEO queue and read on the AUDIO queue, and appending audio
    /// before `startSession(atSourceTime:)` has run is illegal, not merely early. Every read and every write of it
    /// is under `audioLock`.
    private var sessionStarted = false

    // MARK: audio shortfall accounting (there is no drop callback to lean on)

    /// Total duration of the mic buffers actually APPENDED, and the span of the video that actually made it into the
    /// file. `finish` compares the two.
    ///
    /// This bookkeeping exists because `AVCaptureAudioDataOutput` has NO drop callback of any kind — unlike
    /// `AVCaptureVideoDataOutput`, which at least offers `didDrop`. A starved audio delegate therefore loses mic
    /// samples with no signal whatsoever, and the result is a clip whose sound stops half-way, or never starts,
    /// and nothing anywhere says so. Accumulating what we appended and comparing it at the end is the only way
    /// to turn that from a silent quality defect into a loud one.
    private var appendedAudioDuration: CMTime = .zero
    private var firstVideoPTS: CMTime?
    private var lastVideoPTS: CMTime?
    /// First and last presentation timestamp of an APPENDED mic buffer (AN4 A20). The audio mirror of the video
    /// pair above, and it exists because `appendedAudioDuration` cannot tell the two failures apart: a track that
    /// STOPS half-way and a track spread thinly across the whole clip sum to the same number of seconds. The
    /// second case also means the sealed sound is time-compressed against the picture — desynced, not truncated.
    private var firstAudioPTS: CMTime?
    private var lastAudioPTS: CMTime?
    /// Video frames actually APPENDED (AN4 A20). Against `videoSpan` it gives the clip's effective frame rate,
    /// which is the measurement that says whether the sample-buffer queue kept up at all. It was the ONLY such
    /// measurement until A21 phase 3b implemented `captureOutput(_:didDrop:from:)`; the drop counters over in
    /// `CameraSession` now say directly what this could only imply.
    private var appendedVideoFrames = 0

    // MARK: frame-budget accounting (AN4 A22) — what one frame costs, not just how many were lost

    /// WHERE THE VIDEO LANE'S SHARE OF THE ~33.3 ms SLOT GOES. `CameraSession`'s drop counters bound how OFTEN we
    /// overrun it; until A22 nothing anywhere bounded by HOW MUCH, and the two overruns that matter — a hair over
    /// and an order of magnitude over — want opposite fixes. Accumulated in SECONDS (`CACurrentMediaTime`'s own
    /// unit) and converted once, at `frameTimings()`: a per-frame multiply would be arithmetic in the hottest
    /// path in the app for no gain.
    ///
    /// THEY NEST: `appendPoolSeconds` ⊆ `appendRenderSeconds` ⊆ `appendTotalSeconds`. Subtracting one from the
    /// next is what separates a POOL stall from a GPU stall from the CIImage setup around both — see
    /// `CameraSession.CaptureFrameTimings`, which is where the reading is documented.
    ///
    /// VIDEO-LANE, camera-`queue`-confined, lock-free, exactly like `appendedVideoFrames` above. Zeroed in
    /// `start` and `reset` with everything else in the lane.
    private var appendCalls = 0
    private var appendTotalSeconds: CFTimeInterval = 0
    private var appendRenderSeconds: CFTimeInterval = 0
    private var appendPoolSeconds: CFTimeInterval = 0

    /// WHAT THE RENDER WAS ASKED TO DO, sampled ONCE at the first append of a clip (AN4 A22). Constant for the
    /// whole clip — `format` is frozen at the shutter and the source format cannot change mid-session — so
    /// sampling it per frame would measure the same thing thirty times a second.
    ///
    /// `srcPixelFormat` is the one that decides how much `ciContext.render` has to do: a YUV source (`420v` /
    /// `420f`) pays a colour conversion on every frame that a BGRA source does not. The two identity flags say
    /// whether the crop and the fit are no-ops in THIS configuration, which is what makes the availability of a
    /// zero-copy fast path a measured fact rather than something argued from the Format settings.
    private var srcPixelFormat: OSType = 0
    private var srcPixelWidth = 0
    private var srcPixelHeight = 0
    private var cropIsIdentity = false
    private var fitIsIdentity = false

    /// Mic buffers dropped because the audio input was not ready. Counted rather than logged per buffer — the mic
    /// delivers roughly 48 buffers a second, so a per-buffer log line would flood the console exactly when it is
    /// least useful. Reported once, at `finish`.
    ///
    /// ONE OF FOUR (AN4 A20). `appendAudio` has four ways to lose a buffer and until A20 this was the only one
    /// counted, so `audioDropped=0` meant no more than "the writer input was never not-ready" while every reader
    /// took it for "nothing was lost". It was read exactly that way during the 2234 investigation. Each path now
    /// has its own counter and they are emitted separately; this one keeps its name and meaning so lines from
    /// earlier builds still diff.
    private var droppedAudioBuffers = 0
    /// Mic buffers that arrived before `startSession(atSourceTime:)` had opened the writer session — the
    /// deliberate head-drop documented on `appendAudio`. Expected to be one or two per clip.
    private var droppedAudioPreSession = 0
    /// Mic buffers whose sample data was not ready.
    private var droppedAudioDataNotReady = 0
    /// Mic buffers the writer input REFUSED on `append`. Previously logged and never counted.
    private var droppedAudioAppendFailed = 0

    /// Guards the public `isRecording` flag only (the owner reads it off-queue). The VIDEO lane's state is
    /// queue-confined; the AUDIO lane's is guarded by `audioLock` — see the class's THREADING CONTRACT.
    ///
    /// TWO LOCKS, NEVER NESTED. `setRecording` is called from inside `start`, `append` and `finish`, all of which
    /// also take `audioLock` — but never at the same time. Keep it that way: a lock order between these two has
    /// never been needed and inventing one is how a capture pipeline deadlocks.
    private let stateLock = NSLock()
    private var _isRecording = false
    var isRecording: Bool { stateLock.lock(); defer { stateLock.unlock() }; return _isRecording }
    private func setRecording(_ v: Bool) { stateLock.lock(); _isRecording = v; stateLock.unlock() }

    /// THE AUDIO LANE'S LOCK (AN4 A21). Guards `audioWriterInput`, `audioWriterRef`, `sessionStarted`,
    /// `appendedAudioDuration`, `firstAudioPTS`, `lastAudioPTS` and the four `droppedAudio*` counters — the exact
    /// set that `appendAudio` (on `CameraSession.audioQueue`) and the video lane both touch. Nothing else.
    ///
    /// It replaces an argument, not just a queue: the single-queue confinement this class used to rest on was the
    /// reason no locking was needed, and moving the microphone off the shared queue is what made that argument
    /// false. The lock is held around a handful of field accesses and one `AVAssetWriterInput.append` — which
    /// AVFoundation documents as safe per-input, and which is the very call that must not overlap `markAsFinished`.
    private let audioLock = NSLock()

    /// Begin a recording to `url`. Frames will be upright-baked + aspect-cropped per `format`. Returns `false`
    /// (and stays not-recording) if a writer is already live or the writer cannot be created — the caller then
    /// fails LOUD (no silent fallback). Call on the sample-buffer queue.
    ///
    /// `audioSettings` nil = video-only (the muted default). Non-nil = record a microphone track with exactly those
    /// settings; the caller resolves them from the live hardware, never this method. The audio input is created and
    /// added HERE, up front, unlike the video input which is configured lazily on the first buffer: an
    /// `AVAssetWriter` refuses any input added after `startWriting()`, and `startWriting()` does not happen until
    /// that first video buffer arrives. A `canAdd` refusal returns `false`, which routes to the caller's loud path
    /// and records nothing — rather than quietly producing the mute clip the mic UI promised had sound.
    func start(to url: URL, uprightOrientation: CGImagePropertyOrientation,
               format: VideoRecordingFormat, audioSettings: [String: Any]?) -> Bool {
        guard writer == nil else {
            log.error("recorder: start called while already recording — ignoring")
            return false
        }
        do {
            let w = try AVAssetWriter(outputURL: url, fileType: .mov)
            var audioInp: AVAssetWriterInput?
            if let audioSettings {
                // NO `sourceFormatHint`. The prototype passed one alongside hand-derived settings; a hint that
                // contradicts the output settings is its own trap, and the recommended settings already describe
                // the hardware, so the hint has nothing to add and something to break.
                let a = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                a.expectsMediaDataInRealTime = true
                guard w.canAdd(a) else {
                    log.error("recorder: writer refused the audio input — not recording")
                    return false
                }
                w.add(a)
                audioInp = a
            }
            writer = w
            outputURL = url
            self.uprightOrientation = uprightOrientation
            self.format = format
            input = nil
            adaptor = nil
            firstVideoPTS = nil
            lastVideoPTS = nil
            appendedVideoFrames = 0
            outputWidth = 0
            outputHeight = 0
            // The A22 frame-budget accumulators reset with the rest of the video lane, so a clip's per-frame cost
            // is ITS cost and never inherits the previous clip's. The source facts are re-sampled at this clip's
            // first append; zeroing them means a clip that never got a frame reports zeroes rather than the last
            // clip's answers.
            appendCalls = 0
            appendTotalSeconds = 0
            appendRenderSeconds = 0
            appendPoolSeconds = 0
            srcPixelFormat = 0
            srcPixelWidth = 0
            srcPixelHeight = 0
            cropIsIdentity = false
            fitIsIdentity = false
            // THE AUDIO LANE, UNDER ITS LOCK (A21). No append can be in flight here — `isRecording` is still false
            // and `appendAudio` gates on it first — so this is about memory visibility across the two queues
            // rather than about mutual exclusion. Taking the lock anyway is the cheap half of the contract.
            audioLock.lock()
            sessionStarted = false
            audioWriterInput = audioInp
            audioWriterRef = w
            appendedAudioDuration = .zero
            firstAudioPTS = nil
            lastAudioPTS = nil
            droppedAudioBuffers = 0
            droppedAudioPreSession = 0
            droppedAudioDataNotReady = 0
            droppedAudioAppendFailed = 0
            audioLock.unlock()
            // LAST, and it must stay last: this is the gate `appendAudio` passes before it looks at anything the
            // block above just set.
            setRecording(true)
            return true
        } catch {
            log.error("recorder: could not create AVAssetWriter: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Append a video sample buffer (video track only). Lazily configures the writer from the first rendered
    /// (upright + cropped) frame. Drops when the writer is not ready rather than blocking preview.
    func append(_ sampleBuffer: CMSampleBuffer) {
        guard isRecording, let writer else { return }
        // FRAME-BUDGET INSTRUMENTATION (AN4 A22) — measurement only, no capture behaviour below depends on it.
        // The clock starts AFTER the `isRecording` gate on purpose: this method is called for every preview frame
        // whether or not a clip is running, and folding those idle no-ops in would dilute the very average the
        // round exists to read. `defer` so every early return below is still accounted for — an unmeasured exit
        // path would understate the cost of exactly the frames that went wrong.
        let appendStart = CACurrentMediaTime()
        appendCalls += 1
        defer { appendTotalSeconds += CACurrentMediaTime() - appendStart }
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        let upright = CIImage(cvPixelBuffer: pixelBuffer).oriented(uprightOrientation)
        let cropped = CaptureAspectCrop.crop(upright, to: format.aspect)

        if input == nil {
            let fitted = CaptureAspectCrop.fittedEvenDimensions(
                size: cropped.extent.size,
                maxLongEdge: format.maxLongEdge,
                maxShortEdge: format.maxShortEdge)
            outputWidth = fitted.width
            outputHeight = fitted.height
            // WHAT THE RENDER IS ACTUALLY BEING ASKED TO DO (AN4 A22), sampled once, here, because this is the one
            // place in the clip where the source buffer, the upright extent, the cropped extent and the fitted
            // output are all in hand at the same time. Observational: nothing below reads any of it.
            //
            // `fitIsIdentity` is compared against the FLOORED cropped extent because that is the number
            // `fittedEvenDimensions` itself works from — and it deliberately answers "no scale at all", not "close
            // enough". A one-pixel even-floor shave still makes the render resample, so calling that a no-op would
            // report a zero-copy fast path as available when it is not.
            srcPixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
            srcPixelWidth = CVPixelBufferGetWidth(pixelBuffer)
            srcPixelHeight = CVPixelBufferGetHeight(pixelBuffer)
            cropIsIdentity = CaptureAspectCrop.isIdentity(size: upright.extent.size, aspect: format.aspect)
            fitIsIdentity = fitted.width == Int(cropped.extent.width.rounded(.down))
                && fitted.height == Int(cropped.extent.height.rounded(.down))
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: fitted.width,
                AVVideoHeightKey: fitted.height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Self.pinnedVideoBitrate,
                ],
            ]
            let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            inp.expectsMediaDataInRealTime = true
            inp.transform = .identity   // upright + crop already baked into pixels
            let pixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: inp,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                    kCVPixelBufferWidthKey as String: fitted.width,
                    kCVPixelBufferHeightKey as String: fitted.height,
                ])
            guard writer.canAdd(inp) else {
                log.error("recorder: writer refused the video input — aborting recording")
                setRecording(false)
                return
            }
            writer.add(inp)
            input = inp
            adaptor = pixelAdaptor
            guard writer.startWriting() else {
                log.error("recorder: startWriting failed: \(writer.error?.localizedDescription ?? "unknown", privacy: .public)")
                setRecording(false)
                return
            }
            writer.startSession(atSourceTime: pts)
            // THE ONE CROSS-LANE WRITE ON THE VIDEO PATH (A21). `appendAudio` reads this on `audioQueue` to know
            // whether the writer session exists yet, and until it does an audio append is illegal rather than
            // merely early. One bool write under the lock, once per clip — the video lane never contends here in
            // any measurable sense.
            audioLock.lock()
            sessionStarted = true
            audioLock.unlock()
            firstVideoPTS = pts
        }

        guard let input, input.isReadyForMoreMediaData, let adaptor else { return }
        // Timed as its own segment (A22): the pool fetch plus `ciContext.render` is the single biggest suspect in
        // the per-frame budget, and it has to be separable from the CIImage/orient/crop setup above it and the
        // H.264 hand-off below it. The `guard let` was unrolled into a `let` + `guard` ONLY so the clock can close
        // before the failure branch logs — same call, same arguments, same drop-and-return on nil.
        let renderStart = CACurrentMediaTime()
        let rendered = makePixelBuffer(from: cropped, width: outputWidth, height: outputHeight,
                                       pool: adaptor.pixelBufferPool)
        appendRenderSeconds += CACurrentMediaTime() - renderStart
        guard let outPB = rendered else {
            log.error("recorder: could not render Format frame into pixel buffer — dropping frame")
            return
        }
        if !adaptor.append(outPB, withPresentationTime: pts) {
            log.error("recorder: adaptor.append failed — \(writer.error?.localizedDescription ?? "unknown", privacy: .public)")
        } else {
            // Track the LAST SUCCESSFULLY APPENDED frame, not merely the last frame seen, so the video span the
            // audio shortfall is measured against is the span that is actually in the file.
            lastVideoPTS = pts
            // …and COUNT it, for the same reason (AN4 A20). Frames and span together give the effective frame
            // rate, and a rate far below the format's target is the signature of a starved sample-buffer queue —
            // the only signature there is, since late frames are discarded without a callback.
            appendedVideoFrames += 1
        }
    }

    /// Append a microphone sample buffer to the audio track. CALL ON `CameraSession.audioQueue` — this is the ONE
    /// method on this class that does not run on the camera sample-buffer queue (A21), and everything it touches is
    /// under `audioLock`. A no-op for a muted (video-only) recording.
    ///
    /// THE LOCK IS HELD ACROSS THE WHOLE BODY, INCLUDING THE `append` ITSELF, and that is the point rather than
    /// laziness. `finish` detaches this input under the same lock before it calls `markAsFinished()`, so either we
    /// are inside here and `finish` waits, or we arrive afterwards and find nil. Appending to a finished input is
    /// an uncatchable Obj-C exception, so "unlikely" is not an acceptable standard for that gap. Narrowing the hold
    /// to the guards and releasing it before the append would reopen it exactly.
    ///
    /// EVERY BUFFER BEFORE THE SESSION STARTS IS DROPPED, deliberately. `startSession(atSourceTime:)` is anchored on
    /// the first VIDEO buffer's presentation timestamp (that is also where the real frame dimensions come from), and
    /// appending audio before the session exists is illegal. Mic buffers land at roughly one per 21ms, so this
    /// discards one or two of them and sound starts up to about 40ms late — inaudible, and far cheaper than
    /// reworking the proven video path to anchor the session on whichever medium happens to arrive first.
    ///
    /// EVERY WAY OUT OF HERE IS COUNTED (AN4 A20), except the two that are not losses. The compound guard this
    /// method opened with used to swallow three separate outcomes into one silent `return`, and only the
    /// input-not-ready path incremented anything — so a clip could lose two of every five mic buffers and still
    /// report `audioDropped=0`, which is exactly what build 2234 reported and exactly the false comfort that sent
    /// the investigation looking in the wrong place. The two uncounted paths below are the ones where nothing was
    /// ever promised: no recording is running, or the clip is muted and has no audio input at all.
    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        // NOT A LOSS. Mic buffers keep arriving whenever the graph holds a mic input, including while the camera
        // sits idle between clips; and a muted clip has no audio track to miss them. Counting either would bury
        // the real drops in noise. `isRecording` is checked OUTSIDE `audioLock` (it has its own `stateLock`, and
        // the two are never nested — see `stateLock`); everything after it is inside.
        guard isRecording else { return }
        audioLock.lock()
        defer { audioLock.unlock() }
        // Re-read the input INSIDE the lock. `finish` may have detached it between the `isRecording` check above
        // and this line, which is exactly the case the detach exists to make safe.
        guard let audioWriterInput else { return }
        guard sessionStarted else {
            droppedAudioPreSession += 1
            return
        }
        guard CMSampleBufferDataIsReady(sampleBuffer) else {
            droppedAudioDataNotReady += 1
            return
        }
        guard audioWriterInput.isReadyForMoreMediaData else {
            droppedAudioBuffers += 1
            return
        }
        if audioWriterInput.append(sampleBuffer) {
            appendedAudioDuration = CMTimeAdd(appendedAudioDuration,
                                              CMSampleBufferGetDuration(sampleBuffer))
            // WHERE the appended sound sits in the clip, not just how much of it there is (AN4 A20). Taken only on
            // a successful append, so the span describes the track in the file. Non-numeric timestamps are
            // ignored rather than recorded: a NaN here would propagate straight into the diagnostic.
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if pts.isNumeric {
                if firstAudioPTS == nil { firstAudioPTS = pts }
                lastAudioPTS = pts
            }
        } else {
            droppedAudioAppendFailed += 1
            // `audioWriterRef`, not `writer` — the video lane's reference is not ours to read from this queue
            // (A21). Same object, taken under the same lock that got us here.
            log.error("recorder: audio append failed — \(self.audioWriterRef?.error?.localizedDescription ?? "unknown", privacy: .public)")
        }
    }

    /// Render `image` into a BGRA pixel buffer of `width`×`height` (scaled to fill). Prefers the adaptor pool.
    ///
    /// THE POOL FETCH IS TIMED SEPARATELY (AN4 A22). An exhausted pool blocks here, and a busy GPU blocks in
    /// `ciContext.render` below — the two look identical from outside this method and want completely different
    /// fixes, so the caller's `appendRenderMs` minus the `appendPoolMs` this accumulates is the GPU's share.
    /// Only the POOL path is timed: the `CVPixelBufferCreate` fallback allocates fresh rather than waiting on
    /// anything, so timing it would measure a path that by construction cannot stall.
    private func makePixelBuffer(from image: CIImage, width: Int, height: Int,
                                 pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        if let pool {
            let poolStart = CACurrentMediaTime()
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            appendPoolSeconds += CACurrentMediaTime() - poolStart
        }
        if pb == nil {
            let attrs: [String: Any] = [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ]
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                attrs as CFDictionary, &pb)
        }
        guard let pb else { return nil }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        let sx = CGFloat(width) / image.extent.width
        let sy = CGFloat(height) / image.extent.height
        let scaled = image.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        ciContext.render(scaled, to: pb, bounds: target, colorSpace: CGColorSpaceCreateDeviceRGB())
        return pb
    }

    /// Finalise the recording and deliver the url, any writer error, and any AUDIO WARNING to `completion` (fired on
    /// the writer's own queue). Marks the inputs finished and calls `finishWriting`. If the writer never started (no
    /// buffers ever arrived), reports a loud error with the url rather than pretending a clip exists. Call on the
    /// sample-buffer queue; idempotent-safe because the caller guards on `isRecording`.
    ///
    /// The third completion parameter is an already-user-ready sentence, non-nil only when the mic was on and the
    /// audio did NOT come out right. It is a WARNING, never an error: the clip still finishes and seals (workline
    /// AN4 — Carl's decision, which differs from the spec text that said drop the clip), because footage the
    /// photographer believes they took outweighs the missing sound. Announced, not silent.
    ///
    /// The fourth carries the RAW TOTALS behind that verdict (AN4 A19) so the capture-side diagnostic can record
    /// the numbers, not just the sentence they resolved to. Resolved before `reset()` clears the counters.
    func finish(completion: @escaping (URL, Error?, String?, CameraSession.CaptureAudioTrackTotals) -> Void) {
        setRecording(false)
        guard let writer, let url = outputURL else { return }

        // DETACH THE AUDIO LANE BEFORE ANYTHING FINISHES IT (A21 — the race the queue split created).
        // `appendAudio` now runs on `CameraSession.audioQueue` and can be mid-`append` at this instant; calling
        // `markAsFinished()` underneath it raises an uncatchable Obj-C exception. So take the input OUT under
        // `audioLock` and mark it finished OUTSIDE: an in-flight append already holds the lock and completes
        // first, and every later one reads nil and returns. `setRecording(false)` above narrows the window;
        // this closes it. `hadAudioInput` is captured here because the shortfall verdict needs to know a mic
        // track was promised, and the reference is about to be gone.
        audioLock.lock()
        let audioInp = audioWriterInput
        audioWriterInput = nil
        audioWriterRef = nil
        let hadAudioInput = audioInp != nil
        let started = sessionStarted
        audioLock.unlock()

        guard started, writer.status == .writing else {
            // No buffers were ever appended (or the writer failed to start), so there is nothing to finalise.
            let err = writer.error ?? NSError(
                domain: "camera.myclick.recorder", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Recording captured no video frames."])
            log.error("recorder: finish with no started session — reporting error")
            let totals = audioTrackTotals()
            reset()
            completion(url, err, nil, totals)
            return
        }

        // Resolve the totals and the warning BEFORE reset() clears the counters, and before `finishWriting` runs
        // asynchronously.
        let totals = audioTrackTotals()
        let audioWarning = audioShortfallWarning(totals, hadAudioInput: hadAudioInput)

        input?.markAsFinished()
        // The audio input MUST be marked finished too. An `AVAssetWriter` waits for every input it holds, so an
        // unfinished one makes `finishWriting` hang forever with no error and no completion — a trap that could not
        // appear until a clip had a second track, which is what this workline gives it. It is the DETACHED
        // reference: the stored one is already nil, so nothing on the audio queue can reach this object now.
        audioInp?.markAsFinished()
        writer.finishWriting { [weak self] in
            let err = writer.error
            self?.reset()
            completion(url, err, audioWarning, totals)
        }
    }

    /// The RAW audio-track totals for the recording just ending: what was dropped, and the two spans the shortfall
    /// verdict is derived from. Call on the sample-buffer queue while the counters are still live (before `reset`).
    ///
    /// Split out of `audioShortfallWarning` (AN4 A19) so the same numbers serve both the photographer-facing verdict
    /// and the capture-side diagnostic, rather than the diagnostic recomputing them and the two being able to
    /// disagree about the same clip.
    ///
    /// SNAPSHOTS THE AUDIO LANE UNDER `audioLock` (A21). Every counter it reads is written on `audioQueue` now;
    /// the video-side numbers beside them (`firstVideoPTS` / `lastVideoPTS` / `appendedVideoFrames`) stay
    /// lock-free because this method runs on the queue that owns them.
    private func audioTrackTotals() -> CameraSession.CaptureAudioTrackTotals {
        // `isNumeric` on BOTH ends before subtracting. An invalid or indefinite `CMTime` turns into NaN under
        // `CMTimeGetSeconds`, and NaN survives arithmetic all the way into the diagnostic file. The old code
        // happened to land on 0 because `max(0, .nan)` returns 0 — true, but by accident of how `max` compares
        // rather than by decision. Deciding it explicitly is the same result and says so.
        func span(_ first: CMTime?, _ last: CMTime?) -> Double {
            guard let first, let last, first.isNumeric, last.isNumeric else { return 0 }
            return max(0, CMTimeGetSeconds(CMTimeSubtract(last, first)))
        }
        audioLock.lock()
        let audioSpan = appendedAudioDuration.isNumeric
            ? max(0, CMTimeGetSeconds(appendedAudioDuration)) : 0
        let audioPTSSpan = span(firstAudioPTS, lastAudioPTS)
        let dropped = droppedAudioBuffers
        let droppedPreSession = droppedAudioPreSession
        let droppedDataNotReady = droppedAudioDataNotReady
        let droppedAppendFailed = droppedAudioAppendFailed
        audioLock.unlock()
        return CameraSession.CaptureAudioTrackTotals(
            dropped: dropped,
            droppedPreSession: droppedPreSession,
            droppedDataNotReady: droppedDataNotReady,
            droppedAppendFailed: droppedAppendFailed,
            audioSpan: audioSpan,
            audioPTSSpan: audioPTSSpan,
            videoSpan: span(firstVideoPTS, lastVideoPTS),
            videoFrames: appendedVideoFrames)
    }

    /// THE FRAME BUDGET for the recording just ending (AN4 A22) — the video lane's four accumulators plus the
    /// once-per-clip source facts, converted from seconds to milliseconds here so the per-frame path never does
    /// the arithmetic.
    ///
    /// CALL ON THE SAMPLE-BUFFER QUEUE, and call it BEFORE `finish`. Everything it reads is video-lane,
    /// camera-`queue`-confined state, and `finish` ends in `reset()` — which fires on the writer's OWN queue and
    /// zeroes all of it. Taking the numbers afterwards would be a race with a stopwatch.
    ///
    /// THE PREVIEW HALF IS PASSED IN rather than read, because the preview lane belongs to `CameraSession` and
    /// this class cannot see it — the same reason `renderInFlight` is supplied by the caller. Both halves are
    /// confined to the one queue the caller is standing on, so the pair is a consistent snapshot of one clip.
    /// Seconds in, milliseconds out: the caller accumulates in `CACurrentMediaTime`'s unit for the same reason
    /// this class does.
    func frameTimings(previewFrames: Int, previewRenderSeconds: CFTimeInterval,
                      previewDeliverSeconds: CFTimeInterval) -> CameraSession.CaptureFrameTimings {
        CameraSession.CaptureFrameTimings(
            appendFrames: appendCalls,
            appendTotalMs: appendTotalSeconds * 1000,
            appendRenderMs: appendRenderSeconds * 1000,
            appendPoolMs: appendPoolSeconds * 1000,
            previewFrames: previewFrames,
            previewRenderMs: previewRenderSeconds * 1000,
            previewDeliverMs: previewDeliverSeconds * 1000,
            srcPixelFormat: srcPixelFormat,
            srcWidth: srcPixelWidth,
            srcHeight: srcPixelHeight,
            outWidth: outputWidth,
            outHeight: outputHeight,
            cropIdentity: cropIsIdentity,
            fitIdentity: fitIsIdentity)
    }

    /// The plain-English warning for a mic-on recording whose audio did not come out, or nil when there is nothing
    /// to say. Also emits the diagnostic log line with the real numbers behind the verdict.
    ///
    /// THE DECISION ITSELF LIVES IN `CameraSession.audioShortfallMessage` (AN4 A20), which is pure and therefore
    /// testable — this class is file-private and a threshold no test can reach is how the 0.5 line survived a
    /// defect that walked straight through it. This method owns only the logging and the muted-clip guard.
    ///
    /// "Materially short" was half the video's span until A20 and is now `audioShortfallReportingFloor`; the
    /// reasoning for the number is recorded there. The point remains not to police a few dropped buffers (audio
    /// starts up to ~40ms late by design, see `appendAudio`) but to catch the failures that actually mislead the
    /// photographer. Call on the sample-buffer queue with the totals from `audioTrackTotals()`.
    ///
    /// `hadAudioInput` IS PASSED IN RATHER THAN READ (A21). This used to ask `audioWriterInput != nil` to tell a
    /// mic-on clip from a muted one, but `finish` now detaches that input under `audioLock` before it gets here —
    /// so the question has to be answered at the detach, where it is still answerable. Reading it here would have
    /// silently reported every mic-on clip as muted and suppressed the verdict entirely: the exact class of
    /// quiet-wrong the four drop counters were added to stop.
    private func audioShortfallWarning(_ totals: CameraSession.CaptureAudioTrackTotals,
                                       hadAudioInput: Bool) -> String? {
        guard hadAudioInput else { return nil }   // muted clip — nothing was promised
        let videoSpan = totals.videoSpan
        let audioSpan = totals.audioSpan
        // ALL FOUR drop counters in the log, not just the input-not-ready one. A line that reported a single
        // count while three others sat uncounted is what made a 40%-loss clip look clean. Read from `totals`,
        // which snapshotted them under `audioLock` — never from the live fields, which another queue writes.
        let drops = "\(totals.dropped)/\(totals.droppedPreSession)/\(totals.droppedDataNotReady)/\(totals.droppedAppendFailed)"
        let totalDrops = totals.dropped + totals.droppedPreSession
            + totals.droppedDataNotReady + totals.droppedAppendFailed
        let message = CameraSession.audioShortfallMessage(audioSpan: audioSpan, videoSpan: videoSpan)
        if audioSpan <= 0 {
            log.error("recorder: mic was ON but ZERO audio was appended (video span \(videoSpan, format: .fixed(precision: 2))s, mic buffers dropped notReady/preSession/dataNotReady/appendFailed = \(drops, privacy: .public)) — sealing the clip WITHOUT sound")
        } else if message != nil {
            log.error("recorder: mic-on clip is short of audio — \(audioSpan, format: .fixed(precision: 2))s of sound against \(videoSpan, format: .fixed(precision: 2))s of video (\(totals.videoFrames, privacy: .public) frames), mic buffers dropped notReady/preSession/dataNotReady/appendFailed = \(drops, privacy: .public)")
        } else if totalDrops > 0 {
            log.info("recorder: mic-on clip appended \(audioSpan, format: .fixed(precision: 2))s of audio against \(videoSpan, format: .fixed(precision: 2))s of video, mic buffers dropped notReady/preSession/dataNotReady/appendFailed = \(drops, privacy: .public)")
        }
        return message
    }

    /// Drop all writer references so a subsequent recording starts clean. Call after a finish completes / aborts.
    ///
    /// CALLED FROM TWO QUEUES, and always with `isRecording` already false — `finish` clears it on its first line,
    /// on the sample-buffer queue, and then either resets inline (the no-session path) or resets from inside
    /// `finishWriting`'s completion, which fires on the writer's own queue. So no append of either kind can be in
    /// flight while this runs. The audio-lane clears still take `audioLock` (A21): the fields are written on
    /// `audioQueue` and a clip boundary is precisely where a stale value would carry into the next recording's
    /// accounting, which is the failure the four drop counters exist to make visible.
    private func reset() {
        writer = nil
        input = nil
        adaptor = nil
        outputURL = nil
        firstVideoPTS = nil
        lastVideoPTS = nil
        appendedVideoFrames = 0
        outputWidth = 0
        outputHeight = 0
        // The A22 accumulators clear with the rest of the video lane. `stopVideoRecording` reads them via
        // `frameTimings()` on the camera queue BEFORE it calls `finish`, so this can never erase a reading that
        // has not been taken — and leaving them set would carry one clip's cost into the next.
        appendCalls = 0
        appendTotalSeconds = 0
        appendRenderSeconds = 0
        appendPoolSeconds = 0
        srcPixelFormat = 0
        srcPixelWidth = 0
        srcPixelHeight = 0
        cropIsIdentity = false
        fitIsIdentity = false
        audioLock.lock()
        audioWriterInput = nil
        audioWriterRef = nil
        sessionStarted = false
        appendedAudioDuration = .zero
        firstAudioPTS = nil
        lastAudioPTS = nil
        droppedAudioBuffers = 0
        droppedAudioPreSession = 0
        droppedAudioDataNotReady = 0
        droppedAudioAppendFailed = 0
        audioLock.unlock()
    }
}
