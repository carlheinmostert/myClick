import XCTest
import AVFoundation
import CoreGraphics
import CoreVideo
@testable import MyClick

/// Stage B of the video / Live-Photo spine: the BACKGROUND RENDER WORKER. The simulator has no camera, so these
/// tests seed a SYNTHETIC clip (a few real AVAssetWriter-written frames, each with a drawn rectangle standing in
/// for a face), feed it to `putRenderingVideo`, and run the worker — exercising the full detect -> obscure -> write
/// pipeline. AVAssetReader/Writer, CoreImage, and Vision all run on the simulator; only the camera's actual
/// `AVCaptureMovieFileOutput` recording (the device-only trigger) is out of scope here.
final class VideoRenderWorkerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("video-render-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
    }

    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    // MARK: - Direct (synchronous) render: the core assertion set

    func test_renderWorker_producesObscuredRender_flipsRenderingToUndecided_andDevelopsRenderMovie() async throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 6)

        // Seal the (unobscured) original movie as a `.rendering` item.
        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                             mode: "c", clickRefs: nil)
        XCTAssertEqual(try store.loadAll().first?.state, .rendering)
        XCTAssertThrowsError(try store.decryptRenderVideo(id))   // no render yet
        XCTAssertThrowsError(try store.decryptRender(id))        // no poster yet

        // Run the worker synchronously (no scheduling), exactly what the background pump calls.
        let worker = VideoRenderWorker(store: store)
        let rendered = try worker.renderOne(id: id)

        // FLIP: the item is now a reviewable `.undecided` video.
        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.state, .undecided)
        XCTAssertTrue(item.isVideo)

        // An obscured RENDER MOVIE was produced, decrypts, and is DISTINCT from the original (a re-encode).
        let renderMovie = try store.decryptRenderVideo(id)
        XCTAssertFalse(renderMovie.isEmpty)
        XCTAssertNotEqual(renderMovie, clip)

        // A POSTER (obscured first frame) exists — both as the worker's return and as the item's render-image blob.
        XCTAssertGreaterThan(rendered.poster.width, 0)
        XCTAssertGreaterThan(try store.decryptRender(id).width, 0)

        // The original movie is STILL sealed and intact under the same content key (never destroyed by rendering).
        XCTAssertEqual(try store.decryptOriginalVideo(id), clip)

        // #665: Pass-1 track timeline is persisted on the sidecar (empty-roster ⇒ obscure tracks).
        XCTAssertNotNil(item.videoTracks, "Pass-1 timeline must be sealed with the render")
        XCTAssertEqual(rendered.timeline.tracks.count, item.videoTracks?.tracks.count)

        // DEVELOP via a mock VideoSaving: it must receive the RENDER movie bytes, NEVER the original, and the
        // still-photo saver must not be touched (a video develops its movie, not its poster image).
        let videoSaver = SpyVideoSaver()
        let photoSaver = SpyPhotoSaver()
        try await store.saveOneToPhotos(id, using: photoSaver, videoSaver: videoSaver)
        XCTAssertEqual(videoSaver.savedBytes, [renderMovie])
        XCTAssertNotEqual(videoSaver.savedBytes.first, clip)     // privacy invariant: never the original
        XCTAssertTrue(photoSaver.saved.isEmpty)
    }

    // MARK: - Scheduled (background) path: enqueue -> onRendered callback -> flip

    func test_renderWorker_enqueue_firesOnRendered_andFlipsItem() throws {
        let store = try makeStore()
        // Short clip: the two-pass worker is heavy on a contended sim; keep the schedule path cheap.
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 2),
                                             placeholderThumbnail: solid(16, 128))
        // DispatchSemaphore is Sendable, so it can be captured in the @Sendable callback without a data-race warning.
        let done = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        // Pin a clear governance snapshot so the host's thermal / LPM state cannot flake the schedule.
        worker.setGovernanceOverride(Self.clearGovernance)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }
        worker.enqueue(id)
        XCTAssertEqual(done.wait(timeout: .now() + 180), .success, "the background render did not complete in time")
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
        XCTAssertFalse(try store.decryptRenderVideo(id).isEmpty)
    }

    // MARK: - D13 governance scheduling

    func test_renderWorker_thermalBlock_defersWithoutFlipping_thenRunsWhenCleared() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 2),
                                             placeholderThumbnail: solid(16, 128))
        let done = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }

        // Blocked: thermal .serious — must NOT start; item stays `.rendering`.
        worker.setGovernanceOverride(VideoRenderGovernance.Snapshot(
            captureLive: false,
            thermalState: .serious,
            batteryState: .unplugged,
            isLowPowerMode: false,
            memoryPressure: false))
        worker.enqueue(id)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(try store.loadAll().first?.state, .rendering,
                       "a blocked gate must defer — never flip or invent a partial render")
        XCTAssertEqual(done.wait(timeout: .now() + 0.1), .timedOut,
                       "onRendered must not fire while deferred")

        // Clear the gate — the queued id must run and flip.
        worker.setGovernanceOverride(Self.clearGovernance)
        XCTAssertEqual(done.wait(timeout: .now() + 180), .success,
                       "clearing the gate must resume the deferred clip")
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
    }

    func test_renderWorker_recordingSuspend_defersThenResumes() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 2),
                                             placeholderThumbnail: solid(16, 128))
        let done = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        worker.setGovernanceOverride(Self.clearGovernance)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }

        worker.setRecording(true)
        worker.enqueue(id)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(try store.loadAll().first?.state, .rendering)
        XCTAssertEqual(done.wait(timeout: .now() + 0.1), .timedOut)

        worker.setRecording(false)
        XCTAssertEqual(done.wait(timeout: .now() + 180), .success)
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
    }

    private static let clearGovernance = VideoRenderGovernance.Snapshot(
        captureLive: false,
        thermalState: .nominal,
        batteryState: .charging,
        isLowPowerMode: false,
        memoryPressure: false)

    // MARK: - Synthetic clip generator (a few real H.264 frames)

    /// Write a short real `.mov` — `frames` H.264 frames, each a solid backdrop with a drawn rectangle standing in
    /// for a face — and return its bytes. Uses the same AVAssetWriter + pixel-buffer-adaptor machinery the worker
    /// reads, so it is a faithful stand-in for a camera recording (minus the camera).
    static func makeSyntheticClip(frames: Int, size: CGSize = CGSize(width: 128, height: 96)) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                        AVVideoWidthKey: Int(size.width),
                                                        AVVideoHeightKey: Int(size.height)])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: Int(size.width),
                                          kCVPixelBufferHeightKey as String: Int(size.height)])
        writer.add(input)
        guard writer.startWriting() else { throw XCTSkip("AVAssetWriter could not start on this host") }
        writer.startSession(atSourceTime: .zero)

        let fps: Int32 = 15
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            guard let pool = adaptor.pixelBufferPool else { throw NSError(domain: "synthetic", code: 1) }
            var pb: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let buffer = pb else {
                throw NSError(domain: "synthetic", code: 2)
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer),
               let ctx = CGContext(data: base, width: Int(size.width), height: Int(size.height),
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                       | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.setFillColor(gray: 0.35, alpha: 1)
                ctx.fill(CGRect(origin: .zero, size: size))
                ctx.setFillColor(red: 0.9, green: 0.82, blue: 0.72, alpha: 1)   // a "face" stand-in rectangle
                ctx.fill(CGRect(x: 44, y: 28, width: 40, height: 40))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        guard writer.status == .completed else {
            throw writer.error ?? NSError(domain: "synthetic", code: 3)
        }
        return try Data(contentsOf: url)
    }
}

// MARK: - Test doubles

private final class SpyVideoSaver: VideoSaving {
    private(set) var savedBytes: [Data] = []
    func save(videoAt url: URL, stamp: ProvenanceStamp?) async throws {
        savedBytes.append(try Data(contentsOf: url))
    }
}

private final class SpyPhotoSaver: PhotoSaving {
    private(set) var saved: [CGImage] = []
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { saved.append(image) }
}
