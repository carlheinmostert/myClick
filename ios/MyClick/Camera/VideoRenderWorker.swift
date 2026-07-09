import AVFoundation
import CoreImage
import CoreGraphics
import Foundation
import RecognitionKit
import os

/// The background render worker for the video / Live-Photo spine (Stage B).
///
/// It turns a `.rendering` video pocket item — whose UNOBSCURED original movie is sealed in the pocket — into an
/// OBSCURED render movie, streaming FRAME BY FRAME so the whole movie is never held in memory. For every frame it
/// detects faces (Vision) and obscures EVERY detected face (fail-closed "obscure all": the recognition roster is
/// EMPTY here, so no face is kept — per-track recognition that keeps known faces is the NEXT slice, #665). The
/// first obscured frame becomes the item's poster. It then calls `EncryptedPocketStore.setVideoRender(...)` to
/// attach the render + poster and flip the item `.rendering -> .undecided`, and notifies the caller so the
/// in-memory Light Table frame flips from the placeholder tile to the obscured poster (now reviewable/developable).
///
/// GOVERNANCE (this slice): SINGLE-FLIGHT (one item at a time) and SUSPEND-WHILE-RECORDING (the worker never runs
/// while a capture recording is in progress — it would contend the camera + memory). Full thermal / charging /
/// low-power governance (D13) is a NEXT-slice refinement — see the TODO in `kick()`.
///
/// `@unchecked Sendable`: the mutable scheduling state (`pending`, `isRendering`, `recordingInProgress`) is guarded
/// by `lock`; the store is `Sendable`; the detector/obscurer are stateless value/`Sendable` collaborators; the
/// shared `CIContext` (`sharedObscurerContext`) is thread-safe and REUSED (never a fresh `CIContext` per frame).
final class VideoRenderWorker: @unchecked Sendable {
    /// The render outcome the worker hands back so the caller can flip the in-memory Light Table frame from the
    /// `.rendering` placeholder to the obscured poster. The store is already updated by the time this fires.
    struct Rendered: Sendable {
        let id: UUID
        let poster: CGImage
        let faces: [FaceRecord]
    }

    enum VideoRenderError: Error, CustomStringConvertible {
        case noVideoTrack
        case readerFailed(String)
        case writerFailed(String)
        case noFramesProduced
        var description: String {
            switch self {
            case .noVideoTrack:        return "no video track in the sealed movie"
            case .readerFailed(let s): return "AVAssetReader failed: \(s)"
            case .writerFailed(let s): return "AVAssetWriter failed: \(s)"
            case .noFramesProduced:    return "the movie produced no frames"
            }
        }
    }

    private let store: EncryptedPocketStore
    private let detector: FaceDetecting
    private let obscurer: ImageObscuring
    /// Fired on a background queue AFTER the store has the render, so the owner can flip the in-memory frame
    /// (it hops to the main actor itself). Set once during setup (before any enqueue) via `setOnRendered` —
    /// late-bound because the owner's closure captures `self`, which isn't available at the owner's `init` time
    /// (mirrors the `CorrectionTeachRelay` pattern). Guarded by `lock` so the background read is race-free. nil in
    /// a headless test that only drives `renderOne` directly.
    private var _onRendered: (@Sendable (Rendered) -> Void)?

    /// LOW-priority background queue (`.utility`) so rendering never competes with the live camera / UI. Serial,
    /// so the `queue.async` bodies also give single-flight execution; `isRendering` is the belt to that braces.
    private let queue = DispatchQueue(label: "camera.myclick.videorender", qos: .utility)
    private let lock = NSLock()
    private var pending: [UUID] = []          // FIFO of item ids awaiting a render
    private var isRendering = false           // single-flight guard
    private var recordingInProgress = false   // suspend gate: never render while the camera is recording

    private static let log = Logger(subsystem: "camera.myclick", category: "video-render")

    init(store: EncryptedPocketStore,
         detector: FaceDetecting = FaceDetector(),
         obscurer: ImageObscuring = SegmentationObscurer(),
         onRendered: (@Sendable (Rendered) -> Void)? = nil) {
        self.store = store
        self.detector = detector
        self.obscurer = obscurer
        self._onRendered = onRendered
    }

    /// Late-bind the render-complete callback (the owner's closure captures `self`, unavailable at its `init`).
    /// Set once during setup before any `enqueue`; guarded by `lock` so the background completion reads it safely.
    func setOnRendered(_ handler: @escaping @Sendable (Rendered) -> Void) {
        lock.lock(); _onRendered = handler; lock.unlock()
    }

    // MARK: - Scheduling

    /// Suspend / resume the worker around a capture recording. While recording, `kick()` is a no-op, so the
    /// heavy render never contends the camera or the memory footprint; resuming re-kicks the pending queue.
    func setRecording(_ recording: Bool) {
        lock.lock(); recordingInProgress = recording; lock.unlock()
        if !recording { kick() }
    }

    /// Enqueue one `.rendering` item for background rendering (idempotent — a re-enqueue of an id already queued
    /// or in flight is dropped) and kick the single-flight loop.
    func enqueue(_ id: UUID) {
        lock.lock()
        if !pending.contains(id) { pending.append(id) }
        lock.unlock()
        kick()
    }

    /// Drain a batch of pending ids — used on launch to pick up any `.rendering` items left by a previous run
    /// (the reconcile keeps them; their render was never produced), and after a capture enqueues its placeholder.
    func enqueue(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        lock.lock()
        for id in ids where !pending.contains(id) { pending.append(id) }
        lock.unlock()
        kick()
    }

    /// Single-flight pump: start the next render if the worker is idle AND not suspended for recording. Each
    /// completed render re-kicks so the queue drains one item at a time. TODO (#D13, next slice): also gate on
    /// thermal state (`ProcessInfo.thermalState`), Low Power Mode, and available memory before starting.
    private func kick() {
        lock.lock()
        guard !isRendering, !recordingInProgress, !pending.isEmpty else { lock.unlock(); return }
        let next = pending.removeFirst()
        isRendering = true
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            do {
                let rendered = try self.renderOne(id: next)
                self.lock.lock(); let handler = self._onRendered; self.lock.unlock()
                handler?(rendered)
            } catch {
                // FAIL-LOUD, NOT FATAL: the item stays `.rendering` on disk (its original movie is intact), so a
                // later launch drain retries it. Never leak — nothing is developed for a failed render.
                Self.log.error("video render failed for \(next.uuidString, privacy: .public): \(String(describing: error), privacy: .public)")
            }
            self.lock.lock(); self.isRendering = false; self.lock.unlock()
            self.kick()   // process the next pending item, if any
        }
    }

    // MARK: - The render (exposed for the simulator test — synchronous, no scheduling)

    /// Render ONE `.rendering` item to an obscured movie + poster, attach them to the pocket, and return the
    /// outcome. Synchronous and self-contained (no scheduling), so the simulator test drives it directly.
    ///
    /// PRIVACY: the unobscured original is decrypted to an `NSFileProtectionComplete` temp `.mov`, read frame by
    /// frame, and BOTH temp files are removed in a `defer` (the render movie is re-sealed into the pocket by
    /// `setVideoRender`, so the plaintext temp is transient). Nothing unobscured is ever written to Apple Photos.
    @discardableResult
    func renderOne(id: UUID) throws -> Rendered {
        let movie = try store.decryptOriginalVideo(id)

        let tmpDir = FileManager.default.temporaryDirectory
        let inURL = tmpDir.appendingPathComponent("videorender-in-\(id).mov")
        let outURL = tmpDir.appendingPathComponent("videorender-out-\(id).mov")
        // The plaintext original + the (still-plaintext) obscured render live on disk only for this render.
        try FileProtection.writeProtected(movie, to: inURL)
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }

        let (poster, faces) = try Self.obscureMovie(at: inURL, to: outURL,
                                                    detector: detector, obscurer: obscurer)
        let renderData = try Data(contentsOf: outURL)
        try store.setVideoRender(id: id, renderMovie: renderData, posterRender: poster, faces: faces)
        return Rendered(id: id, poster: poster, faces: faces)
    }

    // MARK: - Streaming obscure (frame by frame)

    /// Stream the movie at `inURL` through a per-frame detect->obscure->write and produce the obscured movie at
    /// `outURL`. Returns the POSTER (first obscured frame) and the face records detected in it. Never holds more
    /// than one frame at a time (autoreleasepool per frame); reuses `sharedObscurerContext` for every CoreImage
    /// conversion (no new `CIContext`).
    private static func obscureMovie(at inURL: URL, to outURL: URL,
                                     detector: FaceDetecting, obscurer: ImageObscuring) throws -> (CGImage, [FaceRecord]) {
        let asset = AVURLAsset(url: inURL)
        let track = try loadFirstVideoTrack(asset)
        let (naturalSize, transform) = try loadTrackGeometry(track)

        // Even dimensions for the H.264 encoder; the transform preserves display orientation.
        let width = max(2, Int(naturalSize.width.rounded()) & ~1)
        let height = max(2, Int(naturalSize.height.rounded()) & ~1)

        // Reader: decode frames as 32BGRA (what CoreImage + the obscurer expect).
        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else { throw VideoRenderError.readerFailed("cannot add track output") }
        reader.add(readerOutput)

        // Writer: H.264 .mov, carrying the source track's transform so the render keeps its orientation.
        if FileManager.default.fileExists(atPath: outURL.path) { try FileManager.default.removeItem(at: outURL) }
        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mov)
        let writerInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                             AVVideoWidthKey: width, AVVideoHeightKey: height])
        writerInput.expectsMediaDataInRealTime = false
        writerInput.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: width,
                                          kCVPixelBufferHeightKey as String: height])
        guard writer.canAdd(writerInput) else { throw VideoRenderError.writerFailed("cannot add video input") }
        writer.add(writerInput)

        guard writer.startWriting() else {
            throw VideoRenderError.writerFailed(writer.error.map { String(describing: $0) } ?? "startWriting returned false")
        }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else {
            throw VideoRenderError.readerFailed(reader.error.map { String(describing: $0) } ?? "startReading returned false")
        }

        let style = AppSettings.storedObscureStyle()
        var firstBoxes: [CGRect]?

        while reader.status == .reading, let sample = readerOutput.copyNextSampleBuffer() {
            try autoreleasepoolThrowing {
                defer { CMSampleBufferInvalidate(sample) }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { return }

                // Pixel buffer -> CGImage (via the shared context — no new CIContext).
                let sourceCI = CIImage(cvPixelBuffer: pixelBuffer)
                guard let frameCG = sharedObscurerContext.createCGImage(sourceCI, from: sourceCI.extent) else { return }

                // FAIL-CLOSED obscure-all: detect every face and blur ALL of them (empty roster => nothing kept).
                // On a detection THROW we cannot decide, so we obscure the WHOLE frame; a genuine no-face frame
                // returns no boxes and passes through unobscured (nothing to hide).
                let boxes: [CGRect]
                if let detected = try? detector.detectFaces(in: frameCG) {
                    boxes = detected.map(\.rect)
                } else {
                    boxes = [CGRect(x: 0, y: 0, width: frameCG.width, height: frameCG.height)]
                }
                let obscured = obscurer.obscure(frameCG, blurring: boxes, style: style, quality: .develop) ?? frameCG

                // Wait for the writer, then render the obscured CGImage into a pooled output pixel buffer.
                while !writerInput.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
                guard let pool = adaptor.pixelBufferPool else { return }
                var outPB: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPB) == kCVReturnSuccess,
                      let outBuffer = outPB else { return }
                sharedObscurerContext.render(CIImage(cgImage: obscured), to: outBuffer)
                adaptor.append(outBuffer, withPresentationTime: pts)

                if firstBoxes == nil { firstBoxes = boxes }
                // Drop the shared CoreImage GPU caches each frame so they can't ratchet up across a long clip.
                sharedObscurerContext.clearCaches()
            }
        }

        if reader.status == .failed {
            throw VideoRenderError.readerFailed(reader.error.map { String(describing: $0) } ?? "reader failed mid-stream")
        }
        writerInput.markAsFinished()
        try finishWriting(writer)
        guard let firstBoxes else { throw VideoRenderError.noFramesProduced }
        // The writer stored the source's preferred transform as MOVIE METADATA, so playback is upright — but a
        // still CGImage cannot carry that. Generate the poster THROUGH the transform (appliesPreferredTrackTransform)
        // so the display rotation is baked into the poster PIXELS and the Light Table thumbnail is upright too.
        let poster = try uprightPoster(fromRenderMovieAt: outURL)
        let posterFaces = orientFaces(firstBoxes, nativeSize: naturalSize, transform: transform)
        return (poster, posterFaces)
    }

    // MARK: - Synchronous AVFoundation helpers (semaphore-bridged async loads)

    /// Load the first video track synchronously (bridging the async `loadTracks`), so `renderOne` stays a plain
    /// synchronous call the test can drive. The `Task` runs on the cooperative pool, never on `queue`, so the
    /// `sem.wait()` here cannot deadlock the worker's serial queue.
    private static func loadFirstVideoTrack(_ asset: AVURLAsset) throws -> AVAssetTrack {
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<AVAssetTrack?, Error>!
        Task {
            do { outcome = .success(try await asset.loadTracks(withMediaType: .video).first) }
            catch { outcome = .failure(error) }
            sem.signal()
        }
        sem.wait()
        guard let track = try outcome.get() else { throw VideoRenderError.noVideoTrack }
        return track
    }

    /// The first frame of the finished render movie WITH its preferred transform applied, so the poster pixels are
    /// display-upright (matching playback). A still CGImage can't carry the movie's transform metadata, so we bake it.
    private static func uprightPoster(fromRenderMovieAt url: URL) throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<CGImage, Error>!
        generator.generateCGImageAsynchronously(for: .zero) { image, _, error in
            if let image { outcome = .success(image) }
            else { outcome = .failure(error ?? VideoRenderError.noFramesProduced) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }

    /// Map native-frame face boxes into the display-oriented poster space (same preferred transform the poster is
    /// baked through), so stored face rects line up with the upright poster. Video manual face-fix is a follow-up
    /// (#669 family) — these are stored, not yet surfaced.
    private static func orientFaces(_ boxes: [CGRect], nativeSize: CGSize, transform: CGAffineTransform) -> [FaceRecord] {
        let displayRect = CGRect(origin: .zero, size: nativeSize).applying(transform)
        let normalize = CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY)
        return boxes.map { box in
            let mapped = box.applying(transform).applying(normalize)
            return FaceRecord(rect: mapped, isMatch: false, isHidden: true, source: "detected", shape: "rect")
        }
    }

    private static func loadTrackGeometry(_ track: AVAssetTrack) throws -> (CGSize, CGAffineTransform) {
        let sem = DispatchSemaphore(value: 0)
        var outcome: Result<(CGSize, CGAffineTransform), Error>!
        Task {
            do {
                let size = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                outcome = .success((size, transform))
            } catch { outcome = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return try outcome.get()
    }

    private static func finishWriting(_ writer: AVAssetWriter) throws {
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        if writer.status != .completed {
            throw VideoRenderError.writerFailed(writer.error.map { String(describing: $0) } ?? "writer did not complete")
        }
    }
}

/// `autoreleasepool` that can rethrow — the standard `autoreleasepool` closure is non-throwing, but the per-frame
/// body appends to the writer (which we want inside the pool so the frame's buffers drain each iteration) and can
/// throw. This wraps the pool so a thrown error escapes while the pool still drains.
private func autoreleasepoolThrowing(_ body: () throws -> Void) throws {
    var thrown: Error?
    autoreleasepool {
        do { try body() } catch { thrown = error }
    }
    if let thrown { throw thrown }
}
