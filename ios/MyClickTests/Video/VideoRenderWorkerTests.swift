import XCTest
import AVFoundation
import CoreGraphics
import CoreVideo
import RecognitionKit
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
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 4),
                                             placeholderThumbnail: solid(16, 128))
        // DispatchSemaphore is Sendable, so it can be captured in the @Sendable callback without a data-race warning.
        let done = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }
        worker.enqueue(id)
        XCTAssertEqual(done.wait(timeout: .now() + 60), .success, "the background render did not complete in time")
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
        XCTAssertFalse(try store.decryptRenderVideo(id).isEmpty)
    }

    // MARK: - Wire-cap guarantee: the published re-render pins its average bitrate

    /// The Pass-2 render's video output settings MUST pin `AVVideoAverageBitRateKey` (mirroring the capture pin),
    /// so a ~10 s obscure re-render fits the 16 MiB §11.2.1 wire cap instead of re-encoding at AVFoundation's
    /// default 1080p bitrate — which a motion-heavy clip can overshoot, tripping `streamVideoPublicationBlocked`
    /// at publish. Before the fix these settings omitted the bitrate key entirely.
    func test_renderVideoOutputSettings_pinAverageBitrate_underWireCap() throws {
        let settings = VideoRenderWorker.renderVideoOutputSettings(width: 1920, height: 1080)
        XCTAssertEqual(settings[AVVideoCodecKey] as? AVVideoCodecType, .h264)
        XCTAssertEqual(settings[AVVideoWidthKey] as? Int, 1920)
        XCTAssertEqual(settings[AVVideoHeightKey] as? Int, 1080)

        let compression = try XCTUnwrap(settings[AVVideoCompressionPropertiesKey] as? [String: Any],
                                        "the render must pin compression properties (bitrate), not omit them")
        XCTAssertEqual(compression[AVVideoAverageBitRateKey] as? Int, VideoRenderWorker.pinnedRenderVideoBitrate,
                       "the render bitrate must be pinned to the capture-matching wire budget")

        // The whole point of the pin: a max-duration clip at the pinned bitrate must sit UNDER the wire cap.
        let cap = StreamDistributionCap.current
        let worstCaseBytes = Double(VideoRenderWorker.pinnedRenderVideoBitrate) / 8.0 * cap.maxDurationSeconds
        XCTAssertLessThan(worstCaseBytes, Double(cap.maxEncodedBytes),
                          "a max-duration clip at the pinned render bitrate must fit the §11.2.1 wire cap")
    }

    // MARK: - Live Photo poster geometry: the boxes must be in the POSTER's space

    /// THE LIVE PHOTO POSTER'S BLUR BOXES MUST BE IN THE POSTER'S OWN PIXEL SPACE — never the movie's raw
    /// native space.
    ///
    /// Pass 2 obscures NATIVE frames with NATIVE boxes and hands the rotation to `writerInput.transform`; that
    /// pairing is correct and untouched. The poster is different: it is the already-upright, full-res shutter
    /// still, so the same native boxes are 90 degrees out on every portrait clip AND at the wrong scale on every
    /// clip (the sensor still and the movie are different resolutions). Before the fix the poster block reused
    /// `blurBoxes(onFrame: 0)` verbatim, which is exactly that mistake.
    ///
    /// The fake obscurer records the box set it is handed per call; the poster call is identified by the image
    /// it receives being the shutter still's size, not the movie's. Deliberately NON-UNIFORM scale (2x across,
    /// 3x down) so an implementation that scaled both axes by one ratio — or swapped them — fails here too; a
    /// square fixture or a uniform scale would pass under either error and guard nothing.
    func test_renderMovie_livePhotoPoster_blursInPosterSpace_notRawNativeSpace() throws {
        let tmp = FileManager.default.temporaryDirectory
        let inURL = tmp.appendingPathComponent("poster-space-in-\(UUID().uuidString).mov")
        let outURL = tmp.appendingPathComponent("poster-space-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        // Movie: 128x96 native, identity preferred transform (the writer below sets none), so the movie's
        // upright DISPLAY extent is also 128x96 and the only correction left is the still/movie scale.
        let native = CGSize(width: 128, height: 96)
        try Self.makeSyntheticClip(frames: 3, size: native).write(to: inURL)
        // Poster: 256x288 — 2x the movie across, 3x down.
        let shutterStill = rectImage(width: 256, height: 288, gray: 200)

        // One asymmetric observation, verdict `.obscure` (so it is hidden and therefore blurred).
        let nativeBox = CGRect(x: 10, y: 20, width: 30, height: 40)
        let timeline = VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(),
                       observations: [VideoTrackObservation(frameIndex: 0, rect: nativeBox, isMatch: false,
                                                            similarity: 0, personID: nil, personName: nil,
                                                            associationAmbiguous: false)],
                       personID: nil, personName: nil, verdict: .obscure)
        ])

        let obscurer = RecordingObscurer()
        _ = try VideoRenderWorker.renderMovie(
            at: inURL, to: outURL,
            engine: RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
            obscurer: obscurer,
            roster: [],
            timelineOverride: timeline,
            shutterStill: shutterStill)

        // The poster call is the one that received an image the size of the shutter still.
        let posterCall = try XCTUnwrap(obscurer.calls.first { $0.size == CGSize(width: 256, height: 288) },
                                       "the shutter still must be obscured as the poster")
        let posterBox = try XCTUnwrap(posterCall.boxes.first, "the obscure track must produce a poster box")

        // Native (10,20,30,40) -> movie display (identity) -> poster (x2 across, x3 down).
        XCTAssertEqual(posterBox.minX, 20, accuracy: 0.001)
        XCTAssertEqual(posterBox.minY, 60, accuracy: 0.001)
        XCTAssertEqual(posterBox.width, 60, accuracy: 0.001)
        XCTAssertEqual(posterBox.height, 120, accuracy: 0.001)
        XCTAssertNotEqual(posterBox, nativeBox,
                          "handing the poster raw native-space boxes is the bug this test exists for")

        // Pass 2 is UNCHANGED: the movie-sized calls still receive the raw native box.
        let frameCall = try XCTUnwrap(obscurer.calls.first { $0.size == native },
                                      "Pass 2 must still obscure native frames")
        XCTAssertEqual(frameCall.boxes.first, nativeBox,
                       "Pass 2 pairs native frames with native boxes — that path must not change")
    }

    // MARK: - Live Photo poster handedness: the front-camera still is straightened before it is sealed

    /// THE POSTER MUST BE SEALED IN THE MOVIE'S HANDEDNESS.
    ///
    /// The Live shutter still is `livePreview.displayImage` — the PREVIEW frame, which the front camera
    /// deliberately mirrors (selfie feel) while the paired movie is written un-mirrored. Sealed verbatim, poster
    /// and playback are horizontal flips of each other, and the poster's blur — computed from the movie's
    /// timeline — lands on the WRONG HALF OF THE FACE while still looking plausible. `ViewfinderModel`
    /// straightens the still at the seal; this pins that, then pins that the straightened still blurs where the
    /// box says.
    ///
    /// THE FIXTURE IS ASYMMETRIC IN BOTH AXES ON PURPOSE — a tall 100x200 frame with its marker patch near the
    /// TOP-LEFT. A fixture symmetric in either axis round-trips through a mirror error unchanged and would pass
    /// while the bug shipped. The patch is striped, not flat: a block-sampling fill (the factory mosaic) over a
    /// FLAT patch can return byte-identical pixels and look like "no blur applied" — the same trap
    /// `EllipseObscurerTests` documents.
    func test_livePhotoShutterStill_frontCamera_isStraightenedBeforeItsBoxesAreApplied() throws {
        let truth = markedFixture()                                  // un-mirrored ground truth
        let asPreviewed = try XCTUnwrap(truth.horizontallyFlipped()) // what the FRONT preview hands the shutter
        let sealed = try XCTUnwrap(
            ViewfinderModel.straightenedLivePhotoShutterStill(asPreviewed, wasFrontCamera: true),
            "a front-camera still must be straightened, not dropped")

        // 1. The sealed still is the truth again, pixel for pixel. This is the assertion that fails loudly and
        //    unambiguously if the un-mirror is ever removed.
        XCTAssertEqual(changedFraction(sealed, truth, in: CGRect(x: 0, y: 0, width: 100, height: 200)), 0,
                       accuracy: 0.0001,
                       "the sealed still must be un-mirrored — the movie it pairs with is")

        // 2. The blur lands on the patch...
        let patch = CGRect(x: 10, y: 10, width: 20, height: 20)
        let box = CGRect(x: 5, y: 5, width: 30, height: 30)   // the inscribed ellipse covers the patch
        // Style pinned explicitly (the factory default) rather than read from `AppSettings` — this test is about
        // WHERE the fill lands, and it must not depend on whatever style a previous test left in UserDefaults.
        let out = try XCTUnwrap(EllipseObscurer().obscure(sealed, blurring: [box], style: .mosaic(.square)))
        XCTAssertGreaterThan(changedFraction(out, sealed, in: patch), 0.3,
                             "the patch the box covers must be visibly rewritten")

        // 3. ...and NOT on its mirror image. x in [10,30] mirrors about the 100-wide centreline to x in [70,90];
        //    the same y band, so only the handedness differs between this region and the one above.
        XCTAssertEqual(changedFraction(out, sealed, in: CGRect(x: 70, y: 10, width: 20, height: 20)), 0,
                       accuracy: 0.0001,
                       "the mirrored quadrant is outside the box and must be untouched")
    }

    /// A rear-camera still was never mirrored, so it is passed through byte-identical (no needless redraw).
    func test_livePhotoShutterStill_rearCamera_isPassedThroughUnchanged() throws {
        let truth = markedFixture()
        let out = try XCTUnwrap(ViewfinderModel.straightenedLivePhotoShutterStill(truth, wasFrontCamera: false))
        XCTAssertEqual(changedFraction(out, truth, in: CGRect(x: 0, y: 0, width: 100, height: 200)), 0,
                       accuracy: 0.0001,
                       "the rear preview is not mirrored — straightening must be a no-op")
    }

    // MARK: - Pixel fixtures + comparison (EllipseObscurerTests / ImageCodecTests idiom)

    /// A flat `width`x`height` grey image. Non-square on purpose where the callers use it.
    private func rectImage(width: Int, height: Int, gray: UInt8) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    /// White 100x200 with a 20x20 STRIPED patch at top-left (10,10) — asymmetric in BOTH axes (the patch's
    /// mirror across x is at 70..90, across y at 170..190), so a flip in either direction is detectable by a
    /// pixel comparison. Striped rather than solid so any block-sampling obscure fill visibly rewrites it.
    private func markedFixture() -> CGImage {
        let w = 100, h = 200
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // CGContext is bottom-left origin; the patch is specified in TOP-LEFT coords (10,10,20,20).
        for i in 0..<5 {
            ctx.setFillColor(CGColor(red: i % 2 == 0 ? 0 : 1, green: 0, blue: i % 2 == 0 ? 1 : 0, alpha: 1))
            ctx.fill(CGRect(x: 10 + i * 4, y: h - 30, width: 4, height: 20))
        }
        return ctx.makeImage()!
    }

    /// Fraction of pixels inside `rect` (TOP-LEFT origin) whose RGB differs between the two images.
    private func changedFraction(_ a: CGImage, _ b: CGImage, in rect: CGRect) -> Double {
        func bytes(_ img: CGImage) -> [UInt8] {
            let w = img.width, h = img.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return px
        }
        let lhs = bytes(a), rhs = bytes(b)
        var changed = 0, total = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                let i = (y * a.width + x) * 4
                total += 1
                if lhs[i] != rhs[i] || lhs[i + 1] != rhs[i + 1] || lhs[i + 2] != rhs[i + 2] { changed += 1 }
            }
        }
        return total == 0 ? 0 : Double(changed) / Double(total)
    }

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

/// Records the image SIZE and the box set of every obscure call, and passes the image through unchanged so the
/// render still produces a real movie and a real poster. The size is what tells the Pass-2 frame calls (movie
/// resolution) apart from the single poster call (shutter-still resolution).
private final class RecordingObscurer: ImageObscuring {
    struct Call { let size: CGSize; let boxes: [CGRect] }
    private(set) var calls: [Call] = []
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        calls.append(Call(size: CGSize(width: image.width, height: image.height), boxes: boxes))
        return image
    }
}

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
