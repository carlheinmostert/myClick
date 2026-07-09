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
/// O2: audio passthrough is covered by seeding a synthetic clip that carries a silent AAC track.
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
        // #668: worker stamped the empty-roster render; acknowledge before the leak-boundary write.
        try store.acknowledgeAttention(id)
        let videoSaver = SpyVideoSaver()
        let photoSaver = SpyPhotoSaver()
        try await store.saveOneToPhotos(id, using: photoSaver, videoSaver: videoSaver,
                                        liveRoster: [], rosterKnown: true)
        XCTAssertEqual(videoSaver.savedBytes, [renderMovie])
        XCTAssertNotEqual(videoSaver.savedBytes.first, clip)     // privacy invariant: never the original
        XCTAssertTrue(photoSaver.saved.isEmpty)
    }

    // MARK: - Scheduled (background) path: enqueue -> onRendered callback -> flip

    func test_renderWorker_enqueue_firesOnRendered_andFlipsItem() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 4),
                                             placeholderThumbnail: solid(16, 128))
        // DispatchSemaphore is Sendable, so it can be captured in the @Sendable callback without a data-race warning.
        let done = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        // Pin a clear governance snapshot so the host's thermal / LPM state cannot flake the schedule.
        worker.setGovernanceOverride(Self.clearGovernance)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }
        worker.enqueue(id)
        // Cold Vision/CoreML + first AVAssetWriter pass can exceed 60s on a loaded sim host.
        XCTAssertEqual(done.wait(timeout: .now() + 180), .success, "the background render did not complete in time")
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
        XCTAssertFalse(try store.decryptRenderVideo(id).isEmpty)
    }

    // MARK: - Audio passthrough (O2 — faces obscured, audio not)

    func test_renderWorker_passthroughsAudioTrack_whenOriginalHasAudio() async throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 6, includeAudio: true)
        XCTAssertTrue(try Self.movieHasAudioTrack(clip), "fixture must carry an audio track")

        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                             mode: "c", clickRefs: nil)
        let worker = VideoRenderWorker(store: store)
        // Bound the mux path — a hang here is the device bug (stuck `.rendering` with mic-on).
        let muxDone = expectation(description: "audio mux render completes")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try worker.renderOne(id: id)
                muxDone.fulfill()
            } catch {
                XCTFail("mic-on render/mux threw: \(error)")
                muxDone.fulfill()
            }
        }
        wait(for: [muxDone], timeout: 60)

        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.state, .undecided, "mux must leave `.rendering` (seal to undecided)")
        let renderMovie = try store.decryptRenderVideo(id)
        XCTAssertTrue(try Self.movieHasAudioTrack(renderMovie),
                      "obscured render must remux the original audio unchanged (PROTOCOL §8.18)")
        // Original still sealed intact (including its audio).
        XCTAssertEqual(try store.decryptOriginalVideo(id), clip)
    }

    func test_renderWorker_onRenderFailed_fires_whenRenderThrows() throws {
        let store = try makeStore()
        // Empty / garbage movie bytes → decrypt succeeds but Pass 1 has no video track → throw.
        let id = try store.putRenderingVideo(originalMovie: Data([0, 1, 2, 3, 4, 5]),
                                             placeholderThumbnail: solid(16, 128))
        let failed = DispatchSemaphore(value: 0)
        var failedID: UUID?
        let worker = VideoRenderWorker(store: store)
        worker.setGovernanceOverride(Self.clearGovernance)
        worker.setOnRenderFailed { id, _ in failedID = id; failed.signal() }
        worker.enqueue(id)
        XCTAssertEqual(failed.wait(timeout: .now() + 30), .success,
                       "scheduled render failure must invoke onRenderFailed (leave `.rendering`)")
        XCTAssertEqual(failedID, id)
        // Store still holds the `.rendering` item until the owner shreds — callback is the exit hatch.
        XCTAssertEqual(try store.loadAll().first?.state, .rendering)
    }

    func test_renderWorker_producesSilentRender_whenOriginalHasNoAudio() async throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 4, includeAudio: false)
        XCTAssertFalse(try Self.movieHasAudioTrack(clip))

        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128))
        let worker = VideoRenderWorker(store: store)
        _ = try worker.renderOne(id: id)

        let renderMovie = try store.decryptRenderVideo(id)
        XCTAssertFalse(try Self.movieHasAudioTrack(renderMovie),
                       "a muted original must not invent an audio track on the render")
    }

    // MARK: - D13 governance scheduling

    func test_renderWorker_thermalBlock_defersWithoutFlipping_thenRunsWhenCleared() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 2),
                                             placeholderThumbnail: solid(16, 128))
        let done = DispatchSemaphore(value: 0)
        let waiting = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }
        worker.setOnProgress { progressID, progress in
            if progressID == id, progress.phase == .waiting { waiting.signal() }
        }

        // Blocked: thermal .critical — must NOT start; item stays `.rendering`.
        // (`.serious` may run — see VideoRenderGovernanceTests / PROTOCOL §8.14.)
        worker.setGovernanceOverride(VideoRenderGovernance.Snapshot(
            captureLive: false,
            thermalState: .critical,
            batteryState: .unplugged,
            isLowPowerMode: false,
            memoryPressure: false))
        worker.enqueue(id)
        XCTAssertEqual(waiting.wait(timeout: .now() + 2), .success,
                       "deferred kick must publish Waiting… progress (never a silent spinner)")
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

    func test_renderWorker_thermalSerious_doesNotDefer() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 2),
                                             placeholderThumbnail: solid(16, 128))
        let done = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }
        worker.setGovernanceOverride(VideoRenderGovernance.Snapshot(
            captureLive: false,
            thermalState: .serious,
            batteryState: .unplugged,
            isLowPowerMode: false,
            memoryPressure: false))
        worker.enqueue(id)
        XCTAssertEqual(done.wait(timeout: .now() + 180), .success,
                       "serious thermal must not strand a short clip behind Waiting…")
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
    }

    /// Memory pressure can clear without a NotificationCenter event. The defer-resume poll must
    /// re-kick so a roster re-render does not sit in `.rendering` forever.
    func test_renderWorker_memoryDefer_resumesViaPollWithoutNotification() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 2),
                                             placeholderThumbnail: solid(16, 128))
        let done = DispatchSemaphore(value: 0)
        let waiting = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }
        worker.setOnProgress { progressID, progress in
            if progressID == id, progress.phase == .waiting { waiting.signal() }
        }

        worker.setGovernanceOverride(VideoRenderGovernance.Snapshot(
            captureLive: false,
            thermalState: .nominal,
            batteryState: .charging,
            isLowPowerMode: false,
            memoryPressure: true))
        worker.enqueue(id)
        XCTAssertEqual(waiting.wait(timeout: .now() + 2), .success)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(try store.loadAll().first?.state, .rendering)
        XCTAssertEqual(done.wait(timeout: .now() + 0.1), .timedOut)

        // Clear pressure WITHOUT kicking — only the 2s defer-resume poll may start work.
        worker.setGovernanceOverride(Self.clearGovernance, kickImmediately: false)
        XCTAssertEqual(done.wait(timeout: .now() + 0.5), .timedOut,
                       "clearing without kick must not start instantly — poll owns resume")
        XCTAssertEqual(done.wait(timeout: .now() + 180), .success,
                       "defer-resume poll must unstick after memory pressure clears silently")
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
    static func makeSyntheticClip(frames: Int, size: CGSize = CGSize(width: 128, height: 96),
                                   includeAudio: Bool = false) throws -> Data {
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

        var audioInput: AVAssetWriterInput?
        if includeAudio {
            let a = AVAssetWriterInput(mediaType: .audio,
                                       outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                        AVNumberOfChannelsKey: 1,
                                                        AVSampleRateKey: 44_100,
                                                        AVEncoderBitRateKey: 64_000])
            a.expectsMediaDataInRealTime = false
            guard writer.canAdd(a) else { throw NSError(domain: "synthetic", code: 4) }
            writer.add(a)
            audioInput = a
        }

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

        if let audioInput {
            // Silent AAC covering the clip duration — enough to prove remux, not a real mic.
            // Append BEFORE marking the video input finished (same ordering as the render worker).
            let duration = CMTime(value: CMTimeValue(frames), timescale: fps)
            try Self.appendSilentAAC(to: audioInput, duration: duration)
            audioInput.markAsFinished()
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

    /// Whether `movie` bytes contain at least one audio track (used by O2 passthrough assertions).
    static func movieHasAudioTrack(_ movie: Data) throws -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try movie.write(to: url)
        let asset = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        var tracks: [AVAssetTrack] = []
        var loadError: Error?
        Task {
            do { tracks = try await asset.loadTracks(withMediaType: .audio) }
            catch { loadError = error }
            sem.signal()
        }
        sem.wait()
        if let loadError { throw loadError }
        return !tracks.isEmpty
    }

    /// Feed the AAC writer input a block of silence long enough to cover `duration`.
    private static func appendSilentAAC(to input: AVAssetWriterInput, duration: CMTime) throws {
        let sampleRate: Int = 44_100
        let channels: UInt32 = 1
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 16,
            mReserved: 0)
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        guard status == noErr, let format else {
            throw NSError(domain: "synthetic", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "could not create PCM format"])
        }

        let framesPerBuffer = 1024
        let totalFrames = max(framesPerBuffer,
                              Int((duration.seconds * Double(sampleRate)).rounded(.up)))
        var pts = CMTime.zero
        var remaining = totalFrames
        var silence = [Int16](repeating: 0, count: framesPerBuffer)
        while remaining > 0 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            let n = min(framesPerBuffer, remaining)
            let dataSize = n * MemoryLayout<Int16>.size
            var blockBuffer: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: dataSize,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                dataLength: dataSize, flags: 0, blockBufferOut: &blockBuffer) == noErr,
                  let blockBuffer else {
                throw NSError(domain: "synthetic", code: 6)
            }
            try silence.withUnsafeMutableBytes { raw in
                let st = CMBlockBufferReplaceDataBytes(
                    with: raw.baseAddress!, blockBuffer: blockBuffer,
                    offsetIntoDestination: 0, dataLength: dataSize)
                if st != noErr { throw NSError(domain: "synthetic", code: 7) }
            }
            var sample: CMSampleBuffer?
            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
                presentationTimeStamp: pts,
                decodeTimeStamp: .invalid)
            guard CMSampleBufferCreate(
                allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, dataReady: true,
                makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
                sampleCount: n, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 0, sampleSizeArray: nil,
                sampleBufferOut: &sample) == noErr,
                  let sample else {
                throw NSError(domain: "synthetic", code: 8)
            }
            input.append(sample)
            pts = CMTimeAdd(pts, CMTime(value: CMTimeValue(n), timescale: CMTimeScale(sampleRate)))
            remaining -= n
        }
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
