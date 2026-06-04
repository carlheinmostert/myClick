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
        session.commitConfiguration()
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
    func switchCamera() {
        queue.async {
            self.session.beginConfiguration()
            if let current = self.videoInput { self.session.removeInput(current) }
            self.position = (self.position == .back) ? .front : .back
            self.addInput(for: self.position)
            self.session.commitConfiguration()
        }
    }

    private func addInput(for position: AVCaptureDevice.Position) {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        videoInput = input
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
        return Self.orientation(for: io, position: position)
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
        let ci = CIImage(cvPixelBuffer: pb).oriented(uprightOrientation())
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
