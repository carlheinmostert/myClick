import AVFoundation
import CoreImage
import CoreGraphics
import CoreMedia
import CoreVideo
import os
import QuartzCore
import UIKit

/// A device-independent view of one `AVCaptureDevice.Format`, reduced to exactly the four facts the
/// streaming-format decision needs (issue #153 item 55 wedge fix). The real bug — pinning a 48MP photo-class
/// format that an `AVCaptureVideoDataOutput` cannot stream — wedged the system camera service on device and was
/// invisible to the simulator (the whole path early-returns under the rig). `AVCaptureDevice.Format` cannot be
/// constructed in a test, so the decision is lifted onto THIS plain struct, which CAN be, giving the regression a
/// device-free seam to pin. `CameraSession.selectHighestResolutionVideoFormat()` maps each real format to one of
/// these and feeds the list to `chooseStreamingFormatIndex`.
struct VideoFormatCandidate {
    /// Video dimensions from `CMVideoFormatDescriptionGetDimensions`.
    let width: Int
    let height: Int
    /// The maximum frame rate the format supports (max over its `videoSupportedFrameRateRanges`). A format that
    /// cannot sustain >= 30fps is a still-photo format, not a streamable video one.
    let maxFrameRate: Double
    /// True only for the bi-planar 4:2:0 pixel formats an `AVCaptureVideoDataOutput` streams continuously
    /// (`420v` / `420f`). A 48MP photo-class format reports a non-streaming subtype here, which is the tell.
    let isStreamingPixelFormat: Bool
}

protocol CameraSessionDelegate: AnyObject {
    /// Throttled live frames for the viewfinder loop (delivered on a background queue).
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage)
    /// The session failed to attach a video input (no usable camera for the requested position). The
    /// owner should surface a loud error state rather than waiting on frames that will never arrive.
    /// Delivered on a background queue. Default no-op so non-enrolment callers can ignore it.
    func cameraSessionDidFailInput(_ s: CameraSession)
}

extension CameraSessionDelegate {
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

final class CameraSession: NSObject {
    weak var delegate: CameraSessionDelegate?
    let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "camera.myclick.session")
    private let ciContext = CIContext()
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
    /// `.oriented(...)` for a delivered frame (computed in `captureOutput`, applied by `decode(_:orientation:)`).
    /// Observability only — it records what the existing pipeline already computes; it changes nothing about
    /// what is computed or applied.
    private(set) var lastOrientation: CGImagePropertyOrientation = .up

    /// DIAGNOSTIC (front/selfie attach failure, issue #67 readout): the EXACT outcome of the last
    /// flip/select swap, recorded at the precise step that decided it. Observability only — it records
    /// what the existing swap path already does; it changes NO switching behaviour. Surfaced via
    /// `debugCameraState` so the viewfinder `cam` line shows why a flip-to-front stayed on back.
    /// Candidate values (set by `makeInput` and `swap`):
    ///   - `"<pos>: device-nil"`            — `AVCaptureDevice.default(...)` returned nil for that position.
    ///   - `"<pos>: input-throw: <desc>"`   — `AVCaptureDeviceInput(device:)` threw.
    ///   - `"flip-><pos>: ABORT (<reason>)"`— acquire failed; the prior makeInput reason is folded in.
    ///   - `"flip-><pos>: canAddInput=FALSE (session rejected; reAdd previous) | preset=<p> zsl=<b> rc=<b>"`
    ///   - `"flip-><pos>: OK"`              — new input added successfully.
    ///   - `"flip-><pos>: re-added previous"`/`"flip-><pos>: input-less"` — recovery outcomes.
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
    /// True once a video input has successfully attached. Read by the owner so a session that came up
    /// with no input is observable (fail loud) rather than sitting on an eternal spinner.
    private(set) var hasInput: Bool = false

    /// Read-only accessors for the device probe (issue #153 item 55 wedge fix; numbers only — no pixels). The pinned
    /// video format's dimensions (the saved-still resolution since item 55) and whether the session is running, so a
    /// real-device `-CameraFormatProbe` run can confirm a STREAMABLE format was pinned and the session actually ran.
    /// `(0, 0)` when no input is attached. Observability only.
    var pinnedFormatDimensions: (width: Int, height: Int) {
        guard let device = videoInput?.device else { return (0, 0) }
        let d = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        return (Int(d.width), Int(d.height))
    }
    /// Whether the underlying capture session is currently running. Mirrors `AVCaptureSession.isRunning` for the probe.
    var isSessionRunning: Bool { session.isRunning }
    /// The last capture-session runtime-error description seen this process, nil if none. For the probe's readout.
    var lastRuntimeErrorDescription: String? { lastRuntimeError }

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

    /// Cached window-scene interface orientation, used to choose the upright
    /// `CGImagePropertyOrientation`. Updated on the MAIN thread (configure + device-orientation
    /// notifications) and read on the camera background `queue`, so all access goes through the lock.
    private let orientationLock = NSLock()
    private var cachedInterfaceOrientation: UIInterfaceOrientation = .portrait

    // Throttle detection to ~18fps regardless of camera frame rate.
    private var lastFrameTime: CFTimeInterval = 0
    private let minFrameInterval: CFTimeInterval = 1.0 / 18.0

    /// The most recent live frame from the video-data output, cached for the SILENT still grab (issue #153
    /// item 55). The shutter sound used to TRAIL the burst because the still was taken with
    /// `AVCapturePhotoOutput.capturePhoto`, and iOS plays its OWN system shutter sound when each capture
    /// round-trip COMMITS — under rapid fire those commits queue and resolve after the finger lifts, so the
    /// OS sound landed after the burst ended. Reading the still from the live video frame instead emits NO
    /// system sound, so the only shutter cue is the app's own press-synchronous one (`ShutterFeedback`),
    /// which can neither double-fire nor trail. This is the press-instant frame (the freshest delivered),
    /// so it stays ZERO-shutter-lag in spirit: the grab is the frame from the moment of the press, not a
    /// sensor round-trip.
    ///
    /// CACHED AS A RAW BUFFER, NOT A DECODED `CGImage` (battery/thermal — issue #153 item 55 review). Every
    /// delivered sample buffer is cached here as a cheap `CVPixelBuffer` RETAIN plus the upright orientation
    /// computed for it — NOT a `CIContext.createCGImage` decode. The expensive decode happens only ONCE per
    /// shot, inside `capturePhoto`, on the actual press; the live detection delegate keeps its own throttled
    /// (~18fps) decode. So caching for the still adds no per-frame `CIContext` work at all — the camera serial
    /// queue does the same decode rate it did before item 55 (detection only), plus one decode per press.
    /// (An earlier item-55 cut decoded every buffer here at full camera framerate; that ~1.7x continuous
    /// `CIContext` cost on the A14 min target is what this buffer-retain design removes.)
    ///
    /// Written on the camera `queue` (every sample buffer, UNthrottled — the throttle is for the detection
    /// delegate only) and read on the `queue` by `capturePhoto`, so all access goes through `latestFrameLock`.
    /// Nil until the first frame arrives (a capture before any frame fails loud). The SimRig path has no real
    /// buffers, so it seeds a ready-made `CGImage` via `seededStill` instead (see `configureSimRig`).
    private let latestFrameLock = NSLock()
    private var latestBuffer: CVPixelBuffer?
    private var latestBufferOrientation: CGImagePropertyOrientation = .up
    /// SimRig-only still seed (issue #153 item 55): the device-shaped `CGImage` the camera-less rig grabs on a
    /// press, since the rig never produces real `CVPixelBuffer`s. Nil off the rig. Guarded by `latestFrameLock`.
    private var seededStill: CGImage?

    /// The maximum pixel AREA a pinned video format may have (issue #153 item 55 wedge fix). 4032 x 3024 is the
    /// full-sensor STREAMABLE video resolution (~12MP) on the A14 min target and remains a sane streaming ceiling
    /// on newer devices. The cap deliberately EXCLUDES the 48MP+ photo-class formats (e.g. 8064 x 6048) that the
    /// iPhone 17 Pro exposes: an `AVCaptureVideoDataOutput` cannot stream those continuously, and forcing one as
    /// `activeFormat` under `.inputPriority` makes the session fail to run — which the self-heal loop then re-pins
    /// repeatedly, hammering and WEDGING mediaserverd (the camera then won't initialise until a reboot). Capping to
    /// the largest genuinely-streamable format keeps the saved still full-resolution without ever touching a format
    /// the data output can't sustain.
    static let maxStreamingFormatArea = 4032 * 3024

    /// Set true the moment the capture session reports a runtime error after we pinned a format (issue #153 item 55
    /// wedge fix). Once the session has REJECTED a pinned format, `selectHighestResolutionVideoFormat()` becomes a
    /// permanent no-op for the rest of the process, so the self-heal recovery loop can never re-pin a format the
    /// session already refused — the exact loop that hammered mediaserverd. Written on the main thread (the runtime
    /// -error notification) and read on the camera `queue`; a single bool flip is atomic enough for the guard.
    private var formatPinDisabled = false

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
        // Observe capture-session RUNTIME errors (issue #153 item 55 wedge fix). If the session fails to run after
        // we pinned a format, this is the signal that the pinned format was rejected — `sessionRuntimeError` then
        // disables further pinning so the self-heal loop can never re-hammer the camera service. Registered on every
        // configure() and removed in stop()/deinit alongside the orientation observer (the session object survives a
        // stop(), so re-registering on a re-appear without removing would double-subscribe).
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sessionRuntimeError(_:)),
            name: AVCaptureSession.runtimeErrorNotification,
            object: session)
        refreshInterfaceOrientation()

        // Inputs/outputs survive a stop() (only stopRunning() is called), so configuring them again on a
        // re-appear (e.g. returning from Settings) double-adds the input: canAddInput becomes false, the
        // failure path nils videoInput, and the live input is orphaned -> the flip then jams. Set up the
        // session graph ONCE. (#99)
        guard !isConfigured else { return }
        isConfigured = true

        // CAMERA-LESS SIMULATOR RIG (issue #153 item 55). On a Simulator there is no camera, so the real
        // session graph below would fail to attach an input and fire the loud `.noInput` path. When a rig is
        // active (`SimRig.active`) we SKIP the real `AVCaptureSession` entirely and instead feed device-shaped
        // frames into the same caches the real path writes, so the real press path (`capturePhoto` -> the
        // obscure pipeline -> review) runs end to end with no hardware. Runtime-gated, so this is identical,
        // dormant code on a real device — never a `#if simulator` that compiles out and so can't be trusted.
        if SimRig.active { configureSimRig(); return }

        // Drive resolution from the DEVICE FORMAT, not a session preset (issue #153 item 55 review). The still
        // now comes from the live video-data-output frame (see `capturePhoto`), so the video frame's resolution
        // IS the saved photo's resolution — and `.photo` preset hands the data output a low preview-sized frame
        // (~1080-1920 wide), materially below the full sensor still. `.inputPriority` lets us pin the device's
        // highest-resolution video format instead, so the obscured render written to Photos is full-resolution.
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        addInput(for: position)
        selectHighestResolutionVideoFormat()
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        configureResponsiveCapture()
        pinConnectionMirroringOff()
        session.commitConfiguration()
    }

    /// THE PURE, DEVICE-FREE FORMAT DECISION (issue #153 item 55 wedge fix). Given a device's formats reduced to
    /// `VideoFormatCandidate`s, return the INDEX of the largest-area candidate that is genuinely STREAMABLE by an
    /// `AVCaptureVideoDataOutput` — `maxFrameRate >= 30 && isStreamingPixelFormat && (width * height) <= maxArea`.
    /// Returns nil when none qualify (so the caller leaves the preset's format untouched and logs loud — no silent
    /// fallback). Deterministic: on equal area the FIRST (lowest index) wins, so the choice never depends on the
    /// device's format ordering.
    ///
    /// This is the regression seam the wedge bug lacked. The previous code took `device.formats.max { area }` with
    /// no streamability test, so on the iPhone 17 Pro it picked a ~48MP photo-class format the data output cannot
    /// stream, the session failed to run, and the recovery loop hammered mediaserverd. Because `AVCaptureDevice.Format`
    /// can't be constructed in a test, that bug could not be pinned; lifting the decision onto this plain function makes
    /// it unit-testable, so `CameraFormatChoiceTests` can prove a 48MP format is never chosen.
    static func chooseStreamingFormatIndex(_ candidates: [VideoFormatCandidate],
                                           maxArea: Int = CameraSession.maxStreamingFormatArea) -> Int? {
        let minimumStreamingFrameRate = 30.0
        var bestIndex: Int?
        var bestArea = -1
        for (index, candidate) in candidates.enumerated() {
            let area = candidate.width * candidate.height
            guard candidate.maxFrameRate >= minimumStreamingFrameRate,
                  candidate.isStreamingPixelFormat,
                  area <= maxArea else { continue }
            // Strict `>` keeps the FIRST candidate on an area tie (deterministic tie-break), independent of order.
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// Pin the attached camera to its highest-resolution STREAMABLE video format (issue #153 item 55 review; wedge
    /// fix). Since item 55 the saved still is the live video-data-output frame, so the video format's dimensions ARE
    /// the saved photo's dimensions. With the default `.photo` preset the data output delivers a low preview-sized
    /// frame (materially below the full sensor still), which would silently downgrade every Mode A capture. We run on
    /// `.inputPriority` (set in `configure()`) and choose, among the device's STREAMABLE formats (see
    /// `chooseStreamingFormatIndex`), the one with the largest pixel area within `maxStreamingFormatArea` — typically
    /// the full-sensor video format (e.g. ~4032x3024). It deliberately never pins the 48MP+ photo-class formats the
    /// iPhone 17 Pro exposes, which a data output cannot stream and which wedged mediaserverd before this fix.
    ///
    /// SELF-DISABLING after a session runtime error (`formatPinDisabled`): once the session has rejected a pinned
    /// format, this is a permanent no-op, so the self-heal loop can never re-pin a refused format and hammer the
    /// camera service. No-op-safe otherwise: no input, no streamable format, or a lock failure all leave the preset's
    /// format untouched (logged loud — no silent fallback), so capture still works at whatever the preset chose.
    /// Must be called inside a session configuration block, after the input is attached.
    private func selectHighestResolutionVideoFormat() {
        // Never re-pin after the session has rejected a pinned format (wedge guard) — the recovery loop calls this,
        // so this single guard is what stops it re-hammering a bad format.
        guard !formatPinDisabled else { return }
        guard let device = videoInput?.device else { return }
        let formats = device.formats
        let candidates = formats.map { format -> VideoFormatCandidate in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let maxRate = format.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
            let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let streaming = (subtype == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                             || subtype == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            return VideoFormatCandidate(width: Int(dims.width), height: Int(dims.height),
                                        maxFrameRate: maxRate, isStreamingPixelFormat: streaming)
        }
        guard let chosenIndex = Self.chooseStreamingFormatIndex(candidates) else {
            // No streamable format within the ceiling. DO NOT pin (project rule: no silent fallbacks) — leave the
            // preset's format so the data output keeps streaming, and log LOUD so this is never silent.
            log.error("camera: no streamable video format within \(CameraSession.maxStreamingFormatArea, privacy: .public)px ceiling; leaving preset format")
            return
        }
        let best = formats[chosenIndex]
        do {
            try device.lockForConfiguration()
            device.activeFormat = best
            device.unlockForConfiguration()
            let d = CMVideoFormatDescriptionGetDimensions(best.formatDescription)
            log.info("camera: pinned highest-res streamable video format \(d.width, privacy: .public)x\(d.height, privacy: .public)")
        } catch {
            // Fail LOUD in the log (project rule: no silent fallbacks) but do not crash — the session keeps the
            // preset's format, so capture still works, just at the preview resolution we were trying to beat.
            log.error("camera: could not lock device to pin highest-res format: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Configure the camera-less SimRig path (issue #153 item 55): no `AVCaptureSession`, just a device-shaped
    /// frame seeded into the caches the real video path writes. `hasInput` is set true so the owner's fail-loud
    /// `.noInput` UI never shows; the still seed (`seededStill`) is set immediately so a press the instant the
    /// rig loads already has a frame to grab. `start()` then pushes the same frame once to the detection delegate
    /// so the live preview renders (the shutter button sits over it). The rig has no real `CVPixelBuffer`s, so it
    /// seeds a ready-made `CGImage` rather than the buffer cache the camera path uses. DEBUG-rig only at the call
    /// site (gated by `SimRig.active`), but plain runtime code so the device build is byte-identical and just
    /// never enters it.
    private func configureSimRig() {
        hasInput = true
        let frame = DeviceShapedImage.portrait()
        latestFrameLock.lock(); seededStill = frame; latestFrameLock.unlock()
        simRigSeedFrame = frame
    }

    /// The device-shaped frame the SimRig feeds (nil off the rig). Held so `start()` can push it once to the
    /// detection delegate on the camera queue, mirroring a real frame delivery, so the preview renders. Written
    /// in `configureSimRig` on the main thread, which completes before `start()` dispatches the queue read.
    private var simRigSeedFrame: CGImage?

    /// Belt-and-suspenders for the camera-flip/mirror bug (issue #4): pin AVFoundation's own mirroring
    /// OFF on the video-data-output connection so it never adds a mirror on top of the deterministic
    /// `.oriented(...)` transform we already apply in `decode(_:orientation:)`. Without this, AVFoundation can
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

    /// Zero-shutter-lag + responsive capture (issue #40). These were the still output's "make the grab
    /// instant" settings while the still came from `AVCapturePhotoOutput.capturePhoto`.
    ///
    /// VESTIGIAL SINCE item 55: the still is now grabbed SILENTLY from the live video frame (see
    /// `capturePhoto`), because `capturePhoto`'s OS shutter sound trailed the burst. The `photoOutput` stays
    /// in the session graph only so the camera-flip diagnostics can still read its ZSL/responsive state, and
    /// this config is left applied (harmless — the output is never triggered). Press-instant freshness now
    /// comes from caching the latest video frame, not from ZSL. RESOLUTION now comes from the pinned highest-
    /// resolution video format (`selectHighestResolutionVideoFormat`), not from this still output — so the
    /// saved photo is the full-sensor frame, not a preview-sized one. Each setting is capability-gated
    /// (`isXxxSupported`) — older devices simply skip it, never a crash. Must be set INSIDE the session
    /// configuration block AND after the output is added (these are properties of the configured output).
    ///
    /// FAIL-CLOSED is unaffected throughout: the still is processed in-memory and the obscured result written;
    /// the raw frame never touches disk.
    private func configureResponsiveCapture() {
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

    /// DIAGNOSTIC readout (issue #153 item 55 wedge fix): the description of the LAST capture-session runtime error,
    /// nil if the session has never reported one. Surfaced to the device probe so a pull can confirm the session
    /// stayed clean after the format-choice fix. Observability only — set by `sessionRuntimeError`, read by the probe.
    private(set) var lastRuntimeError: String?

    /// Capture-session RUNTIME-error handler (issue #153 item 55 wedge fix). The session posts this when it fails to
    /// run — the symptom of pinning a format the data output cannot stream. We FAIL LOUD (log the AVError code) and
    /// permanently disable format pinning for this process, so the self-heal recovery loop can never re-pin the
    /// rejected format and hammer mediaserverd. We do NOT try to re-run the session here: the disabled pin means the
    /// next configure path keeps the preset's streamable format. Posted on an arbitrary thread; the bool flip and the
    /// string write are cheap and the values are only read for the wedge guard and the diagnostic readout.
    @objc private func sessionRuntimeError(_ note: Notification) {
        let avError = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
        let code = avError.map { "\($0.code.rawValue)" } ?? "unknown"
        let description = avError?.localizedDescription ?? "unknown runtime error"
        lastRuntimeError = "AVError \(code): \(description)"
        formatPinDisabled = true
        log.error("camera: capture session RUNTIME ERROR (AVError \(code, privacy: .public)): \(description, privacy: .public) — format pinning DISABLED for this process (wedge guard)")
    }

    /// Reads the window-scene interface orientation and stores it under the lock. The scene read
    /// touches `UIApplication`, which is main-thread-only — hop to main if we're not already there.
    private func refreshInterfaceOrientation() {
        if Thread.isMainThread {
            let io = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.interfaceOrientation ?? .portrait
            orientationLock.lock()
            cachedInterfaceOrientation = io
            orientationLock.unlock()
        } else {
            DispatchQueue.main.async { [weak self] in self?.refreshInterfaceOrientation() }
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
                // DIAGNOSTIC (issue #67): this is the CONFIRMED symptom — the session REFUSED the front
                // input (`canAddInput=FALSE`) and we re-added the previous (back) camera, so the flip
                // silently stayed on back. Capture the photoOutput/ZSL state at this exact moment, since
                // an active zero-shutter-lag / responsive-capture config on the still output is the prime
                // suspect for the session rejecting the second video input.
                self.lastSwapReason = "flip->\(targetTag): canAddInput=FALSE (session rejected; reAdd previous)"
                self.log.error("camera: flip->\(targetTag, privacy: .public) canAddInput=FALSE; reAdd previous | preset=\(self.session.sessionPreset.rawValue, privacy: .public) zsl=\(self.photoOutput.isZeroShutterLagEnabled, privacy: .public) rc=\(self.photoOutput.isResponsiveCaptureEnabled, privacy: .public)")
            } else {
                // Neither the new nor the previous input could be attached. Mark input-less so the
                // self-heal below re-acquires SOME camera (it never gives up silently, and fails loud
                // via the existing path only after the retry cap).
                self.videoInput = nil
                self.hasInput = false
                // DIAGNOSTIC (issue #67): neither input attached — left input-less for the self-heal.
                // Same preset/ZSL snapshot as above, since it is the same suspected rejection cause.
                self.lastSwapReason = "flip->\(targetTag): input-less (neither added)"
                self.log.error("camera: flip->\(targetTag, privacy: .public) input-less; neither added | preset=\(self.session.sessionPreset.rawValue, privacy: .public) zsl=\(self.photoOutput.isZeroShutterLagEnabled, privacy: .public) rc=\(self.photoOutput.isResponsiveCaptureEnabled, privacy: .public)")
            }

            // Re-pin the highest-resolution video format for whatever input ended up attached (issue #153 item 55
            // review). A freshly acquired input device carries its OWN default `activeFormat`, which under the
            // `.inputPriority` preset is NOT the full-sensor one — so a flip would otherwise silently drop the
            // saved-still resolution. No-op-safe when input-less (it guards on `videoInput`).
            self.selectHighestResolutionVideoFormat()
            self.pinConnectionMirroringOff()
            self.session.commitConfiguration()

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
            // Re-pin the highest-resolution video format for the recovered input (issue #153 item 55 review),
            // for the same reason as the swap path: a freshly acquired device defaults to a non-full-sensor
            // format under `.inputPriority`. No-op-safe when recovery left it input-less.
            self.selectHighestResolutionVideoFormat()
            self.pinConnectionMirroringOff()
            self.session.commitConfiguration()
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
                // trap, suppressed only under XCTest where the camera-less Simulator host would otherwise
                // crash the whole test run on launch.
                if !isRunningUnderXCTest {
                    assertionFailure("CameraSession could not attach a video input for the requested position")
                }
                delegate?.cameraSessionDidFailInput(self)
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
        // under XCTest (the camera-less Simulator host would otherwise crash the test run on launch).
        if !isRunningUnderXCTest {
            assertionFailure("CameraSession could not attach a video input for the requested position")
        }
        delegate?.cameraSessionDidFailInput(self)
    }

    func start() {
        // CAMERA-LESS SIMULATOR RIG (item 55): no real session to run — instead push the seeded device-shaped
        // frame to the detection delegate (so the preview renders under the shutter button) and keep the still
        // cache warm. One push is enough for a static rig; the cache already holds the frame for `capturePhoto`.
        if SimRig.active {
            queue.async { [weak self] in
                guard let self, let frame = self.simRigSeedFrame else { return }
                self.delegate?.cameraSession(self, didOutput: frame)
            }
            return
        }
        queue.async { if !self.session.isRunning { self.session.startRunning() } }
    }
    func stop()  {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
        // Remove the runtime-error observer too (issue #153 item 55 wedge fix), so a stop()/configure() cycle on a
        // re-appear re-registers exactly one. `configure()` re-adds both observers on every appear.
        NotificationCenter.default.removeObserver(self, name: AVCaptureSession.runtimeErrorNotification, object: session)
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// SILENT in-memory still grab; hands the press-instant frame to the completion. Never writes to disk.
    ///
    /// Returns the most-recent video frame instead of taking an `AVCapturePhotoOutput.capturePhoto`. WHY (issue
    /// #153 item 55): `capturePhoto` makes iOS play its OWN system shutter sound when each capture round-trip
    /// COMMITS, and under rapid fire those commits queue and resolve a beat after the finger lifts — so the OS
    /// sound TRAILED the burst (the exact "after I stop pressing the camera keeps going off" bug). Reading the
    /// live video frame is silent by construction, so the only shutter cue is the app's OWN press-synchronous one
    /// (`ShutterFeedback`), fired once at the press; the cue can neither double-fire with an OS sound nor trail.
    /// The cached frame is the freshest delivered (the press-instant frame), so this stays zero-shutter-lag in
    /// spirit, and it is the FULL-RESOLUTION sensor frame thanks to the pinned highest-res video format
    /// (`selectHighestResolutionVideoFormat`). Rapid-fire is unaffected: each press grabs the current cached
    /// frame independently.
    ///
    /// THE EXPENSIVE DECODE HAPPENS HERE, ON THE PRESS — not per frame. The sample-buffer delegate caches only a
    /// cheap `CVPixelBuffer` retain (+ its upright orientation); the `CIContext.createCGImage` decode runs once,
    /// here, for the actual shot. So the camera serial queue carries no extra per-frame `CIContext` cost for the
    /// still cache (battery/thermal on the A14 min target — issue #153 item 55 review).
    ///
    /// FAIL-LOUD: a grab before any frame has arrived (camera still warming up) hands back nil, exactly as the
    /// old encoding-failure path did, so the caller surfaces "couldn't take the photo" rather than silently
    /// dropping. A buffer that fails to decode likewise hands back nil (same loud path).
    func capturePhoto(_ completion: @escaping (CGImage?) -> Void) {
        queue.async {
            self.latestFrameLock.lock()
            // SimRig path: no real buffers — hand back the seeded still directly.
            if let seeded = self.seededStill {
                self.latestFrameLock.unlock()
                completion(seeded)
                return
            }
            let buffer = self.latestBuffer
            let orientation = self.latestBufferOrientation
            self.latestFrameLock.unlock()
            guard let buffer else { completion(nil); return }
            // Decode the press-instant buffer to an upright full-resolution CGImage. One decode per shot, using
            // the orientation captured WHEN the buffer was delivered.
            completion(self.decode(buffer, orientation: orientation))
        }
    }

    /// Orientation that makes the captured frame upright for the CURRENT interface orientation.
    /// Setting rotation on the connection proved unreliable for the video-data output, so we rotate
    /// the IMAGE deterministically via `.oriented(...)` and only let the CHOSEN orientation depend on
    /// the cached window-scene interface orientation. Reads the cache under the lock so it is safe to
    /// call on the camera `queue` (the sample-buffer delegate / photo callback both run there).
    private func uprightOrientation() -> CGImagePropertyOrientation {
        orientationLock.lock()
        let io = cachedInterfaceOrientation
        orientationLock.unlock()
        // Derive the front/back determination from the ACTUAL attached input device, not the cached
        // `self.position`. `videoInput?.device.position` is the camera actually producing the pixels, so
        // the mirror can never disagree with the live image even if the cached `self.position` drifts out
        // of sync during a session (the camera-flip/mirror regression, issue #4). When the two are in
        // sync this is identical behaviour — no regression risk. Fall back to the cached position only if
        // no input is attached. Record the value actually applied for the diagnostic readout.
        let actualPosition = videoInput?.device.position ?? position
        return Self.orientation(for: io, position: actualPosition)
    }

    /// Maps the window-scene interface orientation + camera position to the
    /// `CGImagePropertyOrientation` passed to `.oriented(...)`. Pure — no device state — so it is
    /// unit-testable, which is exactly the regression guard build 48 lacked.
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

    /// Decode a `CVPixelBuffer` to an upright `CGImage` at the given orientation through the shared
    /// `CIContext`. The ONE place the expensive `createCGImage` decode lives, called from two seams: the
    /// throttled (~18fps) detection path in `captureOutput`, and the once-per-press still grab in
    /// `capturePhoto`. Pure of session state (the orientation is passed in, never re-read) so the press-time
    /// decode uses the orientation captured WHEN the buffer was delivered, not whatever orientation is current.
    private func decode(_ pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> CGImage? {
        let ci = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        return ciContext.createCGImage(ci, from: ci.extent)
    }
}

extension CameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ o: AVCaptureOutput, didOutput buffer: CMSampleBuffer,
                       from c: AVCaptureConnection) {
        // Cache the freshest frame for the SILENT still grab (issue #153 item 55) on EVERY buffer — BEFORE the
        // detection throttle below — so `capturePhoto` always grabs the most-recent frame (the press-instant
        // one), independent of the ~18fps detection cadence. CHEAP: a `CVPixelBuffer` RETAIN plus the upright
        // orientation, NOT a `CIContext.createCGImage` decode. The decode happens once, on the press, inside
        // `capturePhoto` — so the still cache adds no per-frame `CIContext` work to the camera queue at all
        // (battery/thermal on the A14 min target — issue #153 item 55 review).
        guard let pb = CMSampleBufferGetImageBuffer(buffer) else { return }
        let orientation = uprightOrientation()
        // DIAGNOSTIC: record the orientation actually applied (observability only — same value the throttled
        // decode below uses; nothing about the computation or application changes).
        lastOrientation = orientation
        latestFrameLock.lock()
        latestBuffer = pb
        latestBufferOrientation = orientation
        latestFrameLock.unlock()

        // Throttle the DETECTION delegate to ~18fps regardless of camera frame rate; the still cache above is
        // deliberately not throttled (a stale still would mean a stale shot, and caching it is now cheap). The
        // detection decode happens ONLY at this throttled cadence — the only per-frame `CIContext` work, exactly
        // as it was before item 55.
        let now = CACurrentMediaTime()
        guard now - lastFrameTime >= minFrameInterval else { return }
        lastFrameTime = now
        guard let img = decode(pb, orientation: orientation) else { return }
        delegate?.cameraSession(self, didOutput: img)
    }
}
