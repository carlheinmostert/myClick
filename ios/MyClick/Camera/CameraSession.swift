import AVFoundation
import CoreImage
import CoreGraphics
import ImageIO
import os
import QuartzCore
import UIKit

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

final class CameraSession: NSObject {
    weak var delegate: CameraSessionDelegate?
    let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "camera.myclick.session")
    private let ciContext = CIContext()
    private var photoCompletions: [Int64: (CGImage?) -> Void] = [:]
    private let log = Logger(subsystem: "camera.myclick", category: "session")

    private(set) var position: AVCaptureDevice.Position
    private var videoInput: AVCaptureDeviceInput?

    /// DIAGNOSTIC (camera-flip/mirror, issue #4 readout): the orientation value last passed to
    /// `.oriented(...)` in `cgImage(from buffer:)`. Observability only — it records what the existing
    /// pipeline already computes; it changes nothing about what is computed or applied.
    private(set) var lastOrientation: CGImagePropertyOrientation = .up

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
        return "\(cached)/\(device) \(String(describing: lastOrientation))"
    }
    /// True once a video input has successfully attached. Read by the owner so a session that came up
    /// with no input is observable (fail loud) rather than sitting on an eternal spinner.
    private(set) var hasInput: Bool = false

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

    init(position: AVCaptureDevice.Position = .back) {
        self.position = position
        super.init()
    }

    func configure() {
        // configure() is called from SwiftUI .onAppear on the main thread. Start watching the
        // device orientation and seed the cache with the current interface orientation.
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(interfaceOrientationDidChange),
            name: UIDevice.orientationDidChangeNotification,
            object: nil)
        refreshInterfaceOrientation()

        session.beginConfiguration()
        session.sessionPreset = .photo
        addInput(for: position)
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        configureResponsiveCapture()
        pinConnectionMirroringOff()
        session.commitConfiguration()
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

    /// Flip between the rear (photograph others) and front (selfie) cameras.
    ///
    /// RECOVER-ON-FAILURE (camera-flip jam fix, issue #4): if attaching the target camera fails mid
    /// reconfiguration (timing-dependent, so the jam looked random), the session is NOT left input-less
    /// and frozen on the last frame. We capture the previous input first, and if the target add fails we
    /// re-attach the previous one and leave `position` unchanged — a failed flip is a no-op that keeps the
    /// current camera live, never a freeze. DEBOUNCE: a second tap while a switch is in flight is dropped
    /// (`isSwitching` guard), so a rapid double-tap can't reconfigure the session mid-reconfiguration.
    func switchCamera() {
        queue.async {
            guard !self._isSwitching else { return }
            self.setSwitching(true)
            defer { self.setSwitching(false) }

            let previous = self.videoInput
            let target: AVCaptureDevice.Position = (self.position == .back) ? .front : .back

            self.session.beginConfiguration()
            if let previous { self.session.removeInput(previous) }
            if self.addInput(for: target, announceFailure: false) {
                self.position = target
            } else if let previous, self.session.canAddInput(previous) {
                // Target add failed: re-attach the previous input so the session is never input-less.
                // Leave `position` unchanged — the flip is a no-op, the current camera stays live, and we
                // stay quiet (no false `.noInput`).
                self.session.addInput(previous)
                self.videoInput = previous
                self.hasInput = true
            } else {
                // Target add failed AND the previous input can't be re-attached: the session really has no
                // camera now. Announce loudly (project rule: no silent fallbacks).
                self.announceInputFailure(for: target)
            }
            self.pinConnectionMirroringOff()
            self.session.commitConfiguration()
        }
    }

    /// Point the running session at a specific camera position. A no-op if it is already there, so
    /// re-selecting the current camera doesn't churn the session. Reuses the same swap plumbing as
    /// `switchCamera()`, including the recover-on-failure + debounce behaviour (issue #4): a failed add
    /// re-attaches the previous input (never input-less), and a tap while a switch is in flight is dropped.
    func select(position target: AVCaptureDevice.Position) {
        queue.async {
            guard self.position != target else { return }
            guard !self._isSwitching else { return }
            self.setSwitching(true)
            defer { self.setSwitching(false) }

            let previous = self.videoInput

            self.session.beginConfiguration()
            if let previous { self.session.removeInput(previous) }
            if self.addInput(for: target, announceFailure: false) {
                self.position = target
            } else if let previous, self.session.canAddInput(previous) {
                // Target add failed: re-attach the previous input, leave `position` unchanged, stay quiet.
                self.session.addInput(previous)
                self.videoInput = previous
                self.hasInput = true
            } else {
                // Target add failed AND recovery failed: no camera left — announce loudly.
                self.announceInputFailure(for: target)
            }
            self.pinConnectionMirroringOff()
            self.session.commitConfiguration()
        }
    }

    /// Attach the wide-angle camera for `position`. Returns `true` on success. On failure it clears
    /// `hasInput`/`videoInput` and logs, and returns `false` so the caller (`switchCamera`/`select`) can
    /// RECOVER by re-attaching the previous input rather than leaving the session input-less and frozen on
    /// the last frame (the "stuck on selfie" jam, issue #4). Must be called inside a session configuration
    /// block.
    ///
    /// `announceFailure` gates the LOUD signal (assertion + `cameraSessionDidFailInput`). It defaults to
    /// `true` so cold start (`configure()`) keeps its fail-loud behaviour — a session that comes up with no
    /// camera surfaces an error state, never an eternal spinner. The flip/select callers pass `false`: a
    /// failed flip that RECOVERS the previous input is a no-op with the camera still live, so it must NOT
    /// fire a false `.noInput` error (which would otherwise drop enrolment into a "no camera" screen even
    /// though the camera is working). Those callers only announce if recovery ALSO fails.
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
                // state instead of waiting forever on frames that never come.
                assertionFailure("CameraSession could not attach a video input for the requested position")
                delegate?.cameraSessionDidFailInput(self)
            }
            return false
        }
        session.addInput(input)
        videoInput = input
        hasInput = true
        return true
    }

    /// Announce a genuine input failure loudly (assertion + delegate). Called by `switchCamera`/`select`
    /// only when the target add failed AND recovery (re-attaching the previous input) also failed, so the
    /// session really is left without a camera. Kept separate so the recover-on-failure callers can stay
    /// quiet on a successful recovery (no false `.noInput`).
    private func announceInputFailure(for _: AVCaptureDevice.Position) {
        assertionFailure("CameraSession could not attach a video input for the requested position")
        delegate?.cameraSessionDidFailInput(self)
    }

    func start() { queue.async { if !self.session.isRunning { self.session.startRunning() } } }
    func stop()  {
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Full-resolution capture; hands the in-memory frame to the completion. Never writes to disk.
    /// Each capture gets a fresh settings object; its uniqueID keys its completion so rapid-fire
    /// bursts never overwrite or drop each other.
    func capturePhoto(_ completion: @escaping (CGImage?) -> Void) {
        queue.async {
            let settings = AVCapturePhotoSettings()
            // Prioritise SPEED over maximum quality on the still (issue #40): the captured frame feeds
            // the on-device obscure pass and goes to review, not a print, so a fast grab matters more
            // than peak resolution. Clamped to whatever the output supports (it may cap the max).
            if self.photoOutput.maxPhotoQualityPrioritization.rawValue >= AVCapturePhotoOutput.QualityPrioritization.balanced.rawValue {
                settings.photoQualityPrioritization = .balanced
            } else {
                settings.photoQualityPrioritization = .speed
            }
            self.photoCompletions[settings.uniqueID] = completion
            self.photoOutput.capturePhoto(with: settings, delegate: self)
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
        queue.async {
            let image = self.cgImage(from: photo, error: error)
            let completion = self.photoCompletions.removeValue(forKey: photo.resolvedSettings.uniqueID)
            completion?(image)
        }
    }

    /// cgImageRepresentation() can be nil for some capture formats (e.g. HEIC); fall back to
    /// decoding the file representation. Apply the same upright orientation as the live preview.
    private func cgImage(from photo: AVCapturePhoto, error: Error?) -> CGImage? {
        guard error == nil else { return nil }
        let base: CGImage?
        if let cg = photo.cgImageRepresentation() {
            base = cg
        } else if let data = photo.fileDataRepresentation(),
                  let src = CGImageSourceCreateWithData(data as CFData, nil) {
            base = CGImageSourceCreateImageAtIndex(src, 0, nil)
        } else {
            base = nil
        }
        guard let cg = base else { return nil }
        let ci = CIImage(cgImage: cg).oriented(uprightOrientation())
        return ciContext.createCGImage(ci, from: ci.extent)
    }
}
