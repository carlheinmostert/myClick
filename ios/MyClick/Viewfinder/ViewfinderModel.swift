import SwiftUI
import CoreGraphics
import QuartzCore
import UIKit
import RecognitionKit
import os

/// Owns the live camera, the shared detect-blur trunk, and the shutter path.
/// Not @MainActor: the camera delivers frames on a background queue; we process there and
/// publish @Published changes on the main queue. The roster is snapshotted under a lock.
final class ViewfinderModel: NSObject, ObservableObject {
    @Published var displayImage: CGImage?
    /// Recognised faces for the current displayed frame, for the live coral outline + name overlay.
    /// These are the TEMPORALLY SMOOTHED boxes (see `stabilizer`), not the raw per-frame detections,
    /// so a still face's outline doesn't buzz. LIVE PREVIEW ONLY — never baked into the saved photo.
    @Published var recognisedFaces: [RecognisedFace] = []
    @Published var lastError: String?
    @Published var processingCount: Int = 0
    @Published var lastCaptureMs: Int?
    /// Counter-rotation applied to the chrome GLYPHS so they stay upright when the phone is turned.
    /// The app UI is LOCKED to portrait (the chrome never rotates as a layout, Apple-Camera style), so
    /// the system won't rotate the glyphs for us — we drive this angle from the physical device
    /// orientation instead. Updated on the main thread from `UIDevice.orientationDidChangeNotification`.
    @Published var glyphRotation: Angle = .zero
    /// Live-detection PREVIEW toggle (issue #5, Option A). When `true` (the default), the per-frame
    /// recognition pass runs and the live "trust display" overlay is drawn over recognised faces. When
    /// `false`, the photographer has chosen to drop ONLY the realtime preview pass to remove the slight
    /// shutter lag it introduces — the live feed is shown without the per-frame inference and the
    /// recognised-face markers are cleared.
    ///
    /// This is PREVIEW-ONLY and is NOT a Normal Mode. It NEVER affects the post-shutter pipeline:
    /// `shutter()` always runs the full capture pipeline, so unrecognised faces are still obscured
    /// before anything is written to Photos. There is no path in this app that skips obscuring on
    /// capture — the camera must always obscure (Carl, issue #5).
    ///
    /// Per-session by design: it is NOT persisted, so it resets to ON every time the camera opens. A
    /// photographer never silently inherits a "preview off" state from a previous session.
    @Published var livePreviewEnabled: Bool = true

    let store: RosterStore
    let camera = CameraSession()
    let reviewQueue: ReviewQueue
    private let processor: FrameProcessor
    private let capturePipeline: CapturePipeline
    private let rosterLock = NSLock()
    private var rosterSnapshot: [EnrolledPerson] = []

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

    @MainActor
    init(threshold: Double = RecognitionConfig.matchThreshold, store: RosterStore = RosterStore()) {
        self.store = store
        let pipeline = DefaultRecognitionPipeline(threshold: threshold)
        // Live viewfinder: fast feathered-ellipse mask (no per-frame ML).
        self.processor = FrameProcessor(pipeline: pipeline, obscurer: EllipseObscurer())
        self.capturePipeline = CapturePipeline(
            processor: CaptureProcessor(detector: TiledFaceDetector(), pipeline: pipeline))
        // Saved/review (the only artefact that leaves the device): person-segmentation head cutout,
        // with ellipse then rectangle fallbacks built in.
        self.reviewQueue = ReviewQueue(obscurer: SegmentationObscurer(), saver: PhotoLibrarySaver())
        super.init()
        camera.delegate = self
        refreshRoster()
        startObservingOrientation()
    }

    func start() { camera.configure(); camera.start() }
    func stop() { camera.stop() }

    // MARK: Device-orientation -> glyph counter-rotation
    //
    // The UI is locked to portrait, so the chrome layout is frozen (Apple-Camera "controls don't jump
    // around" feel) and the system never rotates the glyphs. We watch the physical device orientation
    // and counter-rotate the glyphs ourselves so icons/labels stay upright as the phone is turned.

    private var orientationObserver: NSObjectProtocol?

    /// Pure mapping from a device orientation to the glyph counter-rotation angle. Single point of
    /// change for the landscape sign. TUNABLE: the landscape signs below are starting values — verify in
    /// the simulator and flip the sign here if a glyph rotates the wrong way. `.faceUp`/`.faceDown`/
    /// `.unknown`/`.portraitUpsideDown` return nil so the caller KEEPS the previous angle (no flip-flop
    /// when the phone is laid flat, and we don't honour upside-down since the UI is portrait-locked).
    static func glyphAngle(for orientation: UIDeviceOrientation) -> Angle? {
        switch orientation {
        case .portrait:       return .degrees(0)
        case .landscapeLeft:  return .degrees(90)    // sign flipped (build 55): device feedback showed glyphs upside-down
        case .landscapeRight: return .degrees(-90)   // sign flipped (build 55): device feedback showed glyphs upside-down
        default:              return nil             // faceUp/faceDown/unknown/portraitUpsideDown: keep previous
        }
    }

    private func startObservingOrientation() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        // Seed from the current orientation so we start upright even if no notification fires.
        if let angle = Self.glyphAngle(for: UIDevice.current.orientation) { glyphRotation = angle }
        orientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // queue: .main guarantees this runs on the main thread, where @Published lives.
            if let angle = Self.glyphAngle(for: UIDevice.current.orientation) {
                self.glyphRotation = angle
            }
        }
    }

    deinit {
        if let orientationObserver { NotificationCenter.default.removeObserver(orientationObserver) }
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    /// Flip between the rear (photograph others) and front (selfie) cameras.
    func flipCamera() { camera.switchCamera() }

    /// Toggle the live-detection PREVIEW pass (issue #5, Option A). Off = drop the realtime overlay and
    /// the per-frame inference to remove shutter lag; obscuring at capture is unaffected. When turning
    /// it OFF we clear the carried-over markers immediately so a stale outline doesn't linger on the feed
    /// while the smoother would otherwise age it out. Main-thread only (drives @Published state).
    @MainActor
    func toggleLivePreview() {
        livePreviewEnabled.toggle()
        if !livePreviewEnabled {
            stabilized = []
            recognisedFaces = []
        }
    }

    /// Re-snapshot the roster (call after enrolment changes it).
    func refreshRoster() {
        let r = store.all()
        rosterLock.lock(); rosterSnapshot = r; rosterLock.unlock()
    }

    private func currentRoster() -> [EnrolledPerson] {
        rosterLock.lock(); defer { rosterLock.unlock() }; return rosterSnapshot
    }

    /// Capture, then process + save through the serial pipeline so recognition is never run
    /// concurrently. processingCount drives the "preparing" indicator; lastCaptureMs records timing.
    func shutter() {
        Task { [weak self] in
            guard let self else { return }
            let original: CGImage
            do { original = try await self.captureFullRes() }
            catch {
                await MainActor.run { self.lastError = "Couldn't take the photo - nothing was saved." }
                return
            }
            let roster = self.currentRoster()
            await MainActor.run { self.processingCount += 1 }
            do {
                let (item, ms) = try await self.capturePipeline.run(original: original, roster: roster)
                await MainActor.run {
                    self.processingCount -= 1
                    self.lastCaptureMs = ms
                    self.reviewQueue.enqueue(item)
                }
            } catch {
                // One generic, calm user message (unified with the capture-failure copy above): the
                // user never needs to know which stage failed. The engineering signal — WHICH stage —
                // lives in the log, where it can be read from a sysdiagnose without attaching Xcode in
                // the field. `ProcessingFailed` is a CustomStringConvertible enum (detection / embedding
                // / matching / obscuring / encoding), so the description names the failing stage (#19).
                os_log("capture pipeline failed: %{public}@", log: .default, type: .error,
                       String(describing: error))
                await MainActor.run {
                    self.processingCount -= 1
                    self.lastError = "Couldn't take the photo - nothing was saved."
                }
            }
        }
    }

    private func captureFullRes() async throws -> CGImage {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<CGImage, Error>) in
            camera.capturePhoto { image in
                // Camera produced no CGImage: name it `.encoding` (the capture output / final image could
                // not be produced) instead of the old contextless empty error (#19).
                if let image { cont.resume(returning: image) }
                else { cont.resume(throwing: CapturePipeline.ProcessingFailed.encoding) }
            }
        }
    }
}

extension ViewfinderModel: CameraSessionDelegate {
    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // On the camera background queue.
        //
        // Live-detection PREVIEW toggle (issue #5, Option A): when the photographer has turned the live
        // preview OFF, we SKIP the per-frame recognition pass entirely — that per-frame detect/embed/
        // match is the cost that introduces the slight shutter lag — and show the raw camera frame for
        // the live feed only. This changes the PREVIEW only; it does NOT touch the post-shutter pipeline
        // in `shutter()`, which always runs the full capture pipeline and still obscures unrecognised
        // faces before anything is written to Photos. The live feed is never saved.
        guard livePreviewEnabled else {
            DispatchQueue.main.async {
                self.displayImage = frame
                // No recognition ran this frame; drop any carried-over markers so nothing stale lingers.
                self.stabilized = []
                self.recognisedFaces = []
                self.lastFrameClock = nil
            }
            return
        }
        // Fail-closed: a nil result publishes nil (no clear frame).
        let result = processor.process(frame, roster: currentRoster())
        DispatchQueue.main.async {
            self.displayImage = result?.image
            // Real frame delta for the One-Euro cutoffs (deterministic step still owns the math; we
            // only supply `dt`). Measured from wall-clock arrival on the main thread; first frame and
            // any nonsensical delta (<= 0, or a long stall e.g. after backgrounding) fall back to
            // `fallbackDt`. Cap at 0.5s so a stall doesn't momentarily over-open the cutoff.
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
            self.recognisedFaces = self.stabilized.map(\.recognised)
        }
    }
}
