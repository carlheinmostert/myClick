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

    // MARK: - AN4: audio survives the obscure render, and a muted clip never gains sound

    /// PROTOCOL §8.18: Pass 2 remuxes the sealed original's audio track into the obscured render UNCHANGED — it
    /// never analyses, strips, or rewrites the samples. Now that capture can actually produce a clip with sound
    /// (workline AN4), that promise is load-bearing rather than theoretical: a mic-on recording whose audio quietly
    /// vanished in the render would be a clip the photographer believes has sound and does not.
    ///
    /// Also pins the privacy invariant alongside it: the sealed ORIGINAL is unchanged by rendering, audio included.
    func test_renderWorker_carriesAudioTrackThroughToTheObscuredRender() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 6, includeAudio: true)
        XCTAssertTrue(try Self.movieHasAudioTrack(clip), "test precondition: the fixture must carry an audio track")

        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                            mode: "c", clickRefs: nil)
        _ = try VideoRenderWorker(store: store).renderOne(id: id)

        XCTAssertTrue(try Self.movieHasAudioTrack(try store.decryptRenderVideo(id)),
                      "the obscured render must remux the original's audio unchanged (PROTOCOL §8.18)")
        XCTAssertEqual(try store.decryptOriginalVideo(id), clip,
                       "rendering must leave the sealed original — audio and all — byte-identical")
    }

    /// The other direction, and it matters just as much: a MUTED capture records no audio track at all (that is what
    /// lets other apps' audio keep playing), and the render must not invent one. A silent-but-present track would
    /// make every muted clip look sound-bearing to the playback surfaces, which decide what to offer from exactly
    /// this signal.
    func test_renderWorker_leavesAMutedClipWithNoAudioTrack() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 4, includeAudio: false)
        XCTAssertFalse(try Self.movieHasAudioTrack(clip), "test precondition: the fixture must be video-only")

        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                            mode: "c", clickRefs: nil)
        _ = try VideoRenderWorker(store: store).renderOne(id: id)

        XCTAssertFalse(try Self.movieHasAudioTrack(try store.decryptRenderVideo(id)),
                       "a muted original must not gain an audio track on the render")
    }

    // MARK: - UI2S-3: the video render persists the obscure-style token it developed in

    /// The render worker resolves `AppSettings.storedObscureStyle()` once and seals its token onto the pocket
    /// record (`setVideoRender(styleToken:)`), exactly as the still path does at `putUndecided(styleToken:)`.
    /// Before UI2S-3 video sealed NO token, so `PocketRecord.styleToken` stayed nil and the provenance stamp
    /// mislabelled every clip as "Blur (legacy)" — and a downstream re-obscure resolved the CURRENT dial rather
    /// than the render-time style. This pins: (1) the record carries the render-time token; (2) the assembled
    /// provenance stamp reads that real token, NOT the legacy Gaussian; (3) the still path is untouched — a still
    /// sealed with its own distinct token still reports that token, proving the change is video-scoped.
    func test_renderWorker_sealsRenderTimeStyleToken_provenanceReadsIt_notLegacy() throws {
        // Pick a style deliberately different from the factory default so a stale/absent token cannot pass by
        // coincidence. Snapshot + restore the global default key so the test leaves no residue.
        let chosen: ObscureStyle = .mosaic(.hex)
        XCTAssertNotEqual(chosen.token, ObscureStyle.factoryDefault.token)
        let key = "obscureStyle"
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.set(chosen.token, forKey: key)
        XCTAssertEqual(AppSettings.storedObscureStyle().token, chosen.token, "test precondition: dial set")

        // Share ONE key provider so a journal opened alongside the store can decrypt what the render sealed.
        let keyProvider = InMemoryStoreKeyProvider()
        let store = try EncryptedPocketStore(directory: dir, keyProvider: keyProvider)
        let journal = PocketJournal(directory: dir, storeKey: try keyProvider.storeKey())
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 4),
                                             placeholderThumbnail: solid(16, 128), mode: "c", clickRefs: nil)
        _ = try VideoRenderWorker(store: store).renderOne(id: id)

        // (1) the item carries the render-time token (surfaced to the UI via PocketItem).
        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.styleToken, chosen.token,
                       "the video render must seal the style it developed in, not nil")

        // (2) the provenance stamp assembled from the sealed record reads that token — never the legacy Gaussian.
        let record = try XCTUnwrap(try journal.loadOne(id))
        let stamp = ProvenanceStamp.from(record: record, appVersion: "test")
        XCTAssertEqual(stamp.style, chosen.token)
        XCTAssertNotEqual(stamp.style, ProvenanceStamp.legacyStyleToken,
                          "a rendered video must never mislabel as Blur (legacy)")

        // (3) still path untouched: a still sealed with its OWN distinct token reports that token (video-scoped).
        let stillToken = ObscureStyle.painterly(.dots).token
        let stillID = try store.putUndecided(original: solid(8, 40), render: solid(8, 200), faces: [],
                                             styleToken: stillToken)
        let stillItem = try XCTUnwrap(try store.loadAll().first { $0.id == stillID })
        XCTAssertEqual(stillItem.styleToken, stillToken)
    }

    /// A nil `styleToken` (the re-render-after-loupe-correction path, which keeps the original style) must LEAVE
    /// the recorded token unchanged — the nil-means-unchanged contract `setVideoRender` shares with `update`.
    func test_setVideoRender_nilStyleToken_leavesRecordedStyleUnchanged() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 3),
                                             placeholderThumbnail: solid(16, 128))
        try store.setVideoRender(id: id, renderMovie: Data([1, 2, 3]), posterRender: solid(8, 200),
                                 faces: [], styleToken: ObscureStyle.sticker(.star).token)
        XCTAssertEqual(try store.loadAll().first { $0.id == id }?.styleToken, ObscureStyle.sticker(.star).token)

        // A subsequent re-render with a nil token must not wipe the sealed style.
        try store.setVideoRender(id: id, renderMovie: Data([4, 5, 6]), posterRender: solid(8, 200),
                                 faces: [], styleToken: nil)
        XCTAssertEqual(try store.loadAll().first { $0.id == id }?.styleToken, ObscureStyle.sticker(.star).token,
                       "nil styleToken must leave the recorded style unchanged")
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
    /// it receives being the shutter still's size, not the movie's.
    ///
    /// THE FIXTURE USED TO USE A NON-UNIFORM SCALE (2x across, 3x down) to catch an implementation that scaled
    /// both axes by one ratio or swapped them. It cannot any more, and that is deliberate rather than a
    /// weakening: a non-uniform scale means the two images have DIFFERENT ASPECT RATIOS, which means different
    /// fields of view, which means no scale can place the boxes correctly at all. `renderMovie` now measures
    /// that and fails closed to the movie-derived poster
    /// (`VideoRenderWorker.posterFramingMatches`, pinned in
    /// `test_posterFramingMatches_acceptsSameShape_rejectsDifferentShape`), so the non-uniform case can no
    /// longer reach this arithmetic — and with framing guaranteed to match, an axis swap is a sub-1% rounding
    /// difference rather than a geometry error. What this test still guards is the headline: raw native-space
    /// boxes must never be handed to the poster, and the still/movie SCALE must be applied.
    ///
    /// The fixture is non-square (4:3, and a 2x scale) so a mapping that dropped one axis, or transposed the
    /// rect's width and height, still fails here.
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
        // Poster: 256x192 — 2x the movie, SAME 4:3 framing. A full-res sensor still against a movie-res clip
        // is exactly this shape in production; a differently-shaped still is refused upstream, not scaled.
        let shutterStill = rectImage(width: 256, height: 192, gray: 200)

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
        let posterCall = try XCTUnwrap(obscurer.calls.first { $0.size == CGSize(width: 256, height: 192) },
                                       "the shutter still must be obscured as the poster")
        let posterBox = try XCTUnwrap(posterCall.boxes.first, "the obscure track must produce a poster box")

        // Native (10,20,30,40) -> movie display (identity) -> poster (x2).
        XCTAssertEqual(posterBox.minX, 20, accuracy: 0.001)
        XCTAssertEqual(posterBox.minY, 40, accuracy: 0.001)
        XCTAssertEqual(posterBox.width, 60, accuracy: 0.001)
        XCTAssertEqual(posterBox.height, 80, accuracy: 0.001)
        XCTAssertNotEqual(posterBox, nativeBox,
                          "handing the poster raw native-space boxes is the bug this test exists for")

        // Pass 2 is UNCHANGED: the movie-sized calls still receive the raw native box.
        let frameCall = try XCTUnwrap(obscurer.calls.first { $0.size == native },
                                      "Pass 2 must still obscure native frames")
        XCTAssertEqual(frameCall.boxes.first, nativeBox,
                       "Pass 2 pairs native frames with native boxes — that path must not change")
    }

    /// THE SEALED FACE SET MUST SHARE THE POSTER'S PIXEL SPACE — not only the blur boxes.
    ///
    /// `renderMovie` used to scale blur onto the full-res shutter still and then return
    /// `timeline.posterFaces` still in movie extent. Loupe markers at rest read that face set against
    /// full-res `displayedImageSize` and piled into the top-left (AN-T4 Step 5). Scrubbing re-scaled
    /// from the timeline each tick and masked the bug. Pin that the returned faces take the same
    /// `toPoster` scale the blur path applies.
    func test_renderMovie_livePhotoPoster_sealsFacesInPosterSpace_notMovieSpace() throws {
        let tmp = FileManager.default.temporaryDirectory
        let inURL = tmp.appendingPathComponent("poster-faces-in-\(UUID().uuidString).mov")
        let outURL = tmp.appendingPathComponent("poster-faces-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        let native = CGSize(width: 128, height: 96)
        try Self.makeSyntheticClip(frames: 3, size: native).write(to: inURL)
        let shutterStill = rectImage(width: 256, height: 192, gray: 200)
        let nativeBox = CGRect(x: 10, y: 20, width: 30, height: 40)
        let trackID = UUID()
        let timeline = VideoTrackTimeline(tracks: [
            VideoTrack(id: trackID,
                       observations: [VideoTrackObservation(frameIndex: 0, rect: nativeBox, isMatch: true,
                                                            similarity: 0.8, personID: trackID,
                                                            personName: "Carl", associationAmbiguous: false)],
                       personID: trackID, personName: "Carl", verdict: .keep)
        ])

        let (poster, faces, _) = try VideoRenderWorker.renderMovie(
            at: inURL, to: outURL,
            engine: RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
            obscurer: EllipseObscurer(),
            roster: [],
            timelineOverride: timeline,
            shutterStill: shutterStill)

        XCTAssertEqual(poster.width, 256)
        XCTAssertEqual(poster.height, 192)
        let face = try XCTUnwrap(faces.first, "the keep track must seal a poster face")
        // Native (10,20,30,40) -> movie display (identity) -> poster (x2).
        XCTAssertEqual(face.rect.minX, 20, accuracy: 0.001)
        XCTAssertEqual(face.rect.minY, 40, accuracy: 0.001)
        XCTAssertEqual(face.rect.width, 60, accuracy: 0.001)
        XCTAssertEqual(face.rect.height, 80, accuracy: 0.001)
        XCTAssertNotEqual(face.rect, nativeBox,
                          "sealing movie-space faces against a full-res poster is the top-left pile bug")
    }

    // MARK: - Live Photo poster handedness: the photo-output still needs no straightening

    /// THE POSTER MUST BE SEALED IN THE MOVIE'S HANDEDNESS — and now it is, at source.
    ///
    /// The Live key still is the `AVCapturePhotoOutput` frame. `CameraSession.photoOutput(_:didFinish…)` stamps
    /// it with `captureUprightOrientation()`, and `CapturedFrame.decode()` applies that stamp — the same
    /// un-mirrored function the paired movie's `recordingTransform` consumes. So `ViewfinderModel` seals it with
    /// NO flip, and the poster's blur — mapped from the movie's timeline with no mirror term — lands where the
    /// box says. (Until this changed the still was the front camera's MIRRORED preview frame and had to be
    /// un-mirrored at the seal; sealed verbatim, poster and playback were flips of each other and correctly
    /// computed blur landed on the WRONG HALF of every face while still looking plausible.)
    ///
    /// This pins the decode half of the chain FROM BOTH DIRECTIONS: an un-mirrored stamp — which is what capture
    /// always produces, pinned purely in
    /// `CameraOrientationTests.test_captureOrientation_isNeverMirrored_eitherLens_everyOrientation` — yields the
    /// truth, and a mirrored stamp yields its flip. The second assertion is not decoration: it is what makes the
    /// first a GUARANTEE rather than a coincidence. A `decode()` that ignored the mirror entirely would satisfy
    /// the first assertion while proving nothing.
    ///
    /// THE FIXTURE IS ASYMMETRIC IN BOTH AXES ON PURPOSE — a tall 100x200 frame with its marker patch near the
    /// TOP-LEFT. A fixture symmetric in either axis round-trips through a mirror error unchanged and would pass
    /// while the bug shipped. The patch is striped, not flat: a block-sampling fill (the factory mosaic) over a
    /// FLAT patch can return byte-identical pixels and look like "no blur applied" — the same trap
    /// `EllipseObscurerTests` documents.
    ///
    /// TOLERANCE: the still now travels as JPEG (the compressed-hold `CapturedFrame`), so the round trip is
    /// lossy. `changedFraction` counts pixels differing by more than its own small threshold, and the accuracy
    /// here absorbs codec ringing at the patch edges. It is nowhere near the ~50% a genuine mirror error moves.
    func test_livePhotoShutterStill_fromPhotoOutput_decodesUnMirrored_andWouldMirrorIfTheStampDid() throws {
        let truth = markedFixture()
        let jpeg = try ImageCodec.encodeJPEG(truth)
        let whole = CGRect(x: 0, y: 0, width: 100, height: 200)

        // `.up` stands in for the whole un-mirrored capture family: it isolates the MIRROR term from the
        // rotation term, so a pixel comparison against the fixture is meaningful. WHICH values capture actually
        // produces is pinned separately, and purely, in `CameraOrientationTests`.
        let sealed = try XCTUnwrap(
            CapturedFrame.compressed(data: jpeg, orientation: .up, depthPayload: nil).decode(),
            "a photo-output frame must decode, not drop")
        XCTAssertEqual(changedFraction(sealed, truth, in: whole), 0, accuracy: 0.05,
                       "an un-mirrored stamp must seal the truth — the movie it pairs with is un-mirrored too")

        // The counterfactual: a mirrored stamp WOULD flip the pixels. This is why the capture lane's
        // never-mirrored property is load-bearing rather than incidental.
        let mirrored = try XCTUnwrap(
            CapturedFrame.compressed(data: jpeg, orientation: .upMirrored, depthPayload: nil).decode())
        let flippedTruth = try XCTUnwrap(truth.horizontallyFlipped())
        XCTAssertEqual(changedFraction(mirrored, flippedTruth, in: whole), 0, accuracy: 0.05,
                       "decode() must honour the stamp's mirror — otherwise the un-mirrored guarantee proves nothing")
        XCTAssertGreaterThan(changedFraction(mirrored, sealed, in: whole), 0.05,
                             "the two stamps must produce visibly different images, or neither assertion above means anything")

        // And the consequence the whole chain exists for: blur lands on the patch...
        let patch = CGRect(x: 10, y: 10, width: 20, height: 20)
        let box = CGRect(x: 5, y: 5, width: 30, height: 30)   // the inscribed ellipse covers the patch
        // Style pinned explicitly (the factory default) rather than read from `AppSettings` — this test is about
        // WHERE the fill lands, and it must not depend on whatever style a previous test left in UserDefaults.
        let out = try XCTUnwrap(EllipseObscurer().obscure(sealed, blurring: [box], style: .mosaic(.square)))
        XCTAssertGreaterThan(changedFraction(out, sealed, in: patch), 0.3,
                             "the patch the box covers must be visibly rewritten")

        // ...and NOT on its mirror image. x in [10,30] mirrors about the 100-wide centreline to x in [70,90];
        // the same y band, so only the handedness differs between this region and the one above.
        XCTAssertEqual(changedFraction(out, sealed, in: CGRect(x: 70, y: 10, width: 20, height: 20)), 0,
                       accuracy: 0.0001,
                       "the mirrored quadrant is outside the box and must be untouched")
    }

    // MARK: - Poster framing guard: a still that does not share the movie's shape is not scaled into place

    /// THE PER-AXIS SCALE IS SOUND ONLY WHILE THE TWO EXTENTS SHOW THE SAME FRAMING.
    ///
    /// The poster path carries movie-space blur boxes onto the full-res still with a plain scale. That assumes
    /// the two images are the same field of view at different resolutions — true while both lanes run off the
    /// `.photo` session preset at 4:3. If they ever disagreed in SHAPE, one would be cropped or padded relative
    /// to the other and no scale could place the boxes: the blur would sit plausibly but wrongly, which is the
    /// exact failure this whole path guards against. So the worker MEASURES and falls back to the
    /// movie-derived poster.
    ///
    /// This became a real risk rather than a theoretical one when the key still stopped being a preview-sized
    /// copy of the movie's own lane and became the independent photo-output frame.
    func test_posterFramingMatches_acceptsSameShape_rejectsDifferentShape() {
        // 4:3 still against a 4:3 movie extent, wildly different resolutions — the ordinary Live Photo case.
        XCTAssertTrue(VideoRenderWorker.posterFramingMatches(
            stillWidth: 4032, stillHeight: 3024, movieExtent: CGSize(width: 1440, height: 1080)))
        // The portrait orientation of the same pair (a portrait clip's display extent is the rotated one).
        XCTAssertTrue(VideoRenderWorker.posterFramingMatches(
            stillWidth: 3024, stillHeight: 4032, movieExtent: CGSize(width: 1080, height: 1440)))
        // Rounding of integer pixel dimensions must not trip it (~3e-4 out).
        XCTAssertTrue(VideoRenderWorker.posterFramingMatches(
            stillWidth: 4032, stillHeight: 3023, movieExtent: CGSize(width: 1440, height: 1080)))
        // 4:3 still against a 16:9 movie — 33% out. THE case this guard exists for.
        XCTAssertFalse(VideoRenderWorker.posterFramingMatches(
            stillWidth: 4032, stillHeight: 3024, movieExtent: CGSize(width: 1920, height: 1080)))
        // Degenerate geometry is never "matching".
        XCTAssertFalse(VideoRenderWorker.posterFramingMatches(
            stillWidth: 4032, stillHeight: 3024, movieExtent: CGSize(width: 0, height: 1080)))
        XCTAssertFalse(VideoRenderWorker.posterFramingMatches(
            stillWidth: 0, stillHeight: 3024, movieExtent: CGSize(width: 1440, height: 1080)))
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
    ///
    /// `includeAudio` adds a real AAC track carrying silence for the clip's duration (workline AN4). Silence, not a
    /// recording: what the render worker's Pass-2 leg is asserted on is whether it REMUXES an audio track it finds,
    /// which is a question about track plumbing, not about what the samples sound like. Everything here runs
    /// headless on the simulator.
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

        // Added BEFORE startWriting, because AVAssetWriter refuses any input after it — the same constraint that
        // forces the capture recorder to build its audio input up front rather than lazily.
        var audioInput: AVAssetWriterInput?
        if includeAudio {
            let a = AVAssetWriterInput(mediaType: .audio,
                                       outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                        AVNumberOfChannelsKey: 1,
                                                        AVSampleRateKey: 44_100,
                                                        AVEncoderBitRateKey: 64_000])
            a.expectsMediaDataInRealTime = false
            guard writer.canAdd(a) else { throw XCTSkip("AVAssetWriter refused an AAC input on this host") }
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
            // Feed the audio BEFORE marking the video input finished, mirroring the render worker's own ordering.
            try appendSilentAAC(to: audioInput, duration: CMTime(value: CMTimeValue(frames), timescale: fps))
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

    /// Whether `movie`'s bytes carry at least one audio track — the assertion the AN4 passthrough tests turn on.
    static func movieHasAudioTrack(_ movie: Data) throws -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try movie.write(to: url)
        let asset = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        var tracks: [AVAssetTrack] = []
        var loadError: Error?
        // `Task.detached`, not an inherited-actor Task: a MainActor caller that then `sem.wait()`s would otherwise
        // deadlock the load continuation (the same trap the app's own sync AVFoundation bridges call out).
        Task.detached {
            do { tracks = try await asset.loadTracks(withMediaType: .audio) }
            catch { loadError = error }
            sem.signal()
        }
        sem.wait()
        if let loadError { throw loadError }
        return !tracks.isEmpty
    }

    /// Feed `input` enough silent PCM to cover `duration`; the writer's AAC settings encode it. Written as real
    /// `CMSampleBuffer`s rather than a canned file so the fixture's audio track is produced by the same machinery a
    /// capture produces one with.
    private static func appendSilentAAC(to input: AVAssetWriterInput, duration: CMTime) throws {
        let sampleRate = 44_100
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0)
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        guard status == noErr, let format else {
            throw NSError(domain: "synthetic", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "could not create the PCM format description"])
        }

        let framesPerBuffer = 1024
        var remaining = max(framesPerBuffer, Int((duration.seconds * Double(sampleRate)).rounded(.up)))
        var pts = CMTime.zero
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
                  let blockBuffer else { throw NSError(domain: "synthetic", code: 6) }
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
                sampleBufferOut: &sample) == noErr, let sample else {
                throw NSError(domain: "synthetic", code: 8)
            }
            guard input.append(sample) else { throw NSError(domain: "synthetic", code: 9) }
            pts = CMTimeAdd(pts, CMTime(value: CMTimeValue(n), timescale: CMTimeScale(sampleRate)))
            remaining -= n
        }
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
