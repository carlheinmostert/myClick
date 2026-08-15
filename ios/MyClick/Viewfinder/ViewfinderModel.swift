import SwiftUI
import AVFoundation
import AudioToolbox
import CoreGraphics
import QuartzCore
import UIKit
import RecognitionKit
import os
import Combine

/// The physical interface orientation the device is held in (Model B orientation refactor). The app's UI
/// auto-rotates, so this is NOT used to counter-rotate any chrome — it feeds ONLY the shutter
/// physical-bottom anchor (so the control cluster hugs the device home-indicator edge). `portraitUpsideDown`
/// is intentionally absent: `UISupportedInterfaceOrientations` is Portrait + LandscapeLeft + LandscapeRight.
enum ViewfinderPhysicalOrientation {
    case portrait
    case landscapeLeft
    case landscapeRight
}

/// Owns the live camera, the shared detect-blur trunk, and the shutter path.
/// Not @MainActor: the camera delivers frames on a background queue; we process there and
/// publish @Published changes on the main queue. The roster is snapshotted under a lock.
final class ViewfinderModel: NSObject, ObservableObject {
    /// THE PER-FRAME CAMERA STATE — the obscured display frame, the smoothed recognised-face overlay set,
    /// and the dev `cam` readout. Deliberately NOT `@Published` properties on this model (AF99c): the probe
    /// measured `RingNavShell` re-rendering 78x in 5s during one bean-handle drag, worst second 18, which is
    /// exactly `CameraSession.minFrameInterval` (1/18s) — the shell was repainting the camera plus BOTH
    /// overlay surfaces once per delivered frame, because `ObservableObject` invalidation is object-level and
    /// the shell observes this model wholesale. Splitting the per-frame traffic into its own object is the
    /// same move `liveFrameStore` below already made; only the small views that draw this data observe it.
    /// See `LivePreviewStore` for the full measurement and reasoning. This model does NOT relay the store's
    /// `objectWillChange` — that would put the per-frame invalidation straight back on the shell.
    let livePreview = LivePreviewStore()
    /// X38 — when false, camera-queue frame delivery skips `livePreview` / live-frame
    /// store writes. RingNavShell pauses this *synchronously* on Light Table bean open so the shell
    /// stops re-rendering at preview FPS before the deferred `stop()` lands. Resume via `start()`.
    private let previewPublishLock = NSLock()
    private var previewPublishingEnabled: Bool = true
    /// The shared frame store the CARD SCREENS' frosted backdrop reads (Settings, Clicks, roster, premises,
    /// the hub, …). It mirrors `livePreview.displayImage` — the obscured DISPLAY frame, never a raw unconsented face —
    /// so those screens float their glass plates over the same `FrostedViewfinderBackdrop` the Light Table
    /// uses, fed the live/last camera feed. Injected into the navigation stack + hub sheet in MyClickApp /
    /// ViewfinderView (see `liveFrameStore(_:)`); kept current by `publishDisplay(_:)`. Held by the model
    /// (one shared `ViewfinderModel` for the app) so every card screen, however deeply pushed, reads one
    /// source without threading a `CGImage` through every init.
    let liveFrameStore = LiveFrameStore()
    @Published var lastError: String? {
        // EVERY writer of `lastError` except one is reporting a capture that did NOT happen, so the alert title
        // resets to "Capture failed" here on every write and no existing call site has to know this exists. The
        // one exception — the microphone warning about a clip that DID save — sets `lastErrorTitle` on the line
        // AFTER setting `lastError`, so this reset runs first and is then deliberately overwritten.
        didSet { lastErrorTitle = Self.captureFailedTitle }
    }
    /// The TITLE for the `lastError` alert. It exists because "Capture failed" is the wrong words for exactly one
    /// message: the workline-AN4 microphone warning, which is about a clip that saved perfectly and merely came out
    /// without the sound the photographer asked for. Titling that "Capture failed" would tell someone they lost a
    /// video they still have. Every other error keeps the default; see the `didSet` above.
    @Published var lastErrorTitle: String = ViewfinderModel.captureFailedTitle
    /// The default alert title — a capture that did not happen.
    static let captureFailedTitle = "Capture failed"
    /// The alert title for every microphone message (workline AN4): a refused mic attach, a denied permission, and
    /// the warning about a clip that saved without its sound all read correctly under it, and none of them is a
    /// failed capture.
    static let microphoneTitle = "Microphone"
    /// A28 — the restart net's title. Not "Capture failed": nothing failed to save, the camera stopped
    /// and came back, and the user mainly needs to know a clip in flight ended early.
    static let cameraRestartedTitle = "Camera restarted"
    /// Called on the MAIN thread when the microphone toggle must be returned to MUTED against the user's last tap —
    /// today, a denied microphone permission (workline AN4 decision 5). `AppSettings.micEnabled` is owned by
    /// `ViewfinderView`, not this model, so the model cannot flip it itself; the view sets this closure and pushes
    /// the setting back to false. Recording carries on silently, which is the whole point of reverting rather than
    /// blocking: a permission the user can grant later must not cost them the clip they are taking now.
    var onMicrophoneReverted: (() -> Void)?
    /// WHERE THE CAMERA IS IN ITS LIFECYCLE, so the viewfinder can draw an INLINE message ("camera access
    /// is off" / "the camera isn't available") in place of the fail-closed spinner, instead of a modal
    /// alert (#299 follow-up). This REPLACES the old `cameraAccessDenied` Bool, which was a permanent
    /// trap: nothing ever cleared it except the alert's own two buttons, so a dismissed alert left the
    /// user on a silent black screen with a spinner, no explanation, and no route to Settings — a
    /// transient affordance over a permanent broken state.
    ///
    /// Mirrors `EnrolmentModel.cameraState` — the SAME `CameraAccessState` and the same three transitions,
    /// so both camera surfaces speak one vocabulary: `start()` resets to `.starting`, the first delivered
    /// frame flips to `.running`, and the input-failure delegate sets `.denied` / `.noInput`. The reset in
    /// `start()` is the load-bearing half: it is precisely what makes this state RECOVERABLE where the
    /// Bool was not.
    ///
    /// `private(set)` so only those transitions can move it. Always written on main — see
    /// `publishCameraState(_:)`, which also swallows same-value writes so the per-frame `.running`
    /// re-assert cannot invalidate this model's observers at camera rate (the AF99c fix).
    @Published private(set) var cameraState: CameraAccessState = .starting
    /// How many captures are currently being obscured in the background (issue #40). The shutter is
    /// decoupled from processing: a press bumps this immediately and the deferred obscure pass drops it
    /// when it lands, so it counts work IN FLIGHT (the "in the oven" shots) rather than gating the next
    /// press. Feeds `onTableCount` (the ring's right-edge PeanutHandle badge and the Light Table's
    /// `/ total`) and is threaded into `LightTableView`, so in-flight shots count on the table the
    /// instant they are fired. There is no separate banner.
    @Published var processingCount: Int = 0 {
        // Mirror the burst state into the lock-guarded suspend controller the camera queue reads
        // (wave-suspend-detect). A burst is "in flight" whenever one or more captures are being obscured;
        // crossing zero in either direction flips whether the live overlay detection is suspended. Mutated
        // on the main thread (every `processingCount` write hops to the main actor first), so this didSet is
        // always main-thread; the controller's own lock makes the camera-queue read safe.
        didSet { liveDetectionSuspend.setBurstInFlight(processingCount > 0) }
    }
    /// Bumped at the INSTANT the shutter is pressed (issue #40) — before any processing — so the view
    /// can fire an immediate shutter blink the moment of the press. Decoupled from `processingCount`,
    /// which tracks the deferred pass. A monotonic token so each press triggers exactly one blink.
    @Published var shutterFlash: Int = 0
    @Published var lastCaptureMs: Int?
    /// The current PHYSICAL interface orientation, resolved from the foreground window scene (Model B
    /// orientation refactor). The app's UI auto-rotates (plain SwiftUI `WindowGroup`, landscape enabled,
    /// NO orientation lock anywhere), so iOS already keeps chrome glyphs upright — there is no glyph
    /// counter-rotation. This signal feeds ONLY the shutter physical-bottom anchor (the cluster must hug
    /// the device home-indicator edge regardless of how the auto-rotated layout flows). Updated on the main
    /// thread from `UIDevice.orientationDidChangeNotification` (resolved through the window scene's interface
    /// orientation so a downward/upward tilt can't freeze it — confirmed pass from the glyph era).
    @Published var physicalOrientation: ViewfinderPhysicalOrientation = .portrait
    /// THE DEVICE-TRUE SCREEN SIZE + SAFE AREA, mirrored here from `ViewfinderView`'s root capture (issue #153
    /// item 22). `ViewfinderView` measures these at its own root (a nested reader at overlay depth reports an
    /// inflated width + zero insets on device). The RING'S Light Table mount (`RingNavShell`) reads them here so
    /// it lays the loupe out against the SAME device truth the camera's own Light Table mount uses — without
    /// adding its own root reader (which would collapse the camera, the documented gotcha). Default safe area
    /// matches `ViewfinderView`'s seed; size is .zero until the first camera layout pass.
    @Published var deviceScreenSize: CGSize = .zero
    @Published var deviceSafeArea: EdgeInsets = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
    /// Whether the Light Table review surface is presented over the viewfinder. Lifted out of
    /// `ViewfinderView`'s local @State into the model so the APP-LEVEL nav bar (People / Clicks /
    /// Settings, defined in `MyClickApp`) can hide itself while the table is up — that chrome must not
    /// float over the review surface. Toggled on the main thread inside the warm-up / warm-down animation.
    @Published var showReview = false

    /// Capture mode for the viewfinder shutter + pill (#67–#70). Photo is default. Video / Live selection
    /// drives Mic L1 promotion; full Video recording / Live Photo capture pipelines may still be stubbed
    /// on this branch — selecting a mode always updates the pill + shutter look.
    /// Changing mode swaps which persisted Format values are active on the session (when not recording).
    @Published var captureMode: CaptureMode = .photo {
        didSet {
            guard oldValue != captureMode else { return }
            syncCaptureFormatToSession()
        }
    }

    /// Camera Format (aspect + quality) — per-mode persistence. UI Format sheet binds here; Live uses
    /// photo keys. Pipeline reads construction-free `CaptureFormatSettings.stored*` at shutter / seal.
    let formatSettings = CaptureFormatSettings()

    // The live-detection PREVIEW pass is ALWAYS on (the user-facing on/off toggle was removed). Every
    // frame runs the per-frame recognition pass and draws the live "trust display" overlay over
    // recognised faces. Obscuring at capture has always been unconditional and is untouched here:
    // `shutter()` runs the full capture pipeline on every press, so strangers are obscured before
    // anything is written to Photos. There is no path in this app that skips obscuring on capture —
    // the camera must always obscure (Carl, issue #5).

    /// Mirrors `camera.isSwitching` (camera-flip jam fix, issue #4) so the flip button can disable itself
    /// while a switch is reconfiguring the session — a second tap mid-switch is dropped at the source, and
    /// the button reflects that it's busy. Updated on the main thread from `camera.onSwitchingChanged`.
    @Published private(set) var isSwitching: Bool = false

    /// LIVE ORIENTATION DIAGNOSIS readout for the gated developer overlay (item 5): the coordinator preview
    /// angle, device orientation, the `CGImagePropertyOrientation` actually applied, and the probe override —
    /// mirrored from `camera.onOrientationDiagnostic` (which fires on main, throttled to ~4x/sec on a pairing
    /// change). The VIEWFINDER renders this when the "Camera orientation diagnosis" toggle is on, so the
    /// evidence is readable on-screen without a tethered console. Dev builds only; empty until diagnostics are
    /// on and a frame has logged (and cleared the moment diagnostics are switched off).
    @Published private(set) var orientationDiagnostic: String = ""

    let store: RosterStore
    let camera = CameraSession()
    /// Variant G zoom engine — one factor for Photo / Video / Live. Capsule + shutter observe **this**
    /// object (AF99c: do not relay factor ticks onto `ViewfinderModel.objectWillChange`). Exposes
    /// `factor`, `isDigital`, `isOnOpticalStop`, `isGestureActive`.
    let zoom = ZoomController()
    /// Tap-to-focus / EV / AE-AF Lock (#26 / #32). Reticle + pull EV mode observe **this** object
    /// (AF99c — same rule as zoom). Do not relay onto `ViewfinderModel.objectWillChange` except the
    /// low-frequency `focusChromeActive` flag RingNavShell needs for bean hide.
    let focus = FocusController()
    /// True while focus chrome (unlocked reticle or AE/AF Lock) is up. Ring peanuts hide when true.
    /// Updated only on mode transitions — not per-frame.
    @Published private(set) var focusChromeActive: Bool = false
    /// THE single source of the shutter's TACTILE press cue (issue #153 item 55 revert). Fired SYNCHRONOUSLY
    /// from the press path in `shutter()`, exactly once per press, so the cue lands with the finger and never
    /// trails the burst. Production uses `SystemShutterFeedback` (medium impact, HAPTIC-ONLY); tests and the rig
    /// inject a `RecordingShutterFeedback` to count/timestamp fires. The AUDIBLE cue is iOS's own `capturePhoto`
    /// shutter sound (the proven capture path), grabbed synchronously at the press, so this haptic cue never
    /// double-fires a sound and the OS sound never trails.
    private let shutterFeedback: ShutterFeedbackFiring
    let reviewQueue: ReviewQueue
    /// The persistent encrypted pocket behind the Light Table, and the session the surface observes.
    /// Captures are written here (`putUndecided`) so the table survives backgrounding / relaunch; the
    /// pocket is reconciled (not emptied) on launch. The render written is the same obscured image the
    /// review pass produced — never the raw original (the original is held encrypted in the pocket and
    /// shredded on Develop / cut). Nil only if the store could not be opened (no Keychain key, etc.),
    /// in which case the Light Table is unavailable but the in-memory review tray still works.
    let pocketStore: EncryptedPocketStore?
    let lightTable: LightTableSession?
    /// Forwards the Light Table session's changes so the viewfinder pill (which observes this model)
    /// re-renders when the persistent table changes — keep / shred / develop / launch-load.
    private var lightTableObserver: AnyCancellable?
    /// Forwards `formatSettings.objectWillChange` onto this model (masks + Format chips).
    private var formatSettingsCancellables = Set<AnyCancellable>()

    /// The background render worker for the video / Live-Photo spine (Stage B). Turns each `.rendering` video
    /// pocket item into an obscured render movie + poster, single-flight and suspended while the camera is
    /// recording, then flips the in-memory Light Table frame to the reviewable obscured poster. Nil when the
    /// pocket could not open (Light Table unavailable), exactly like `lightTable`.
    let videoRenderWorker: VideoRenderWorker?
    /// True while a Video or Live movie is recording. Mirrored into the worker so background rendering
    /// cannot contend with camera capture. Main-thread only.
    /// A37 — the phone was turned while recording and the app held the orientation. Drives the recording HUD's
    /// one-line explanation; transient (see `noteRotationHeldDuringRecording`).
    @Published private(set) var rotationHeldDuringRecording = false
    private var rotationHeldNoticeTask: Task<Void, Never>?

    /// A37 — THE ORIENTATION A ROLLING VIDEO CLIP STARTED IN, and the single gate for holding rotation.
    ///
    /// Non-nil means "rotation is held right now". `RingNavShell.applyOrientationGate` narrows the shared
    /// `OrientationGate.mask` to exactly this orientation while it is set, which is what actually stops the
    /// chrome turning; it is also the baseline the held-rotation notice compares the raw device against.
    ///
    /// SET ONLY FOR VIDEO, never for Live (see `recordVideo`), so `!= nil` is the one condition every part of
    /// the hold reads — the mask, the shutter anchor's freeze, and the notice. `isRecordingVideo` alone is the
    /// wrong gate: a Live capture sets it too, and pinning the interface for 1.5 s with nothing on screen
    /// saying why is precisely the silent fallback this project forbids.
    @Published private(set) var recordingOrientation: ViewfinderPhysicalOrientation? {
        // Mirror the hold into the camera's PREVIEW lane, from the didSet for the same reason `isRecordingVideo`
        // does: three call sites move this value (`recordVideo`, `stopVideoRecording`, and the
        // `didFinishRecordingTo` delegate), and a hand-placed call at each is a fourth path away from being
        // wrong. DISPLAY-ONLY — `CameraSession.captureUprightOrientation()` (the capture lane) is untouched and
        // still resolves live. Without this the chrome would hold while the picture inside it turned, which is
        // the same broken promise the held-rotation notice exists to prevent.
        didSet {
            guard (oldValue == nil) != (recordingOrientation == nil) else { return }
            camera.setPreviewOrientationHeld(recordingOrientation != nil)
        }
    }

    @Published private(set) var isRecordingVideo = false {
        // Mirror the recording window into the lock-guarded suspend controller the camera queue reads
        // (AN4 A21 — the shared-queue starvation fix). The 4 Hz live detect -> embed -> match runs
        // synchronously on the sample-buffer queue that also feeds the recorder, and build 2235 measured it
        // costing 39% of the picture (18.3 fps against 30) plus an 871 ms block of the delegate queue on one
        // real 11.6 s clip. So the overlay pass stands down for the length of a recording.
        //
        // DRIVEN FROM THE didSet, exactly as `processingCount` drives `setBurstInFlight` above, and for the
        // same reason: three call sites set this flag (`recordVideo`, `stopVideoRecording`, and the
        // `didFinishRecordingTo` delegate), a refused shutter takes only one of them, and a hand-placed call
        // at each is a fourth path away from being wrong. The property is main-thread only (every writer is
        // `@MainActor`), so this `didSet` is always main-thread; the controller's own lock makes the
        // camera-queue read safe.
        //
        // The obscuring guarantee is untouched — the live preview is never saved and the recorded original
        // is fully re-analysed by `VideoRenderWorker` Pass 1 at develop time. See `LiveDetectionSuspend`.
        didSet { liveDetectionSuspend.setRecordingInFlight(isRecordingVideo) }
    }
    /// Wall-clock start for Video's elapsed timer. Deliberately nil during Live auto-capture.
    @Published private(set) var recordingStartedAt: Date? = nil
    /// Latched at recording start so changing mode mid-roll cannot add/drop the matching end cue.
    private var recordingUsesAudioCues = false

    /// Viewfinder self-timer delay (0 / 3 / 5 / 10). Cold start is always off; not persisted.
    @Published var selfTimerDelay: SelfTimerDelay = .off
    /// True while the pre-shutter countdown is running (digit overlay + dim).
    @Published private(set) var isSelfTimerCountingDown = false
    /// Whole seconds left on the countdown digit (`N … 1`); 0 when idle.
    @Published private(set) var selfTimerCountdownRemaining = 0
    /// Bumped when a countdown begins so FloatingToolPill can collapse an open L2 branch.
    @Published private(set) var selfTimerChromeCollapseEpoch = 0
    /// Schedules one-second countdown ticks on the main queue.
    private var selfTimerTickWorkItem: DispatchWorkItem?

    /// Auto-stop work item for a Live Photo capture (~1.5 s). Cancelled if the user / system stops early.
    private var livePhotoAutoStopWorkItem: DispatchWorkItem?

    /// The durable record of UNOBSCURED scratch movies on disk (ADR-0005, PROTOCOL §8.4). Registered before
    /// the recorder writes, settled when the clip is sealed, and reconciled to empty at launch — so a crash
    /// mid-capture defers cleanup instead of stranding an unobscured movie of whoever was in frame. Injectable
    /// so tests can drive the register/destroy/reconcile cycle against a temp directory.
    let scratchJournal: CaptureScratchJournal
    /// AN5 / OCD61 — the launch-reconcile MEDIA GATE (PROTOCOL §8.4). True when the capture-scratch journal
    /// could not be reconciled at launch, so we cannot prove an unobscured scratch movie isn't stranded on
    /// disk. Video and Live are the frame-INACCESSIBLE / OS-owned pipelines that write such a movie, so while
    /// this is set they are PAUSED — but stills stay available, because a still never touches the scratch
    /// directory. Fail-loud: the viewfinder shows a banner offering Retry (and a rare journal reset) rather
    /// than degrading silently or blocking every surface. Set once at launch from `MyClickApp`; cleared by a
    /// successful `retryCaptureReconcile()` / `resetCaptureJournal()`.
    @Published private(set) var captureReconcileBlocked: Bool
    /// The REAL full-resolution shutter still for the in-flight Live capture — the frame
    /// `AVCapturePhotoOutput` produced at the press, held COMPRESSED (`CapturedFrame`, ~3-5MB) and decoded
    /// once at seal time, exactly as the still path does. Nil until the photo output's completion lands.
    ///
    /// SOURCE MATTERS FOR HANDEDNESS. This is the PHOTO-OUTPUT lane, not the preview lane. The photo delegate
    /// stamps it with `CameraSession.captureUprightOrientation()`, which resolves through
    /// `captureOrientation(for:position:)` and is NEVER mirrored — the same function the movie's
    /// `recordingTransform` consumes. Still and movie therefore share a handedness by construction and the
    /// seal applies no flip. (The preview frame this slot used to hold WAS mirrored on the front camera and
    /// needed un-mirroring; that is history now — see `captureLivePhoto`.)
    private var liveShutterStill: CapturedFrame?
    /// True once the photo-output completion for the in-flight Live capture has resolved — with a frame OR
    /// with nil (a capture failure, or the seal-time wait timing out). Distinguishes "no still was produced"
    /// from "the still has not arrived yet", which is the whole point of the seal-time wait: the recorder
    /// stops on a fixed ~1.5 s timer that has no relationship to when the ISP finishes the still.
    private var liveShutterStillResolved = false
    /// Parked seal path, waiting for the photo output. Resumed EXACTLY ONCE by `resolveLiveShutterStill`.
    private var liveShutterStillWaiter: CheckedContinuation<CapturedFrame?, Never>?

    /// THE SINGLE SOURCE OF TRUTH for "photos currently on the Light Table" (wave-lt-count). The persistent
    /// pocket count (`visibleFrames` — undecided + kept) PLUS any captured-but-still-processing placeholders
    /// (`processingCount`), so it includes in-flight shots the INSTANT they are fired (the badge jumps to the
    /// full total immediately, then stays put while they process) and decrements only when the user shreds or
    /// develops a photo. This exact number drives BOTH the viewfinder review badge AND the Light Table's own
    /// `/ total` (threaded into `LightTableView`), so the two always agree. A keep does NOT change it (a kept
    /// frame is still on the table, hanging on the drying line, until Develop prints it).
    ///
    /// @MainActor: reads the @MainActor-isolated `LightTableSession.onTableCount` and the @Published
    /// `processingCount`. The readers are on the main actor — the Light Table's own `/ total` and RingNavShell's
    /// right-edge PeanutHandle count (#12, which replaced the old viewfinder drill-IN handle badge) — so the
    /// isolation costs nothing at the call site.
    @MainActor var onTableCount: Int { (lightTable?.onTableCount ?? 0) + processingCount }
    /// The burst-memory backpressure gate (rapid-fire capture crash fix). Bounds how many captures may hold
    /// a full-res un-obscured original in the ACTIVE heavy pipeline (detect -> segment -> composite) at once.
    /// A rapid-fire burst beyond `maxInFlightCaptures` is captured and queued safely (the placeholder lands
    /// immediately — no shot is ever dropped), but its heavy work SUSPENDS on this permit pool until a slot
    /// frees, so the queued full-res originals can't stack up unbounded and trip Jetsam. Combined with the
    /// reduced-resolution segmentation (which drains each capture faster), the held count stays low.
    private let captureBackpressure = CaptureBackpressure(maxInFlight: ViewfinderModel.maxInFlightCaptures)
    /// The maximum number of captures allowed in the active heavy pipeline at once (the backpressure cap).
    /// Small (the serial CapturePipeline actor already drains one at a time; this bounds how many originals
    /// are HELD around it). 3 keeps a little overlap for pipelining without letting a long burst balloon the
    /// footprint. A named constant so the cap is auditable in one place.
    /// History: pinned to 1 while the burst memory leak was unfixed (it was the de-facto memory bound). Now that
    /// the leak is fixed (originals release per shot) AND each shot obscures only ONCE (the render is reused for
    /// the pocket + thumbnail), 3 concurrent captures stay well within the iPhone-12 footprint ceiling — restored
    /// to 3 for parallel obscuring (device-verified). Conservative on purpose; raise only with a fresh device check.
    static let maxInFlightCaptures = 3
    /// A 1x1 stand-in `CGImage` used ONLY to satisfy `enqueuePlaceholder`'s non-optional `original` on the rare
    /// path where a capture's compressed bytes could not even be proxy-decoded (corrupt/empty representation). The
    /// placeholder is enqueued and IMMEDIATELY marked failed on that path, so this pixel is never rendered or held —
    /// it exists only so the fail-closed "mark this shot failed" flow can run through the normal placeholder API
    /// rather than a special case. Built once (a 1x1 is a few bytes).
    ///
    /// FAIL LOUD, NOT FAIL CRASH (#527): a `CGContext` with an unexpected colorspace/pixel-format combination
    /// returns nil (Apple-documented), so a force-unwrap here would crash the app at launch — a static `let` is
    /// realised on first touch, and a launch-time crash is far worse than a graceful degrade. A 1x1 RGBA context
    /// cannot fail on any supported device, so the guard below is belt-and-braces: on the impossible nil it logs a
    /// fault and falls back to a `UIGraphicsImageRenderer` 1x1 (which draws a real bitmap independent of the
    /// `CGColorSpaceCreateDeviceRGB` path), so the non-optional contract holds without ever force-unwrapping. If
    /// the platform cannot produce even a 1x1 bitmap by EITHER path it is fundamentally broken; we trap with a
    /// clear message (an honest, explained fail-loud) rather than an opaque `!` crash.
    static let tinyPlaceholderPixel: CGImage = {
        if let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let image = ctx.makeImage() {
            return image
        }
        // Unreachable on any supported device; log loudly and degrade rather than crash at launch (#527).
        os_log("tinyPlaceholderPixel: 1x1 CGContext unavailable; falling back to UIGraphicsImageRenderer",
               log: .default, type: .fault)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in }
        if let cg = rendered.cgImage { return cg }
        // Both bitmap paths failed — the platform can't make a 1x1 image at all. Fail loud with an explanation
        // (never an opaque force-unwrap): the placeholder API needs a real CGImage, so there is nothing safe to
        // return, but at least the crash names its cause.
        preconditionFailure("tinyPlaceholderPixel: no 1x1 CGImage available via CGContext or UIGraphicsImageRenderer")
    }()
    // Rebuilt on each camera open (`start()`) so a developer threshold change applies on the next open
    // (see `rebuildPipelines`). `var` rather than `let` purely to allow that re-source; the rebuild only
    // swaps the threshold VALUE — the detect/embed/match kernel and obscurers are unchanged. Read on the
    // camera background queue (the frame callback) and rewritten on the main thread, so access is guarded
    // by `pipelineLock` to keep the swap race-free on the obscure-decision path (mirrors `rosterLock`).
    private var processor: FrameProcessor
    private var capturePipeline: CapturePipeline
    private let pipelineLock = NSLock()
    private let rosterLock = NSLock()
    private var rosterSnapshot: [EnrolledPerson] = []

    // MARK: Cold-start roster auto-retry (peer-Click key-race self-heal)
    //
    // On a COLD app start a peer Click can drop out of the recognition union because its per-Click group key
    // hasn't finished downloading / unwrapping by the time the first `refreshRoster()` runs — its decrypt
    // throws, that Click is dropped per-Click fail-closed, and (without this) it stays dark until the user
    // reopens the camera. The provider now flags that exact symptom on the snapshot (`hadDecryptShortfall`);
    // here we react with a BOUNDED, self-cancelling auto-retry that re-runs the EXISTING fail-closed path a
    // few times over ~10s. A later pass — once the key has landed — decrypts the Click cleanly and folds it
    // back in. No new crypto, no decrypt-boundary change: each retry is just another `refreshRoster()`.

    /// Guards the three cold-start retry fields below so they are consistent regardless of the calling
    /// thread: the publish hop and the retry task run on the main actor, but `stop()` is a plain method
    /// invoked from SwiftUI lifecycle callbacks. A small dedicated lock (mirroring `rosterLock`/`pipelineLock`)
    /// keeps schedule / cancel / reset atomic against each other. Held only for the brief field mutations,
    /// NEVER across the `await`-ing `refreshRoster` body (the retry task re-enters that outside the lock).
    private let retryLock = NSLock()
    /// The single pending retry task. At most ONE retry is ever scheduled — a new schedule cancels the prior
    /// pending one first (`scheduleColdStartRetry`), so retry chains never stack in parallel. Cancelled
    /// outright when the surface deactivates (`stop()`), and reset by every event-driven `refreshRoster()`.
    /// Guarded by `retryLock`.
    private var rosterRetryTask: Task<Void, Never>?
    /// How many cold-start retries have fired in the CURRENT chain. Reset to 0 by every event-driven
    /// `refreshRoster()` (so a fresh trigger always gets the full budget) and incremented only by a
    /// scheduled retry. When it reaches `rosterRetryBackoffs.count` the chain gives up (logged loudly).
    /// Guarded by `retryLock`.
    private var rosterRetryAttempt = 0
    /// Whether the recognition surface (the camera viewfinder) is currently active. The cold-start retry
    /// chain runs ONLY while it is — a retry is pointless once the camera is no longer the recognition
    /// surface, and would needlessly wake the app. Set true on each event-driven `refreshRoster()` (the
    /// surface is live whenever a refresh is triggered) and false in `stop()` (true scene-background
    /// teardown; every path that stops the camera routes through here: scene backgrounding, Light Table
    /// open, and the sign-in gate). Guarded by `retryLock`.
    private var recognitionSurfaceActive = true
    /// The DEFAULT bounded back-off schedule (seconds) for the cold-start retry chain: ~0.6, 1.2, 2, 3, 4 —
    /// five attempts capping the total wait near ~10s, after which the chain gives up (the peer Click stays
    /// blurred until the next event-driven refresh). Short at first (the key usually lands within a second
    /// or two), widening so a slow key fetch still gets a couple of late tries without battery-draining spam.
    static let defaultRosterRetryBackoffs: [Double] = [0.6, 1.2, 2, 3, 4]
    /// The LIVE back-off schedule the chain uses. Defaults to `defaultRosterRetryBackoffs`; tests shrink it to
    /// near-zero delays via `setRosterRetryBackoffsForTesting(_:)` so the bounded-retry behaviour (schedule /
    /// stop-on-clean / stop-at-budget / event-reset) is asserted without ~10s of real sleeping. Read under
    /// `retryLock` alongside the rest of the retry state. `.count` is the attempt budget.
    private var rosterRetryBackoffs: [Double] = ViewfinderModel.defaultRosterRetryBackoffs
    /// The cold-start retry chain's loud, privacy-safe log (no key/plaintext bytes — only attempt counts and
    /// delays), so the bench/device log shows a retry being scheduled and the chain giving up after the budget.
    private static let rosterLog = Logger(subsystem: "camera.myclick", category: "RosterRetry")

    #if DEBUG
    /// TEST SEAM: shrink the cold-start retry back-off schedule so the bounded-retry unit tests run in
    /// milliseconds instead of the ~10s production chain. Same code path, only the delays change. DEBUG-only,
    /// so no production path can alter the real schedule. `retryLock`-guarded.
    func setRosterRetryBackoffsForTesting(_ backoffs: [Double]) {
        retryLock.lock(); rosterRetryBackoffs = backoffs; retryLock.unlock()
    }

    /// TEST SEAM: is a cold-start retry chain currently armed?
    ///
    /// EXISTS TO KILL A FLAKY TEST, and the flake is the argument for it. `test_surfaceDeactivation_cancelsThe
    /// RetryChain` used to prove cancellation by WALL CLOCK — pin the back-off to 0.4s, call `stop()`, sleep
    /// 0.7s, and assert the attempt count did not move. That failed 2 of 4 full-suite runs on 2026-08-06 and
    /// passed every time in isolation: under load the 0.4s retry can wake and get past its own cancellation
    /// check around the `stop()`, so one more attempt lands. Lengthening the sleep only moves the threshold;
    /// the assertion has to stop being about time.
    ///
    /// `stop()` takes the pending task, nils it and cancels it, so an armed chain is exactly `rosterRetryTask
    /// != nil` — the mechanism the consequence depended on, observable with no sleeping at all.
    var hasArmedRosterRetryForTesting: Bool {
        retryLock.lock(); defer { retryLock.unlock() }
        return rosterRetryTask != nil
    }
    #endif
    /// Builds the recognition roster from the DECRYPTED BACKEND roster (Slice 3) — the camera now
    /// recognises the people opted into the active Click by decrypting their templates on-device with
    /// the Secure Enclave identity key + held group keys, NOT by reading the local plaintext roster.
    /// Fail-closed throughout: every failure (signed out, no active Click, decrypt throws — e.g. the
    /// simulator's software-key unwrap failure — or an empty roster) yields an EMPTY snapshot
    /// (everyone obscured) and a loud banner; the local plaintext roster is NEVER read for recognition
    /// templates. The local `store` is still WRITTEN by enrolment's dual-write and is read here ONLY as
    /// the id -> display-name bridge (the names are not in the roster ciphertext).
    private let backendRoster: BackendRosterProvider
    /// The on-device location resolver, held so the model can drive its FOREGROUND, camera-active-only
    /// lifecycle (recognition-union spec §5.2): authorization is requested only when a premises-gated
    /// Click exists, updates start while the camera is the active recognition surface and stop when it
    /// is not, and the coordinate NEVER leaves the device. Shared with the `backendRoster`, which reads
    /// the same resolver for the point-in-polygon scope test.
    // `var`, not `let`: `LocationResolving.onCoordinateUpdate` is a settable requirement (#455), and a
    // value-type conformer's setter is `mutating`, so the held reference must be assignable. The
    // production conformer is the reference-type `CoreLocationProvider` (the assignment mutates through
    // the reference); a value-type test double's setter mutates the stored copy.
    private var location: LocationResolving
    /// The fail-closed banner copy for the viewfinder, or `nil` when the recognition roster loaded
    /// normally. Set on the main thread by `refreshRoster()` from the provider's outcome: a non-nil
    /// value means recognition is degraded (everyone is obscured) and the viewfinder must say so
    /// loudly — never a silent fail. Founder-voice, plain English.
    /// NOTE: RETAINED ONLY for the Slice-3 banner test contract (`ViewfinderModelTests`). The VIEW now
    /// renders from `rosterOutcome` via `nudge(for:)`; this derived String is no longer read by the UI.
    @Published private(set) var rosterUnavailableBanner: String?
    /// The RAW roster outcome behind the banner/card (Slice 4). The thin-banner String above is the
    /// derived form the transient capsule reads; this is the richer value the soft-gate CARD is built
    /// from (`nudge(for:)`), so a DURABLE outcome (signed out / empty roster / no active Click) can
    /// show an honest card with one founder-voice line and one CTA, while the TRANSIENT outcome stays
    /// the thin auto-fading banner. Set on the main thread by `refreshRoster()`; defaults to `.pending`
    /// (#F12 — the NEUTRAL pre-verdict state, mapping to `NudgeState.none`) so NO signed-out card flashes
    /// on the viewfinder's second surface in the sub-frame gap while the app-level gate is still coming
    /// down. `refreshRoster()` replaces it with the real verdict (including `.signedOut`) once it lands.
    @Published private(set) var rosterOutcome: BackendRosterProvider.RosterOutcome = .pending
    /// The Clicks contributing to recognition RIGHT NOW — the data behind the viewfinder
    /// contributing-Clicks chip (recognition-union spec §7.1). Derived from the `.ready(contributing:)`
    /// outcome on every `refreshRoster()`; empty when recognition is degraded (any non-ready outcome).
    /// The chip REPORTS this set ("whose people will this camera recognise here?") — it never switches
    /// anything, because in the automatic-union model there is nothing to switch.
    @Published private(set) var contributingClicks: [BackendRosterProvider.ClickRef] = []

    /// ITEM #3: where each active non-family Click sits relative to the device right now — the placement
    /// (Here / Elsewhere / a degraded reason) + the active premises label + the unrestricted ("Anywhere")
    /// marker that drives the My Clicks hub's LOCATION-BASED sections. Derived on every `refreshRoster()`
    /// from the snapshot's `clickPlacements` (computed on-device from the SAME premises rows + location fix
    /// recognition scoped against, so the hub and the camera never disagree about which Clicks are live
    /// here). Empty on the signed-out / no-Clicks / membership-read-failed paths, where the hub falls back
    /// to its own grouping. The hub reads this LIVE (by Click id) to place + label each row.
    @Published private(set) var clickPlacements: [BackendRosterProvider.ClickPlacement] = []

    /// #480 (corrected, build 892): the entitled Clicks that are the FAMILY Click (`category == .family`).
    /// The Publish band rack hides ONLY the family Click — the SAME signal the Clicks list uses to hide My
    /// Family — so a peer/school Click ALWAYS shows as a destination, even single-member (My Photos always
    /// stands). Derived on every `refreshRoster()` from the snapshot. The Publish context reads it LIVE (by
    /// Click id at render time). Empty on every degraded path. On-device only; never sent anywhere.
    @Published private(set) var familyClickIDs: Set<UUID> = []

    /// The account's PUBLISH DESTINATIONS: active, non-family Clicks with streaming enabled
    /// (`list_my_clicks().streaming_enabled`) that it also holds `can_capture` in, in server list order. The
    /// Light Table Publish rack uses this set (not `contributingClickIDs`) for destination bands. Recomputed
    /// on every `refreshRoster()` from the snapshot. On-device only.
    ///
    /// C29: the `can_capture` half is what keeps a DEAD destination off the rack — the server refuses a
    /// publish into a Click the account has no photographer right in, so offering the band could only ever
    /// end in a failed flick.
    @Published private(set) var streamingClickIDs: [UUID] = []

    /// Display names for `streamingClickIDs` — used when a streaming destination is not in the premises-scoped
    /// contributing set. Recomputed on every `refreshRoster()` from the snapshot.
    @Published private(set) var streamingClickRefs: [BackendRosterProvider.ClickRef] = []

    /// FAIL-LOUD (#457): a SEPARATE, non-blocking informational banner shown when one or more enrolled
    /// faces HELD the group key on this device but their templates would not decrypt — an orphaned or
    /// corrupt enrolment that would otherwise vanish silently and be obscured like a stranger. It is
    /// INDEPENDENT of the fail-closed `rosterOutcome` banner: recognition can be fully `.ready` AND
    /// still carry an undecryptable person, so this is its own surface, not a `RosterOutcome` case.
    /// `nil` in the clean case (and on every fail-closed path, where the snapshot carries none). Set on
    /// the main thread by `refreshRoster()` from `snapshot.undecryptablePersonIDs`. Founder-voice.
    @Published private(set) var undecryptableBanner: String?

    /// FAIL-LOUD (ADR-0019 Option D, #495): a SEPARATE, non-blocking informational banner shown when one
    /// or more of the photographer's Clicks have opted-in people on the wire but this device holds NO
    /// group key for them — the lost-device-identity-key orphan, where the Click vanishes entirely and is
    /// otherwise indistinguishable from "nobody opted in." A DIFFERENT case from `undecryptableBanner`
    /// (#457, the per-PERSON "held the key but a template wouldn't open"): this is the WHOLE-CLICK "no key
    /// at all," with a different fix (ask an admin of that Click to re-send your key). INDEPENDENT of the
    /// fail-closed `rosterOutcome` banner: recognition can be fully `.ready` from OTHER Clicks AND still
    /// carry an orphaned one. `nil` when no Click is orphaned. Set on the main thread by `refreshRoster()`
    /// from `snapshot.orphanedClickIDs`. Founder-voice.
    @Published private(set) var orphanedClickBanner: String?

    /// The SESSION-ONLY set of muted Click ids — the My Clicks hub's eye-off toggle (item 19). A muted
    /// Click is dropped from the recognition union (`BackendRosterProvider.currentRoster(mutedClickIDs:)`)
    /// so ITS people are blurred for the session, exactly like a non-recognised face. NON-DESTRUCTIVE and
    /// EPHEMERAL by construction: it lives only here in memory, is never persisted, and resets when the
    /// app is relaunched (a fresh model starts with it empty). `private(set)` so only `toggleMute` /
    /// `setMuted` mutate it; the hub reads it to render eye vs eye-off.
    @Published private(set) var mutedClickIDs: Set<UUID> = []

    /// Flip the session mute for one Click and immediately re-run the recognition union so the change
    /// takes effect on the live camera at once (mute = the Click's people blur; un-mute = they're
    /// recognised again). Session-only — see `mutedClickIDs`. Fire-and-forget the refresh; it is the
    /// same fail-closed path `refreshRoster()` runs.
    @MainActor func toggleMute(clickID: UUID) {
        if mutedClickIDs.contains(clickID) { mutedClickIDs.remove(clickID) }
        else { mutedClickIDs.insert(clickID) }
        Task { await refreshRoster() }
    }
    #if MYCLICK_DEVELOPER
    /// A monotonically-increasing stamp bumped every time the LOCAL roster file is re-pointed by the
    /// DEBUG multi-account switcher (`repointLocalRoster`). The People / Family list (`RosterListView`)
    /// observes this and re-reads `store.all()` the instant it changes, so a switch shows the NEW
    /// account's people promptly instead of leaving the PREVIOUS account's people on screen for several
    /// seconds (BUG 2). `RosterStore` is a plain (non-observable) class shared by reference, so this is
    /// the published signal a SwiftUI view can react to without polling. Gated on MYCLICK_DEVELOPER (which
    /// ships in Release, ADR-0047) rather than the switcher's own MYCLICK_ACCOUNT_SWITCHER flag because
    /// RingNavShell reads it under MYCLICK_DEVELOPER; in Release it is inert — the only writer is the
    /// account switcher, which IS compiled out of Release, so this stamp simply never advances there.
    @Published private(set) var localRosterGeneration: Int = 0

    /// Re-point the shared local `RosterStore` at a per-account file AND publish the change, so the
    /// People / Family list re-reads promptly (BUG 2). The switcher calls THIS rather than
    /// `store.usePerAccountFile` directly: the store reload is synchronous, but `RosterListView` keeps
    /// its own `@State` snapshot and only reloaded on `.onAppear` — bumping `localRosterGeneration`
    /// drives its `.onChange` reload so no stale, previous-account roster lingers. Main-actor (the
    /// `@Published` write lives here); the store's own reload is internally serialised.
    @MainActor func repointLocalRoster(toFileNamed fileName: String) {
        store.usePerAccountFile(named: fileName)
        localRosterGeneration &+= 1
    }
    #endif
    /// THE single saved/review-path obscurer (the real person-segmentation cutout), used to render each
    /// capture's obscured image EXACTLY ONCE per shot (ADR-0008 follow-on a). That one render is reused for
    /// BOTH the Light Table pocket blob AND the round light box thumbnail — the pocket write no longer
    /// re-obscures, and the thumbnail no longer runs a second (ellipse) obscure. Obscuring is the dominant
    /// per-shot cost in a rapid-fire burst, so collapsing the two obscures into one roughly halves the heavy
    /// work each shot does. One shared instance (not a fresh one per shot): `SegmentationObscurer` is
    /// stateless and the heavy `CIContext` it uses is the process-wide `sharedObscurerContext`, so reuse
    /// costs nothing and avoids per-shot allocation. The render is held ONLY transiently in the capture
    /// task's scope (compute -> thumbnail -> persist -> out of scope), never stored on the `ReviewItem` or
    /// anywhere that accumulates across a burst, so the burst-memory bound is unchanged: at most
    /// `maxInFlightCaptures` renders are alive at a time, exactly as the decoded originals are.
    private let captureObscurer: ImageObscuring = SegmentationObscurer()

    // MARK: Temporal stabilization of the live recognised-face boxes
    //
    // Vision hands back a slightly different rect every frame even for a still face, so the raw
    // outline buzzes. We smooth it with a pure One-Euro filter + flicker tolerance (FaceStabilizer):
    // a low-pass whose cutoff ADAPTS to speed, so the box is rock-steady when the face is still (kills
    // jitter) and opens up when the face actually moves (no lag on real motion). The overlay draws
    // these smoothed rects DIRECTLY — there is deliberately no SwiftUI `.animation` chasing the
    // values, since the filter already eases them and a chasing animation would double-lag.
    private let stabilizer = FaceStabilizer()
    private var stabilized: [StabilizedFace] = []      // carried across frames (main thread only)
    /// One-Euro tunables (minCutoff / beta / dCutoff). Defaults bias HEAVY (calm) per device feedback;
    /// device-tunable in `OneEuroParams`.
    private let stabilizeParams = OneEuroParams.default
    /// How many consecutive undetected frames a box survives before it's dropped — damps the
    /// detect/no-detect flicker. ~2 frames. Device-tunable.
    private let stabilizeMaxMisses: Int = 2
    /// Wall-clock arrival time of the previous processed frame, for the One-Euro `dt`. The camera
    /// hands us bare CGImages (no presentation timestamp), so we time arrival on the main thread where
    /// `stabilized` lives. `nil` until the first frame; the first dt falls back to `fallbackDt`.
    private var lastFrameClock: CFTimeInterval?
    /// Fallback frame delta when no real interval is available (first frame) or the measured delta is
    /// nonsensical (<= 0, or a long stall after backgrounding). ~1/15s matches the throttled frame rate.
    private let fallbackDt: CGFloat = 1.0 / 15.0

    // MARK: Live-detection throttle (build-417 cpu_resource fix)
    //
    // The live overlay's recognition work — a Vision detect (two passes) + a per-face MobileFaceNet
    // embed + the match — is the dominant continuous GPU / Neural-Engine cost in the viewfinder, and it
    // does NOT need to run on every ~18fps preview frame. The on-screen "trust display" markers and the
    // live stranger-blur read perfectly well refreshing several times a second. So we DECOUPLE detection
    // from the preview frame rate: the preview keeps updating every frame (decoded once in CameraSession),
    // but the heavy detect -> embed -> match pass runs only at `liveDetectionInterval`. Between passes the
    // preview frame is obscured with the LAST pass's blur boxes (so strangers stay blurred in the
    // viewfinder — no privacy regression vs the every-frame path) and the recognised-face markers are
    // kept as-is (no flicker). This is LIVE PREVIEW ONLY; the shutter always re-detects at FULL fidelity
    // in `CaptureProcessor` (tiled, multi-pass), so the SAVED photo's privacy correctness is untouched.

    /// Target live-detection cadence: ~4fps (250ms). A named constant, independent of the camera's ~18fps preview
    /// throttle. Detection runs at most this often; preview frames in between reuse the last result.
    private let liveDetectionInterval: CFTimeInterval = 1.0 / 4.0
    /// The shared detect-or-skip gate (also driven by `CameraLoadProbe`, so the probe measures this exact
    /// cadence). Confined to the camera background (serial) queue — the ONE place the frame callback runs —
    /// so it needs no lock. Seeded at the throttled interval; the same `1.0 / 4.0` literal as
    /// `liveDetectionInterval` (a stored property can't reference another in its initialiser, so the value
    /// is repeated here with this note rather than split into a static).
    private var liveCadence = LiveDetectionCadence(minInterval: 1.0 / 4.0)
    /// The last detection pass's stranger / fail-closed blur boxes, reused to obscure preview-only frames
    /// between detections. Confined to the camera queue (written and read only in the frame callback).
    /// LIVE PREVIEW ONLY — never the saved-photo contract.
    private var cachedLiveBlurBoxes: [CGRect] = []
    /// True once a detection pass has SUCCEEDED at least once, so preview-only frames have a valid box set
    /// to reuse. Until then every frame must detect (fail-closed: never obscure a frame with an unknown
    /// box set, and never display an undetected frame). Confined to the camera queue.
    private var hasCachedLiveDetection = false
    /// The camera position that produced the LAST frame we processed. When the actual attached camera
    /// changes (a front/back flip, or the first frame after a re-open), the cached blur boxes are in the
    /// OLD camera's pixel space and must NOT be reused on the new scene — applying back-camera stranger
    /// boxes to a front frame could leave a real stranger unblurred. So a position change forces a fresh
    /// detection and clears the stale cache (fail-closed across a flip). Confined to the camera queue.
    private var lastSeenLivePosition: AVCaptureDevice.Position?

    /// The live-detection burst-suspend lever (wave-suspend-detect — the rapid-fire MEMORY / Jetsam fix).
    /// A lock-guarded mirror of the two suspend inputs so the CAMERA BACKGROUND QUEUE (the frame callback)
    /// can read the live decision without touching the main-actor `@Published processingCount` or
    /// `AppSettings` across queues. The lever side is seeded from the persisted toggle at camera-open
    /// (`start()`) and updated live when the toggle flips; the burst side is updated whenever
    /// `processingCount` crosses zero (the `processingCount` didSet). When suspended, the frame callback
    /// SKIPS the detect -> embed -> match overlay pass (freeing its working set for the obscure pass) and
    /// clears the recognised-face overlay — but the preview IMAGE still draws (strangers stay blurred with
    /// the last cached boxes via the existing preview-only composite, which runs no ML). NEVER affects
    /// capture-time obscuring. Default lever ON.
    private let liveDetectionSuspend = LiveDetectionSuspendController()
    /// True while the LAST processed frame was SUSPENDED (burst in flight + lever on). Confined to the
    /// camera queue. Used to act exactly ONCE on each suspend transition: when we ENTER suspend we clear the
    /// recognised-face overlay (so no stale box floats over the moving scene); when we LEAVE suspend we force
    /// a fresh detection (the cached blur boxes are now up to a whole burst stale, and the scene has moved —
    /// fail-closed, never reuse them on resume). Seeded false (no burst at launch).
    private var lastFrameWasSuspended = false

    @MainActor
    init(threshold: Double = RecognitionConfig.default.matchThreshold,
         store: RosterStore = RosterStore.production(),
         backendRoster: BackendRosterProvider? = nil,
         location: LocationResolving = Backend.location,
         shutterFeedback: ShutterFeedbackFiring = SystemShutterFeedback(),
         rosterMembers: (() -> [(id: UUID, name: String)])? = nil,
         scratchJournal: CaptureScratchJournal = .shared,
         reconcileBlockedAtLaunch: Bool = false) {
        self.store = store
        self.location = location
        self.scratchJournal = scratchJournal
        // AN5: the launch reconcile already ran (in `MyClickApp.init`, on the SAME `.shared` journal this
        // model holds). Seed the gate from its verdict so Video + Live start paused iff §8.4 could not prove
        // the scratch directory clear. A stored-property set — no actor hop — so it is safe from any init caller.
        self.captureReconcileBlocked = reconcileBlockedAtLaunch
        // OFFLINE HARDENING (2026-07-08): the review/Light Table roster-member source — the "Who is
        // this?" picker and the `FaceIdentityHydration` name→id heal. Defaults to the local store (the
        // historical behaviour); the app root passes `RosterAuthority.people` instead so CLOUD-ONLY
        // people (enrolled from another device, hydrated from the encrypted hub snapshot when offline)
        // resolve too — without it a cloud person's id-less legacy face could never heal offline and
        // stayed fail-closed obscured in every lens verdict.
        let rosterMembersSource = rosterMembers ?? { store.all().map { (id: $0.id, name: $0.name) } }
        // Slice 3+union: the recognition roster comes from the premises-scoped union of the decrypted
        // backend Clicks, with the local `store` used only as the id -> name bridge. Default to the
        // production provider over the same store + the shared location resolver; tests inject a double.
        // (Resolved in the body, not the parameter default, because the default needs `store`, which a
        // default expression can't reference.)
        self.backendRoster = backendRoster ?? BackendRosterProvider.production(store: store, location: location)
        self.shutterFeedback = shutterFeedback
        (self.processor, self.capturePipeline) = Self.buildPipelines(threshold: threshold,
                                                                     minFaceRatio: Self.currentMinFaceRatio())
        // Saved/review (the only artefact that leaves the device): person-segmentation head cutout,
        // with ellipse then rectangle fallbacks built in. The "Who is this?" correction (slice d2) reuses a
        // DefaultRecognitionPipeline for the embed — threshold is irrelevant to `embed` (it only gates the
        // matcher), so a default-threshold pipeline is correct — and folds corrected captures into the
        // existing roster via the d1 core `appendCorrection`, carrying the FULL seam descriptor (variant +
        // conservatively-inferred occludesEyes — review finding 5: the params are live end-to-end, nothing
        // falls off the wiring). `rosterMembers` snapshots the roster live so a just-finished enrolment
        // shows in the picker; only existing people are ever offered (never-mint, §4.7). After a successful
        // teach, `onTaught` fires the relay so the LIVE roster snapshot refreshes immediately (finding 9) —
        // otherwise the corrected child is re-obscured on the very next shot. The relay is late-bound
        // because this closure is built before `self` is fully initialised; the handler attaches right
        // after `super.init()`.
        let correctionPipeline = DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)
        let teachRelay = CorrectionTeachRelay()
        let correction = CorrectionService(
            pipeline: correctionPipeline,
            appendCorrection: { personID, capture in
                // Returns the surviving capture id (or nil if the budget evicted the correction on the
                // way in) so the service can persist the sidecar for captures that actually landed.
                try store.appendCorrection(toPersonID: personID, embedding: capture.embedding,
                                           pose: capture.pose, score: capture.score,
                                           yaw: capture.yaw, pitch: capture.pitch,
                                           variant: capture.variant, occludesEyes: capture.occludesEyes)
            },
            // The taught capture's encrypted sidecar (ADR-0007 / §4.8): the subject-masked context crop
            // + matcher rect, sealed under the surviving capture's id on successful teach only. Fails
            // loud in the logs, never fails the teach.
            persistSidecar: store.sidecars.map { sidecars in
                { jpegData, captureID, matcherRect in
                    do { try sidecars.put(jpegData, forCaptureID: captureID, matcherRect: matcherRect) }
                    catch {
                        Logger(subsystem: "camera.myclick", category: "sidecar")
                            .error("correction sidecar write failed for \(captureID.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }
            },
            onTaught: { teachRelay.fire() })
        self.reviewQueue = ReviewQueue(
            obscurer: SegmentationObscurer(), saver: PhotoLibrarySaver(),
            correction: correction,
            rosterMembers: rosterMembersSource)
        // Open the persistent encrypted pocket behind the Light Table. Reconcile (prune vanished blobs,
        // delete orphans) on launch — the pocket persists, it is not emptied. If the store cannot open
        // (e.g. the Keychain key is unavailable) we surface it loudly in the log and leave the Light
        // Table unavailable rather than crash the camera; the in-memory review tray still functions.
        // No silent fallback: the failure is logged at error level, not swallowed.
        var openedStore: EncryptedPocketStore?
        do {
            let store = try Self.makePocketStore()
            try store.reconcile()
            openedStore = store
        } catch {
            os_log("pocket store unavailable; Light Table disabled: %{public}@",
                   log: .default, type: .error, String(describing: error))
        }
        self.pocketStore = openedStore
        // The Light Table session shares the SAME "Who is this?" teach collaborator + live roster snapshot the
        // review tray uses (item 52), so the LIVE review surface (`LightTableInspectEditor`) can identify-and-
        // teach a wrongly-obscured face against the pocket frame's decrypted original — not only the degraded
        // `ReviewView` fallback. Only existing members are ever offered (never-mint, §4.7); a successful teach
        // fires the same relay so the live roster refreshes immediately (finding 9).
        self.lightTable = openedStore.map {
            LightTableSession(store: $0,
                              correction: correction,
                              rosterMembers: rosterMembersSource)
        }
        // The background video render worker (#665 / PROTOCOL §8.14). Built over the SAME pocket store.
        // Roster provider + render-complete callback are late-bound after `super.init()` (they capture `self`).
        self.videoRenderWorker = openedStore.map { VideoRenderWorker(store: $0) }
        super.init()
        // Fresh roster at render time (PROTOCOL §8.16 — frozen clickRefs, live roster). Empty ⇒ obscure-all.
        videoRenderWorker?.setRosterProvider { [weak self] in self?.currentRoster() ?? [] }
        // AF87 — the video safety seam: bind the render engine's threshold to the SAME live operating point
        // the still path re-sources on every camera open (`currentThreshold()` → `effectiveMatchThreshold`).
        // Without this the video engine ran the compile-time constant, divorced from the live cut-off, and a
        // stranger the still path would obscure could be KEPT in a video/Live Photo. Now stills and video read
        // one number — they can never diverge again (see VideoRenderWorkerThresholdParityTests).
        videoRenderWorker.map(Self.bindVideoThreshold)
        // Late-bind the render-complete hook: when a background render finishes, flip the in-memory Light Table
        // frame from the `.rendering` placeholder to the reviewable obscured poster (on the main actor).
        videoRenderWorker?.setOnRendered { [weak self] rendered in
            Task { @MainActor in
                self?.lightTable?.applyVideoRender(id: rendered.id, poster: rendered.poster,
                                                   faces: rendered.faces, timeline: rendered.timeline)
            }
        }
        // A13 — THE FAILURE HOOK, and until now the only one of the three that was never bound. `VideoRenderWorker`
        // has had `setOnRenderFailed` since the X63 stall guard landed, but nothing in the app called it, so
        // `_onRenderFailed` was permanently nil: a render that threw wrote one `os_log` line (invisible on device)
        // and vanished. The tile stayed `.rendering` forever, its progress bar frozen at its last value, with no
        // message and nothing to press — and the launch drain re-enqueued the same stuck frame on every cold start
        // to fail identically, burning a full Pass-1 recognition sweep each time. Every mic-on clip did this.
        videoRenderWorker?.setOnRenderFailed { [weak self] id, reason, terminal in
            Task { @MainActor in
                self?.lightTable?.markRenderFailed(id: id, reason: reason, terminal: terminal)
            }
        }
        // A13 — and the way back out: Retry on the failed tile asks the worker for another attempt. Carl's
        // decision is that the USER presses it; nothing here re-runs a failed render on its own.
        lightTable?.requestReRender = { [weak self] id in
            self?.videoRenderWorker?.enqueue(id)
        }
        // A-T91 — the worker-queue truth "Render again" consults before enqueueing: `enqueue` de-duplicates
        // against the waiting queue but not against the render in flight, so without this a second tap
        // during a render would queue a second, identical pass behind it. Read under the worker's own lock;
        // no worker (the pocket failed to open) honestly means nothing can be outstanding.
        lightTable?.isRenderOutstanding = { [weak self] id in
            self?.videoRenderWorker?.isOutstanding(id) ?? false
        }
        // The photographer asking a render to stop — Pause or Discard. Same late-bound shape as the re-render
        // above, because the session cannot reach the worker directly.
        lightTable?.cancelRender = { [weak self] id in
            self?.videoRenderWorker?.cancel(id)
        }
        // A stop is NOT a failure and must not raise the A13 failure tile with a Retry at somebody who just
        // pressed Discard. This handler exists so the worker has somewhere to say so; the session already knows
        // what it asked for, so there is nothing to undo here — binding it is what stops the stop going silent.
        // `setOnRenderFailed` sat unbound for the whole life of the X63 stall guard and every render failure went
        // quiet; that is the mistake this binding exists not to repeat.
        // The live frame, about 4/sec while a clip renders. Hop to the main actor to touch @Published state.
        videoRenderWorker?.setOnLatestRenderedFrame { [weak self] id, image in
            Task { @MainActor in
                self?.lightTable?.updateLatestRenderedFrame(id: id, image: image)
            }
        }
        videoRenderWorker?.setOnRenderCancelled { [weak self] id in
            Task { @MainActor in self?.lightTable?.clearLatestRenderedFrame(id: id) }
            Logger(subsystem: "camera.myclick", category: "video-render")
                .info("video render stopped at the user's request: \(id.uuidString, privacy: .public)")
        }
        // A72 (repaired) — iOS TOOK THE RENDER'S BACKGROUND TIME BACK. Not a failure and not a request: the
        // photographer was in another app. A72's first cut sent this to `markRenderFailed`, which raises
        // "Couldn't finish this video" with a Retry at somebody who put their phone in a pocket — and before A72
        // that same act merely froze the render, which then finished when they came back. The clip is set aside
        // instead, and `resumeRendersPausedForBackground()` (below, on the foreground) starts it again.
        //
        // BINDING IT IS THE POINT. Unbound, an expiry is a clip that stops with no state and no message — the
        // silent suspension A72 exists to end, which is exactly what `setOnRenderFailed` being unbound did for
        // the whole life of the X63 stall guard.
        videoRenderWorker?.setOnRenderPausedForBackground { [weak self] id in
            Task { @MainActor in
                self?.lightTable?.markRenderPausedForBackground(id: id)
            }
        }
        // X46 — forward REAL frame-counted render progress to the Light Table so the rendering tile shows an
        // in-place progress bar driven by actual work (not a faked timer). Fires on the worker queue; hop to
        // the main actor to touch the @Published session state.
        videoRenderWorker?.setOnProgress { [weak self] id, phase, fraction, currentFrame, totalFrames in
            Task { @MainActor in
                self?.lightTable?.updateRenderProgress(id: id, phase: phase, fraction: fraction,
                                                       currentFrame: currentFrame, totalFrames: totalFrames)
            }
        }
        // A46 — WHICH CLIP IS ACTUALLY TURNING OVER. Renders are single-flight, so everything recorded behind a
        // long one sits `.rendering` with no progress and no frame count — which the Light Table drew as an empty
        // ring with no caption, indistinguishable from a render broken at 0%. This is the only honest source for
        // "waiting its turn" versus "being worked on"; without it the tile would have to guess from progress that
        // has not arrived. Fires off the worker queue; hop to the main actor for the @Published write.
        videoRenderWorker?.setOnRenderingIDChanged { [weak self] id in
            Task { @MainActor in self?.lightTable?.renderInFlightID = id }
        }
        // The teach -> live-roster-refresh hook (finding 9): the viewfinder + capture pipeline must see a
        // corrected template on the very next frame/shot. `refreshRoster()` is now async (it decrypts the
        // backend roster), lock-guarded, so firing it in a detached Task from the main-actor identify path
        // is safe alongside the camera queue's readers. (Slice 3 caveat: a local-only "Who is this?"
        // correction is not yet dual-written to the backend, so this refresh re-reads the backend roster —
        // dual-writing corrections is a later slice; the hook stays so the refresh fires at the right time.)
        teachRelay.handler = { [weak self] in Task { await self?.refreshRoster() } }
        camera.delegate = self
        // Mirror the camera's switching flag into our @Published so the flip button can disable while a
        // switch is in flight (issue #4). The callback is delivered on the main thread by CameraSession.
        camera.onSwitchingChanged = { [weak self] value in self?.isSwitching = value }
        // MICROPHONE FAILURES, loud (workline AN4). The camera's mic attach is async, so it cannot report through
        // `setMicrophoneEnabled`'s return value, and a mic-on clip that sealed without sound is only known after the
        // fact, from the recorder. Both arrive here as ready-to-show sentences. They take the MICROPHONE title, not
        // "Capture failed": the loudest of them is about a video that saved perfectly and is sitting in the pocket
        // right now, and telling someone they lost a clip they still have is its own kind of wrong.
        // Delivered on the main thread by CameraSession.
        camera.onMicrophoneGraphFailed = { [weak self] message in
            guard let self else { return }
            self.lastError = message
            self.lastErrorTitle = Self.microphoneTitle
        }
        // A28 — the camera died and the net brought it back. Shown, never swallowed: a silent restart would hide
        // the very defect the runtime-fault observer exists to surface. Delivered on main by CameraSession.
        camera.onCameraRestartedAfterFault = { [weak self] message in
            guard let self else { return }
            self.lastError = message
            self.lastErrorTitle = Self.cameraRestartedTitle
        }
        // Format Better/Best availability (no silent downgrade). Delivered on main by CameraSession.
        camera.onVideoQualityAvailabilityChanged = { [weak self] better, best in
            DispatchQueue.main.async {
                guard let self else { return }
                self.formatSettings.videoBetterAvailable = better
                self.formatSettings.videoBestAvailable = best
            }
        }
        // Max still pixel count → photo quality MB labels (Standard/High HEIF estimates).
        camera.onPhotoQualityPixelCountChanged = { [weak self] pixelCount in
            DispatchQueue.main.async {
                guard let self else { return }
                self.formatSettings.photoQualityPixelCount = pixelCount
                self.objectWillChange.send()
            }
        }
        // Forward Format @Published changes onto this model so ViewfinderView (observing the model)
        // redraws masks / Format chips without a second ObservableObject.
        formatSettings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &formatSettingsCancellables)
        // Seed Format onto the session (photo defaults until the user opens Video).
        syncCaptureFormatToSession()
        // Mirror the camera's live orientation-diagnosis readout into our @Published so the gated viewfinder
        // overlay can render it (item 5). Delivered on the main thread by CameraSession, throttled to a pairing
        // change; empty unless diagnostics are on.
        camera.onOrientationDiagnostic = { [weak self] readout in self?.orientationDiagnostic = readout }
        // Variant G zoom: bind engine ↔ hardware. Capture-mode switches do NOT reset factor (shared session).
        // Instant for drag/pinch; ramp for double-tap optical jumps. On device change (flip / recovery),
        // re-adopt optical stops and clamp the live factor into the new range — do not snap to the
        // hardware's default 1× (preserves framing across flip when the new lens can still reach it).
        zoom.applyToHardware = { [weak self] factor, animated in
            if animated {
                self?.camera.rampVideoZoomFactor(factor)
            } else {
                self?.camera.setVideoZoomFactor(factor)
            }
        }
        // Light tick when drag/pinch crosses or lands on an optical stop (debounced in ZoomMath).
        zoom.fireOpticalStopHaptic = {
            Haptics.tap()
        }
        camera.onZoomHardwareChanged = { [weak self] caps, deviceFactor in
            // `deviceFactor` is raw `videoZoomFactor`; ZoomController converts via display multiplier.
            self?.zoom.adoptCapabilities(caps, deviceFactor: deviceFactor)
        }
        // Tap-to-focus / EV / AE-AF Lock — bind engine ↔ hardware. Flip clears via `flipCamera()`.
        focus.applyPointOfInterest = { [weak self] point in
            self?.camera.setFocusAndExposurePointOfInterest(point)
        }
        focus.applyExposureBias = { [weak self] bias in
            self?.camera.setExposureTargetBias(bias)
        }
        focus.applyLock = { [weak self] in
            self?.camera.lockFocusAndExposure()
        }
        focus.applyUnlockContinuous = { [weak self] in
            self?.camera.unlockFocusAndExposureToContinuous()
        }
        // Low-frequency bean-hide signal for RingNavShell (not per-frame).
        focus.onChromeVisibilityChanged = { [weak self] visible in
            DispatchQueue.main.async {
                guard let self, self.focusChromeActive != visible else { return }
                self.focusChromeActive = visible
            }
        }
        // Seed the recognition roster from the decrypted backend roster (Slice 3) off the init path. On a
        // cold launch the auth session + crypto are bootstrapped asynchronously (MyClickApp's launch task),
        // so this first fetch may land fail-closed (empty + banner) until that completes and a foreground /
        // sign-in trigger re-fetches; that is the correct fail-closed behaviour, never a local-roster read.
        Task { await refreshRoster() }
        startObservingOrientation()
        // Reflect the persistent Light Table count on the viewfinder pill from launch, and keep it live
        // as the table changes (keep / shred / develop): the pocket is the source of truth, not the
        // in-memory tray. Forward the session's changes so the observing view re-renders.
        // X38 — NEVER sync `load()` / `loadAll()` on the main actor (decrypts every thumbnail). Launch
        // load is async; badge fills in when the detached decrypt finishes. Bean-tap open must not pay
        // for a main-thread pocket decode on the same turn as first paint.
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.lightTable?.loadFromPocketAsync()
            // LAUNCH DRAIN (video/Live-Photo spine): any `.rendering` video left by a previous run (its original
            // movie is intact in the pocket; its render was never produced) is re-enqueued so the background
            // worker finishes it. Runs AFTER the async pocket load so the `.rendering` set is populated.
            //
            // A69/A13 — `rendersOwedOnLaunch`, NOT every `.rendering` frame. A clip that already ended in a
            // recorded failure is left alone: re-running it is a full Pass-1 recognition sweep spent arriving at
            // the same failure, and before the failure was written down that happened on every cold start
            // forever. The photographer's own Retry is the way back for a first failure; this is the automatic
            // one, and the automatic one has to stop.
            if let pending = self.lightTable?.rendersOwedOnLaunch, !pending.isEmpty {
                self.videoRenderWorker?.enqueue(pending)
            }
            // A91 — and the journaled RE-development asks ("Render again" a process death interrupted): the
            // sealed original + sealed timeline are intact, so the worker's pump takes the timelineOverride
            // re-render path exactly as it does for a live ask. Recorded failures are already excluded, the
            // same A69/A13 subtraction the first-render drain makes — never an automatic re-run of a failure.
            if let owedReRenders = self.lightTable?.reRendersOwedOnLaunch, !owedReRenders.isEmpty {
                self.videoRenderWorker?.enqueue(owedReRenders)
            }
        }
        // THE RELAY, and the reason `ViewfinderModel` is NOT silent while the Light Table is up (AF99c
        // follow-on finding). `pausePreviewPublishing()` + `stop()` on Light Table open silence the CAMERA
        // path — `publishPreviewFrame` early-returns, so nothing per-frame publishes. This line is not on
        // that path: it funnels `LightTableSession`'s ENTIRE published surface (~22 properties, including
        // `renderProgress` and `renderFrameCounts`, which tick per rendered video frame while a video
        // render is in flight) straight onto this model's `objectWillChange` — and therefore onto every
        // observer of this model, including the whole ring shell. `ShellRenderProbe` cannot see through it
        // either: a relayed publish is attributed to "ViewfinderModel", because that is genuinely which
        // object fired. So a Light-Table-surface reading that blames ViewfinderModel may be THIS, not the
        // camera. Left in place deliberately — the observing view does need to re-render as the table
        // changes — but it is the next thing to look at if the stutter persists on the Light Table.
        lightTableObserver = lightTable?.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        #if DEBUG
        // Start the session memory watchdog at launch (wave-suspend-detect — the measurement instrument).
        // A ~0.5s sampler that tracks the peak `phys_footprint` and persists it so the value survives a Jetsam
        // kill. NOT "cheap", as this comment claimed: its periodic write walks the whole VM map and encodes
        // JSON. It is affordable because it ticks on its own serial `.utility` queue, never on main — starting
        // it from here costs main only the `start()` call itself. DEBUG-only; surfaced read-only in
        // Settings > Developer. Idempotent `start()`.
        MemoryWatchdog.shared.start()
        #endif
    }

    /// The on-disk directory backing the encrypted pocket (`.../pocket`). Surfaced so a co-located marker — the
    /// Mode B import resume checkpoint (ADR-0026) — can live beside the pocket it tracks. A nil only if
    /// Application Support can't be resolved (never, in practice).
    private static func pocketDirectory() -> URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory,
                                                      in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        return base.appendingPathComponent("pocket", isDirectory: true)
    }

    /// Build the encrypted pocket store under Application Support (`.../pocket`), keyed by the
    /// device-bound Keychain store key. Application Support is excluded from the user's document space
    /// and the per-file encryption + non-synchronizable key keep the originals off iCloud and backups.
    private static func makePocketStore() throws -> EncryptedPocketStore {
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                               in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("pocket", isDirectory: true)
        return try EncryptedPocketStore(directory: dir, keyProvider: Self.pocketKeyProvider())
    }

    /// The pocket key source. Keychain on device; a deterministic in-process key on the iOS Simulator
    /// outside XCTest, so the Light Table rigs actually render there instead of silently disabling the
    /// pocket on a -34018 Keychain failure. Compiled out of device/release builds (issue #272).
    private static func pocketKeyProvider() -> StoreKeyProviding {
        #if targetEnvironment(simulator)
        if SimulatorDevStoreKeys.isActive {
            return InMemoryStoreKeyProvider(key: SimulatorDevStoreKeys.pocket)
        }
        #endif
        return KeychainStoreKeyProvider()
    }

    /// AUTH-GATE SUSPENSION. True while the root sign-in gate covers the camera. Written ONLY by
    /// `MyClickApp`'s `session.isGateUp` observer, which is the single source of truth for the gate.
    ///
    /// WHY THIS EXISTS. Pausing preview PUBLISHING is not enough: `pausePreviewPublishing()` deliberately
    /// leaves AVFoundation running, so capture and the whole recognition pipeline keep working and only the
    /// display feed stops. Device-proven on an iPhone 12 mini (our MINIMUM supported device): with the gate
    /// up the app still climbed to the 2 GB per-process cap and was jetsam-killed (`per-process-limit`)
    /// within seconds, so a new user could not type an email address, let alone sign in. Silencing it needs
    /// the Light Table's full pattern — `pausePreviewPublishing()` THEN `stop()` — which `stop()` already
    /// does, and which also releases GPS. Recognition cannot work signed out anyway (no roster, no group
    /// key), so every frame decoded behind this gate is work whose result is discarded.
    ///
    /// WHY A FLAG AND NOT JUST A `stop()` CALL. The camera is started from `ViewfinderView.onAppear` and
    /// from scene-activation, and the viewfinder mounts UNDERNEATH the gate overlay — so a gate-driven
    /// `stop()` races a view-driven `start()` with no guaranteed ordering. The guard in `start()` makes the
    /// suspension authoritative no matter who calls what, or when.
    ///
    /// FAIL-SAFE DIRECTION. Only ever set true while the gate is genuinely up; the gate dismissing drives it
    /// back to false and restarts the camera. Nothing else writes it.
    private(set) var isSuspendedByAuthGate = false

    /// Suspend or resume the camera for the sign-in gate. Idempotent: a repeat call in the same direction
    /// does nothing, so it never restarts a running camera nor re-stops a stopped one.
    func setSuspendedByAuthGate(_ suspended: Bool) {
        guard isSuspendedByAuthGate != suspended else { return }
        isSuspendedByAuthGate = suspended
        if suspended {
            stop(route: .gate)      // pauses publishing, tears down AVFoundation, stops GPS
        } else {
            start(route: .gate)     // the guard below now passes, so this is an ordinary camera open
        }
    }

    /// Open the camera. `route` names the ENTRY PATH for the capture-side audio diagnostic only — nothing branches
    /// on it — because `CameraSession.start()` now restores the microphone posture as well as the video session,
    /// and a silent clip is far easier to reproduce when the run says which surface handed the camera back. The
    /// default is deliberately honest rather than a guess: a caller that never said reads as `unattributed`.
    func start(route: CameraSession.MicApplyRoute = .unattributed) {
        camera.noteMicApplyRoute(route)
        // Refuse to open the camera while the sign-in gate covers it (see `isSuspendedByAuthGate`). This is
        // the authoritative half of the suspension: `onAppear` and scene-activation both call `start()`
        // without knowing about the gate, and one of them WILL fire after the gate raises.
        guard !isSuspendedByAuthGate else { return }
        // RE-ARM THE CAMERA-STATE MESSAGE on every open. This is the half the old `cameraAccessDenied`
        // Bool never had: nothing but the alert's buttons ever cleared it, so a denial recorded once
        // outlived the grant that fixed it and would have pinned a "camera access is off" message over a
        // perfectly good live camera forever. Resetting here means the inline message is only ever as old
        // as the current camera open — the delegate re-sets `.denied` / `.noInput` within the same open if
        // the cause is still there, and the first frame flips it to `.running` if it is not.
        publishCameraState(.starting)
        // Re-source the recognition threshold on each camera open. In production this is the calibrated
        // `Matcher.defaultThreshold` constant (unchanged from build time); in developer builds it picks up
        // the live Settings > Developer slider override, so changing the slider and re-opening the camera
        // takes effect — exactly what the slider footer promises ("Applies on next camera open"). The
        // tiled detector's small-face floor (#130 / #51) is re-sourced on the same open via its matching
        // dev override.
        resumePreviewPublishing()
        rebuildPipelines(threshold: Self.currentThreshold(),
                         minFaceRatio: Self.currentMinFaceRatio())
        // Re-source the live-detection burst-suspend lever on each camera open (wave-suspend-detect). The
        // persisted toggle is the source of truth; the view also pushes live flips via
        // `setPauseDetectionDuringBurst` so an A/B flip applies without re-opening the camera.
        liveDetectionSuspend.setPauseEnabled(AppSettings.storedPauseDetectionDuringBurst())
        // Camera-less hosts (XCTest / SimRig) keep the old configure→start path: there is no real
        // permission dialog, and `hasInput` stays false by design. Device path mirrors Enrolment's
        // `powerOnCamera` — request access when undetermined, fail loud on denial, and never sit on
        // `.starting` forever when the session graph has no video input.
        if CameraSession.isHostedTest || SimRig.active {
            camera.configure(); camera.start()
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            beginAuthorizedCameraSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                self.onMain {
                    guard !self.isSuspendedByAuthGate else { return }
                    if granted {
                        self.beginAuthorizedCameraSession()
                    } else {
                        self.publishCameraState(.denied)
                        self.livePreview.clearDisplayFrame()
                    }
                }
            }
        case .denied, .restricted:
            onMain {
                self.publishCameraState(.denied)
                self.livePreview.clearDisplayFrame()
            }
        @unknown default:
            onMain {
                self.publishCameraState(.denied)
                self.livePreview.clearDisplayFrame()
            }
        }
    }

    /// Configure + start after camera access is known-granted. If the one-shot session graph previously
    /// failed to attach an input (`CameraSession.configure` is idempotent for outputs), re-surface
    /// `.noInput` instead of leaving the fail-closed spinner up forever with shutter chrome.
    private func beginAuthorizedCameraSession() {
        camera.configure()
        camera.start()
        // Re-apply Format after the session graph exists (preset / fps / photo ceiling).
        syncCaptureFormatToSession()
        if !camera.hasInput {
            onMain {
                self.publishCameraState(.noInput)
                self.livePreview.clearDisplayFrame()
            }
        }
    }

    /// The ONE writer of `cameraState`. Two jobs, both load-bearing:
    ///
    /// 1. MAIN-THREAD SAFETY. This model is deliberately not `@MainActor` (frames arrive on the camera
    ///    queue), but `cameraState` is `@Published`, so every write must land on main. Callers reach here
    ///    from the view lifecycle (main) AND from the camera delegate (background), so the hop is decided
    ///    here rather than remembered at four call sites. The `isMainThread` fast path keeps the common
    ///    case synchronous — which is also what lets a test assert `start()`'s reset without awaiting.
    ///
    /// 2. SAME-VALUE SUPPRESSION. `@Published` fires on assignment, not on change, and the `.running`
    ///    assert below runs on EVERY delivered frame. An unguarded write there would invalidate every
    ///    observer of this model 18 times a second — reintroducing by the back door exactly the
    ///    whole-shell repaint storm AF99c was measured and fixed for. The state genuinely changes about
    ///    once per camera open, and that is how often observers hear about it.
    private func publishCameraState(_ new: CameraAccessState) {
        onMain { if self.cameraState != new { self.cameraState = new } }
    }

    /// Run main-actor work, SYNCHRONOUSLY when the caller is already on the main thread. The synchronous
    /// path is not just an optimisation: it is what lets `start()`'s reset and the input-failure delegate
    /// be asserted in a test without pumping a runloop, and it keeps `publishCameraState` cheap enough to
    /// sit on the per-frame path.
    private func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { @MainActor in work() }
        }
    }

    /// X38 — cheap MainActor-safe gate: stop feeding the `livePreview` store without tearing down
    /// AVFoundation yet (full `stop()` stays deferred past stub paint).
    func pausePreviewPublishing() {
        previewPublishLock.lock()
        previewPublishingEnabled = false
        previewPublishLock.unlock()
    }

    func resumePreviewPublishing() {
        previewPublishLock.lock()
        previewPublishingEnabled = true
        previewPublishLock.unlock()
    }

    private var isPreviewPublishingEnabled: Bool {
        previewPublishLock.lock()
        defer { previewPublishLock.unlock() }
        return previewPublishingEnabled
    }

    /// Close the camera. `route` names the ENTRY PATH for the capture-side audio diagnostic only — see `start`.
    func stop(route: CameraSession.MicApplyRoute = .unattributed) {
        camera.noteMicApplyRoute(route)
        pausePreviewPublishing()
        camera.stop()
        // Obscure-cost probe: final flush of any partial measurement window now that the camera is no
        // longer producing frames (every path that stops the camera routes through here). A no-op when
        // the probe never armed; formatting/IO happens off this thread inside the probe.
        #if DEBUG || MYCLICK_DEVELOPER
        ObscureCostProbe.shared.noteCameraStopped()
        #endif
        // Stop sampling GPS the instant the camera is no longer the active recognition surface (spec
        // §5.2). Without this, foreground location kept sampling after the camera screen disappeared.
        // Idempotent: a no-op if updates were never started (the all-unrestricted user).
        location.stopUpdating()
        // Clear the recompute-on-fix edge (#455) so no late fix re-scopes after the camera is gone.
        location.onCoordinateUpdate = nil
        // COLD-START SELF-HEAL: the camera is no longer the recognition surface (true scene-background
        // teardown; every path that stops the camera routes through here: scene backgrounding, Light Table
        // open, and the sign-in gate), so tear down any in-flight cold-start retry chain. A
        // retry off the surface is pointless and would needlessly wake the app; returning to `.active`
        // re-runs `start()` + an event-driven `refreshRoster()`, which re-arms the chain with a full budget.
        // `retryLock`-guarded so this is safe whatever thread `stop()` is called on.
        retryLock.lock()
        recognitionSurfaceActive = false
        let pending = rosterRetryTask
        rosterRetryTask = nil
        rosterRetryAttempt = 0
        retryLock.unlock()
        pending?.cancel()
    }

    /// Stop foreground location sampling without tearing down the camera session — used on a scene-phase
    /// move out of `.active` (background / inactive), where the camera stays configured but is no longer
    /// the active recognition surface (spec §5.2). Returning to `.active` re-arms it via `refreshRoster`.
    /// Idempotent (a no-op if updates were never started).
    func stopLocationUpdates() {
        location.stopUpdating()
        // Clear the recompute-on-fix edge (#455); the return to `.active` re-arms it via `refreshRoster`.
        location.onCoordinateUpdate = nil
    }

    /// Push a live flip of the burst-suspend lever from the Settings toggle (wave-suspend-detect), so an
    /// A/B flip applies immediately without re-opening the camera. The view binds this to
    /// `AppSettings.pauseDetectionDuringBurst` (seed on appear + on every change). The camera-open
    /// re-source in `start()` covers the cold-launch case; this covers a flip while the camera is live.
    func setPauseDetectionDuringBurst(_ enabled: Bool) {
        liveDetectionSuspend.setPauseEnabled(enabled)
    }

    /// Builds the live-viewfinder `FrameProcessor` and the still `CapturePipeline` from one shared
    /// `DefaultRecognitionPipeline` at the given threshold. Constructing the pipeline is cheap — the
    /// MobileFaceNet model is a lazily-loaded singleton (`FaceEmbedder` -> `MobileFaceNetEmbedder.shared`),
    /// so this only swaps the matcher's threshold value; no model reload. The obscurers (live = fast
    /// feathered-ellipse, capture = the still path) are unchanged regardless of threshold. Nonisolated:
    /// nothing here touches actor-isolated state (the `CapturePipeline` actor's init is nonisolated), so
    /// it can run from `start()` on whatever thread `.onAppear` delivers.
    private static func buildPipelines(threshold: Double, minFaceRatio: Double) -> (FrameProcessor, CapturePipeline) {
        let pipeline = DefaultRecognitionPipeline(threshold: threshold)
        let processor = FrameProcessor(pipeline: pipeline, obscurer: EllipseObscurer(),
                                       liveStyle: AppSettings.storedObscureStyle())
        // STILL (capture) path only. The recall lever lands here and NOT on the live viewfinder's
        // `FrameProcessor` (which stays the fast single-pass path): the tiled first pass uses the
        // (dev-tunable) small-face floor `minFaceRatio` (#130 / #51).
        let capture = CapturePipeline(
            processor: CaptureProcessor(detector: TiledFaceDetector(minFaceRatioInTile: minFaceRatio),
                                        pipeline: pipeline))
        return (processor, capture)
    }

    /// Re-source the recognition pipelines at a (possibly) new threshold. Called on camera open so a
    /// developer override applies on the next open / next capture. Only the threshold VALUE changes —
    /// the recognition decision logic in `Matcher`/`RecognitionEngine` is untouched. Written under
    /// `pipelineLock` because the frame callback reads these on the camera queue. Nonisolated: the write
    /// is serialised by the lock, not by the main actor, so it is safe to call from `start()`.
    private func rebuildPipelines(threshold: Double, minFaceRatio: Double) {
        let built = Self.buildPipelines(threshold: threshold, minFaceRatio: minFaceRatio)
        pipelineLock.lock(); (self.processor, self.capturePipeline) = built; pipelineLock.unlock()
    }

    /// Lock-guarded snapshots of the current pipelines, for the readers that run off the main thread
    /// (the frame callback on the camera queue; the capture task). A struct copy under the lock, used
    /// outside it — so a concurrent `rebuildPipelines` swap can never tear the reference.
    private func currentProcessor() -> FrameProcessor {
        pipelineLock.lock(); defer { pipelineLock.unlock() }; return processor
    }
    private func currentCapturePipeline() -> CapturePipeline {
        pipelineLock.lock(); defer { pipelineLock.unlock() }; return capturePipeline
    }

    /// The recognition match threshold the pipeline should use right now, read at camera-open time (and
    /// LIVE at render time by the video closure below — never captured as a value). Resolution lives in
    /// `AppSettings.operatingMatchThreshold` — the ONE flag-branch site (DUPC-7): dev flag present, the
    /// persisted Settings > Developer slider override; absent, the calibrated
    /// `RecognitionConfig.default.matchThreshold` constant unconditionally.
    private static func currentThreshold() -> Double {
        AppSettings.operatingMatchThreshold()
    }

    /// AF87 / R1 — the PRODUCTION binding of the video render worker's threshold provider to the live still-path
    /// operating point (`currentThreshold()` → `effectiveMatchThreshold`). Extracted from `init` so a unit test can
    /// exercise the REAL wiring — the exact `{ currentThreshold() }` closure the app installs, not an injected stub —
    /// and prove the worker's resolved threshold tracks the live cut-off. A refactor that re-pins the video engine to
    /// a compile-time constant (the AF87 regression) changes this body and fails `VideoRenderWorkerThresholdParityTests`.
    static func bindVideoThreshold(to worker: VideoRenderWorker) {
        worker.setThresholdProvider { currentThreshold() }
    }

    /// The still path's tiled-detector `minFaceRatioInTile` floor to use right now (#130 / closing #51).
    /// Production: the calibrated `TiledFaceDetector.defaultMinFaceRatioInTile` (0.06) via
    /// `RecognitionConfig`. Developer builds: the live Settings > Developer slider override, read at
    /// camera-open time. The override branch is gated on MYCLICK_DEVELOPER, which ships in Release (ADR-0047),
    /// so it is present in the public build but only reachable via the runtime-hidden Developer slider; absent
    /// the flag the branch drops and the constant is used unconditionally. Symmetric to `currentThreshold()`.
    private static func currentMinFaceRatio() -> Double {
        #if MYCLICK_DEVELOPER
        return AppSettings.storedEffectiveMinFaceRatio()
        #else
        return RecognitionConfig.default.minFaceRatioInTile
        #endif
    }

    // MARK: Interface-orientation signal (shutter anchor only)
    //
    // Model B orientation refactor: the app's UI AUTO-ROTATES (plain SwiftUI `WindowGroup`, landscape
    // enabled in project.yml, NO orientation lock anywhere), so iOS already keeps chrome glyphs upright.
    // There is NO glyph counter-rotation. This signal feeds ONLY the shutter physical-bottom anchor (the
    // cluster must hug the device home-indicator edge regardless of how the auto-rotated layout flows;
    // the camera buffer orientation is resolved separately, off the same physical orientation, in
    // `CameraSession`).

    private var orientationObserver: NSObjectProtocol?

    /// Pure mapping from a device orientation to the physical interface orientation. `.faceUp`/`.faceDown`/
    /// `.unknown`/`.portraitUpsideDown` return nil so the caller KEEPS the previous value (no flip-flop
    /// when the phone is laid flat, and upside-down is not a supported interface orientation —
    /// `UISupportedInterfaceOrientations` is Portrait + LandscapeLeft + LandscapeRight, NOT
    /// PortraitUpsideDown). This is the EARLY-LAUNCH fallback only; the window scene's interface
    /// orientation is the primary source.
    static func physicalOrientation(for orientation: UIDeviceOrientation) -> ViewfinderPhysicalOrientation? {
        switch orientation {
        case .portrait:       return .portrait
        // UIKit inverts device<->interface for landscape
        // (`UIDeviceOrientation.landscapeLeft == UIInterfaceOrientation.landscapeRight`), so map the raw
        // accelerometer reading through that inversion to land on the interface-true value.
        case .landscapeLeft:  return .landscapeRight
        case .landscapeRight: return .landscapeLeft
        default:              return nil             // faceUp/faceDown/unknown/portraitUpsideDown: keep previous
        }
    }

    /// Pure mapping from the WINDOW SCENE'S INTERFACE orientation (the reliable signal that actually
    /// rotated the UI) to the physical-orientation enum. This is the primary driver — the raw
    /// accelerometer (`physicalOrientation(for: UIDeviceOrientation)`) goes faceUp/faceDown/unknown when
    /// the phone is held at a downward/upward tilt (the normal camera posture), which froze the old glyphs
    /// sideways in landscape; the interface orientation does not. `.unknown` / `.portraitUpsideDown`
    /// return nil so the caller KEEPS the previous value (no flip-flop).
    static func physicalOrientation(forInterface io: UIInterfaceOrientation) -> ViewfinderPhysicalOrientation? {
        switch io {
        case .portrait:       return .portrait
        case .landscapeLeft:  return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default:              return nil             // unknown/portraitUpsideDown: keep previous
        }
    }

    /// Recompute `physicalOrientation` from the reliable UI signal. Resolves the foreground-active window
    /// scene's `interfaceOrientation` (the value that actually rotated the chrome) and maps it through
    /// `physicalOrientation(forInterface:)`. Falls back to the raw device orientation ONLY when no active
    /// window scene is found (e.g. very early launch). If BOTH resolve to nil, KEEPS the previous value so
    /// the shutter anchor never flip-flops. Call on the main thread (it touches the @Published value).
    func refreshPhysicalOrientation() {
        // A37 — ORIENTATION IS HELD FOR THE DURATION OF A VIDEO RECORDING (Carl's call, 2026-07-31).
        //
        // Rotating mid-clip never worked: `uprightOrientation` is frozen at `recorder.start` and passed in ONCE,
        // in both the old and the new capture code. What CHANGED is the cost of ever supporting it. Since A26,
        // rotation travels as a single FILE-LEVEL transform, and a movie track carries exactly one preferred
        // transform — so a clip whose orientation changes partway literally cannot be expressed that way.
        // Supporting it would mean baking orientation per frame again (giving back the frame-rate win that
        // change bought) or splitting the recording into segments. So the chrome no longer rotates either, and
        // the user is TOLD, because a control that quietly stops responding is a silent fallback.
        //
        // WHAT HOLDS THE CHROME IS THE MASK, NOT THIS BRANCH. `OrientationGate.mask` is narrowed to the clip's
        // single orientation by `RingNavShell.applyOrientationGate` for as long as `recordingOrientation` is
        // set, and iOS simply never offers the scene another orientation to rotate into. Build 2358 asserted
        // that freezing THIS value was the hold; it is not, and never was — this feeds only the shutter
        // cluster's physical-bottom anchor. Freezing it alone left the chrome rotating with the cluster pinned
        // to the wrong edge, which is worse than doing nothing.
        //
        // The branch still earns its place twice over. It keeps the anchor consistent with the PINNED interface
        // (the no-active-scene device fallback below would otherwise drift it), and it is where the notice is
        // raised — from the RAW DEVICE, which is the only signal that can still move. Comparing interface
        // orientations here could never fire: under a pinned interface the resolved value is the frozen value
        // by construction.
        if recordingOrientation != nil {
            if Self.rotationHeldNoticeShouldFire(rawDevice: UIDevice.current.orientation,
                                                 held: recordingOrientation) {
                noteRotationHeldDuringRecording()
            }
            return
        }
        let interfaceOrientation = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .interfaceOrientation
        if let io = interfaceOrientation, let resolved = Self.physicalOrientation(forInterface: io) {
            physicalOrientation = resolved
        } else if let resolved = Self.physicalOrientation(for: UIDevice.current.orientation) {
            // No active window scene yet — fall back to the accelerometer's last meaningful reading.
            physicalOrientation = resolved
        }
        // Both nil: keep the previous value (no flip-flop).
    }

    /// A37 — should the held-rotation notice fire? Pure, so the one decision that tells the user why nothing
    /// turned is testable rather than buried behind `UIApplication`.
    ///
    /// IT MUST COMPARE THE RAW DEVICE, and that is the entire lesson of build 2358. While a clip is rolling the
    /// mask pins the INTERFACE, so any interface-derived reading is the held value by construction and a notice
    /// keyed off one can never fire. The accelerometer is the only signal left that still moves.
    ///
    /// `physicalOrientation(for:)` returns nil for faceUp/faceDown/unknown/upside-down, and nil does NOT fire:
    /// laying the phone flat is not "the user turned it and we refused", so it earns no explanation.
    static func rotationHeldNoticeShouldFire(rawDevice: UIDeviceOrientation,
                                             held: ViewfinderPhysicalOrientation?) -> Bool {
        guard let held else { return false }              // not holding: nothing to explain
        guard let turned = Self.physicalOrientation(for: rawDevice) else { return false }
        return turned != held
    }

    /// Raise the transient "rotation is held" line on the recording HUD, and drop it again a few seconds later.
    /// Transient rather than permanent: it answers the question the user just asked by turning the phone, and a
    /// banner that never leaves becomes furniture nobody reads.
    private func noteRotationHeldDuringRecording() {
        rotationHeldDuringRecording = true
        rotationHeldNoticeTask?.cancel()
        rotationHeldNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.rotationHeldDuringRecording = false
        }
    }

    private func startObservingOrientation() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        // Seed from the reliable UI signal so we start correct even if no notification fires.
        refreshPhysicalOrientation()
        orientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // queue: .main guarantees this runs on the main thread, where @Published lives. We read the
            // window scene's interface orientation (not the raw accelerometer) so a downward/upward tilt
            // can't freeze the shutter anchor in landscape.
            self.refreshPhysicalOrientation()
        }
    }

    deinit {
        if let orientationObserver { NotificationCenter.default.removeObserver(orientationObserver) }
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    /// Flip between the rear (photograph others) and front (selfie) cameras.
    /// Clears tap-to-focus chrome, AE/AF Lock, and EV bias (spec: flip resets focus state).
    /// Mid-countdown flip cancels the countdown and keeps the armed delay (self-timer §8).
    @MainActor
    func flipCamera() {
        cancelSelfTimerCountdown()
        focus.clearForFlip()
        camera.switchCamera()
    }

    // MARK: - Camera Format (aspect + quality) session hooks

    /// Push the active Format snapshot onto `CameraSession`. No-ops mid Video recording (session graph
    /// stays frozen; desired values remain in `formatSettings` for the next idle apply). Call after Format
    /// sheet chip taps and whenever capture mode changes.
    func syncCaptureFormatToSession() {
        let locked = CaptureFormatSettings.isLocked(
            captureMode: captureMode, isRecordingVideo: isRecordingVideo)
        let config = CaptureFormatSessionConfig(
            mode: captureMode,
            aspect: formatSettings.aspect(for: captureMode),
            photoQuality: formatSettings.photoQuality,
            videoQuality: formatSettings.videoQuality)
        _ = camera.applyCaptureFormat(config, allowReconfigure: !locked)
    }

    /// Whether the Format sheet must treat chips as non-interactive (Video recording lock).
    var isCaptureFormatLocked: Bool {
        CaptureFormatSettings.isLocked(captureMode: captureMode, isRecordingVideo: isRecordingVideo)
    }

    // MARK: - Self-timer (viewfinder FT)

    /// Selects a delay from the Timer L2 row. Ignored while a countdown is already running.
    @MainActor
    func setSelfTimerDelay(_ delay: SelfTimerDelay) {
        guard !isSelfTimerCountingDown else { return }
        selfTimerDelay = delay
    }

    /// A72 (repaired) — the app is back in the foreground: restart any clip iOS parked while it was away.
    ///
    /// A thin forward to `LightTableSession.resumeRendersPausedForBackground()`, for the same reason
    /// `requestReRender` and `cancelRender` are late-bound closures rather than direct reaches: the scene-phase
    /// hook lives on the view, the state lives on the session, and the view talks to this model. A no-op when
    /// nothing was parked, and when there is no pocket at all.
    @MainActor
    func resumeRendersPausedForBackground() {
        lightTable?.resumeRendersPausedForBackground()
    }

    /// Cancels an in-flight countdown without capturing. Armed delay is unchanged.
    @MainActor
    func cancelSelfTimerCountdown() {
        selfTimerTickWorkItem?.cancel()
        selfTimerTickWorkItem = nil
        isSelfTimerCountingDown = false
        selfTimerCountdownRemaining = 0
    }

    /// Advances the countdown by one second. At 0, runs the mode's shutter action once and resets
    /// delay to `.off`. Scheduled by the 1s work item; tests call this directly (no wall-clock wait).
    @MainActor
    func advanceSelfTimerCountdown() {
        guard isSelfTimerCountingDown else { return }
        let next = selfTimerCountdownRemaining - 1
        if next > 0 {
            selfTimerCountdownRemaining = next
            scheduleSelfTimerTick()
            return
        }
        selfTimerTickWorkItem?.cancel()
        selfTimerTickWorkItem = nil
        isSelfTimerCountingDown = false
        selfTimerCountdownRemaining = 0
        performShutterAction(
            CaptureModeRouting.shutterAction(forModeRawValue: captureMode.rawValue))
        selfTimerDelay = .off
    }

    @MainActor
    private func beginSelfTimerCountdown() {
        let seconds = selfTimerDelay.seconds
        guard seconds > 0 else { return }
        selfTimerChromeCollapseEpoch &+= 1
        isSelfTimerCountingDown = true
        selfTimerCountdownRemaining = seconds
        scheduleSelfTimerTick()
    }

    @MainActor
    private func scheduleSelfTimerTick() {
        selfTimerTickWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.advanceSelfTimerCountdown()
            }
        }
        selfTimerTickWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }

    @MainActor
    private func performShutterAction(_ action: CaptureShutterAction) {
        switch action {
        case .takeStill:
            shutter()
        case .toggleVideoRecording:
            if isRecordingVideo {
                stopVideoRecording()
            } else {
                recordVideo()
            }
        case .captureLivePhoto:
            captureLivePhoto()
        }
    }

    // MARK: - Launch-reconcile media gate (AN5 / OCD61, PROTOCOL §8.4)

    /// Open or close the media gate. Closing it (blocked == true) also snaps `captureMode` back to Photo if
    /// Video or Live is selected, so the shutter is never pointed at a paused pipeline; the pill separately
    /// renders Video + Live disabled. Opening it (a successful retry/reset) re-enables both — the user picks
    /// the mode again themselves, we don't silently restore a mode they never chose this session.
    @MainActor
    func setCaptureReconcileBlocked(_ blocked: Bool) {
        guard captureReconcileBlocked != blocked else { return }
        captureReconcileBlocked = blocked
        if blocked && captureMode != .photo { captureMode = .photo }
    }

    /// Retry §8.4 launch reconciliation (the banner's "Try again"). Re-runs `reconcile()` on the shared
    /// journal off the main thread; success OPENS the gate (Video + Live return), failure keeps it closed and
    /// stays loud. Returns the verdict so the caller can settle its in-flight state. Never throws — the gate
    /// state IS the honest signal.
    @MainActor
    @discardableResult
    func retryCaptureReconcile() async -> Bool {
        let ok = await runScratchReconcile(reset: false)
        setCaptureReconcileBlocked(!ok)
        return ok
    }

    /// Support recovery (the banner's guarded "Reset"): forcibly reset the capture-scratch journal, then
    /// reconcile. For the rare stuck state where an unreadable / corrupt journal keeps `retryCaptureReconcile`
    /// failing. Destructive in the safe direction — every scratch file is an unobscured clear movie whose only
    /// correct fate is unlink — which is why the UI confirms before calling this. Success opens the gate.
    @MainActor
    @discardableResult
    func resetCaptureJournal() async -> Bool {
        let ok = await runScratchReconcile(reset: true)
        setCaptureReconcileBlocked(!ok)
        return ok
    }

    /// Run the journal's `reconcile()` (or `reset()`) off the main thread and report success. The journal is
    /// `@unchecked Sendable` (an internal `NSLock` serialises its file I/O), so a detached task is safe and
    /// keeps the file work off the UI. A throw is the failure signal — reported as `false`, never swallowed
    /// into a silent success.
    private func runScratchReconcile(reset: Bool) async -> Bool {
        let journal = scratchJournal
        return await Task.detached {
            do {
                if reset { _ = try journal.reset() } else { _ = try journal.reconcile() }
                return true
            } catch {
                return false
            }
        }.value
    }

    // MARK: - Video / Live Photo capture (mode-routed via #666 + #669)
    //
    // Capture mode lives on `captureMode` (Photo / Video / Live). Photo → still. Video → start/stop
    // recording. Live → single-press ~1.5 s clip that auto-stops and seals as isLivePhoto
    // (PROTOCOL §8.13 / #669). Live is NOT Video-with-a-label.
    // SIM-SAFE: `CameraSession.startVideoRecording` no-ops on the Simulator (no camera);
    // the synthetic-clip test exercises the render worker instead.

    /// Mode-aware shutter press (Photo / Video / Live). Prefer this over calling `shutter()` / `recordVideo()`
    /// directly from chrome so Live never falls through to Video start/stop.
    ///
    /// Self-timer gate: Video stop while recording ignores the timer; otherwise an armed delay starts
    /// a countdown (shutter mid-countdown is inert). On countdown 0 the same action path runs once.
    @MainActor
    func shutterPressed() {
        let action = CaptureModeRouting.shutterAction(forModeRawValue: captureMode.rawValue)
        if SelfTimerShutterGate.ignoresTimer(isRecordingVideo: isRecordingVideo, action: action) {
            performShutterAction(action)
            return
        }
        if isSelfTimerCountingDown {
            return
        }
        if SelfTimerShutterGate.shouldStartCountdown(
            delay: selfTimerDelay, isCountingDown: isSelfTimerCountingDown) {
            beginSelfTimerCountdown()
            return
        }
        performShutterAction(action)
    }

    /// Live Photo capture (#669): take a REAL full-resolution still at the press, then start the ~1.5 s
    /// paired clip, auto-stopping after `CaptureModeRouting.livePhotoDuration`. A second press while
    /// recording stops early.
    ///
    /// ORDER IS DELIBERATE — still first, recorder second. PROTOCOL §8.21 defines the baseline as "captures
    /// the full-resolution still at the shutter press" with the movie beginning "at or after that press", so
    /// triggering the photo output first and the recorder immediately after is exactly the specified shape.
    /// Zero-shutter-lag (`CameraSession.configureResponsiveCapture`) means the still is pulled from the
    /// rolling buffer at the press instant regardless of when `capturePhoto` is serviced, so the pair stays
    /// temporally honest. Taking the still first also keeps iOS's own shutter sound ahead of the clip rather
    /// than inside it.
    ///
    /// WHY THIS IS SAFE ALONGSIDE THE RECORDER (the corrected comment). This used to seal
    /// `livePreview.displayImage` — the obscured, preview-sized frame — on the stated grounds that
    /// `capturePhoto` must not be called while the `AVAssetWriter` recorder is live. That was an untested
    /// assumption, and it contradicted three things at once: `EncryptedPocketStore.setLivePhotoShutterStill`
    /// documents this slot as "the full-resolution UNOBSCURED shutter still", the persisted field is named
    /// `keyPhotoIsFullResShutter`, and PROTOCOL §8.18 calls the default key photo the full-resolution shutter
    /// frame. Apple's own `AVCapturePhotoOutput.h` names the conflict precisely: "Simultaneous Live Photo
    /// capture and MovieFileOutput capture is not supported... Note that simultaneous Live Photo capture and
    /// AVCaptureVideoDataOutput is supported." This session has NO `AVCaptureMovieFileOutput` at all (it
    /// cannot coexist with our `AVCaptureVideoDataOutput` — `CameraSession.configure`); the recorder is an
    /// `AVAssetWriter` fed from that data output, outside the session graph. UNMEASURED RESIDUAL, stated
    /// honestly: the photo output's ISP work overlaps the first ~100-200 ms of the clip and may cost frames
    /// there. Nobody has measured it on device.
    ///
    /// The still is held COMPRESSED and decoded once at seal time (`processVideoCapture`) — decoding a
    /// full-res frame here would hitch the capture it is supposed to be part of.
    ///
    /// Live mirrors Photo's press-instant blink and haptic, but not Video's elapsed/stop chrome. The paired
    /// movie starts at press; X11 pre-roll is deliberately outside this baseline.
    /// Fail-closed: if already recording, stop instead of stacking a second clip.
    @MainActor
    func captureLivePhoto() {
        guard captureMode == .live else { return }
        if isRecordingVideo {
            stopVideoRecording()
            return
        }
        ShutterEventLog.shared?.record(.shutterPressed)
        fireImmediateShutterFeedback()
        // Arm BEFORE the trigger so a completion that lands immediately (the SimRig seeded path calls back
        // synchronously on the capture queue) cannot be cleared by the arming that followed it.
        armLiveShutterStill()
        camera.capturePhoto { [weak self] frame in
            Task { @MainActor in self?.resolveLiveShutterStill(frame) }
        }
        recordVideo()
        scheduleLivePhotoAutoStop()
    }

    /// Reset the press-instant still state for a new Live capture. One capture is in flight at a time (the
    /// `isRecordingVideo` guard above), so there is never a live waiter to strand here.
    @MainActor
    private func armLiveShutterStill() {
        liveShutterStill = nil
        liveShutterStillResolved = false
    }

    /// Settle the in-flight Live capture's still — the photo output's completion, or the seal-time timeout.
    /// FIRST RESOLUTION WINS and the parked seal path is resumed exactly once (resuming a `CheckedContinuation`
    /// twice is a hard trap, so the `resolved` latch is load-bearing, not tidiness).
    @MainActor
    private func resolveLiveShutterStill(_ frame: CapturedFrame?) {
        guard !liveShutterStillResolved else { return }
        liveShutterStillResolved = true
        liveShutterStill = frame
        if let waiter = liveShutterStillWaiter {
            liveShutterStillWaiter = nil
            waiter.resume(returning: frame)
        }
    }

    /// Wait (bounded) for the press-instant still before sealing the clip.
    ///
    /// The recorder stops on a fixed ~1.5 s timer; the photo output finishes whenever the ISP is done. In
    /// practice the still lands first by a wide margin at `.speed` quality, but "in practice" is not a
    /// guarantee — an early second press can stop the clip in well under 100 ms. So the seal waits, briefly.
    /// FAIL-CLOSED on expiry: resolve to nil, which seals NO still and lets `VideoRenderWorker` fall back to
    /// a movie-derived poster (correctly oriented, correctly obscured). Never hangs the seal — a hang would
    /// strand the unobscured scratch movie, which is precisely what the capture-scratch journal exists to
    /// prevent and not a hole worth opening here.
    @MainActor
    private func awaitLiveShutterStill() async -> CapturedFrame? {
        if liveShutterStillResolved { return liveShutterStill }
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.liveShutterStillWaitSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.liveShutterStillResolved else { return }
            os_log("live photo: the press-instant still did not arrive within %{public}.1fs — sealing NO still; the render falls back to a movie-derived poster",
                   log: .default, type: .error, Self.liveShutterStillWaitSeconds)
            self.resolveLiveShutterStill(nil)
        }
        let frame = await withCheckedContinuation { (cont: CheckedContinuation<CapturedFrame?, Never>) in
            // Re-check under the main actor: the completion can land between the check above and here.
            if liveShutterStillResolved {
                cont.resume(returning: liveShutterStill)
            } else {
                liveShutterStillWaiter = cont
            }
        }
        timeout.cancel()
        return frame
    }

    /// How long the seal waits for the photo output before giving up on the full-res key still. Generous
    /// relative to a `.speed` capture (tens of ms) and still far short of anything a user would notice — the
    /// clip is already recorded by the time this is reached.
    private static let liveShutterStillWaitSeconds: Double = 2.0

    /// Schedule the Live Photo auto-stop (~1.5 s). Cancelled by `stopVideoRecording` / finish callback.
    @MainActor
    private func scheduleLivePhotoAutoStop() {
        livePhotoAutoStopWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.isRecordingVideo, self.captureMode == .live else { return }
                self.stopVideoRecording()
            }
        }
        livePhotoAutoStopWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + CaptureModeRouting.livePhotoDuration, execute: item)
    }

    /// Start recording a clip (Video toggle, or Live single-press). Suspends the background render worker
    /// for the duration, then records into an `NSFileProtectionComplete` temp file.
    ///
    /// REGISTERED BEFORE A SINGLE BYTE IS WRITTEN (ADR-0005, PROTOCOL §8.4). The file about to appear is the
    /// UNOBSCURED movie; a crash between writing it and sealing it used to strand it with nothing recording
    /// that it existed. `CaptureScratchJournal.register` commits that record first, and if the commit is not
    /// durable we DO NOT RECORD — an unregistered clear file is precisely the unrecoverable state the journal
    /// exists to prevent, and §8.4 puts it plainly: a capture mode that cannot satisfy pre-registration must
    /// not ship. Fail loud, no silent fallback.
    @MainActor
    func recordVideo() {
        guard !isRecordingVideo else { return }
        guard captureMode != .photo else { return }
        // AN5: belt-and-braces. `setCaptureReconcileBlocked` already forces the mode back to Photo when the
        // gate closes and the pill disables Video + Live, so this should be unreachable while blocked — but a
        // recording is exactly the write §8.4 must not permit until reconciliation succeeds, so refuse loud
        // here too rather than trust the UI to have held.
        guard !captureReconcileBlocked else {
            lastError = "Video and Live are paused until myClick can safely store the unprocessed original. Take a photo, or try again from the banner."
            return
        }
        guard let url = Self.makeRecordingTempURL() else {
            lastError = "Couldn't start recording — no temporary space available."
            return
        }
        guard scratchJournal.register(path: url) else {
            lastError = "Couldn't start recording — the safety record for the unprocessed clip couldn't be saved."
            return
        }
        isRecordingVideo = true
        recordingStartedAt = CaptureModeRouting.showsRecordingElapsedTimer(
            modeRawValue: captureMode.rawValue) ? Date() : nil
        // A37 — freeze the clip's orientation, VIDEO only. Gated on the same routing flag as the elapsed timer
        // because that flag IS the recording HUD's existence, and the HUD is where the held-rotation line lives:
        // pin the interface only where there is somewhere to explain the pin. Read from `physicalOrientation`
        // (the current INTERFACE orientation) rather than the device, so the mask we are about to narrow to
        // already matches what is on screen and iOS has nothing to snap.
        recordingOrientation = CaptureModeRouting.showsRecordingElapsedTimer(
            modeRawValue: captureMode.rawValue) ? physicalOrientation : nil
        // THE CUE GOES QUIET WHEN THE MIC IS LIVE (workline AN4, Carl's decision). The begin/end cues are played
        // through the SPEAKER, so with a microphone on the phone they land in the first fraction of a second of
        // every clip — the app's own beep, recorded into the photographer's footage. Video already has the elapsed
        // timer HUD and the haptic to say "you are recording", so the sound is the one cue we can afford to lose.
        recordingUsesAudioCues = CaptureModeRouting.playsRecordingCues(
            modeRawValue: captureMode.rawValue) && !camera.microphoneEnabled
        if recordingUsesAudioCues { Self.playRecordingCue(starting: true) }
        videoRenderWorker?.setRecording(true)   // never render while the camera is recording
        // READ THE RENDER STATE AFTER THE LINE ABOVE, not before — and it is not a mistake that the answer can
        // still be `true` (AN4 A20 diagnostic). Since A21 `setRecording(true)` does two things: it blocks the
        // NEXT render AND parks a render already turning over at its next frame boundary. A parked render still
        // OWNS the single-flight slot, so `isRenderInFlight` stays true for it — and it is read here, at the
        // shutter, before that render has necessarily reached the boundary. So `renderInFlight=1` now means "a
        // render was outstanding", not "the phone was rendering through this clip", which is the reading it
        // carried on build 2234/2235.
        camera.startVideoRecording(to: url,
                                   renderInFlight: videoRenderWorker?.isRenderInFlight ?? false)
    }

    /// Stop the in-flight recording. The finished file arrives via
    /// `cameraSession(_:didFinishRecordingTo:error:)`. Idempotent — a no-op if not recording.
    @MainActor
    func stopVideoRecording() {
        livePhotoAutoStopWorkItem?.cancel()
        livePhotoAutoStopWorkItem = nil
        guard isRecordingVideo else { return }
        let usedAudioCues = recordingUsesAudioCues
        recordingUsesAudioCues = false
        isRecordingVideo = false
        recordingStartedAt = nil
        // A37 — hand orientation back. NOT "restore `.allButUpsideDown`": the shell recomputes the mask from
        // the live surface, so ending a clip on a portrait-locked surface correctly stays portrait.
        recordingOrientation = nil
        rotationHeldDuringRecording = false
        rotationHeldNoticeTask?.cancel()
        rotationHeldNoticeTask = nil
        if usedAudioCues { Self.playRecordingCue(starting: false) }
        camera.stopVideoRecording()
        // Resume the worker; `didFinishRecordingTo` will enqueue the just-recorded clip once it lands.
        videoRenderWorker?.setRecording(false)
        // Apply any Format changes that were stashed under the recording lock.
        syncCaptureFormatToSession()
    }

    /// Video-only begin/end cues are UI feedback, played through the speaker.
    ///
    /// They ARE mixable into the sealed movie, now that a clip can carry sound — which is why `recordVideo` stops
    /// asking for them whenever the mic is on. (This comment used to assert they "are never mixed into the sealed
    /// movie"; that was true only while no clip had an audio track, and workline AN4 made it false.) Live keeps
    /// Photo-like one-tap feedback and therefore does not emit Video start/stop sounds at all.
    private static func playRecordingCue(starting: Bool) {
        AudioServicesPlaySystemSound(SystemSoundID(starting ? 1113 : 1114))
    }

    /// Seal a just-recorded movie into the pocket as a `.rendering` video item and enqueue the background render
    /// worker (video/Live-Photo spine). Mirrors `persistToPocket` / `ModeBImporter.persist`: the UNOBSCURED
    /// original movie is sealed as ciphertext (never developed), a content-free placeholder frame is appended to
    /// the open Light Table, and the worker produces the obscured render off the main actor. The temp recording
    /// file is destroyed once its bytes are sealed. Fail-loud: a read/seal failure logs and drops the clip (nothing
    /// unobscured is ever written to Photos). Live mode also seals the press-time shutter still when present.
    ///
    /// THE CLEAR FILE'S DESTRUCTION IS JOURNALED, not best-effort. `CaptureScratchJournal.destroy` moves the
    /// record to `unlinkPending`, unlinks, and VERIFIES the path is absent before dropping the record — so an
    /// unlink that silently failed, or a crash inside this very `defer`, leaves work on file for the next
    /// launch's reconciliation instead of leaving an unobscured movie nobody is looking for. It is the delete,
    /// not a substitute for it: the file still goes away on the normal path exactly as before. (Platform
    /// UNLINK, never a crypto-shred — the clear handoff has no app-held key; PROTOCOL §8.4/§8.5.)
    ///
    /// `geometry` RIDES IN FROM THE DELEGATE AND IS NOT RE-DERIVED HERE (A24). Capture stopped baking the upright
    /// + aspect crop + quality scale into the recorded pixels — the per-frame CoreImage pass cost about a quarter
    /// of every clip's frames — so the render applies them instead and this is the value it reads. The camera
    /// froze it at the shutter, on the queue a rotation and a lens swap also run on. This method runs about a
    /// second later on the main actor, so reading `storedAspect` or the orientation HERE would seal whatever the
    /// phone happened to be doing at seal time and render a clip rotated mid-recording sideways. Carry it, do not
    /// re-read it.
    @MainActor
    private func processVideoCapture(url: URL, geometry: CaptureGeometry) async {
        defer { destroyScratchRecording(at: url) }
        guard let store = pocketStore, let session = lightTable, let worker = videoRenderWorker else {
            armLiveShutterStill()
            return
        }
        let movie: Data
        do {
            movie = try Data(contentsOf: url)
        } catch {
            os_log("video capture: could not read the recorded movie — dropping it: %{public}@",
                   log: .default, type: .error, String(describing: error))
            armLiveShutterStill()
            return
        }
        // The content-free placeholder tile shown while the render is in flight (never a scene frame — no
        // unobscured pixels reach the strip). A small neutral grey tile.
        let placeholder = Self.neutralVideoPlaceholder()
        let clickIDs = contributingClicks.map(\.clickID)
        let asLivePhoto = CaptureModeRouting.sealsAsLivePhoto(modeRawValue: captureMode.rawValue)
        // The press-instant full-res still, still COMPRESSED. Bounded wait — see `awaitLiveShutterStill`.
        let shutterFrame = asLivePhoto ? await awaitLiveShutterStill() : nil
        armLiveShutterStill()
        // Seal the original movie (off the main actor — AES + file write), then append the placeholder + enqueue.
        // The full-res still's DECODE rides along in the SAME detached task: decoding a ~12MP frame on the main
        // actor would hitch the viewfinder, and by holding the compressed bytes until here we never carry a
        // ~48MB decode across the recording (the `CapturedFrame` compressed-hold contract).
        let id: UUID? = await Task.detached(priority: .userInitiated) {
            do {
                let sealed = try store.putRenderingVideo(originalMovie: movie,
                                                         placeholderThumbnail: placeholder,
                                                         mode: ProvenanceStamp.Mode.capture.rawValue,
                                                         clickRefs: clickIDs,
                                                         isLivePhoto: asLivePhoto,
                                                         captureGeometry: geometry)
                if asLivePhoto, let shutterFrame {
                    // NO MIRROR TERM HERE, BY CONSTRUCTION. `CapturedFrame.decode()` applies the orientation the
                    // photo delegate stamped — `CameraSession.captureUprightOrientation()`, which resolves through
                    // `captureOrientation(for:position:)` and is never a `...Mirrored` value — the SAME function
                    // the movie's `recordingTransform` consumes. So poster and playback already share a handedness
                    // and straightening would BE the bug. (Until this changed, the still was the mirrored PREVIEW
                    // frame and did need un-mirroring; `CameraOrientationTests` pins the property this now rests on.)
                    //
                    // FAIL-CLOSED on a nil decode (corrupt/empty representation): seal NO still rather than a
                    // broken one. `VideoRenderWorker.renderOne` then falls through to
                    // `uprightPoster(fromRenderMovieAt:)` — a movie-derived poster, correctly oriented and
                    // correctly obscured. Dropping the whole clip would be too harsh.
                    if let still = shutterFrame.decode() {
                        // Same photo-aspect crop as the paired movie (Format Live → photo keys).
                        let aspect = CaptureFormatSettings.storedPhotoAspect()
                        let cropped = CaptureAspectCrop.crop(still, to: aspect) ?? still
                        try store.setLivePhotoShutterStill(id: sealed, shutterStill: cropped)
                    } else {
                        os_log("live photo: the press-instant still could not be decoded — sealing NO still; the render falls back to a movie-derived poster",
                               log: .default, type: .error)
                    }
                }
                return sealed
            } catch {
                os_log("video capture: failed to seal the recorded movie to the pocket — dropping it: %{public}@",
                       log: .default, type: .error, String(describing: error))
                return nil
            }
        }.value
        guard let id else { return }
        session.appendRenderingVideo(id: id, placeholder: placeholder, clickRefs: clickIDs,
                                     isLivePhoto: asLivePhoto)
        worker.enqueue(id)
    }

    // THE LIVE PHOTO KEY STILL IS NOT STRAIGHTENED ANY MORE — and that is a fix, not an omission.
    //
    // `straightenedLivePhotoShutterStill(_:wasFrontCamera:)` used to live here and un-mirror the still with
    // `CGImage.horizontallyFlipped()` before sealing. It existed because the still was
    // `livePreview.displayImage` — the PREVIEW frame, which `CameraSession.orientation(for:position:)`
    // deliberately mirrors on the front camera (selfie feel) while the paired movie is written un-mirrored.
    // Sealed verbatim, poster and playback were horizontal flips of each other and the poster's blur — mapped
    // from the movie's timeline — landed on the wrong half of every face.
    //
    // The still now comes from the PHOTO OUTPUT (`captureLivePhoto`), whose frames the delegate stamps with
    // `CameraSession.captureUprightOrientation()`. That resolves through `captureOrientation(for:position:)`,
    // which is never a `...Mirrored` value for either lens — the SAME function the movie's `recordingTransform`
    // consumes. The two lanes therefore agree by construction and a flip would REINTRODUCE the bug.
    //
    // The property this rests on is pinned, not assumed: `CameraOrientationTests`
    // `test_captureOrientation_isNeverMirrored_eitherLens_everyOrientation` is the tripwire for the day someone
    // makes the capture lane mirror, and `VideoRenderWorkerTests` pins the pixel consequence both ways.

    /// A small, content-free neutral grey tile — the `.rendering` video placeholder shown on the strip while the
    /// obscured render is produced in the background (NEVER a scene frame). A 256x256 solid, downscaled to the
    /// strip thumbnail by the append; nil-proof (a 1x1 fallback is impossible on any supported device).
    private static func neutralVideoPlaceholder() -> CGImage {
        let side = 256
        if let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.setFillColor(gray: 0.16, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            if let image = ctx.makeImage() { return image }
        }
        return Self.tinyPlaceholderPixel   // unreachable on supported devices; never force-unwrap on this path
    }

    /// Destroy a scratch recording through the journal — unlink, verify absent, then clear the record.
    ///
    /// FAIL-LOUD AND LEAVE THE WORK ON FILE. A throw here means the clear file could not be proven gone, so the
    /// record deliberately survives and the next launch's reconciliation retries it. Never swallowed silently:
    /// this is the one file the whole Mode A guarantee says must not survive.
    @MainActor
    private func destroyScratchRecording(at url: URL) {
        do {
            try scratchJournal.destroy(path: url)
        } catch {
            os_log("video capture: could NOT destroy the unobscured scratch movie — the journal record is kept and the next launch will retry: %{public}@",
                   log: .default, type: .fault, String(describing: error))
        }
    }

    /// A temp `.mov` URL inside an `NSFileProtectionComplete` directory (video/Live-Photo spine). The directory's
    /// complete-protection default is inherited by the movie file the OS writes into it, so the unobscured
    /// recording is encrypted at rest for the brief window before it is sealed into the pocket and destroyed.
    ///
    /// The directory comes from `CaptureScratchJournal.productionScratchDirectory` — ONE definition, so the
    /// journal's orphan sweep can never end up looking at a different directory from the one we record into.
    private static func makeRecordingTempURL() -> URL? {
        let dir = CaptureScratchJournal.productionScratchDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            // Belt-and-braces: (re)assert complete protection on the directory so files created inside inherit it.
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                  ofItemAtPath: dir.path)
        } catch {
            os_log("video capture: could not create a protected temp directory: %{public}@",
                   log: .default, type: .error, String(describing: error))
            return nil
        }
        return dir.appendingPathComponent("capture-\(UUID().uuidString).mov")
    }

    /// Apply the desired microphone state to the camera. MUTED (the default) keeps a polite mixing audio session so
    /// other audio keeps playing; ON claims a record-capable session and attaches the mic to the capture graph, so
    /// the next video or Live Photo records sound (workline AN4). Surfaces every failure with no silent fallback.
    /// Call on the main thread (ViewfinderView drives it from onAppear and from the toggle).
    ///
    /// `userInitiated` is what makes the permission handling honest, and the two call sites differ on it:
    ///   * `true` — the photographer TAPPED the mic toggle. An undetermined permission is prompted for, because
    ///     they just asked for the microphone and the prompt is the answer to their tap.
    ///   * `false` — the camera simply OPENED and is honouring the persisted setting. An undetermined permission is
    ///     treated as not-granted and the toggle reverts to muted WITHOUT prompting. An existing install carrying a
    ///     persisted mic-on must never get an unasked-for microphone prompt just for opening the camera.
    ///
    /// A DENIED permission returns the toggle to muted, says so in one plain sentence, and lets recording carry on
    /// silently (decision 5). Blocking the recording would punish the photographer for a permission they can grant
    /// later, and cost them the clip they are taking now.
    ///
    /// `route` names the ENTRY PATH, for the capture-side audio diagnostic only — nothing branches on it. A silent
    /// clip is nearly impossible to reproduce without knowing whether the photographer arrived from a cold launch,
    /// a foreground return, or a tap, so the run records which one it was (see `CameraSession.MicApplyRoute`).
    func applyMicrophone(enabled: Bool, userInitiated: Bool, route: CameraSession.MicApplyRoute) {
        camera.noteMicApplyRoute(route)
        // THE MODE DOES NOT ENTER INTO THIS, AND THAT IS A DELIBERATE REVERT (build 2368). A40 Layer 2 gated the
        // session claim on `CaptureModeRouting.claimsMicrophoneSession(modeRawValue:)` so Photo held the polite
        // `.ambient` posture and the photographer's music kept playing; the switch to Video re-claimed it from a
        // capture-mode `onChange`. It wedged the camera: gating the claim also gated the capture-graph attach
        // behind it, which moved `CameraSession`'s mic attach off the STOPPED session in `start()` and onto a
        // RUNNING one at every Photo -> Video switch. The phone then delivered ZERO video and zero audio sample
        // buffers, with no runtime error, until the app was force-quit. The evidence and the shape a second
        // attempt would have to take are written up over the hole `claimsMicrophoneSession` left in
        // `CaptureModeRouting`.
        //
        // So the mic state pushed to the camera is simply what the photographer asked for. It is claimed while
        // the camera is open and handed back when the mic goes off or the camera closes.
        // Mic OFF needs no permission at all — it is the polite default and the release of the hardware.
        guard enabled else {
            pushMicrophoneState(false)
            return
        }
        // Camera-less hosts (XCTest / SimRig) have no permission dialog and no capture graph; keep the plain path so
        // the audio-session category still lands and nothing sits waiting on a prompt that can never appear.
        if CameraSession.isHostedTest || SimRig.active {
            pushMicrophoneState(true)
            return
        }
        // Mirrors `start()`'s video-permission switch exactly — all four arms, the same shapes, the same `onMain`
        // hop for every UI write — so the two permissions this surface asks for behave the same way.
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            pushMicrophoneState(true)
        case .notDetermined:
            guard userInitiated else {
                // A camera open must not prompt (see `userInitiated` above). Revert to muted, quietly: nothing has
                // gone wrong and there is nothing to tell the user — they have simply never been asked yet, and the
                // next tap on the toggle is what asks.
                revertMicrophoneToMuted(message: nil)
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                guard let self else { return }
                self.onMain {
                    if granted {
                        self.pushMicrophoneState(true)
                    } else {
                        self.revertMicrophoneToMuted(message: Self.microphoneDeniedMessage)
                    }
                }
            }
        case .denied, .restricted:
            onMain { self.revertMicrophoneToMuted(message: Self.microphoneDeniedMessage) }
        @unknown default:
            onMain { self.revertMicrophoneToMuted(message: Self.microphoneDeniedMessage) }
        }
    }

    /// One plain sentence for a microphone the user has refused, or that policy forbids. Founder voice: says what is
    /// true, says where the fix is, does not scold.
    static let microphoneDeniedMessage =
        "myClick doesn't have permission to use the microphone, so the mic is back to muted — you can grant access in Settings."

    /// Hand the desired mic state to the camera and surface a failed audio-session change loudly. The CAPTURE-GRAPH
    /// half of the change is asynchronous and reports separately, through `camera.onMicrophoneGraphFailed`.
    private func pushMicrophoneState(_ enabled: Bool) {
        let ok = camera.setMicrophoneEnabled(enabled)
        // ON is the only direction whose audio-session change is synchronous, so it is the only direction this
        // return value can speak for (A10). Muting now changes the category AFTER the graph detach, on the camera
        // queue, and reports a refusal through `camera.onMicrophoneGraphFailed` — the same funnel the attach uses.
        //
        // The OFF arm of this used to read "myClick couldn't update the microphone setting.", and that sentence
        // fired on EVERY mute: the old order downgraded the category to `.ambient` while the mic input was still
        // attached to a running capture session, iOS refused, and the refusal came back here as `false` — while the
        // mute itself had worked perfectly. It is gone rather than reworded, because the condition it described
        // can no longer occur on this path.
        guard enabled, !ok else { return }
        lastError = "myClick couldn't switch the microphone on."
        lastErrorTitle = Self.microphoneTitle
    }

    /// Return the toggle to muted and, when there is something to tell the user, tell them once. `onMicrophoneReverted`
    /// is what pushes `AppSettings.micEnabled` back to false — the setting is owned by the view, not this model.
    /// Main thread.
    private func revertMicrophoneToMuted(message: String?) {
        pushMicrophoneState(false)
        onMicrophoneReverted?()
        if let message {
            lastError = message
            lastErrorTitle = Self.microphoneTitle
        }
    }

    /// Re-snapshot the recognition roster from the DECRYPTED BACKEND roster (Slice 3). Call after a
    /// sign-in, on app foreground, and after an enrolment opt-in. The camera now recognises the people
    /// opted into the active Click by decrypting their templates on-device with the Secure Enclave
    /// identity key + held group keys — it no longer reads the local plaintext roster for recognition.
    ///
    /// FAIL-CLOSED: the provider folds EVERY failure (signed out, no active Click, decrypt throws — the
    /// simulator's software-key unwrap failure lands here — or an empty roster) into an EMPTY snapshot,
    /// so on any failure the camera obscures everyone; the local plaintext roster is NEVER read for
    /// recognition templates. The snapshot FILL is the only thing that changed in Slice 3 — the
    /// `rosterLock` snapshot mechanism, `currentRoster()`, and the Matcher's consumption are unchanged.
    /// The provider's outcome drives a loud, non-blocking banner so the degraded state is visible.
    ///
    /// Async because the decrypt is an async Storage-Port round-trip; it hops to the main actor to
    /// publish the banner and takes `rosterLock` for the snapshot write (the same lock the camera-queue
    /// reader takes), so it is safe to call alongside the frame callback.
    func refreshRoster() async {
        await refreshRoster(resetRetryBudget: true)
    }

    /// The shared refresh body. `resetRetryBudget` distinguishes the two ways a refresh is triggered:
    ///   * `true` — an EVENT-DRIVEN refresh (init, app-foreground, location fix, teach, mute, the soft-gate
    ///     Retry button). It cancels any pending cold-start retry and RESETS the attempt counter, so a fresh
    ///     trigger always starts the bounded retry budget over (cold-start retries never permanently consume
    ///     it) and marks the recognition surface active. This is the only signature callers use.
    ///   * `false` — a SCHEDULED cold-start retry continuing an existing chain (see `scheduleColdStartRetry`).
    ///     It must NOT reset the counter (that would let the chain run forever); the schedule already
    ///     incremented the attempt before invoking this.
    private func refreshRoster(resetRetryBudget: Bool) async {
        // F9 + F9b shared fix: reload the shared Click-name cache on EVERY roster refresh. This is
        // the cold-start self-heal — `MyClickApp`'s launch task calls `refreshRoster()` once the
        // auth session + crypto are bootstrapped (line 256), so a name that returned nil on the
        // cold-start fetch (crypto not ready yet) re-resolves here and reaches BOTH the Hub (via
        // `ClicksListModel`'s Combine forwarding) AND the Light Table stream chip / RingNav host
        // (which read `ClickNameCache.shared` directly). One source, one refresh, every surface.
        // Cheap + idempotent + fail-soft (the cache keeps last-good on a blip).
        await ClickNameCache.shared.load()
        // #region agent log
        // LT3-H2: log the ClickNameCache row count AFTER load + whether the just-created Click id is
        // present. If the new Click is absent here, the cache fetch raced / didn't include it, and
        // the Light Table band can't resolve its name (so the band drops).
        let cacheRows = await MainActor.run { ClickNameCache.shared.rows }
        F6LT3DebugLog.event("refreshRoster.cacheAfterLoad", hypothesisId: "LT3-H2",
                            clickID: F6LT3DebugLog.lastCreatedClickID,
                            payload: ["rowCount": cacheRows.count,
                                      "newClickInCache": cacheRows.contains { $0.clickID == F6LT3DebugLog.lastCreatedClickID }])
        // #endregion
        if resetRetryBudget {
            // An event-driven trigger: the surface is live, cancel any in-flight cold-start retry chain and
            // hand the next one the full budget. Cancelling here also means a normal refresh never races a
            // stale retry (the retry checks `Task.isCancelled` after its sleep before re-entering).
            retryLock.lock()
            recognitionSurfaceActive = true
            let pending = rosterRetryTask
            rosterRetryTask = nil
            rosterRetryAttempt = 0
            retryLock.unlock()
            pending?.cancel()
        }
        // Snapshot the session mute set on the main actor (where it is mutated) before the async union,
        // so the live camera respects the hub's eye-off toggles. Empty in the common case — no-op.
        let muted = await MainActor.run { self.mutedClickIDs }
        let snapshot = await backendRoster.currentRoster(mutedClickIDs: muted)
        rosterLock.lock(); rosterSnapshot = snapshot.roster; rosterLock.unlock()
        let banner = Self.banner(for: snapshot.outcome)
        // FAIL-LOUD (#457): a SEPARATE, non-blocking banner when one or more enrolled faces held the
        // group key here but would not decrypt — independent of the fail-closed `outcome` banner above
        // (recognition can be `.ready` AND still have an undecryptable person). Founder-voice, calm.
        let undecryptable = Self.undecryptableBanner(count: snapshot.undecryptablePersonIDs.count)
        // FAIL-LOUD (ADR-0019 Option D, #495): a SEPARATE banner when one or more Clicks are orphaned on
        // this device (rows on the wire, no held group key) — independent of the `outcome` and the #457
        // banner. Recognition can be `.ready` from other Clicks AND still carry an orphaned one.
        let orphaned = Self.orphanedClickBanner(count: snapshot.orphanedClickIDs.count)
        // Drive the location lifecycle (recognition-union spec §5.2): request *When In Use* ONLY when
        // an entitled Click is premises-gated (the all-unrestricted user is never prompted), and start
        // sampling so the NEXT refresh has a fix to scope against. A premises-gated Click that had no
        // fix this pass lands fail-closed `.outOfPremises`; once the fix arrives a re-refresh recomposes
        // it in. The coordinate never leaves the device.
        location.requestAuthorizationIfNeeded(hasPremisesGatedClick: snapshot.locationNeeded)
        if snapshot.locationNeeded {
            // The missing edge (#455): wire the location feed BACK to the union so the first fix after
            // arming re-scopes. On a cold camera open `refreshRoster()` runs while `currentCoordinate()`
            // is still nil (fail-closed `.outOfPremises`); the fix lands ~1s later, and without this hook
            // nothing recomputes, so an inside-polygon Click stays "outside the fence." Idempotent: the
            // provider coalesces fixes, and re-setting the same kind of closure is harmless. No coordinate
            // value rides through — it is a bare "re-scope now" signal.
            location.onCoordinateUpdate = { [weak self] in
                Task { @MainActor in await self?.refreshRoster() }
            }
            location.startUpdating()
        }
        // The contributing-Clicks chip (spec §7.1): report exactly the Clicks live in the roster now.
        let contributing: [BackendRosterProvider.ClickRef]
        let outcomeIsReady: Bool
        if case .ready(let clicks) = snapshot.outcome { contributing = clicks; outcomeIsReady = true } else { contributing = []; outcomeIsReady = false }
        // #region agent log
        // LT3-H2 + LT3-H4: log the recognition-union result AFTER the roster fetch. H2: is the new
        // Click in the live contributing set (so NEW captures include it in their frozen
        // contributingClickIDs)? H4: this is the data source the Light Table's PublishContext.live
        // reads (model.contributingClicks) — diverges from ClickNameCache.shared.rows if the union
        // dropped the Click (out of premises, muted) while the cache still holds it.
        let contributingIDs = contributing.map { $0.clickID }
        F6LT3DebugLog.event("refreshRoster.unionResult", hypothesisId: "LT3-H2/LT3-H4",
                            clickID: F6LT3DebugLog.lastCreatedClickID,
                            payload: ["contributingCount": contributing.count,
                                      "outcomeIsReady": outcomeIsReady,
                                      "newClickInUnion": contributingIDs.contains(F6LT3DebugLog.lastCreatedClickID ?? UUID())])
        // #endregion
        await MainActor.run {
            self.rosterUnavailableBanner = banner
            // FAIL-LOUD (#457): publish the separate undecryptable-enrolment banner (nil when clean).
            self.undecryptableBanner = undecryptable
            // FAIL-LOUD (ADR-0019 Option D, #495): publish the separate orphaned-Click banner (nil when
            // no Click is orphaned). Independent of `outcome` and the #457 banner.
            self.orphanedClickBanner = orphaned
            // Publish the raw outcome too (Slice 4): the soft-gate CARD reads this richer value via
            // `nudge(for:)`, so a durable outcome shows an honest card + CTA while the transient one
            // stays the thin banner. The two never disagree — both derive from the SAME outcome.
            self.rosterOutcome = snapshot.outcome
            self.contributingClicks = contributing
            // ITEM #3: publish the per-Click placements (Here / Elsewhere + premises label + Anywhere
            // marker) so the My Clicks hub groups + labels its rows. Recomputed on every refresh from the
            // same fix recognition scoped against, so the hub and the camera agree on which Clicks are here.
            self.clickPlacements = snapshot.clickPlacements
            // #480 (corrected, build 892): publish the family-Click set so the Publish bands hide ONLY the
            // family Click. Mirrors the contributing set's freshness — recomputed on every roster refresh.
            self.familyClickIDs = snapshot.familyClickIDs
            self.streamingClickIDs = snapshot.streamingClickIDs
            self.streamingClickRefs = snapshot.streamingClickRefs
            // Mirror the live recognition context onto the review queue so the DEGRADED save path (pocket
            // unavailable) can stamp with the same Click set the healthy path reads off the pocket record.
            // Names never leave the device — only the opaque ids ride into the best-effort fallback stamp.
            self.reviewQueue.contributingClickIDs = contributing.map(\.clickID)
            // COLD-START SELF-HEAL: react to a decrypt shortfall on the just-published snapshot. If a peer
            // Click dropped out because its group key hadn't arrived yet, schedule a bounded auto-retry; if
            // this pass was clean, stop any chain in flight (the surface has healed). Done on the main actor,
            // inside the same publish hop, so the retry-task state and the @Published snapshot stay coherent.
            self.reactToDecryptShortfall(snapshot.hadDecryptShortfall)
        }
    }

    /// React to the decrypt-shortfall flag on a freshly-published snapshot (cold-start self-heal). The
    /// retry-state mutations are `retryLock`-guarded, so this is safe to call from the publish hop (main
    /// actor) regardless of the model's actor isolation.
    ///
    ///   * SHORTFALL + surface active + budget left -> schedule the next bounded retry (cancelling any prior
    ///     pending one first, so chains never stack).
    ///   * NO shortfall (a clean pass) -> the surface has self-healed: cancel the chain and reset the budget,
    ///     so a future cold start gets the full budget again.
    ///   * Surface inactive, or budget exhausted -> let the chain die (the exhaustion case is logged loudly in
    ///     `scheduleColdStartRetry`); `stop()` also cancels on deactivation.
    private func reactToDecryptShortfall(_ hadDecryptShortfall: Bool) {
        guard hadDecryptShortfall else {
            // A clean pass: nothing dropped out (or whatever dropped has healed). Tear down any retry chain
            // and reset the budget so the NEXT cold start starts fresh. No-op if no chain was running.
            retryLock.lock()
            let pending = rosterRetryTask
            let hadChain = pending != nil || rosterRetryAttempt != 0
            rosterRetryTask = nil
            rosterRetryAttempt = 0
            retryLock.unlock()
            pending?.cancel()
            if hadChain {
                Self.rosterLog.notice("cold-start roster retry chain cleared — a clean pass decrypted every applicable Click")
            }
            return
        }
        scheduleColdStartRetry()
    }

    /// Schedule the NEXT cold-start retry in the bounded chain, or give up loudly when the budget is spent.
    /// Cancels any prior pending retry before scheduling a new one, so exactly one retry is ever in flight —
    /// retry chains never stack in parallel. The scheduled task sleeps the current back-off, re-checks it
    /// wasn't cancelled (a deactivation / event-driven refresh in the meantime) and that the surface is still
    /// active, then re-runs the EXISTING fail-closed path via `refreshRoster(resetRetryBudget: false)` so the
    /// budget keeps counting down. Retry-state mutations are `retryLock`-guarded.
    private func scheduleColdStartRetry() {
        retryLock.lock()
        // Pointless to retry off the recognition surface — bail without consuming budget.
        guard recognitionSurfaceActive else { retryLock.unlock(); return }
        let backoffs = rosterRetryBackoffs
        guard rosterRetryAttempt < backoffs.count else {
            // Budget spent: give up. Fail-loud (privacy-safe — no key/plaintext bytes) so the bench/device log
            // shows the chain stopped. The dropped peer Click stays blurred until the next event-driven
            // refresh (foreground, a teach, a location fix) re-arms recognition.
            let pending = rosterRetryTask
            rosterRetryTask = nil
            retryLock.unlock()
            pending?.cancel()
            Self.rosterLog.error(
                "cold-start roster retry gave up after \(backoffs.count, privacy: .public) attempts — a Click's key may still be unavailable; everyone in it stays blurred until the next refresh")
            return
        }
        let delay = backoffs[rosterRetryAttempt]
        let attempt = rosterRetryAttempt + 1   // 1-based for the log
        rosterRetryAttempt += 1
        // Cancel the prior pending retry BEFORE installing the new one — never two chains in parallel.
        let prior = rosterRetryTask
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            // Cancelled while sleeping (surface deactivated, or a normal refresh superseded us)? Stop — do
            // not re-run, do not consume more budget.
            if Task.isCancelled { return }
            guard let self else { return }
            // Re-check the surface one more time after the sleep (a deactivation may have raced the cancel).
            self.retryLock.lock()
            let active = self.recognitionSurfaceActive
            self.retryLock.unlock()
            guard active else { return }
            // Re-run the existing fail-closed path WITHOUT resetting the budget — a clean pass clears the
            // chain in `reactToDecryptShortfall`, a still-short pass schedules the next bounded retry.
            await self.refreshRoster(resetRetryBudget: false)
        }
        rosterRetryTask = task
        retryLock.unlock()
        prior?.cancel()
        // Fail-loud (privacy-safe) when scheduling, so the cold-start self-heal is visible in the log.
        Self.rosterLog.error(
            "scheduling cold-start roster retry \(attempt, privacy: .public)/\(backoffs.count, privacy: .public) in \(delay, privacy: .public)s (a Click dropped out — its key may still be downloading)")
    }

    #if DEBUG
    /// DEV-ONLY: directly seed the contributing-Clicks set so a camera-less rig can render the Clicks
    /// pill + dropdown without a backend round-trip (the real union needs a signed-in account + the
    /// Supabase staging branch). Mirrors what `refreshRoster()` publishes on `.ready`; no production path
    /// calls it (compiled out of release). Sets the outcome to `.ready` too so the soft-gate card stays
    /// down and the pill is the only Clicks surface on screen.
    @MainActor func debugSeedContributingClicks(_ clicks: [BackendRosterProvider.ClickRef]) {
        contributingClicks = clicks
        rosterOutcome = .ready(contributing: clicks)
        rosterUnavailableBanner = nil
        undecryptableBanner = nil
        orphanedClickBanner = nil
    }

    /// DEV-ONLY (#457): force the undecryptable-enrolment banner copy so a camera-less rig can screenshot
    /// it without an actual orphaned enrolment (which isn't reproducible on the sim). Pass the person
    /// COUNT; `nil`/0 clears it. No production path calls it (compiled out of release).
    @MainActor func debugSeedUndecryptableBanner(count: Int) {
        undecryptableBanner = Self.undecryptableBanner(count: count)
    }

    /// DEV-ONLY (ADR-0019 Option D, #495): force the orphaned-Click banner copy so a camera-less rig can
    /// screenshot it without an actual orphaned Click (a lost device identity key isn't reproducible on
    /// the sim). Pass the Click COUNT; `nil`/0 clears it. No production path calls it (compiled out of release).
    @MainActor func debugSeedOrphanedClickBanner(count: Int) {
        orphanedClickBanner = Self.orphanedClickBanner(count: count)
    }
    #endif

    /// The loud, non-blocking viewfinder banner for a fail-closed roster outcome, or `nil` when the
    /// roster loaded normally (`.ready`). Founder-voice, plain English — honest that everyone is
    /// blurred while the Click roster can't be reached. A pure mapping so it is unit-testable.
    static func banner(for outcome: BackendRosterProvider.RosterOutcome) -> String? {
        switch outcome {
        case .ready:          return nil
        case .pending:        return nil   // #F12 neutral pre-verdict — no banner until a real verdict lands.
        case .signedOut:      return "Sign in to recognise your Clicks — everyone's blurred until then."
        case .noCaptureClick: return "You're not in a Click you can shoot under yet — everyone's blurred."
        case .outOfPremises:  return "Your Clicks only recognise at their places — everyone's blurred here."
        case .preciseLocationOff: return "Precise Location is off, so myClick can't tell which of your places you're in — everyone's blurred. Turn it on in Settings."
        case .premisesUnavailable: return "Can't check your places right now — everyone's blurred to be safe."
        case .decryptFailed:  return "Can't reach your Clicks right now — everyone's blurred to be safe."
        case .emptyRoster:    return "No one's in your Clicks yet — everyone's blurred."
        }
    }

    /// FAIL-LOUD (#457): the non-blocking informational banner for `count` enrolled faces that HELD the
    /// group key on this device but would not decrypt — an orphaned/corrupt enrolment that would
    /// otherwise be silently obscured like a stranger. `nil` when `count == 0` (nothing to say).
    /// Calm and factual, NOT alarming — founder voice, honest about the limit and the one fix
    /// (re-enrol). Singular/plural. A pure mapping so it is unit-testable.
    static func undecryptableBanner(count: Int) -> String? {
        switch count {
        case ..<1:
            return nil
        case 1:
            return "One enrolled face can't be read on this device, so it won't be recognised here. Re-enrol that person to fix it."
        default:
            return "\(count) enrolled faces can't be read on this device, so they won't be recognised here. Re-enrol them to fix it."
        }
    }

    /// FAIL-LOUD (ADR-0019 Option D, #495): the non-blocking informational banner for `count` Clicks that
    /// have opted-in people on the wire but no group key on THIS device — the lost-device-identity-key
    /// orphan, where the whole Click vanishes and looks like "nobody opted in." `nil` when `count == 0`.
    /// Calm and factual, founder voice — honest about the limit and the fix (ask an admin to re-send
    /// your key).
    ///
    /// THE FIX THIS NAMES CHANGED. It used to say "re-join, or have an admin re-admit you" — the
    /// SEQUENTIAL remedy, which rotates the group key for every member of the Click to repair one
    /// device. `ClickMembersSection`'s admin re-key control (#495) replaced that: it re-wraps the
    /// CURRENT key to the member's CURRENT key, one wrap, nobody else touched. The banner kept
    /// pointing at the old path long after the new one shipped, so a member following it made the
    /// whole Click pay for their reinstall. It now names the cheap remedy.
    ///
    /// A DIFFERENT case + fix from `undecryptableBanner` (#457, the per-person miss).
    /// Singular/plural. A pure mapping so it is unit-testable.
    static func orphanedClickBanner(count: Int) -> String? {
        switch count {
        case ..<1:
            return nil
        case 1:
            return "One of your Clicks can't be opened on this device — its people won't be recognised here until it's re-keyed. Ask an admin of that Click to re-send your key."
        default:
            return "\(count) of your Clicks can't be opened on this device — their people won't be recognised here until they're re-keyed. Ask an admin of each one to re-send your key."
        }
    }

    /// FAIL-LOUD (ADR-0048 Stage 0, #880): the banner for a device that is signed in but is NOT the
    /// one holding the account's identity key. It REPLACES `orphanedClickBanner` whenever
    /// `AuthSessionModel.isSecondaryDevice` is set — see `rosterBanner(orphanedClickCount:isSecondaryDevice:)`.
    ///
    /// Why it must replace rather than accompany it: on a secondary device EVERY Click looks
    /// orphaned, so the Option D banner fires at full count and tells the user to ask an admin to
    /// re-send their key. That is the remedy for SEQUENTIAL key loss and it cannot work here — the
    /// admin would re-wrap to the ACCOUNT's registered identity key, which belongs to the OTHER
    /// device, so this one still cannot open it. Sending someone round a loop that is guaranteed
    /// not to terminate is worse than saying nothing.
    ///
    /// So this copy does three things the old line could not: it names the real cause (another
    /// device holds the keys), it gives the remedy that actually works today (use that device), and
    /// it is honest that the fix is not built yet rather than implying user error. Founder voice —
    /// plain, unalarmed, no apology, no blame. A pure mapping so it is unit-testable.
    static func secondaryDeviceBanner() -> String {
        "Your Clicks are set up on another device, so they can't be opened here yet. "
        + "Open myClick on that device to keep it active. If you no longer have it, this device "
        + "can take over after a month of that one going unused."
    }

    /// Which roster banner to show: the already-computed orphan line, or the secondary-device line
    /// that supersedes it. Pure, so the precedence rule is unit-testable rather than buried in a
    /// view body.
    ///
    /// Two rules, both deliberate:
    ///   * **Secondary wins.** Same symptom, but the only cause and remedy that are true here.
    ///   * **Silence still wins over both.** A `nil` orphan line means nothing is actually broken
    ///     on screen, and a secondary device with no Clicks yet (a fresh account) must not be
    ///     handed an alarming explanation for a problem it does not have. We explain the symptom
    ///     when the symptom exists, never pre-emptively.
    static func rosterBanner(orphanedClickBanner orphaned: String?, isSecondaryDevice: Bool) -> String? {
        guard orphaned != nil else { return nil }
        return isSecondaryDevice ? secondaryDeviceBanner() : orphaned
    }

    // MARK: - Soft-gate nudge (Slice 4) — honest CARD for durable states, thin banner for the transient one

    /// What the soft-gate surface should show for a fail-closed roster outcome — the PURE mapping the
    /// view renders (unit-tested across all five outcomes). Carl's locked choice: the DURABLE outcomes
    /// (signed out, empty roster, no active Click) become a restrained honest CARD low on screen with ONE
    /// founder-voice line + ONE clear button. The decrypt-failed outcome (issue #325) is ALSO a card now —
    /// it can persist, so it carries a `.retry` recovery affordance rather than a dead button-less banner.
    /// The place-bound outcomes (out of premises, premises unavailable) stay thin banners with no button —
    /// there's no in-app fix. `.ready` shows nothing.
    struct NudgeState: Equatable {
        /// How the nudge is surfaced. `.card` = the honest card with a CTA; `.banner` = the thin
        /// auto-fading capsule (no CTA); `.none` = nothing (the healthy `.ready` state).
        enum Style: Equatable { case card, banner, none }

        /// What the card's one button does. Each maps to the only HONEST paths to recognition (there is
        /// no Clicks create/join feature yet — issue #71): sign in, enrol someone, or re-run provisioning.
        enum Action: Equatable {
            /// Navigate to the sign-in screen (signed out).
            case signIn
            /// Navigate to the People screen, which owns the enrol entry point (empty roster).
            case enrol
            /// Re-run provisioning then re-fetch the roster (provisioning incomplete — rare).
            case retry
        }

        /// The card's single call to action: a button label + the action it performs. `nil` for the
        /// transient banner and the healthy state.
        struct CTA: Equatable {
            let label: String
            let action: Action
        }

        let style: Style
        /// The founder-voice line. Empty only when `style == .none`.
        let message: String
        /// The single CTA, present only on a `.card`.
        let cta: CTA?

        static let none = NudgeState(style: .none, message: "", cta: nil)
    }

    /// The PURE soft-gate mapping (Slice 4): a roster outcome -> the nudge surface to show. Founder voice,
    /// honest that everyone is blurred while recognition is degraded. Unit-tested across every outcome.
    static func nudge(for outcome: BackendRosterProvider.RosterOutcome) -> NudgeState {
        switch outcome {
        case .ready:
            return .none
        case .pending:
            // #F12: the NEUTRAL pre-verdict state (no roster fetch has produced a verdict yet). Show
            // NOTHING — exactly like `.ready` — so no signed-out card flashes on this second surface in
            // the sub-frame gap while the app-level gate is still coming down. The real verdict (including
            // `.signedOut`) replaces it the moment `refreshRoster()` lands.
            return .none
        case .signedOut:
            return NudgeState(
                style: .card,
                message: "Everyone's blurred until you sign in — then myClick recognises your people.",
                cta: .init(label: "Sign in", action: .signIn))
        case .emptyRoster:
            return NudgeState(
                style: .card,
                message: "No one's in your Clicks yet — enrol someone so myClick can recognise them.",
                cta: .init(label: "Enrol someone", action: .enrol))
        case .noCaptureClick:
            return NudgeState(
                style: .card,
                message: "You're not in a Click you can shoot under yet — everyone's blurred until you are.",
                cta: .init(label: "Try again", action: .retry))
        case .outOfPremises:
            // A DURABLE-but-place state with no in-app fix: you just have to be at the Click's place.
            // The thin auto-fading banner (no button) — honest about WHY (the place, not a failure),
            // never a card pushing an action the user can't take from here.
            return NudgeState(
                style: .banner,
                message: "Your Clicks only recognise at their places — everyone's blurred here.",
                cta: nil)
        case .preciseLocationOff:
            // A DURABLE state with a fix the user makes in iOS Settings (not in-app): with Precise
            // Location off, the coarse fix can't match a house-sized geofence at all. A thin banner
            // (like the other place-bound outcomes) — honest about the real cause and the fix, no
            // in-app button since the toggle lives in Settings.
            return NudgeState(
                style: .banner,
                message: "Precise Location is off, so myClick can't tell which of your places you're in — everyone's blurred. Turn it on in Settings.",
                cta: nil)
        case .premisesUnavailable:
            // A TRANSIENT fault like decryptFailed: the premises read failed, so we can't check where
            // any Click applies and fail closed. Nothing for the user to DO — the thin auto-fading
            // banner, no button; it re-applies on the next successful read.
            return NudgeState(
                style: .banner,
                message: "Can't check your places right now — everyone's blurred to be safe.",
                cta: nil)
        case .decryptFailed:
            // A can't-reach-the-Click / key-fetch-or-decrypt fault (issue #325). It can PERSIST — a flaky
            // network, a session whose keys haven't provisioned yet — and a button-less banner left the
            // user stuck with no way out. So it's an honest CARD with ONE recovery action: `.retry`
            // re-runs provisioning (re-establishes the keys) then re-fetches the roster (re-drives the
            // very decrypt that failed). On success the card clears; while still degraded it stays. (The
            // permanent simulator state simply shows the card with a retry that keeps failing — honest.)
            return NudgeState(
                style: .card,
                message: "Can't reach your Clicks right now — everyone's blurred to be safe.",
                cta: .init(label: "Try again", action: .retry))
        }
    }

    private func currentRoster() -> [EnrolledPerson] {
        rosterLock.lock(); defer { rosterLock.unlock() }; return rosterSnapshot
    }

    /// ASYNCHRONOUS capture pipeline (issue #40), with the SYNCHRONOUS-PRESS shutter contract (issue #153 item 55
    /// revert). The shutter is DECOUPLED from PROCESSING the way Apple Camera is, but the CAPTURE itself fires at
    /// the press:
    ///
    ///  1. IMMEDIATE FEEDBACK at the press instant — a shutter blink + the HAPTIC cue fire NOW, before any
    ///     processing, so the press is acknowledged the moment the button is tapped.
    ///  2. SYNCHRONOUS FRAME GRAB — `camera.capturePhoto` is invoked RIGHT HERE, on the press handler (main
    ///     thread), NOT deferred through an async task. WHY (item 55 revert): the proven capture path is
    ///     `AVCapturePhotoOutput.capturePhoto`, and iOS plays its OWN system shutter sound when the capture
    ///     commits. Item 55's #232 pipeline DEFERRED the `capturePhoto` call into an async task, so that OS sound
    ///     landed a beat AFTER the finger lifted — the exact "after I stop pressing the camera keeps going off"
    ///     bug. Invoking `capturePhoto` synchronously at the press makes each OS shutter sound track its press.
    ///     The grab is still zero-shutter-lag (configured in `CameraSession`), so the frame is the press-instant
    ///     one. `capturePhoto`'s completion lands on the camera background queue.
    ///  3. PLACEHOLDER + FREE — the moment the frame is in hand (in the completion), a `.processing` placeholder
    ///     lands in the review tray (the count bumps, the photographer sees their shot is "in the oven"). Presses
    ///     QUEUE FREELY: each press fires its OWN `capturePhoto` and grabs its OWN zero-shutter-lag frame, so
    ///     rapid-fire never waits on a previous shot's obscure pass.
    ///  4. DEFERRED OBSCURE PASS — the heavy detect -> segment -> embed -> composite pass runs OFF the critical
    ///     path on the serial `CapturePipeline` actor (the #232 ASYNC work — recognition is still never run
    ///     concurrently with itself), and RESOLVES the placeholder to a finished, safe `.ready` card a beat later
    ///     — or marks it `.failed` (a loud retry/discard card) if it could not be made safe.
    ///
    /// FAIL-CLOSED is preserved absolutely: nothing unobscured is ever shown or written. A placeholder
    /// is not saveable and never renders the raw original; only the deferred pass's `.ready` result —
    /// which has every stranger hidden — can be saved. A failed pass HOLDS the photo as a loud card and
    /// releases the raw frame; it never auto-saves and never leaks. (See `ReviewQueue`/`ReviewItem`.)
    func shutter() {
        // (1) Immediate feedback at the PRESS INSTANT — before the capture commits or any processing. The
        // TACTILE cue and a visual blink token are fired SYNCHRONOUSLY here (this is called on the main thread
        // from the SwiftUI button), so the press is acknowledged the moment the finger lands. The cue is
        // HAPTIC-ONLY now (item 55 revert): the audible cue is iOS's own `capturePhoto` shutter sound, fired by
        // the synchronous grab below, so there is no app-played sound to double it. A new id per press keys the
        // placeholder <-> resolve handshake.
        let captureID = UUID()
        ShutterEventLog.shared?.record(.shutterPressed)
        fireImmediateShutterFeedback()

        // The Light Table button count must respond to the PRESS, not to when the frame later arrives and
        // processes (Carl): bump the in-flight count SYNCHRONOUSLY here, on the main thread at the press
        // instant, so the badge jumps +1 the moment the shutter is tapped — `onTableCount` = pocket count +
        // `processingCount`, so this makes it include the just-pressed shot immediately. Reconciled by exactly
        // ONE decrement per shot downstream: a capture failure (the `guard let captured` below) or one of
        // `processCapture`'s terminal branches (decode-nil / success / failure). Press +1 always matches one -1.
        processingCount += 1

        // (2) SYNCHRONOUS grab at the press (item 55 revert). `capturePhoto` is invoked here on the press handler,
        // NOT deferred through an async task, so iOS's system shutter sound (which the proven `AVCapturePhotoOutput`
        // path emits on commit) tracks the press and never trails the burst. The completion lands on the camera
        // background queue; we hand the returned still straight to the async obscure pipeline (#232), which is
        // FREE to trail. A capture failure surfaces calmly and adds nothing to the tray (there is no placeholder
        // yet, so nothing to clean up).
        camera.capturePhoto { [weak self] frame in
            guard let self else { return }
            guard let captured = frame else {
                Task { @MainActor in
                    self.lastError = "Couldn't take the photo - nothing was saved."
                    self.processingCount -= 1   // reconcile the press-time +1: this press produced no frame
                }
                return
            }
            // The press-synchronous capture returned a COMPRESSED frame (~3-5MB), NOT a decoded 12MP original
            // (compressed-hold fix). The heavy obscure work runs ASYNC off the press path and decodes the bytes
            // on demand exactly once, so the burst's waiting line holds compressed blobs, not stacked decodes.
            self.processCapture(id: captureID, captured: captured)
        }
    }

    /// The DEFERRED obscure pass for one captured still (issue #40 / item 55 revert), spun OFF the press path. The
    /// `capturePhoto` grab fires SYNCHRONOUSLY at the press (see `shutter()`); this is the #232 async work that runs
    /// on the returned still — placeholder, obscure, resolve. Called from `capturePhoto`'s completion on the camera
    /// background queue, so it spins its own `Task` to do the async pipeline run and hops to the main actor for the
    /// @Published mutations.
    ///
    /// COMPRESSED-HOLD (rapid-fire burst MEMORY fix): this holds the COMPRESSED `CapturedFrame` (~3-5MB) across the
    /// whole task lifetime — including the backpressure SUSPENSION, where a burst's shots wait. It decodes the full
    /// 12MP `CGImage` (~36-48MB) only AFTER a permit is acquired, just before the obscure pass, and lets that decode
    /// free the instant the pass is done. So a long burst's waiting line stacks compressed blobs, not full-res
    /// decodes — the bound that keeps the footprint off the Jetsam ceiling. The placeholder gets a cheap proxy
    /// (a few tens of KB) for sizing, never the full original (the tray never renders a `.processing` placeholder).
    // MARK: Deferred obscure pass (the capture pipeline, #529 decomposition)
    //
    // #529: `processCapture` was one ~190-line `Task` body interleaving nine responsibilities. It is broken
    // into named steps below — WITHOUT any behaviour change. The pipeline reads as a linear sequence:
    //
    //   proxy placeholder → acquire permit → decode → run+obscure → resolve+persist
    //
    // The exactly-once contracts are unchanged and now each live in ONE place:
    //   • processingCount: the press adds +1; EXACTLY ONE of the terminal steps drops it back — the proxy-nil
    //     path, `failAndRelease(...)` (decode-nil / obscure-nil / thrown), or `resolveAndPersist(...)` (success).
    //   • the backpressure permit: acquired ONCE in `processCapture`; released ONCE by whichever terminal step
    //     the flow reaches after acquisition (`failAndRelease` or `resolveAndPersist`). The pre-acquire proxy-nil
    //     path returns before any permit exists, so it must NOT release — and does not.
    // The step helpers are the SAME statements as the old inline body, in the SAME order, with the SAME
    // MainActor hops; only the bracketing moved.
    private func processCapture(id captureID: UUID, captured: CapturedFrame) {
        Task { [weak self] in
            guard let self else { return }
            let roster = self.currentRoster()

            // (3) Placeholder + free. Enqueue the cheap proxy placeholder IMMEDIATELY, before any backpressure
            // wait, so no shot is ever dropped. A nil proxy fails the shot terminally (BEFORE any permit exists),
            // so this path returns without touching the permit pool.
            guard await self.enqueuePlaceholderOrFail(id: captureID, captured: captured) else { return }

            // (4a) BACKPRESSURE (the burst-memory cap). Acquire a permit before the heavy work; from HERE on,
            // every exit path MUST release it exactly once — the terminal helpers below own that release.
            await self.captureBackpressure.acquire()

            // DECODE-ON-DEMAND (compressed-hold fix). Decode the full 12MP `CGImage` only now, after a permit is
            // in hand. A nil decode fails the shot and releases the permit inside `failAndRelease`.
            guard let decoded = captured.decode() else {
                os_log("capture pipeline failed: decode produced no image", log: .default, type: .error)
                ShutterEventLog.shared?.record(.pipelineCompleted)
                await self.failAndRelease(id: captureID)
                return
            }
            // Format aspect: tight center crop on the upright still (matches viewfinder masks + Live movie).
            // Construction-free read so this background task never hops to MainActor for settings.
            let aspect = CaptureFormatSettings.storedPhotoAspect()
            let original = CaptureAspectCrop.crop(decoded, to: aspect) ?? decoded
            var depthPayload = captured.depthPayload
            if depthPayload != nil,
               !CaptureAspectCrop.isIdentity(
                size: CGSize(width: decoded.width, height: decoded.height), aspect: aspect) {
                // Depth map no longer matches the cropped still — fail closed to segmentation DoF.
                os_log("capture Format crop: dropping depth payload (dimensions no longer match)",
                       log: .default, type: .info)
                depthPayload = nil
            }

            // (4b) Deferred obscure pass on the serial actor, then obscure-once, then resolve + persist. Each
            // terminal branch releases the permit exactly once (fail branches via `failAndRelease`; success via
            // `resolveAndPersist`). Mode A capture-depth rides with the compressed frame until pocket seal.
            await self.runObscurePass(id: captureID, original: original, roster: roster,
                                      depthPayload: depthPayload)
        }
    }

    /// STEP 1 (#529): enqueue the placeholder for a fresh capture, or fail the shot if it can't even be proxied.
    /// Returns `true` when the placeholder was enqueued and the pipeline should continue; `false` when the shot
    /// was terminally failed here (nil proxy). Runs BEFORE any backpressure permit exists, so the fail path
    /// reconciles `processingCount` but touches NO permit (there is none to release yet).
    ///
    /// The placeholder carries a CHEAP PROXY (downscaled, ~tens of KB), NOT the full-res decode: the tray never
    /// renders a `.processing` placeholder (fail-closed — only a `.ready` item's obscured render reaches the
    /// screen), so the placeholder needs the original only for sizing, and holding the full 12MP decode here is
    /// exactly the waiting-line stack-up the compressed-hold fix removes. A nil proxy (decode failed) is surfaced
    /// as a failed card rather than holding an unusable shot.
    private func enqueuePlaceholderOrFail(id captureID: UUID, captured: CapturedFrame) async -> Bool {
        guard let proxy = captured.placeholderProxy() else {
            await MainActor.run {
                self.reviewQueue.enqueuePlaceholder(id: captureID, original: Self.tinyPlaceholderPixel)
                self.reviewQueue.markFailed(id: captureID)
                self.processingCount -= 1   // reconcile the press-time +1 (this shot failed at the proxy)
            }
            os_log("capture decode produced no proxy; capture marked failed", log: .default, type: .error)
            return false
        }
        await MainActor.run {
            self.reviewQueue.enqueuePlaceholder(id: captureID, original: proxy)   // press-time +1 already counted this shot
        }
        return true
    }

    /// STEP 2 (#529): the deferred obscure pass on the serial actor, the obscure-once render, and the resolve +
    /// persist tail. On success the placeholder RESOLVES in place to the finished, safe card; on any failure it
    /// is MARKED failed (loud, held, never leaked). Either way the in-flight count drops and the permit is
    /// released EXACTLY ONCE — the fail branches through `failAndRelease`, the success branch through
    /// `resolveAndPersist`. No exception-driven control flow: the obscure-nil case is an `ASK`, not a trap.
    ///
    /// Called only after a backpressure permit has been acquired; every path out of it releases that permit.
    private func runObscurePass(id captureID: UUID, original: CGImage, roster: [EnrolledPerson],
                                depthPayload: Data?) async {
        do {
            let (item, ms) = try await self.currentCapturePipeline().run(original: original, roster: roster)
            // The async obscure pass finished — this is the background work (#232). The rig log records it so
            // a timing rig can prove the pipeline still runs (and is FREE to trail the burst) while NO
            // feedback fired here: feedback is press-synchronous only (item 55).
            ShutterEventLog.shared?.record(.pipelineCompleted)

            // OBSCURE ONCE PER SHOT (ADR-0008 follow-on a). The pipeline returns a decided face set
            // (`blurRects`) but NO rendered image. Render the obscured image HERE, exactly once, with the
            // real saved/review-path segmentation obscurer (`captureObscurer`) — then persist that single
            // render to the pocket. This replaces the old two-obscures-per-shot waste (ellipse +
            // segmentation). The render is a value local to this scope: it flows into persist below and
            // goes out of scope as this method returns, so no EXTRA long-lived full-res copy is retained
            // (it is NOT stored on the ReviewItem — that would re-introduce the burst-memory accumulation
            // the cap-of-1 just fixed). `item.original` is non-nil for a freshly-run capture (the pipeline
            // always builds the item with the input frame as its original), but we guard rather than
            // force-unwrap so a contract change can only ever fail CLOSED (mark failed), never crash on a
            // privacy-critical path.
            //
            // FAIL-CLOSED: if there is no original, or the obscure returns nil, the capture FAILS — we mark
            // the card failed and persist/display NOTHING, exactly as the old `PocketWriter.persist` did when
            // its obscure returned nil (it returned nil, and `persistToPocket` did not append). The raw
            // original is never surfaced or written. We drop into the same terminal cleanup as the decode-nil
            // branch: mark failed, decrement the in-flight count, release the permit. No exception-driven
            // control flow — we ASK whether the obscure succeeded.
            // The style this capture DEVELOPS in — read once so the render and the persisted
            // styleToken can never disagree (a Settings flip mid-burst affects the NEXT capture).
            let captureStyle = AppSettings.storedObscureStyle()
            guard let frame = item.original,
                  let render = self.captureObscurer.obscure(frame, blurring: item.blurRects,
                                                            style: captureStyle, quality: .develop) else {
                os_log("capture pipeline failed: obscure produced no render; capture marked failed",
                       log: .default, type: .error)
                await self.failAndRelease(id: captureID)
                return
            }
            await self.resolveAndPersist(id: captureID, item: item, ms: ms, render: render,
                                         styleToken: captureStyle.token, depthPayload: depthPayload)
        } catch {
            // One generic, calm signal in the tray (the failed card carries the user-facing copy);
            // the engineering signal — WHICH stage — lives in the log, readable from a sysdiagnose
            // without attaching Xcode. `ProcessingFailed` is CustomStringConvertible (detection /
            // embedding / matching / obscuring / encoding), so the description names the stage (#19).
            // We do NOT surface a blocking alert here: the photographer may already be lining up the
            // next shot, and the held failed card is the durable, reviewable signal (fail-loud in
            // the tray, never a silent drop).
            os_log("capture pipeline failed: %{public}@", log: .default, type: .error,
                   String(describing: error))
            // A FAILED pass also "completes" the background work for this capture — record it so the rig
            // sees the pipeline trailing event on both branches. NO feedback fires here (the failure
            // surfaces loudly as a held card in review; feedback was already given at the press, marking
            // the user's commitment — item 55).
            ShutterEventLog.shared?.record(.pipelineCompleted)
            await self.failAndRelease(id: captureID)
        }
    }

    /// TERMINAL, FAIL (#529): mark a capture failed, drop the in-flight count, and release the backpressure
    /// permit — the SHARED terminal cleanup for the decode-nil, obscure-nil, and thrown-pipeline paths (they
    /// were byte-identical inline). `markFailed` drops the held original (an unobscurable frame is not
    /// retained), so this also releases the capture's full-res original. Exactly one `processingCount` decrement
    /// and exactly one permit release per capture that reached this point — the permit was acquired before any
    /// caller of this helper.
    private func failAndRelease(id captureID: UUID) async {
        await MainActor.run {
            self.processingCount -= 1
            self.reviewQueue.markFailed(id: captureID)
        }
        await self.captureBackpressure.release()
    }

    /// TERMINAL, SUCCESS (#529): resolve the placeholder to the finished card, persist the obscured render into
    /// the encrypted pocket, then hand off the badge count and release the permit. Unchanged from the old inline
    /// success tail — same MainActor hops, same #256 monotone-badge ordering, same release point.
    ///
    /// Persist the capture into the Light Table's encrypted pocket so it survives backgrounding / relaunch. The
    /// render written is the OBSCURED image (the same one the review tray shows / would save) — never the raw
    /// original; the original is held encrypted in the pocket for re-review and crypto-shredded on Develop / cut.
    /// Only a fully-decided `.ready` item with both an in-memory original and a renderable obscured image is
    /// written; a `.processing`/`.failed` item has nothing safe to persist. The AES-encrypt + disk write run OFF
    /// the main actor in a `Task.detached`, AND concurrently across the in-flight burst (burst-perf optimisation
    /// #4), so the shutter — press-synchronous and decoupled from this Task (item 55) — is never gated; only the
    /// in-memory append hops back to main.
    ///
    /// BURST-MEMORY ROOT-CAUSE FIX (persist holds the permit): we AWAIT the persist BEFORE releasing the permit,
    /// so at most `maxInFlightCaptures` decoded originals are alive across the WHOLE obscure+persist lifecycle;
    /// the rest of the burst waits holding only ~5 MB compressed blobs. `releaseOriginal` runs INSIDE
    /// `persistToPocket` only after the write SUCCEEDS; if the pocket is unavailable or the write fails it does
    /// NOT release, so the fallback can still render/save the original.
    private func resolveAndPersist(id captureID: UUID, item: ReviewItem, ms: Int, render: CGImage,
                                   styleToken: String, depthPayload: Data?) async {
        await MainActor.run {
            // NOTE: `processingCount -= 1` deliberately does NOT happen here (#256). On the success
            // path the badge is the SUM `lightTable.onTableCount + processingCount`, and the Light
            // Table count only goes UP later, inside `persistToPocket`'s `appendPersisted`. If we
            // decremented the in-flight count HERE — before the on-table count had risen — the combined
            // badge would dip by 1 and snap back up on every shot, reading as jitter across a burst.
            // We keep the resolve / timing here (they are safe to land early — they do not feed the
            // badge sum) and move the in-flight decrement to AFTER the persist appends, so the
            // hand-off is on-table +1 THEN processing -1 = a steady, monotone badge (see below).
            self.lastCaptureMs = ms
            self.reviewQueue.resolve(id: captureID, with: item)
            #if DEBUG
            RetentionProbe.log("resolved", liveOriginals: self.reviewQueue.liveOriginalCount,
                               tray: self.reviewQueue.count)
            #endif
        }
        await self.persistToPocket(item, render: render, releasingTrayOriginalFor: captureID,
                                   styleToken: styleToken, depthPayload: depthPayload)
        // MONOTONE-BADGE HAND-OFF (#256): decrement the in-flight count ONLY NOW — after `persistToPocket`
        // has run, so on the common success path `appendPersisted` has ALREADY bumped the Light Table
        // count. The badge sum is `onTableCount + processingCount`, so doing on-table +1 (in persist)
        // THEN processing -1 (here) means the combined value goes up-then-steady, never dipping -1/+1 the
        // way it did when this decrement sat in the early `MainActor.run` above. Exactly-once-per-path is
        // preserved: this is the SOLE decrement on the whole success branch. If the persist itself failed to
        // append (pocket unavailable, non-`.ready`, or a write error — the early-returns inside
        // `persistToPocket`), the on-table count did NOT rise, so a rare dip is possible in that edge case;
        // that is acceptable (the processing genuinely finished and the in-flight count MUST come back down so
        // the burst-suspend lever, which reads `processingCount > 0`, can release). `persistToPocket` never
        // throws (write failures are caught inside it), so this decrement always runs on the success branch.
        await MainActor.run {
            self.processingCount -= 1
        }
        await self.captureBackpressure.release()
    }

    /// Immediate press-instant feedback (issue #40 / item 55 revert): a visual shutter blink token PLUS the
    /// TACTILE cue, fired SYNCHRONOUSLY at the press. Loud and in-your-face by design (Carl's call) so the press
    /// is unmistakably acknowledged the moment it happens, decoupled from the deferred obscure pass. The tactile
    /// cue goes through the single `ShutterFeedback` seam, which is HAPTIC-ONLY now: the audible cue is iOS's own
    /// `capturePhoto` shutter sound, fired by the press-synchronous grab in `shutter()`, so there is no app-played
    /// sound to double it. The cue is press-synchronous, so it can never trail the burst (item 55). Main-thread
    /// only (drives @Published `shutterFlash` and the haptic API); `shutter()` is called from the SwiftUI button
    /// on the main thread.
    private func fireImmediateShutterFeedback() {
        shutterFlash &+= 1
        // The ONE tactile trigger — fired here, at the press, and nowhere else (item 55). The audible cue is the
        // OS `capturePhoto` shutter sound (the proven path), so no sound is played here to double it.
        shutterFeedback.fire()
        ShutterEventLog.shared?.record(.feedbackFired)
    }

    /// Persist a finished capture into the Light Table's encrypted pocket (issue #153), OFF the main
    /// thread. Writes the OBSCURED `render` — the one already computed once in the capture task with the
    /// saved/review-path segmentation obscurer (ADR-0008 follow-on a) — alongside the encrypted original,
    /// with the per-face metadata bridged into the store's string-typed `FaceRecord`. Only a `.ready` item
    /// with an original is written — there is nothing safe to persist for a `.processing`/`.failed` item.
    ///
    /// OBSCURE ONCE (ADR-0008 follow-on a): this used to re-obscure the original a SECOND time inside
    /// `PocketWriter.persist`. The render is now produced exactly once in `processCapture` and threaded in
    /// here, so the heavy person-segmentation pass runs once per shot. The render is the SAME quality as
    /// before (same obscurer), so the persisted image is byte-for-byte the kind of image the pocket always
    /// held — only the duplicate work is gone.
    ///
    /// THREADING (issue #40 follow-up + burst-perf optimisation #4 — concurrent pocket writes): the heavy
    /// work — AES-encrypt + four blob/sidecar writes — runs in a `Task.detached`, OFF the main actor AND
    /// concurrently across captures, NOT serialized behind one actor. The SwiftUI shutter button lives on the
    /// main actor, so running crypto / IO here would gate the next press on this finishing.
    /// `EncryptedPocketStore` is `Sendable` (all-immutable members; see its declaration), so `putUndecided` is
    /// safe to call off the main actor; only the cheap in-memory append hops back to the main actor afterwards.
    ///
    /// WHY CONCURRENT IS SAFE NOW (ADR-0008): this write used to be serialized on a single `PocketWriter`
    /// actor because the OLD monolithic `journal.enc` was a read-modify-write of one shared file — two
    /// overlapping captures would each load the journal, append their own record, and the second clobber the
    /// first (a SILENTLY dropped capture). ADR-0008 retired that shared journal for PER-ITEM sealed sidecars:
    /// each `putUndecided` mints a fresh `UUID` and writes only its own `<id>.{orig,render,thumb,meta}.enc`
    /// files. Distinct ids => distinct files => no shared mutable state, on disk or in memory — so the serial
    /// actor is no longer needed and the writes for the in-flight burst (cap 3) now OVERLAP instead of queueing
    /// one at a time. (Only `putUndecided` runs during a burst; shred/commit/reorder are user-action paths,
    /// never concurrent with a burst.) We deliberately do NOT call `session.load()` (which re-decrypts +
    /// re-decodes the WHOLE pocket on the main actor, O(table size)) — instead we append the single new frame
    /// in place via `appendPersisted`, reusing the render we already produced. The store write is the source of
    /// truth on disk; the append keeps the open surface in sync cheaply.
    ///
    /// FAIL-CLOSED is unchanged: only a `.ready` item with an in-memory original is ever persisted, and the
    /// RENDER written is the obscured image passed in (never the raw original — the original is held as
    /// encrypted scratch in the pocket and crypto-shredded on Develop / cut). The render itself is already
    /// fail-closed: `processCapture` aborts the whole capture if the obscure returned nil, so by the time we
    /// reach here `render` is a guaranteed-obscured image. A write failure is logged at error level and not
    /// silently swallowed; the in-memory review tray is unaffected. Called from `MainActor.run`; the
    /// fail-closed guards read `item` here on the main actor before handing the (value-type-safe) inputs to
    /// the background task.
    ///
    /// `releasingTrayOriginalFor` is the capture's tray id: ONLY when this write SUCCEEDS does the tray's
    /// in-RAM decoded original for that id get released (the burst-memory leak fix — the pocket now holds
    /// both the obscured render and the encrypted original, so the ~48 MB decode in the tray is redundant).
    /// The two early-returns below — pocket unavailable (`lightTable`/`pocketStore` nil, the ReviewView
    /// fallback path) and a non-`.ready`/no-original item — both leave WITHOUT releasing, which is exactly
    /// the fail-safe: when there is no pocket to re-fetch from, the original must stay so the fallback can
    /// still render/save it. A write FAILURE (persist returns nil) likewise does not release.
    @MainActor
    private func persistToPocket(_ item: ReviewItem, render: CGImage,
                                 releasingTrayOriginalFor captureID: UUID,
                                 styleToken: String, depthPayload: Data? = nil) async {
        guard let session = lightTable, let store = pocketStore else { return }
        guard item.status == .ready, let original = item.original else { return }
        let faces = item.faces.map(FaceBridge.record)
        // The opaque Click ids contributing to recognition right now — the provenance stamp's Click set
        // for this capture (names never leave the device; only the ids ride into the sealed record).
        // Captured by VALUE here, off the main-actor `self`, BEFORE the detached task: the closure must not
        // touch main-actor state.
        let clickIDs = contributingClicks.map(\.clickID)
        // CONCURRENT, OFF-MAIN write (burst-perf optimisation #4). The heavy AES-seal + four-file write runs in a
        // `Task.detached`, so it (a) does NOT run on the main actor — the press-synchronous shutter stays free —
        // and (b) is NOT serialized behind a single actor — the in-flight burst's writes (cap 3) OVERLAP. This is
        // safe because ADR-0008's per-item sidecars mean each `putUndecided` mints a fresh id and writes only its
        // own `<id>.*` files: distinct ids => distinct files => no shared mutable state, so concurrent writes for
        // different captures never contend (no lost record, the bug the old serial `PocketWriter` actor guarded).
        // `EncryptedPocketStore` is `Sendable` (all-immutable members) so it crosses the detached boundary; the
        // value-type inputs (`original`/`render` are immutable `CGImage`s, `faces` an array of value structs) are
        // `Sendable` too. AWAITED here WITHIN the capture permit (the burst-memory root-cause fix): only
        // `maxInFlightCaptures` originals are alive across obscure+persist, instead of an unbounded fan-out of
        // fire-and-forget tasks each pinning a 48 MB original. `putUndecided` no longer re-obscures — it stores
        // the `render` we computed once above (ADR-0008 follow-on a).
        //
        // The defer-clear of the shared CoreImage context (moved here from the old `PocketWriter`) runs INSIDE the
        // detached task per write: the obscure happened upstream on `sharedObscurerContext`, so we still drop its
        // intermediate GPU caches after each write to stop them ratcheting up across a burst (the "current never
        // comes down" leak). `render` is a concrete already-rendered CGImage, so clearing the context's caches
        // never invalidates it.
        //
        // FAIL-CLOSED on a write failure: the detached task returns nil (logged loud, never a silent drop), we do
        // NOT release the original (so the tray fallback can still render/save it, and reconcile can recover), and
        // the caller's permit is released exactly once on its own path regardless — no permit leak.
        // Optional Mode A depthPayload seals as `<id>.depth.enc` under the same content key (PROTOCOL §8.8).
        let receipt: PocketAppendReceipt? = await Task.detached(priority: .userInitiated) {
            defer { sharedObscurerContext.clearCaches() }
            do {
                return try store.putUndecidedWithReceipt(
                    original: original, render: render, faces: faces,
                    mode: ProvenanceStamp.Mode.capture.rawValue,
                    clickRefs: clickIDs, styleToken: styleToken, depthPayload: depthPayload)
            } catch {
                os_log("failed to persist capture to the Light Table pocket: %{public}@",
                       log: .default, type: .error, String(describing: error))
                return nil
            }
        }.value
        guard let receipt else { return }   // write failed (logged loud above); do NOT release — keep the original
        // Resumed on the main actor (this func is @MainActor; the await hopped to the detached task and back).
        session.appendPersisted(receipt, render: render, faces: faces)
        // The pocket now durably holds the obscured render AND the encrypted original for this capture, so the
        // tray's in-RAM decoded original is redundant — drop it. Keeps the item `.ready` + its faces + the
        // ring/badge counts (releaseOriginal touches neither count nor readyCount); the Light Table re-fetches
        // the original from the pocket for teach/save.
        reviewQueue.releaseOriginal(id: captureID)
        #if DEBUG
        RetentionProbe.log("released", liveOriginals: reviewQueue.liveOriginalCount, tray: reviewQueue.count)
        #endif
    }

    // MARK: Mode B — import processing (school photo batches)

    /// The in-flight import's cancellable task (ADR-0026, item #19). The attended foreground batch runs inside
    /// this task so `cancelImport()` can request finish-current-then-stop, and the importer's own
    /// `Task.isCancelled` checks observe it. nil when no import is running.
    private var importTask: Task<ModeBImporter.Result, Never>?

    /// Request the in-flight import stop (ADR-0026): finish-current-then-stop. The importer seals the photo it is
    /// mid-way through, then bails between images; everything already sealed STAYS (non-destructive). A no-op when
    /// nothing is importing. The awaiting caller receives a `.cancelled(count:failed:)` result.
    @MainActor
    func cancelImport() { importTask?.cancel() }

    /// Compose and run the Mode B importer on a picked batch (spec §6). This is the production assembly
    /// point: it wires the SAME collaborators the camera uses — the backend roster resolver (so import
    /// resolves its recognition context identically to a shutter press), the segmentation obscurer, the
    /// encrypted pocket, and the Light Table session. Each imported original is recognised at STILL
    /// fidelity (a `CaptureProcessor` at the live threshold + small-face floor, the same recipe
    /// `buildPipelines` uses for the shutter path — NOT the fast single-pass live `FrameProcessor`),
    /// obscured, sealed into the pocket, and appended to the open Light Table via `appendPersisted`.
    ///
    /// ATTENDED FOREGROUND BATCH (ADR-0026, item #19): the user watches the Light Table fill, so this owns the
    /// run-lifetime concerns the camera path doesn't need:
    ///   - KEEP-AWAKE: `isIdleTimerDisabled` is set for the run and ALWAYS cleared in a `defer`, so a long school
    ///     batch doesn't dim/lock the screen mid-import, and a thrown/cancelled run never leaves the timer wedged.
    ///   - DEFINED BACKGROUNDING: the run is wrapped in a `beginBackgroundTask`/`endBackgroundTask` assertion
    ///     (ALSO ended in the `defer`) so a brief app-switch doesn't suspend the batch the instant it backgrounds;
    ///     the importer stamps a done-count checkpoint each image, so a forced suspend resumes from the pocket
    ///     journal (the sealed prints are already on disk) rather than re-importing.
    ///   - CANCELLABLE: the importer body runs inside `importTask`, which `cancelImport()` cancels.
    ///
    /// Fail-closed on readiness: if the pocket / Light Table aren't open (no Keychain key, etc.) we
    /// return `.blocked` with a plain reason rather than silently dropping the batch.
    @MainActor
    func importImages(_ batch: ModeBImportBatch,
                      onProgress: @escaping @MainActor (_ done: Int, _ total: Int) -> Void = { _, _ in },
                      onTick: @escaping @MainActor (_ tick: ModeBImporter.ProgressTick) -> Void = { _ in }) async -> ModeBImporter.Result {
        guard let store = pocketStore, let session = lightTable else {
            return .blocked(reason: "The Light Table isn't ready yet.")
        }
        // IMPORT GUARD (review): one import at a time. A second tap while a batch is in flight must not orphan
        // the first run's cancel handle (which would leave `cancelImport()` unable to stop the original task and
        // the keep-awake/background assertions wedged). If an import is already running, refuse the new one with
        // a plain reason rather than starting a second, racing run.
        guard importTask == nil else {
            return .blocked(reason: "An import is already running. Let it finish or stop it first.")
        }
        // Still-fidelity recogniser built at the current threshold + small-face floor, exactly as the
        // shutter path's `CapturePipeline` composes its `CaptureProcessor` (see `buildPipelines`). Both
        // knobs are resolved ONCE here so the recogniser and the DEBUG diagnostics below record the same
        // operating point the import actually ran at.
        let threshold = Self.currentThreshold()
        let minFaceRatio = Self.currentMinFaceRatio()
        let processor = CaptureProcessor(
            detector: TiledFaceDetector(minFaceRatioInTile: minFaceRatio),
            pipeline: DefaultRecognitionPipeline(threshold: threshold))
        #if DEBUG
        // A-B rig: append the per-face recognition detail (best candidate + best score, even for rejected
        // strangers) to `Documents/ab-rig/diagnostics/recognition.log` so a DEVICE run can be read back
        // with `xcrun devicectl device copy from`. Logs what the pipeline decided; never re-runs it.
        let recognizer = processor.withABRecognitionDiagnostics(threshold: threshold,
                                                                minFaceRatio: minFaceRatio)
        #else
        let recognizer = processor
        #endif
        // Resume hint co-located with the pocket (ADR-0026): the importer stamps how far the batch got so a
        // forced suspend can tell an interrupted batch from no import. nil only if Application Support can't
        // resolve (never, in practice) — the importer then just runs without the hint.
        let checkpoint = Self.pocketDirectory().map(ImportCheckpointStore.init(directory:))
        let importer = ModeBImporter(context: BackendModeBContextProvider(provider: backendRoster),
                                     recognizer: recognizer,
                                     obscurer: captureObscurer,
                                     store: store,
                                     session: session,
                                     checkpoint: checkpoint)
        // KEEP-AWAKE for the run; ALWAYS cleared in the defer (a normal finish, a cancel, OR a throw).
        UIApplication.shared.isIdleTimerDisabled = true
        // DEFINED BACKGROUNDING: hold a background-task assertion so a brief app-switch doesn't suspend the batch
        // the moment it backgrounds; the expiration handler ends it (the OS reclaims time) and the importer's
        // checkpoint lets the next launch resume from the pocket. Always ended in the defer.
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "ModeBImport") { [weak self] in
            self?.cancelImport()                                   // out of background time — stop cleanly
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask); bgTask = .invalid }
        }
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask); bgTask = .invalid }
            importTask = nil
        }
        // Run the batch inside a cancellable task so `cancelImport()` reaches the importer's `Task.isCancelled`.
        let task = Task { await importer.importImages(batch, onProgress: onProgress, onTick: onTick) }
        importTask = task
        let result = await task.value
        return result
    }

}

extension ViewfinderModel: CameraSessionDelegate {
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // On the camera background (serial) queue — the ONE place `liveCadence` / `cachedLiveBlurBoxes` /
        // `hasCachedLiveDetection` are touched, so they need no lock.
        //
        // Obscure-cost probe (permanent instrument; see `ObscureCostProbe`): the whole delegate body is
        // the `frame` bucket, defer-scoped here at the top so every early return is covered. Disarmed
        // (the default) this is one switch read per frame and nothing else. The cached box set at frame
        // entry is what the two obscureOnly arms will composite with, so its count / widest box ride
        // along; the style closure is evaluated at most once per flush window, and only while armed.
        #if DEBUG || MYCLICK_DEVELOPER
        ObscureCostProbe.shared.beginFrame(width: frame.width, height: frame.height,
                                           boxes: cachedLiveBlurBoxes,
                                           style: { self.currentProcessor().liveStyle.token })
        defer { ObscureCostProbe.shared.endFrame() }
        #endif
        //
        // LIVE-DETECTION THROTTLE (build-417 cpu_resource fix). The per-frame detect -> embed -> match is
        // the dominant continuous GPU / Neural-Engine cost, and it does NOT need to run every ~18fps
        // preview frame. We run it only at `liveDetectionInterval` (~4fps (250ms)); preview frames in between are
        // displayed obscured with the LAST detection's blur boxes, and the recognised-face markers are
        // kept as-is so they don't flicker. This is PREVIEW ONLY — the shutter (`shutter()` -> the full
        // `CapturePipeline` / `CaptureProcessor` tiled multi-pass) still re-detects every captured still at
        // FULL fidelity and obscures before anything is written to Photos. The live feed is never saved.
        //
        // Refresh the developer camera-state readout live (issue #4). Read off the camera here (on its
        // background queue) and publish on main; #if-gated in the view, but cheap enough to always keep
        // current so the gated overlay never shows a stale string.
        let camState = s.debugCameraState
        let processor = currentProcessor()   // snapshot under the lock so a re-source can't tear the ref

        // POSITION-CHANGE GUARD (fail-closed across a flip). If the actual attached camera changed since
        // the last frame, the cached blur boxes belong to the OLD camera's scene; drop them and force a
        // fresh detection so a preview-only frame can never obscure the NEW scene with stale boxes. A fresh
        // cadence restarts the throttle cleanly from this frame. Resetting `hasCachedLiveDetection` makes
        // every frame force-detect until the next success re-populates the cache.
        let currentPosition = s.resolvedPosition
        if lastSeenLivePosition != currentPosition {
            lastSeenLivePosition = currentPosition
            cachedLiveBlurBoxes = []
            hasCachedLiveDetection = false
            liveCadence = LiveDetectionCadence(minInterval: liveDetectionInterval)
        }

        // SUSPEND, FOR EITHER OF TWO REASONS — a burst being obscured, or a clip recording. Both skip the
        // live overlay detect -> embed -> match entirely: NO Vision request and NO embedding on this frame.
        // `LiveDetectionSuspend` owns the decision and the reasoning for both arms; the short version is:
        //
        //   * BURST (wave-suspend-detect — the rapid-fire MEMORY / Jetsam fix). While a capture burst is
        //     being obscured AND the lever is on, the live overlay's Vision + MobileFaceNet working set is
        //     freed for the obscure pass that is tipping the process over.
        //   * RECORDING (AN4 A21 — the shared-queue STARVATION fix). This whole callback runs SYNCHRONOUSLY
        //     on the camera's sample-buffer queue, the same queue that feeds the recorder's video track. The
        //     4 Hz pass is the heaviest thing on it, and on a real phone (build 2235) it cost 39% of the
        //     picture — 212 frames over 11.60 s, 18.3 fps against a 30 fps target — and blocked the delegate
        //     queue for 871 ms in one stretch, which is where the missing sound went. So it stands down for
        //     the length of a clip. Unlike the burst arm this one answers to no toggle.
        //
        // This is LIVE PREVIEW ONLY — the shutter path's `CapturePipeline` still runs the FULL detection +
        // obscure on every captured still, so a photo captured during this window is still fully obscured
        // (fail-closed; untouched here), and a RECORDED clip is fully re-analysed frame by frame by
        // `VideoRenderWorker` Pass 1 at develop time. The live feed is never saved, so nothing a viewer ever
        // sees is decided by the pass being skipped here.
        //
        // The preview IMAGE still draws (framing is unaffected): we composite the LAST cached stranger blur
        // boxes onto the frame via `obscureOnly` — a pure CoreImage composite that runs NO ML — so strangers
        // stay blurred in the viewfinder using the pre-suspend boxes. We CLEAR the recognised-face overlay on
        // the suspend transition so no stale box floats over the moving scene, and on RESUME we force a fresh
        // detection (the cached boxes are now up to a whole burst — or a whole clip — stale). That staleness
        // is the accepted, and only, user-visible cost of the recording arm.
        let suspended = liveDetectionSuspend.shouldRunLiveDetection() == false
        if suspended {
            if !lastFrameWasSuspended {
                // ENTER suspend: clear the recognised-face overlay once (not every frame).
                lastFrameWasSuspended = true
                DispatchQueue.main.async { @MainActor in
                    self.livePreview.publishRecognisedFaces([])
                    self.stabilized = []
                }
            }
            #if DEBUG || MYCLICK_DEVELOPER
            let probeStart = ObscureCostProbe.shared.stageStartIfArmed()   // suspend-arm obscureOnly
            #endif
            let obscured = processor.obscureOnly(frame, blurring: cachedLiveBlurBoxes)
            #if DEBUG || MYCLICK_DEVELOPER
            ObscureCostProbe.shared.recordObscureOnly(startedAt: probeStart)
            #endif
            DispatchQueue.main.async { @MainActor in
                self.publishPreviewFrame(obscured, camState: camState)
            }
            return
        }
        if lastFrameWasSuspended {
            // LEAVE suspend: force a fresh detection on this frame. The cached blur boxes are up to a whole
            // burst stale and the scene has moved, so a preview-only frame must NOT reuse them (fail-closed).
            // Resetting `hasCachedLiveDetection` makes the cadence gate below force-detect until the next
            // success re-populates the cache; a fresh cadence restarts the throttle cleanly from this frame.
            lastFrameWasSuspended = false
            hasCachedLiveDetection = false
            liveCadence = LiveDetectionCadence(minInterval: liveDetectionInterval)
        }

        // DETECT this frame? The cadence gate admits the first frame and then at most once per interval.
        // Until the first SUCCESSFUL detection we force-detect every frame (fail-closed: never reuse an
        // unknown box set, never display an undetected frame).
        let detectThisFrame = !hasCachedLiveDetection || liveCadence.shouldDetect(at: CACurrentMediaTime())

        if detectThisFrame {
            // FULL live pass: detect -> embed -> match -> obscure. Fail-closed: a nil result publishes nil
            // (no clear frame). On success, cache the blur boxes so the next preview-only frames reuse them.
            #if DEBUG || MYCLICK_DEVELOPER
            let probeStart = ObscureCostProbe.shared.stageStartIfArmed()   // 4 Hz detection arm
            #endif
            let result = processor.process(frame, roster: currentRoster())
            #if DEBUG || MYCLICK_DEVELOPER
            ObscureCostProbe.shared.recordFull(startedAt: probeStart)
            #endif
            if let result {
                cachedLiveBlurBoxes = result.blurBoxes
                hasCachedLiveDetection = true
            }
            DispatchQueue.main.async { @MainActor in
                self.publishPreviewFrame(result?.image, camState: camState)
                // Real frame delta for the One-Euro cutoffs (deterministic step still owns the math; we
                // only supply `dt`). Measured from wall-clock arrival on the main thread. Now that
                // detections arrive at the throttled cadence, the delta is ~`liveDetectionInterval`; the
                // first frame and any nonsensical delta (<= 0, or a long stall e.g. after backgrounding)
                // fall back to `fallbackDt`, and the 0.5s cap still guards a stall. The stabilizer is
                // stepped ONLY on detection frames (with the real detections), so the One-Euro `dt`
                // matches the true interval between detections — preview-only frames must NOT step it.
                guard self.isPreviewPublishingEnabled else { return }
                let now = CACurrentMediaTime()
                let dt: CGFloat
                if let last = self.lastFrameClock {
                    let raw = CGFloat(now - last)
                    dt = (raw > 0 && raw <= 0.5) ? raw : self.fallbackDt
                } else {
                    dt = self.fallbackDt
                }
                self.lastFrameClock = now
                // Temporally smooth the boxes (main thread, where `stabilized` lives). On a nil/failed
                // frame we step with EMPTY detections rather than clearing outright, so the markers AGE
                // OUT over `maxMisses` frames instead of blinking off on a single dropped frame — the
                // calmer behaviour, and it matches the flicker tolerance we already apply per-face.
                let detections = result?.recognised ?? []
                self.stabilized = self.stabilizer.step(previous: self.stabilized,
                                                       detections: detections,
                                                       dt: dt,
                                                       params: self.stabilizeParams,
                                                       maxMisses: self.stabilizeMaxMisses)
                let faces = self.stabilized.map(\.recognised)
                self.livePreview.publishRecognisedFaces(faces)
                // Silent face-follow AF (no yellow reticle) while idle — recognised faces only.
                let imgSize = CGSize(width: frame.width, height: frame.height)
                self.focus.tickFaceFollow(
                    faces: faces,
                    imageSize: imgSize,
                    isFrontCamera: currentPosition == .front)
            }
        } else {
            // PREVIEW-ONLY frame: NO detection. Obscure the new frame with the cached blur boxes (the SAME
            // obscurer, so the blur is pixel-identical to a freshly-detected frame — only the box SET is up
            // to one interval stale, which is fine for the live preview). When the cached set is empty this
            // is a cheap passthrough (no GPU composite). Fail-closed: a nil obscure publishes nil. We do NOT
            // touch the stabilizer, `recognisedFaces`, or `lastFrameClock` here — the markers are KEPT from
            // the last detection so they don't flicker, and the One-Euro `dt` stays measured between real
            // detections only.
            #if DEBUG || MYCLICK_DEVELOPER
            let probeStart = ObscureCostProbe.shared.stageStartIfArmed()   // preview-only obscureOnly
            #endif
            let obscured = processor.obscureOnly(frame, blurring: cachedLiveBlurBoxes)
            #if DEBUG || MYCLICK_DEVELOPER
            ObscureCostProbe.shared.recordObscureOnly(startedAt: probeStart)
            #endif
            DispatchQueue.main.async { @MainActor in
                self.publishPreviewFrame(obscured, camState: camState)
            }
        }
    }

    /// Main-queue preview publish — skipped while Light Table (or any non-camera surface) has paused
    /// the ring's `@ObservedObject` re-render storm (X38).
    @MainActor
    private func publishPreviewFrame(_ image: CGImage?, camState: String) {
        guard isPreviewPublishingEnabled else { return }
        // A FRAME ARRIVED, so the camera is running — clear any stale `.starting` / `.denied` / `.noInput`
        // message state (precedent: `EnrolmentModel.offer(frame:cameraIsFront:)`). Deliberately keyed on
        // frame ARRIVAL, not on `image != nil`: a nil image is the fail-closed "the processor produced
        // nothing safe to show" case, and the camera is still very much running — frame-first rendering
        // then correctly shows the spinner, not a false "no camera" message. `publishCameraState` swallows
        // the same-value write, so this costs one comparison per frame and publishes once per open.
        publishCameraState(.running)
        // AF99c: both of these land on `livePreview`, NOT on this model — they fire at camera rate
        // (18 fps cap) and used to invalidate every observer of `ViewfinderModel`, including the whole
        // ring shell. Only the views that draw them observe the store now. Same gate, same cadence,
        // same values; only the notification audience changed.
        livePreview.publishFrame(image, camState: camState)
        liveFrameStore.publish(image)   // card frosted backdrop (1 Hz via LiveFrameStore)
    }

    func cameraSession(_ s: CameraSession, didFailInputWith reason: CameraInputFailure) {
        // The session has no usable video input. Without surfacing this the viewfinder would sit on its
        // "waiting for a safe frame" spinner forever with no explanation — a frozen black screen. Project
        // rule: no silent fallbacks. Both causes now route to an INLINE message drawn where the spinner
        // would be (`LivePreviewLayer`), not to a modal alert:
        //   - permissionDenied -> `.denied`, which draws the message PLUS an Open-Settings button (the
        //     user can act on this one);
        //   - noInput          -> `.noInput`, which draws a message with no button, because there is
        //     nothing in Settings to fix — the camera is absent, or another app is holding it.
        //
        // `.noInput` no longer writes `lastError`. That channel is the "Capture failed" alert, which
        // still carries the genuinely transient, genuinely alert-worthy failures (a photo that didn't
        // save, a recording that wouldn't start, a video that couldn't be written). A missing camera is a
        // persistent state of the surface, not an event — an alert for it is dismissable, and once
        // dismissed it left nothing behind.
        //
        // Delivered on the camera background queue; `onMain` owns the hop, and takes both writes in ONE
        // hop so the state and the frame can never be observed disagreeing (a body pass that saw `.denied`
        // while the old frame was still published would draw the stale frame under frame-first, and no
        // further frame would arrive to correct it).
        onMain {
            switch reason {
            case .permissionDenied: self.publishCameraState(.denied)
            case .noInput:          self.publishCameraState(.noInput)
            }
            // DROP THE STALE FRAME. Rendering is frame-first (a delivered frame always beats the state),
            // which is what stops a stale state blacking out a working camera — but it cuts both ways:
            // `stop()` does not clear `displayImage`, so without this a mid-session loss (access revoked in
            // Settings, the camera seized by another app, an `AVCaptureSessionRuntimeError`) would leave
            // the last good frame frozen on screen with the message unreachable behind it. This delegate is
            // the one authoritative "there is no input" signal, so it is the one place where dropping the
            // frame is provably correct rather than a guess — and it is already what
            // `CameraSession.sessionRuntimeError` documents as the behaviour here ("an honest error instead
            // of a frozen last frame"). Self-healing either way: if a frame does arrive after all, it
            // republishes and wins.
            self.livePreview.clearDisplayFrame()
        }
    }

    /// A video recording finished (video/Live-Photo spine, Stage B). Delivered on AVFoundation's background queue.
    /// On a clean finish, seal + enqueue the clip; on an error with no usable file, drop it (fail-loud in the log,
    /// never a leak — nothing unobscured is ever developed).
    func cameraSession(_ s: CameraSession, didFinishRecordingTo url: URL, error: Error?,
                       geometry: CaptureGeometry) {
        // A non-nil error can still leave a usable file (a max-duration stop), but a hard failure may not — guard
        // on the file existing before sealing it. Either way, hop to the main actor for the pocket / Light Table.
        let usable = FileManager.default.fileExists(atPath: url.path)
        Task { @MainActor in
            self.livePhotoAutoStopWorkItem?.cancel()
            self.livePhotoAutoStopWorkItem = nil
            self.isRecordingVideo = false
            self.recordingStartedAt = nil
            // A37 — release the orientation hold on the terminal path too, so a recording that ends without a
            // `stopVideoRecording` (max duration, a writer error) can never strand the interface pinned.
            self.recordingOrientation = nil
            self.rotationHeldDuringRecording = false
            self.rotationHeldNoticeTask?.cancel()
            self.rotationHeldNoticeTask = nil
            self.recordingUsesAudioCues = false
            self.videoRenderWorker?.setRecording(false)
            // Recording ended (stop may have already synced); re-apply any stashed Format values.
            self.syncCaptureFormatToSession()
            guard usable else {
                self.armLiveShutterStill()
                // Through the journal, not a bare remove: the registration exists whether or not the recorder
                // produced a usable file, so it must be settled here too or it lingers as phantom work.
                self.destroyScratchRecording(at: url)
                if let error { self.lastError = "That video couldn't be saved. \(error.localizedDescription)" }
                return
            }
            await self.processVideoCapture(url: url, geometry: geometry)
        }
    }
}

/// BURST-MEMORY BACKPRESSURE for the rapid-fire capture crash (the MEMORY one). An async permit pool: at
/// most `maxInFlight` `acquire()` calls succeed without suspending; further callers SUSPEND until a holder
/// `release()`s. It is the bound on how many captures hold a full-res un-obscured original in the active
/// heavy pipeline at once — so a long rapid-fire burst can't pile queued originals up and trip Jetsam.
///
/// WHY AN ACTOR + CONTINUATIONS, not a `DispatchSemaphore`: the wait must be ASYNC (it suspends a `Task`,
/// never blocks a thread — a blocked thread in the capture path would itself stall the burst). The actor
/// serialises the permit count safely off the main actor; an FCFS waiter queue makes the pacing fair (the
/// earliest-queued shot proceeds first) so no shot is starved. Nothing is ever dropped — backpressure only
/// PACES the heavy work; the placeholder for every press is already in the tray before `acquire()` is called.
actor CaptureBackpressure {
    /// Permits currently available. Starts at the cap; an `acquire` that finds one > 0 takes it immediately,
    /// otherwise the caller is parked on `waiters` until a `release` hands a permit straight to them.
    private var available: Int
    /// FCFS queue of suspended acquirers. A `release` resumes the FRONT waiter (handing it the permit) rather
    /// than bumping `available`, so a just-freed slot goes to the longest-waiting shot, never to a latecomer.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxInFlight: Int) {
        // At least one permit, always — a zero cap would deadlock every capture. Guards a misconfiguration.
        self.available = max(1, maxInFlight)
    }

    /// Take a permit, suspending until one is free. Pairs 1:1 with `release()`.
    func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            waiters.append(cont)
        }
    }

    /// Return a permit. If a caller is waiting, hand the permit DIRECTLY to the front waiter (resume it)
    /// rather than incrementing `available`, so the permit count stays exactly the cap and the freed slot
    /// goes to the earliest-queued capture. Otherwise the permit returns to the pool.
    func release() {
        if !waiters.isEmpty {
            let cont = waiters.removeFirst()
            cont.resume()
        } else {
            available += 1
        }
    }
}

/// Late-binding relay for the teach -> roster-refresh hook (spec §14 / finding 9). The correction
/// service's `onTaught` closure must be constructed inside `ViewfinderModel.init` BEFORE `self` is fully
/// initialised (Swift forbids capturing `self` there), so the closure captures this small box instead and
/// the real handler — `{ [weak self] in self?.refreshRoster() }` — attaches right after `super.init()`.
/// The closure holds the relay strongly; the relay holds the model weakly, so there is no cycle.
private final class CorrectionTeachRelay {
    var handler: () -> Void = {}
    func fire() { handler() }
}

#if DEBUG
/// DEBUG burst-memory leak diagnosis. Appends one JSONL line per capture event to
/// `Documents/retention-probe.jsonl`: how many tray items still hold a full-res decoded original, plus the
/// CoreImage / IOSurface / phys_footprint at that instant. A real burst then shows whether `releaseOriginal`
/// actually frees the decoded originals or a retained COPY survives — and where. Numbers only, never pixels.
/// Gated by the `-RetentionProbe` launch arg so normal runs and the suite never write it. The first event of a
/// process TRUNCATES the file so each run is clean.
enum RetentionProbe {
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("-RetentionProbe") }
    @MainActor private static var started = false

    @MainActor
    static func log(_ stage: String, liveOriginals: Int, tray: Int) {
        guard enabled else { return }
        let snap = MemoryBreakdown.snapshot()
        func mb(_ name: String) -> Int { Int((snap.categories.first { $0.name == name }?.mb ?? 0).rounded()) }
        let foot = Int((MemoryProbe.physFootprintMB() ?? 0).rounded())
        // Monotonic timestamp (seconds since boot) so the gap between consecutive `released` events measures the
        // per-shot save cadence — flat gaps across a burst prove the ADR-0008 sidecar write is O(1) (no
        // progressive slowdown); growing gaps would mean the metadata write still scales with the table.
        let t = (ProcessInfo.processInfo.systemUptime * 1000).rounded() / 1000
        let line = "{\"t\":\(t),\"stage\":\"\(stage)\",\"liveOriginals\":\(liveOriginals),\"tray\":\(tray)," +
            "\"coreImageMB\":\(mb("CoreImage")),\"ioSurfaceMB\":\(mb("IOSurface")),\"footprintMB\":\(foot)}\n"
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let data = line.data(using: .utf8) else { return }
        let url = docs.appendingPathComponent("retention-probe.jsonl")
        if !started {
            started = true
            try? data.write(to: url)   // fresh file for this run
            return
        }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            h.seekToEndOfFile()
            h.write(data)
        } else {
            try? data.write(to: url)
        }
    }
}
#endif
