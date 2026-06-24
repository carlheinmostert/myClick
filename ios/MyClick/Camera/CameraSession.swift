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
}

extension CameraSessionDelegate {
    func cameraSession(_ s: CameraSession, didFailInputWith reason: CameraInputFailure) {
        // Default: fold the reason away and call the legacy hook, so a delegate that only implements
        // the old method still gets notified. A delegate that wants the permission-denied distinction
        // overrides THIS method (and typically leaves the legacy one to the no-op default).
        cameraSessionDidFailInput(s)
    }
    func cameraSessionDidFailInput(_ s: CameraSession) {}
}

/// True when the process is hosting an XCTest bundle. The unit-test target uses the app as its
/// TEST_HOST, so launching the suite mounts the SwiftUI viewfinder, which calls `configure()` and
/// tries to open a camera. On a Simulator there is no camera, so input attachment legitimately fails;
/// the runtime handling for that (the loud `.noInput` delegate + UI state) is correct and stays. What
/// must NOT happen under test is the *developer* `assertionFailure` trap — it would crash the host app
/// during test bootstrap and take the whole suite down. This flag suppresses ONLY that debug trap when
/// running tests; the delegate fail-loud path is untouched, so behaviour on real devices is unchanged.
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
/// runtime-error observer, and the still comes from `AVCapturePhotoOutput.capturePhoto` again (full-resolution
/// by design). The flip path here is the proven 481976a one (which worked) with no per-flip format re-pin.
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
    /// moves here. AVFoundation still delivers the capture COMPLETION on its own internal queue, NOT on this one —
    /// which is exactly why `photoCompletions` is guarded by `photoCompletionsLock` (below), not by serialising on
    /// a queue.
    private let captureQueue = DispatchQueue(label: "camera.myclick.capture")
    /// The PREVIEW decode CIContext (`cgImage(from buffer:)` renders through it on the preview `queue`). The
    /// photo-capture decode no longer happens in `CameraSession` (compressed-hold fix): the 12MP decode is
    /// deferred to the consumer via `CapturedFrame.decode()`, which uses its OWN dedicated CIContext — so a
    /// captured-photo decode still never serialises against a preview-frame decode at CoreImage's per-context
    /// render lock, and this context carries the preview lane alone.
    // `.cacheIntermediates: false` (burst CoreImage leak fix): the live-preview lane renders a fresh frame
    // each tick and reuses no intermediates, so CoreImage's default cache only accumulates while the camera
    // runs — part of the ~2 GB "CoreImage" pile the device VM breakdown named. Disable it on this context too.
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    /// uniqueID -> completion map for in-flight captures. WRITTEN on `captureQueue` (insert in `capturePhoto`) and
    /// READ/REMOVED in the `AVCapturePhotoCaptureDelegate` callback, which AVFoundation delivers on ITS OWN internal
    /// queue — not `captureQueue`. That is a genuine cross-queue data race, so every access is guarded by
    /// `photoCompletionsLock`. Do NOT assume the delegate runs on `captureQueue`.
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

    /// Read-only accessor for the `-CameraFlipProbe` device harness (issue #153 item 55 revert): the camera
    /// position ACTUALLY producing pixels right now (the attached input device's position), falling back to the
    /// cached `position` when no input is attached. Observability only — the probe reads it to confirm a flip
    /// to front actually attached the front camera, numbers-only (no pixels).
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

    /// Cached window-scene interface orientation, used to choose the upright
    /// `CGImagePropertyOrientation`. Updated on the MAIN thread (configure + device-orientation
    /// notifications) and read on the camera background `queue`, so all access goes through the lock.
    private let orientationLock = NSLock()
    private var cachedInterfaceOrientation: UIInterfaceOrientation = .portrait

    /// LANDSCAPE PREVIEW FIX (item 17), the PRIMARY orientation source. The app's UI is portrait-LOCKED, so
    /// `UIWindowScene.interfaceOrientation` is frozen at `.portrait`; the earlier `UIDevice.current.orientation`
    /// arm helped the SAVED still but the LIVE preview still came out 90deg-wrong when the phone was held in
    /// landscape, because device-orientation notifications can lag, report `.faceUp`/`.faceDown`, or be
    /// suppressed while generation is off. `AVCaptureDevice.RotationCoordinator` (iOS 17+) reads the rotation
    /// from the CAPTURE PIPELINE / horizon level itself — exactly the angle AVFoundation would apply to a
    /// preview connection — and is the device-truth source the preview should track. We observe
    /// `videoRotationAngleForHorizonLevelPreview` via KVO and stash the latest angle here (degrees, clockwise),
    /// guarded by `orientationLock` since it is WRITTEN on the KVO callback (main) and READ on the camera queue.
    /// `nil` until the first coordinator value lands (or when no input is attached); the orientation resolver
    /// falls back to the device-orientation arm until then, so nothing regresses on a device where the
    /// coordinator is unavailable.
    private var coordinatorPreviewAngle: CGFloat?
    /// The `RotationCoordinator` is recreated whenever the attached input device changes (cold-start + every
    /// flip), because it is bound to a specific `AVCaptureDevice`. Held strongly so its KVO observation stays
    /// alive; replaced (and its observation torn down) in `installRotationCoordinator`.
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    /// The KVO token for `videoRotationAngleForHorizonLevelPreview`. Invalidated before a new coordinator is
    /// installed and on teardown, so we never leak an observation onto a discarded coordinator.
    private var previewAngleObservation: NSKeyValueObservation?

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

        // Inputs/outputs survive a stop() (only stopRunning() is called), so configuring them again on a
        // re-appear (e.g. returning from Settings) double-adds the input: canAddInput becomes false, the
        // failure path nils videoInput, and the live input is orphaned -> the flip then jams. Set up the
        // session graph ONCE. (#99)
        guard !isConfigured else { return }
        isConfigured = true

        // CAMERA-LESS SIMULATOR RIG (issue #153 item 55 revert). On a Simulator there is no camera, so the real
        // session graph below would fail to attach an input and fire the loud `.noInput` path. When a rig is
        // active (`SimRig.active`) we SKIP the real `AVCaptureSession` entirely and seed a device-shaped still, so
        // the real press path (`capturePhoto` -> the obscure pipeline -> review) runs end to end with no hardware.
        // Runtime-gated, so this is identical, dormant code on a real device — never a `#if simulator` that compiles
        // out and so can't be trusted. (The item-55 video-frame still cache is gone; the rig now seeds a ready-made
        // `CGImage` that `capturePhoto` returns directly, since the proven path has no live-frame still.)
        if SimRig.active { configureSimRig(); return }
        // XCTEST HOST: a unit-test run has no camera and no rig seeding — leave the session dormant so the
        // real attach below never fires the camera-less "input failed to attach" failure. The model tests
        // feed frames straight to the detection delegate, so a dormant camera changes nothing they assert.
        if CameraSession.isHostedTest { return }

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
        configureResponsiveCapture()
        pinConnectionMirroringOff()
        session.commitConfiguration()
        // LANDSCAPE PREVIEW FIX (item 17): stand up the RotationCoordinator for the just-attached input so the
        // preview tracks the physical orientation from the very first frame (the UI is portrait-locked, so the
        // device's interface orientation never reports landscape — see `coordinatorPreviewAngle`).
        installRotationCoordinator()
        // Seed the polite (muted) audio session so other audio keeps playing the moment the camera
        // appears. microphoneEnabled is false by default, so this lands on the ambient/mixing branch.
        applyAudioSession()
    }

    // MARK: - Audio session (the mute default that lets other audio keep playing)

    /// Switch the microphone on/off. MUTED (the default) keeps a polite, mixing audio session so
    /// music / YouTube / podcasts keep playing while the camera is open; ON claims a record-capable
    /// session (needed once video-with-sound capture exists). Returns whether the session was applied
    /// so the caller can surface a failure with NO silent fallback. Call on the main thread.
    @discardableResult
    func setMicrophoneEnabled(_ enabled: Bool) -> Bool {
        microphoneEnabled = enabled
        return applyAudioSession()
    }

    /// Apply the audio-session category for the current `microphoneEnabled` state. Returns false (no
    /// silent fallback) if the session could not be configured, so the UI can revert + tell the user.
    @discardableResult
    private func applyAudioSession() -> Bool {
        let audio = AVAudioSession.sharedInstance()
        do {
            if microphoneEnabled {
                // Mic ON: a record-capable session. We still pass .mixWithOthers so we are as polite
                // as a recording session can be, but capturing the mic interrupts other audio by
                // nature. (Requires NSMicrophoneUsageDescription, declared in project.yml.)
                try audio.setCategory(.playAndRecord, mode: .videoRecording,
                                      options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth])
                try audio.setActive(true)
            } else {
                // MUTED (default): an ambient (mixing, non-interrupting) session that claims no
                // microphone, then hand the channel back so anything we may have interrupted resumes.
                // This is what keeps YouTube playing when the camera opens.
                try audio.setCategory(.ambient, options: [])
                // Best-effort hand-back: deactivating a session that was never active can throw on
                // some states, and that must NOT be treated as a failure (it would pop a spurious
                // "couldn't update the microphone" alert on launch). The category above is what makes
                // us non-interrupting; this only nudges others to resume.
                try? audio.setActive(false, options: [.notifyOthersOnDeactivation])
            }
            return true
        } catch {
            return false
        }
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
    /// `.oriented(...)` transform we already apply in `cgImage(from:)`. Without this, AVFoundation can
    /// auto-mirror the front camera at the connection level (in addition to our `...Mirrored` orientation),
    /// and after a flip the auto-mirror state can lag the cached position. Capability-gated
    /// (`isVideoMirroringSupported`) — older paths simply skip it, never a crash. Must be called inside a
    /// session configuration block.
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
        // SPEED-CEILING the output (rapid-fire shutter jam fix). Cap the output's quality ceiling at `.speed` so it
        // does not RESERVE the multi-frame-merge (balanced/quality) sensor/ISP resources that briefly commandeer the
        // pipeline and hitch the preview during each capture. The still feeds the on-device obscure pass + review
        // screen, never a print, so speed over peak quality is the right trade here (the same reason `capturePhoto`
        // requests `.speed`). This must be set BEFORE the per-capture `photoQualityPrioritization` and is independent
        // of — and deliberately ordered before — the zero-shutter-lag / responsive-capture switches below, which are
        // LEFT EXACTLY AS THEY WERE: ZSL stays on (the press-instant frame) and responsive + fast-capture stay on
        // (rapid fire doesn't serialise). We only lower the quality CEILING; we do not touch the ZSL config.
        photoOutput.maxPhotoQualityPrioritization = .speed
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
    }

    /// Notification handler for device-orientation changes. Posted on the main thread.
    @objc private func interfaceOrientationDidChange() { refreshInterfaceOrientation() }

    /// Resolves the orientation to drive the upright-capture transform and stores it under the lock.
    /// The scene read touches `UIApplication`, which is main-thread-only — hop to main if we're not
    /// already there.
    ///
    /// LANDSCAPE-CAPTURE FIX (issue #167). The app's UI is LOCKED to portrait
    /// (`UISupportedInterfaceOrientations` in project.yml), so `UIWindowScene.interfaceOrientation`
    /// is ALWAYS `.portrait` no matter how the phone is physically held — the chrome never rotates.
    /// Sourcing the capture orientation from the window scene therefore always picked the portrait
    /// branch of `captureOrientation(for:position:)`, so a photo shot in physical landscape was
    /// `.right`-rotated into a PORTRAIT frame (saved 90deg-wrong) and the obscure boxes — computed in
    /// that same wrongly-portrait upright space — followed the wrong axis (the leak Carl's screenshot
    /// showed). The PHYSICAL device orientation is what we actually want, and the app already watches
    /// it (for the glyph counter-rotation) precisely because the window scene is frozen. So prefer the
    /// device orientation here, mapping it to the equivalent interface orientation, and fall back to
    /// the window scene only when the device orientation is flat/unknown (face-up/-down on a table,
    /// where there is no meaningful capture orientation and the last good value should stand).
    private func refreshInterfaceOrientation() {
        if Thread.isMainThread {
            let device = UIDevice.current.orientation
            let io: UIInterfaceOrientation
            if let mapped = Self.interfaceOrientation(forDevice: device) {
                io = mapped
            } else {
                // Device orientation is flat/unknown (faceUp/faceDown/unknown) or upside-down (not an
                // allowed UI orientation). Fall back to the window scene — itself portrait under the
                // lock, which is the correct neutral default when the phone is laid flat.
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
    /// `unknown`) and for `portraitUpsideDown` (not an allowed UI orientation under the portrait lock),
    /// so the caller keeps the window-scene fallback rather than honouring an undefined turn.
    static func interfaceOrientation(forDevice device: UIDeviceOrientation) -> UIInterfaceOrientation? {
        switch device {
        case .portrait:       return .portrait
        case .landscapeLeft:  return .landscapeRight   // device left-edge-down == interface landscapeRight
        case .landscapeRight: return .landscapeLeft    // device right-edge-down == interface landscapeLeft
        default:              return nil               // faceUp/faceDown/unknown/portraitUpsideDown: caller falls back
        }
    }

    /// LANDSCAPE PREVIEW FIX (item 17): (re)build the `RotationCoordinator` for the CURRENTLY attached input
    /// device and observe its preview rotation angle. Called from `configure()` (cold start) and after every
    /// `swap`/recovery (the coordinator is bound to one `AVCaptureDevice`, so a flip needs a fresh one). The
    /// coordinator reads the rotation from the capture pipeline / horizon level, so it tracks the PHYSICAL
    /// orientation even though the app UI is portrait-locked. We pass `previewLayer: nil` — there is no
    /// `AVCaptureVideoPreviewLayer` in this app (the preview is rendered from the rotated `CGImage`), and the
    /// horizon-level-preview angle does not depend on a layer. The angle is observed via KVO and stashed under
    /// `orientationLock`; `uprightOrientation()` prefers it over the device-orientation arm.
    private func installRotationCoordinator() {
        // Tear down any prior observation + coordinator before standing up a new one, so a flip never leaks an
        // observation onto the discarded coordinator. Safe to call with nothing installed (both are optional).
        previewAngleObservation?.invalidate()
        previewAngleObservation = nil
        guard let device = videoInput?.device else {
            // No input attached (e.g. mid-recovery): drop the coordinator and clear the cached angle so the
            // resolver falls back to the device-orientation arm until an input + coordinator return.
            rotationCoordinator = nil
            orientationLock.lock(); coordinatorPreviewAngle = nil; orientationLock.unlock()
            return
        }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotationCoordinator = coordinator
        // Seed the current angle immediately so the very first frame after a flip is already correct, then keep
        // it live via KVO (the angle changes as the phone physically rotates, with the UI frozen in portrait).
        let seed = coordinator.videoRotationAngleForHorizonLevelPreview
        orientationLock.lock(); coordinatorPreviewAngle = seed; orientationLock.unlock()
        previewAngleObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview, options: [.new]
        ) { [weak self] _, change in
            guard let self, let angle = change.newValue else { return }
            // KVO delivers on the thread that mutated the property (main); store under the lock the camera
            // queue reads through. Cheap (one CGFloat write) — never stalls anything.
            self.orientationLock.lock(); self.coordinatorPreviewAngle = angle; self.orientationLock.unlock()
        }
    }

    /// Map a `RotationCoordinator` preview angle (degrees clockwise, as AVFoundation reports it for
    /// `videoRotationAngleForHorizonLevelPreview`) + camera position to the `CGImagePropertyOrientation` that
    /// makes the LIVE PREVIEW frame upright (item 17). Pure (no device state) so it is unit-testable next to the
    /// interface-orientation table. The angle is the clockwise rotation AVFoundation would apply to a preview
    /// connection; the SAME upright values the proven `orientation(for:position:)` table uses are reproduced
    /// here keyed off the angle instead of the (frozen) interface orientation:
    ///   - 90deg  (portrait, the common case): back `.right`, front `.leftMirrored` — the proven portrait pair.
    ///   - 0deg   (landscape): back `.up`, front `.upMirrored`.
    ///   - 180deg (the other landscape): back `.down`, front `.downMirrored`.
    ///   - 270deg (portrait upside-down): back `.left`, front `.rightMirrored`.
    /// The front camera returns a MIRRORED value on purpose (a selfie preview must read like a mirror); the
    /// CAPTURED/STORED frame strips the mirror via the capture lane, unchanged by this fix. Any unexpected angle
    /// falls back to the proven portrait pair (`.right` / `.leftMirrored`), never an undefined turn.
    static func previewOrientation(forPreviewAngle angle: CGFloat,
                                   position: AVCaptureDevice.Position) -> CGImagePropertyOrientation {
        let front = (position == .front)
        // Snap to the nearest of the four right-angle buckets so a transient in-between value resolves cleanly.
        let normalized = Int((angle.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360))
        switch normalized {
        case 90:  return front ? .leftMirrored  : .right   // portrait (proven pair)
        case 0:   return front ? .upMirrored    : .up      // landscape
        case 180: return front ? .downMirrored  : .down    // the other landscape
        case 270: return front ? .rightMirrored : .left    // portrait upside-down
        default:  return front ? .leftMirrored  : .right   // unexpected angle: safe portrait fallback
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

    /// Build a fresh wide-angle `AVCaptureDeviceInput` for `position` WITHOUT touching the session.
    /// Returns `nil` on any failure (no such camera, or the input can't be constructed). Pure
    /// acquisition — no side effects — so `swap`/recovery can acquire the new camera BEFORE removing the
    /// old one and abort cleanly if it can't be had.
    private func makeInput(for position: AVCaptureDevice.Position) -> AVCaptureDeviceInput? {
        // DIAGNOSTIC (issue #67): a precise position tag for the reason string. Behaviour is unchanged —
        // this still returns the input on success or nil on either failure; we only RECORD which failure.
        let posTag = (position == .front) ? "front" : (position == .back ? "back" : "other")
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else {
            // The system has no wide-angle camera for this position (or it is unavailable to us right now).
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
            self.session.commitConfiguration()
            // LANDSCAPE PREVIEW FIX (item 17): the attached device may have changed (a flip), so rebuild the
            // RotationCoordinator for whatever input is now live. A no-op-shaped call when input-less (it clears
            // the coordinator + cached angle, and the recovery below will rebuild once an input returns).
            self.installRotationCoordinator()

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
            self.session.commitConfiguration()
            // LANDSCAPE PREVIEW FIX (item 17): re-bind the RotationCoordinator to whatever input the self-heal
            // just attached (it is bound to a specific device), so the preview orientation tracks correctly
            // after a recovery too. If recovery still failed, this clears the coordinator until the next attempt.
            self.installRotationCoordinator()
            // Keep trying up to the cap (or reset/return now that an input is attached).
            self.recoverInputIfNeeded()
        }
    }

    /// COLD-START input attach used only by `configure()`. Attaches the wide-angle camera for `position`;
    /// returns `true` on success. On failure it clears `hasInput`/`videoInput`, logs, and (when
    /// `announceFailure`) surfaces a loud error so a session that comes up with no camera shows an error
    /// state, never an eternal spinner. Must be called inside a session configuration block.
    ///
    /// The flip/select path NO LONGER routes through here — it uses `makeInput` + `swap(to:)`, which
    /// acquire the new camera BEFORE removing the old one and self-heal via `recoverInputIfNeeded()` so a
    /// swap can never end input-less (camera-flip robustness, issue #4). `announceFailure` is retained so
    /// the cold-start call keeps its fail-loud default.
    @discardableResult
    private func addInput(for position: AVCaptureDevice.Position, announceFailure: Bool = true) -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            hasInput = false
            videoInput = nil
            log.error("camera input failed to attach for position \(position.rawValue, privacy: .public)")
            if announceFailure {
                // Surface it loudly (project rule: no silent fallbacks) so the owner can show an error
                // state instead of waiting forever on frames that never come. The delegate is the
                // load-bearing fail-loud signal (drives the `.noInput` UI); the assertion is a developer
                // trap, suppressed under XCTest AND on any interactive Simulator (both camera-less hosts
                // where it would otherwise crash on launch). The real-device path keeps the assert.
                if !isRunningUnderXCTest && !SimRig.active {
                    assertionFailure("CameraSession could not attach a video input for the requested position")
                }
                delegate?.cameraSession(self, didFailInputWith: currentInputFailureReason())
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
        // The delegate is the load-bearing fail-loud signal; the assertion is a developer trap suppressed
        // under XCTest AND on any interactive Simulator (both camera-less hosts where it would otherwise
        // crash on launch). The real-device path keeps the assert.
        if !isRunningUnderXCTest && !SimRig.active {
            assertionFailure("CameraSession could not attach a video input for the requested position")
        }
        delegate?.cameraSession(self, didFailInputWith: currentInputFailureReason())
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
        queue.async { if !self.session.isRunning { self.session.startRunning() } }
    }
    func stop()  {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
        flushPendingCaptures()
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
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
        // LANDSCAPE PREVIEW FIX (item 17): tear down the RotationCoordinator's KVO observation so it never
        // outlives the session. Invalidating a nil/already-invalid observation is safe.
        previewAngleObservation?.invalidate()
        previewAngleObservation = nil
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
                completion(.seeded(cgImage: seeded))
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
            // ALWAYS `.speed` (rapid-fire shutter jam fix). The previous `.balanced` branch ran Apple's multi-frame
            // merge, which is heavy and briefly commandeers the sensor/ISP — so the preview HITCHED during each
            // capture and rapid-fire presses returned late. The captured still feeds the on-device obscure pass and
            // goes to the review screen, NOT a print, so a fast, single-frame grab that returns promptly is the right
            // trade over peak resolution. `.speed` skips the merge so each capture is light and finishes quickly.
            // The output's ceiling is already set to `.speed` in `configureResponsiveCapture()`, so this never asks
            // for more than the output reserves.
            settings.photoQualityPrioritization = .speed
            // Guard the completions-map INSERT: written on `captureQueue` here, read/removed on AVFoundation's
            // internal delegate queue. The lock makes that cross-queue access safe.
            self.photoCompletionsLock.lock()
            self.photoCompletions[settings.uniqueID] = completion
            self.photoCompletionsLock.unlock()
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    /// Orientation that makes the LIVE PREVIEW frame upright for the CURRENT device orientation.
    /// Setting rotation on the connection proved unreliable for the video-data output, so we rotate
    /// the IMAGE deterministically via `.oriented(...)` and only let the CHOSEN orientation depend on
    /// the physical device orientation, resolved fresh per frame via `liveInterfaceOrientation()` so the
    /// viewfinder tracks the device the same way the saved still does (issue #167, live-preview arm).
    /// Safe to call on the camera `queue` (the sample-buffer delegate / photo callback both run there):
    /// the device read is a cheap cached property and the cache fallback is taken under the lock.
    private func uprightOrientation() -> CGImagePropertyOrientation {
        // Derive the front/back determination from the ACTUAL attached input device, not the cached
        // `self.position`. `videoInput?.device.position` is the camera actually producing the pixels, so
        // the mirror can never disagree with the live image even if the cached `self.position` drifts out
        // of sync during a session (the camera-flip/mirror regression, issue #4). When the two are in
        // sync this is identical behaviour — no regression risk. Fall back to the cached position only if
        // no input is attached.
        let actualPosition = videoInput?.device.position ?? position
        // LANDSCAPE PREVIEW FIX (item 17): prefer the `RotationCoordinator`'s preview angle — the device-truth
        // source that tracks the PHYSICAL orientation even though the UI is portrait-locked (the interface
        // orientation is frozen at `.portrait`, which is exactly why the prior device-orientation arm couldn't
        // straighten the live preview reliably). Fall back to the device-orientation arm only until the first
        // coordinator angle lands or when no input/coordinator is available, so nothing regresses on a device
        // where the coordinator is unavailable.
        orientationLock.lock()
        let angle = coordinatorPreviewAngle
        orientationLock.unlock()
        if let angle {
            return Self.previewOrientation(forPreviewAngle: angle, position: actualPosition)
        }
        let io = liveInterfaceOrientation()
        return Self.orientation(for: io, position: actualPosition)
    }

    /// Maps the window-scene interface orientation + camera position to the
    /// `CGImagePropertyOrientation` passed to `.oriented(...)` FOR THE LIVE PREVIEW. Pure — no device
    /// state — so it is unit-testable, which is exactly the regression guard build 48 lacked.
    ///
    /// PREVIEW vs CAPTURE (issue #287): this is the PREVIEW orientation. For the front camera it returns a
    /// MIRRORED value on purpose — a selfie preview must read like a mirror or the framing feels wrong. The
    /// CAPTURED/STORED/EMBEDDED image must NOT be mirrored, though (a mirrored crop trains the matcher on a
    /// flipped face and silently halves recall), so use `captureOrientation(for:position:)` everywhere the
    /// pixels are kept. Connection-level mirroring is pinned OFF (`pinConnectionMirroringOff`), so the enum
    /// here is the ONLY mirror in the pipeline.
    static func orientation(for interfaceOrientation: UIInterfaceOrientation,
                            position: AVCaptureDevice.Position) -> CGImagePropertyOrientation {
        let front = (position == .front)
        switch interfaceOrientation {
        // PORTRAIT — PROVEN, correct-by-construction (the original hard-coded values). Do not change.
        case .portrait:
            return front ? .leftMirrored : .right
        // LANDSCAPE — DEVICE-TUNABLE (unverifiable in the simulator; Carl confirms on device and
        // flips a single row if a landscape comes out rotated).
        // Corrected in build 51: build 50's values were the right 180deg-apart pair but assigned
        // to the wrong landscapes (both came out upside-down on device). Back camera is
        // evidence-based; front follows by mirror symmetry (still to confirm on device).
        case .landscapeLeft:
            return front ? .upMirrored : .up
        case .landscapeRight:
            return front ? .downMirrored : .down
        // Upside-down is not an allowed UI orientation; unknown -> safe portrait fallback.
        case .portraitUpsideDown:
            return front ? .rightMirrored : .left
        default:
            return front ? .leftMirrored : .right
        }
    }

    /// The TRUE (un-mirrored) orientation for what we CAPTURE/STORE/EMBED/SAVE (issue #287). Identical to
    /// `orientation(for:position:)` for the REAR camera (the rear preview and rear capture are already the
    /// same, un-mirrored); for the FRONT camera it strips the mirror so the stored frame matches reality.
    /// Front and rear thus resolve to the SAME upright value (`.right` portrait, `.up`/`.down` landscape,
    /// `.left` upside-down) — exactly the values the rear camera uses today. Pure, so it is unit-testable
    /// next to the preview contract. Connection mirroring is pinned off, so stripping the mirror here yields
    /// a genuinely un-mirrored stored image, never a double-flip.
    static func captureOrientation(for interfaceOrientation: UIInterfaceOrientation,
                                   position: AVCaptureDevice.Position) -> CGImagePropertyOrientation {
        // The rear value is the canonical un-mirrored orientation for this interface orientation; the front
        // preview value is that same orientation plus a mirror. So the true capture orientation is just the
        // un-mirrored preview value, which equals the rear value for both cameras.
        unmirrored(orientation(for: interfaceOrientation, position: position))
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
        let ci = CIImage(cvPixelBuffer: pb).oriented(orientation)
        return ciContext.createCGImage(ci, from: ci.extent)
    }
}

extension CameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ o: AVCaptureOutput, didOutput buffer: CMSampleBuffer,
                       from c: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard now - lastFrameTime >= minFrameInterval else { return }
        lastFrameTime = now
        if let img = cgImage(from: buffer) { delegate?.cameraSession(self, didOutput: img) }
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
    /// decode immediately. Returns nil on a capture error or a missing data representation, which the caller
    /// surfaces the same fail-closed "couldn't take the photo" way a nil capture already takes. The orientation
    /// is captured on the preview queue by the caller, so the eventual decode is deterministic and needs no live
    /// camera state. Privacy: the bytes live ONLY in RAM and are never written to disk.
    private func capturedFrame(from photo: AVCapturePhoto, error: Error?,
                               orientation: CGImagePropertyOrientation) -> CapturedFrame? {
        guard error == nil else { return nil }
        guard let data = photo.fileDataRepresentation() else {
            log.error("camera: capturePhoto produced no fileDataRepresentation — returning nil")
            return nil
        }
        return .compressed(data: data, orientation: orientation)
    }
}
