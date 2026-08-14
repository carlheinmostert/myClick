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
                                             mode: "c", clickRefs: nil,
                                             captureGeometry: .legacyPreBaked)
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
    ///
    /// THE CLIP LENGTH IS THE TEST (A12). This used to render a 6-frame, 0.4-second fixture — SHORTER than
    /// `AVAssetWriter`'s interleave window, so writer back-pressure never engaged and the test was structurally
    /// incapable of catching the deadlock it sat next to. On device every mic-on clip hit it: Pass 2 wrote every
    /// video frame, marked the video input finished, and only then opened a reader for audio; the writer would not
    /// let the video input run that far ahead of a sibling that had been neither fed nor finished, so
    /// `isReadyForMoreMediaData` went false and stayed false and the X63 bound threw ten seconds later, every time.
    /// `MIN_INTERLEAVE_SECONDS` is generously past any plausible window — the point is to be unambiguously longer
    /// than it, not to sit near it.
    func test_renderWorker_carriesAudioTrackThroughToTheObscuredRender() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: Self.interleavingFrameCount, includeAudio: true)
        XCTAssertTrue(try Self.movieHasAudioTrack(clip), "test precondition: the fixture must carry an audio track")
        let sourceAudioSeconds = try Self.movieAudioDurationSeconds(clip)
        XCTAssertGreaterThanOrEqual(sourceAudioSeconds, Self.minInterleaveSeconds,
                                    "test precondition: the fixture must be long enough to engage writer back-pressure")

        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                            mode: "c", clickRefs: nil,
                                            captureGeometry: .legacyPreBaked)
        // PASS 2 IS THE WHOLE SUBJECT HERE, so Pass 1 and the segmentation obscurer are taken out of the way: a
        // 6-second clip through Vision face detection AND person segmentation is minutes of simulator time per
        // frame-pair, and neither has anything to do with the writer plumbing this test exists for. An empty
        // `timelineOverride` skips Pass 1 exactly as the re-render-after-correction path does, and the recording
        // obscurer passes frames through. Every line of the audio interleave still runs, unmodified.
        let worker = VideoRenderWorker(store: store, obscurer: RecordingObscurer())
        _ = try worker.renderOne(id: id, timelineOverride: VideoTrackTimeline(tracks: []))

        let render = try store.decryptRenderVideo(id)
        XCTAssertTrue(try Self.movieHasAudioTrack(render),
                      "the obscured render must remux the original's audio unchanged (PROTOCOL §8.18)")
        // UNCHANGED means the whole track, not its first second: a truncated remux is exactly what a sequential
        // drain produces when the writer stalls partway.
        XCTAssertEqual(try Self.movieAudioDurationSeconds(render), sourceAudioSeconds, accuracy: 0.25,
                       "the render's audio must run the length of the original's, not stop partway")
        XCTAssertEqual(try store.decryptOriginalVideo(id), clip,
                       "rendering must leave the sealed original — audio and all — byte-identical")
    }

    /// A render must come back with EVERY frame it read. A dropped or rejected video frame used to be silent:
    /// the two pixel-buffer guards `return`ed, and `adaptor.append`'s result was discarded while `wroteAny` was set
    /// regardless — so a render in which every append was rejected still passed the `noFramesProduced` guard,
    /// sealed an EMPTY movie as the obscured render, and developed it to Photos reporting success. This is the
    /// behavioural half of that fix: the sealed render's frame count must equal the source's.
    func test_renderWorker_sealsEveryFrameItRead_neverASilentlyShortenedRender() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 30)
        // Measured, not assumed: the count is whatever the H.264 track actually presents on this host, and the
        // invariant is a COMPARISON — the render must present as many frames as the source did. Pinning a literal
        // would be asserting something about the encoder rather than about the render.
        let sourceFrames = try Self.movieVideoSampleCount(clip)
        XCTAssertGreaterThan(sourceFrames, 0, "test precondition: the fixture must present frames at all")

        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        // Pass 1 + segmentation skipped for cost, as above — the frame accounting this asserts is entirely Pass 2's.
        let worker = VideoRenderWorker(store: store, obscurer: RecordingObscurer())
        _ = try worker.renderOne(id: id, timelineOverride: VideoTrackTimeline(tracks: []))

        XCTAssertEqual(try Self.movieVideoSampleCount(try store.decryptRenderVideo(id)), sourceFrames,
                       "the obscured render must carry every frame the source did — a shorter movie is a silent loss")
    }

    /// A13 — A FAILED RENDER MUST BE LOUD, AND MUST SEAL NOTHING.
    ///
    /// `VideoRenderWorker.setOnRenderFailed` existed for the whole life of the X63 stall guard and NOTHING in the
    /// app ever called it, so `_onRenderFailed` was permanently nil: `kick()`'s catch wrote one `os_log` line
    /// (invisible on a device) and called nil. The tile stayed `.rendering` forever with its progress bar frozen,
    /// there was no Retry, and the launch drain re-enqueued the same stuck frame on every cold start to fail
    /// identically. This pins both halves of the contract the fix restores: the callback fires with the frame's id,
    /// and the pocket item is untouched — still `.rendering`, still holding its intact original, with no render
    /// movie and no poster sealed. Nothing half-written, nothing developed.
    func test_renderWorker_failedRender_firesOnRenderFailed_andSealsNothing() throws {
        let store = try makeStore()
        // Not a movie. `AVURLAsset` finds no video track, so Pass 1 throws before anything can be written.
        let notAMovie = Data((0..<4096).map { _ in UInt8.random(in: 0...255) })
        let id = try store.putRenderingVideo(originalMovie: notAMovie, placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)

        let worker = VideoRenderWorker(store: store)
        // DispatchSemaphore is Sendable, so it can be captured in the @Sendable callback without a data-race warning.
        let failed = DispatchSemaphore(value: 0)
        let reasonBox = FailureReasonBox()
        worker.setOnRenderFailed { failedID, reason, _ in
            guard failedID == id else { return }
            reasonBox.set(reason)
            failed.signal()
        }
        worker.enqueue(id)
        XCTAssertEqual(failed.wait(timeout: .now() + 60), .success,
                       "a failed render must report through onRenderFailed, not vanish into a log line")
        XCTAssertFalse(reasonBox.value.isEmpty, "the failure must carry a reason the tile can show")

        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.state, .rendering, "a failed render must leave the item retryable, not flipped")
        XCTAssertThrowsError(try store.decryptRenderVideo(id),
                             "a failed render must seal no render movie — an empty one would develop to Photos")
        XCTAssertThrowsError(try store.decryptRender(id), "and no poster")
        XCTAssertEqual(try store.decryptOriginalVideo(id), notAMovie,
                       "the sealed original is untouched, which is what makes a retry a real offer")
    }

    /// A69/A13 — THE SAME FAILURE TWICE IS TERMINAL, AND IT IS WRITTEN DOWN.
    ///
    /// The failure state lived only in `LightTableSession.renderFailures` and nothing about a failure touched the
    /// item's `.rendering` state on disk — so the launch drain re-enqueued the same clip on every cold start and
    /// burned a full Pass-1 recognition sweep before failing identically, forever. A69's throw (right, and Carl's
    /// call: a lost render is recoverable and a leaked face is not) made exactly the kind of failure that
    /// repeats, which is what turned the loop from theoretical into real.
    ///
    /// The fixture is a clip with no video track, so Pass 1 throws for the same reason every time — which is the
    /// point: this is the deterministic case, not a flaky one.
    func test_a69_theSameFailureTwice_isRecordedAsTerminal() throws {
        let store = try makeStore()
        let notAMovie = Data((0..<4096).map { _ in UInt8.random(in: 0...255) })
        let id = try store.putRenderingVideo(originalMovie: notAMovie, placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let worker = VideoRenderWorker(store: store)

        let terminalReports = TerminalReportBox()
        let failed = DispatchSemaphore(value: 0)
        worker.setOnRenderFailed { failedID, _, terminal in
            guard failedID == id else { return }
            terminalReports.append(terminal)
            failed.signal()
        }

        worker.enqueue(id)
        XCTAssertEqual(failed.wait(timeout: .now() + 60), .success, "first attempt must fail")
        worker.enqueue(id)
        XCTAssertEqual(failed.wait(timeout: .now() + 60), .success, "second attempt must fail the same way")

        XCTAssertEqual(terminalReports.value, [false, true],
                       "one failure is bad luck and keeps its Retry; the SAME failure twice is a statement about "
                       + "the clip, and a third attempt is a full recognition sweep spent arriving in the same "
                       + "place; got \(terminalReports.value)")

        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertNotNil(item.renderFailure,
                        "the failure must be WRITTEN DOWN — in memory only, the launch drain forgets it and "
                        + "re-runs this clip from scratch on every single cold start")
        XCTAssertGreaterThanOrEqual(item.renderFailureRepeats, VideoRenderWorker.terminalFailureRepeats,
                                    "the repeat count is what survives the process; without it the terminal "
                                    + "verdict dies with the app that made it")
        XCTAssertEqual(item.state, .rendering,
                       "a terminal failure must still leave the clip destroyable by the ordinary swipe-up cut, "
                       + "which only runs `stopRenderForCut` on a `.rendering` item")
        XCTAssertEqual(try store.decryptOriginalVideo(id), notAMovie, "the sealed original is untouched")
    }

    /// A DIFFERENT FAILURE IS A DIFFERENT QUESTION, and gets its own attempt. Counting any two failures as
    /// terminal would retire a clip that hit a transient writer stall and then a transient decode error — two
    /// pieces of bad luck, neither of which says the clip cannot be rendered.
    func test_a69_aDifferentFailure_resetsTheCount() throws {
        let store = try makeStore()
        let notAMovie = Data((0..<4096).map { _ in UInt8.random(in: 0...255) })
        let id = try store.putRenderingVideo(originalMovie: notAMovie, placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)

        XCTAssertEqual(try store.recordRenderFailure(id: id, reason: "AVAssetWriter failed: stalled",
                                                    signature: "VideoRenderError.writerFailed"), 1)
        XCTAssertEqual(try store.recordRenderFailure(id: id, reason: "AVAssetWriter failed: stalled again",
                                                    signature: "VideoRenderError.writerFailed"), 2,
                       "the same KIND twice is a repeat, even though the two reason strings differ — which is "
                       + "the whole reason the signature is a separate field")
        XCTAssertEqual(try store.recordRenderFailure(id: id, reason: "AVAssetReader failed: other",
                                                    signature: "VideoRenderError.readerFailed"), 1,
                       "a different failure must start its own count, not inherit the last one's")
    }

    /// MUTATION GUARD on the signature itself. Comparing REASON strings is what the first cut did, and it
    /// counted no repeats at all: a bridged `NSError` prints pointer addresses for its userInfo, so the same
    /// broken clip produced a different reason every single attempt and stayed retryable forever. The failing
    /// fixture below is exactly that shape — AVFoundation's "Cannot Open" — so this pins the property that
    /// makes the terminal rule work in production rather than only on hand-written strings.
    func test_a69_theFailureSignature_isStableAcrossIdenticalAttempts() {
        let a = NSError(domain: AVFoundationErrorDomain, code: -11829,
                        userInfo: [NSUnderlyingErrorKey: NSError(domain: "X", code: 1)])
        let b = NSError(domain: AVFoundationErrorDomain, code: -11829,
                        userInfo: [NSUnderlyingErrorKey: NSError(domain: "X", code: 1)])
        XCTAssertNotEqual(String(describing: a), String(describing: b),
                          "precondition: two identical NSErrors do NOT describe identically — they print "
                          + "pointer addresses, which is why the reason string cannot be the comparison key")
        XCTAssertEqual(VideoRenderWorker.failureSignature(of: a), VideoRenderWorker.failureSignature(of: b))

        // And our own errors key on the CASE, not on a payload that moves between attempts.
        XCTAssertEqual(
            VideoRenderWorker.failureSignature(of: VideoRenderWorker.VideoRenderError.obscureFailed(frameIndex: 0, boxCount: 2)),
            VideoRenderWorker.failureSignature(of: VideoRenderWorker.VideoRenderError.obscureFailed(frameIndex: 900, boxCount: 1)),
            "dying on a later frame is the same failure, not a new one")
        XCTAssertNotEqual(
            VideoRenderWorker.failureSignature(of: VideoRenderWorker.VideoRenderError.obscureFailed(frameIndex: 0, boxCount: 2)),
            VideoRenderWorker.failureSignature(of: VideoRenderWorker.VideoRenderError.noVideoTrack),
            "but two different kinds must stay different, or any two failures would retire a clip")
    }

    /// A RENDER THAT WORKED CLEARS THE HISTORY. Left behind, a clip that failed once and then rendered fine
    /// would count its NEXT, unrelated failure as a repeat and retire itself on the first go.
    func test_a69_aSuccessfulRender_forgetsAnEarlierFailure() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 4)
        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        XCTAssertEqual(try store.recordRenderFailure(id: id, reason: "AVAssetWriter failed: stalled",
                                                    signature: "VideoRenderError.writerFailed"), 1)

        let worker = VideoRenderWorker(store: store, obscurer: RecordingObscurer(),
                                       backgroundTask: FakeRenderBackgroundTask())
        let rendered = DispatchSemaphore(value: 0)
        worker.setOnRendered { _ in rendered.signal() }
        worker.enqueue(id)
        XCTAssertEqual(rendered.wait(timeout: .now() + 180), .success, "the render must actually finish")

        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertNil(item.renderFailure,
                     "a clip that has now rendered is not a clip that cannot be rendered")
        XCTAssertEqual(item.renderFailureRepeats, 0)
    }

    /// Long enough that `AVAssetWriter` genuinely applies back-pressure between the two inputs. 15 fps, so
    /// 90 frames is 6 seconds.
    static let interleavingFrameCount = 90
    static let minInterleaveSeconds = 5.0

    /// The other direction, and it matters just as much: a MUTED capture records no audio track at all (that is what
    /// lets other apps' audio keep playing), and the render must not invent one. A silent-but-present track would
    /// make every muted clip look sound-bearing to the playback surfaces, which decide what to offer from exactly
    /// this signal.
    func test_renderWorker_leavesAMutedClipWithNoAudioTrack() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 4, includeAudio: false)
        XCTAssertFalse(try Self.movieHasAudioTrack(clip), "test precondition: the fixture must be video-only")

        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                            mode: "c", clickRefs: nil,
                                            captureGeometry: .legacyPreBaked)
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
                                             placeholderThumbnail: solid(16, 128), mode: "c", clickRefs: nil,
                                             captureGeometry: .legacyPreBaked)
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
                                             placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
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
                                             placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        // DispatchSemaphore is Sendable, so it can be captured in the @Sendable callback without a data-race warning.
        let done = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }
        worker.enqueue(id)
        XCTAssertEqual(done.wait(timeout: .now() + 60), .success, "the background render did not complete in time")
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
        XCTAssertFalse(try store.decryptRenderVideo(id).isEmpty)
    }

    // MARK: - AN4 A21 phase 3a: setRecording actually PAUSES an in-flight render

    /// An open gate must not cost a render anything. This is the per-frame path — it runs once for every frame of
    /// every pass — so "returns immediately when not paused" is a correctness property, not a nicety.
    func test_pauseGate_openGate_doesNotBlock() {
        let gate = RenderPauseGate()
        XCTAssertFalse(gate.isPaused)
        gate.waitWhilePaused()   // must return; a hang here fails the suite by timeout, which is the assertion
        gate.setPaused(true)
        gate.setPaused(false)
        XCTAssertFalse(gate.isPaused)
        gate.waitWhilePaused()
    }

    /// THE WHOLE POINT OF PHASE 3a. A closed gate parks the calling thread and keeps it parked — `setRecording(true)`
    /// used only to block the NEXT render, so a render already turning over competed with the capture for the
    /// entire clip (build 2235 recorded `renderInFlight=1` against a clip that came out at 18.3 fps).
    ///
    /// The "still parked" half is load-safe: if the gate is correct the flag stays false no matter how starved the
    /// machine is, so a heavily loaded CI box cannot turn this red spuriously. Only a gate that wrongly RELEASED
    /// could fail it.
    func test_pauseGate_closedGate_parksTheThread_untilItReopens() {
        let gate = RenderPauseGate()
        gate.setPaused(true)
        XCTAssertTrue(gate.isPaused)

        let entered = XCTestExpectation(description: "the render thread reached the gate")
        let released = XCTestExpectation(description: "the render thread was released")
        let releasedFlag = NSLock()
        var didRelease = false
        Thread.detachNewThread {
            entered.fulfill()
            gate.waitWhilePaused()
            releasedFlag.lock(); didRelease = true; releasedFlag.unlock()
            released.fulfill()
        }
        wait(for: [entered], timeout: 10)

        // Give it a real chance to wrongly pass through before asserting it did not.
        Thread.sleep(forTimeInterval: 0.25)
        releasedFlag.lock(); let escapedEarly = didRelease; releasedFlag.unlock()
        XCTAssertFalse(escapedEarly, "a closed gate let a render through — 3a is not pausing anything")

        gate.setPaused(false)
        wait(for: [released], timeout: 10)
        XCTAssertFalse(gate.isPaused)
    }

    /// The worker drives the gate from `setRecording`, which is the ONE signal the viewfinder sends on both the
    /// start and the end of a clip. Pins the wiring, not just the gate: a gate nobody closes is no fix.
    func test_renderWorker_setRecording_drivesThePauseGate() throws {
        let worker = VideoRenderWorker(store: try makeStore())
        XCTAssertFalse(worker.isRenderPaused, "a fresh worker must not be paused")
        worker.setRecording(true)
        XCTAssertTrue(worker.isRenderPaused, "a recording must park an in-flight render")
        worker.setRecording(false)
        XCTAssertFalse(worker.isRenderPaused, "the end of a recording must release it")
    }

    /// A-T91 — `isOutstanding` is the worker-queue truth "Render again" refuses on: an id in the WAITING
    /// queue (here held there deterministically by a recording, which stops `kick()` from starting it) reads
    /// outstanding, and an id the worker has never been asked for does not. The in-flight half of the answer
    /// is the same lock-guarded `renderingID` that `test_renderWorker_publishesTheIdItIsTurningOver…` proves
    /// the pump maintains; what this pins is that the QUEUED state — invisible to the session's published
    /// mirror — answers too, because that is exactly the state a double-tap would corrupt into a second pass.
    func test_renderWorker_isOutstanding_seesTheQueuedClip_andNotAStranger() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let worker = VideoRenderWorker(store: store)
        worker.setRecording(true)   // hold the pump so the enqueue stays queued, deterministically

        XCTAssertFalse(worker.isOutstanding(id), "nothing has been asked for yet")
        worker.enqueue(id)
        XCTAssertTrue(worker.isOutstanding(id), "a queued clip is owed a render and must read outstanding")
        XCTAssertFalse(worker.isOutstanding(UUID()), "a clip the worker was never asked for must not")
    }

    // MARK: - A-T91: the pump's Pass-1 skip decision (`pass1Override`) fails loud, never degrades

    /// A minimal sealed timeline for the override laws — one kept track, content otherwise irrelevant:
    /// presence and verbatim adoption are the facts under test.
    private func tinyTimeline(personID: UUID = UUID()) -> VideoTrackTimeline {
        let obs = VideoTrackObservation(frameIndex: 0, rect: CGRect(x: 1, y: 1, width: 4, height: 4),
                                        isMatch: true, similarity: 0.5, personID: personID,
                                        personName: "Carl", associationAmbiguous: false, corroboration: nil)
        return VideoTrackTimeline(tracks: [VideoTrack(id: UUID(), observations: [obs],
                                                      personID: personID, personName: "Carl",
                                                      verdict: .keep)])
    }

    /// A developed clip (a #669 correction re-render, an A-T91 Render again) rides its SEALED timeline —
    /// verbatim, so Pass 1 never re-runs and the sealed verdicts are never re-derived.
    func test_pass1Override_forADevelopedClip_returnsTheSealedTimelineVerbatim() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let timeline = tinyTimeline()
        try store.setVideoRender(id: id, renderMovie: Data(repeating: 2, count: 32),
                                 posterRender: solid(16, 200), faces: [], videoTracks: timeline)
        let worker = VideoRenderWorker(store: store)

        XCTAssertEqual(try worker.pass1Override(for: id, isResume: false), timeline)
    }

    /// THE WIPE, REFUSED. A developed clip whose sealed timeline cannot be produced (a legacy pre-#665
    /// record) used to fall back silently to a full Pass-1 re-analysis, whose completion then OVERWROTE the
    /// sealed timeline — editorial Show-anyway reveals wiped, verdicts re-derived behind "Render again"'s
    /// mutates-nothing contract. Now it throws into the pump's ordinary failure path instead.
    func test_pass1Override_forADevelopedClipWithNoSealedTimeline_refusesLoudly() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        try store.setVideoRender(id: id, renderMovie: Data(repeating: 2, count: 32),
                                 posterRender: solid(16, 200), faces: [], videoTracks: nil)
        let worker = VideoRenderWorker(store: store)

        XCTAssertThrowsError(try worker.pass1Override(for: id, isResume: false)) { error in
            guard let ours = error as? VideoRenderWorker.VideoRenderError,
                  case .sealedTimelineMissing(let bad) = ours else {
                return XCTFail("expected sealedTimelineMissing, got \(error)")
            }
            XCTAssertEqual(bad, id)
        }
    }

    /// A first-time `.rendering` item has nothing to skip with: nil override, Pass 1 as usual. This is the
    /// normal first-render path, not a fallback.
    func test_pass1Override_forAFirstRender_runsPass1() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let worker = VideoRenderWorker(store: store)

        XCTAssertNil(try worker.pass1Override(for: id, isResume: false))
    }

    /// A RESUME (A72) rides its checkpointed Pass-1 analysis — the head start that makes pausing beat
    /// discarding — and a resume paused DURING Pass 1 simply has no checkpoint yet: nil, re-analyse, losing
    /// only the head start.
    func test_pass1Override_forAResume_adoptsTheCheckpointedAnalysis_orReanalysesWithoutOne() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                             placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let worker = VideoRenderWorker(store: store)

        XCTAssertNil(try worker.pass1Override(for: id, isResume: true),
                     "paused during Pass 1: no checkpoint yet, so Pass 1 re-runs — nothing sealed to wipe")

        let timeline = tinyTimeline()
        try store.setVideoTracks(id: id, timeline: timeline)
        XCTAssertEqual(try worker.pass1Override(for: id, isResume: true), timeline,
                       "paused after Pass 1: the checkpointed analysis is adopted verbatim")
    }

    /// A worker whose gate is CLOSED must still render correctly once released — the pause is a delay, never a
    /// truncation. The render is enqueued while "recording", so it cannot start; the recording then ends, and the
    /// clip must come out whole and sealed exactly as an unpaused one does.
    func test_renderWorker_renderHeldByARecording_stillCompletesWhole_onceReleased() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 4),
                                             placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let done = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        worker.setOnRendered { rendered in if rendered.id == id { done.signal() } }
        worker.setRecording(true)
        worker.enqueue(id)
        XCTAssertEqual(done.wait(timeout: .now() + 2), .timedOut,
                       "a render must not complete while a clip is recording")
        worker.setRecording(false)
        XCTAssertEqual(done.wait(timeout: .now() + 60), .success,
                       "the render did not complete after the recording ended")
        XCTAssertEqual(try store.loadAll().first?.state, .undecided)
        XCTAssertFalse(try store.decryptRenderVideo(id).isEmpty)
    }

    // MARK: - A46: which clip is actually turning over

    /// THE SIGNAL THE LIGHT TABLE COULD NOT INFER. Renders are single-flight, so every clip recorded during a
    /// long one sits `.rendering` with no progress and no frame count — which drew as an empty ring with no
    /// caption, identical to a render broken at 0%. `renderingID` already existed inside the pump; this pins
    /// that it is now PUBLISHED, and in the right order.
    ///
    /// TWO CLIPS, DELIBERATELY. One would prove the handler fires; two prove the ORDER, which is the part that
    /// can be got wrong invisibly: the pump clears the id, fires idle, then starts the next clip. Publish idle
    /// AFTER `kick()` and there is a window where the UI believes nothing is running while a render turns over,
    /// and every queued tile — including the one being worked on — captions itself "Waiting".
    func test_renderWorker_publishesTheIdItIsTurningOver_andGoesIdleBetweenClips() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 3)
        let first = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                                captureGeometry: .legacyPreBaked)
        let second = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                                 captureGeometry: .legacyPreBaked)

        let lock = NSLock()
        var seen: [UUID?] = []
        let bothDone = DispatchSemaphore(value: 0)
        let worker = VideoRenderWorker(store: store)
        worker.setOnRenderingIDChanged { id in
            lock.lock(); seen.append(id); lock.unlock()
        }
        worker.setOnRendered { _ in bothDone.signal() }
        worker.enqueue([first, second])

        XCTAssertEqual(bothDone.wait(timeout: .now() + 90), .success, "first render did not finish")
        XCTAssertEqual(bothDone.wait(timeout: .now() + 90), .success, "second render did not finish")
        // The final idle is published from the completion block, which runs after `setOnRendered`.
        let settled = XCTestExpectation(description: "worker settles idle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { settled.fulfill() }
        wait(for: [settled], timeout: 5)

        lock.lock(); let published = seen; lock.unlock()
        let spelled = published.map { $0.map(\.uuidString) ?? "idle" }
        XCTAssertEqual(published.count, 4, "one start and one idle per clip, in order — got \(spelled)")
        guard published.count == 4 else { return }
        XCTAssertEqual(published[0], first, "the first clip's id must be published when it STARTS")
        XCTAssertNil(published[1], "idle must be published BEFORE the next clip starts, never after")
        XCTAssertEqual(published[2], second)
        XCTAssertNil(published[3], "the worker must publish nil when it finally goes idle")
    }

    /// A worker nobody asked anything of publishes nothing. Cheap, and it is the guard against firing the
    /// handler from `kick()`'s early return — which would report a start for a clip that never began.
    func test_renderWorker_publishesNothingWhenThereIsNothingToRender() throws {
        let store = try makeStore()
        let lock = NSLock()
        var seen: [UUID?] = []
        let worker = VideoRenderWorker(store: store)
        worker.setOnRenderingIDChanged { id in lock.lock(); seen.append(id); lock.unlock() }
        worker.enqueue([])
        Thread.sleep(forTimeInterval: 0.2)
        lock.lock(); let published = seen; lock.unlock()
        XCTAssertTrue(published.isEmpty, "an empty enqueue must not announce a render")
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

    // MARK: - Deferred capture geometry (AN4 A24): the render does the upright + crop + scale

    /// THE WHOLE CHANGE, END TO END, THROUGH THE ONE PATH THAT CAN HIDE A REGRESSION.
    ///
    /// Capture used to orient, crop and scale every frame on the camera queue and lost about a quarter of them to
    /// `FrameWasLate`. Now the scratch original is written raw and `renderMovie` applies the identical three
    /// operations. What must hold afterwards is that the RENDER'S PIXEL SPACE is the derived one everywhere at
    /// once — the writer's dimensions, the poster's extent, and the timeline's boxes — because those are read
    /// from three different places in the function and any one of them left on the SOURCE size is a silent
    /// mis-framing rather than an error.
    ///
    /// THE POSTER IS THE ONE THAT FAILS QUIETLY, and it is why the fixture is shaped the way it is. The source
    /// clip is 128x96 (landscape 4:3). Recorded in portrait (`.right`) it is upright 96x128 and crops to 96x128
    /// at 3:4. The shutter still is 192x256 — the SAME 3:4 framing at 2x, which is exactly the full-res-still
    /// against movie-res-clip shape production produces. `posterFramingMatches` compares aspects: fed the derived
    /// 96x128 it matches and the full-res still becomes the key photo; fed the SOURCE 128x96 it sees 4:3 against
    /// 3:4, refuses, and every Live Photo quietly drops to a movie-derived poster. So asserting the poster comes
    /// back at 192x256 is asserting `movieExtent` was derived — and it is the assertion that fails first if
    /// anyone reconnects `naturalSize` to the source track.
    func test_renderMovie_deferredGeometry_rendersUpright_croppedAndScaled_inOneSpace() throws {
        let tmp = FileManager.default.temporaryDirectory
        let inURL = tmp.appendingPathComponent("deferred-in-\(UUID().uuidString).mov")
        let outURL = tmp.appendingPathComponent("deferred-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        let sourceSize = CGSize(width: 128, height: 96)
        try Self.makeSyntheticClip(frames: 3, size: sourceSize).write(to: inURL)

        // Portrait 4:3 — the ordinary phone-held-upright capture, and the case where an un-applied orientation
        // shows up as a 90-degree error rather than a subtle one.
        let geometry = CaptureGeometry.deferred(upright: .right, aspect: .fourByThree,
                                                maxLongEdge: 1920, maxShortEdge: 1440)
        let derived = try XCTUnwrap(geometry.renderedSize(forSourceSize: sourceSize))
        XCTAssertEqual(derived.width, 96)
        XCTAssertEqual(derived.height, 128)

        // A shutter still at 2x the DERIVED extent, sharing its 3:4 framing.
        let shutterStill = rectImage(width: 192, height: 256, gray: 200)
        // One observation, obscured, so both the poster blur and Pass 2 have something to place. The box is in
        // the render's own (derived) space, which is where Pass 1 would have produced it.
        let derivedBox = CGRect(x: 10, y: 20, width: 30, height: 40)
        let timeline = VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(),
                       observations: [VideoTrackObservation(frameIndex: 0, rect: derivedBox, isMatch: false,
                                                            similarity: 0, personID: nil, personName: nil,
                                                            associationAmbiguous: false)],
                       personID: nil, personName: nil, verdict: .obscure)
        ])

        let obscurer = RecordingObscurer()
        let (poster, _, _) = try VideoRenderWorker.renderMovie(
            at: inURL, to: outURL,
            engine: RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
            obscurer: obscurer,
            roster: [],
            timelineOverride: timeline,
            shutterStill: shutterStill,
            captureGeometry: geometry)

        // (1) THE MOVIE. Written at the derived size, upright IN ITS PIXELS, with no residual rotation left on
        //     the track — a transform here on top of already-rotated pixels would rotate the clip twice.
        let renderedTrack = try XCTUnwrap(
            AVURLAsset(url: outURL).tracks(withMediaType: .video).first, "the render must produce a video track")
        XCTAssertEqual(renderedTrack.naturalSize.width, 96, accuracy: 1,
                       "the render movie must be the DERIVED width — the source's 128 means the crop never ran")
        XCTAssertEqual(renderedTrack.naturalSize.height, 128, accuracy: 1,
                       "the render movie must be the DERIVED height — the source's 96 means the upright never ran")
        XCTAssertTrue(renderedTrack.preferredTransform.isIdentity,
                      "the rotation is in the pixels now; leaving it on the track too rotates the clip twice")

        // (2) PASS 2 saw frames in the derived space, not the source's.
        XCTAssertNotNil(obscurer.calls.first { $0.size == CGSize(width: 96, height: 128) },
                        "Pass 2 must obscure frames at the derived size")
        XCTAssertNil(obscurer.calls.first { $0.size == sourceSize },
                     "a frame at the SOURCE size means the geometry was never applied")

        // (3) THE POSTER. 192x256 back means `posterFramingMatches` was asked about the DERIVED extent and said
        //     yes. A 96x128 poster here is the fail-closed movie-derived fallback — the silent Live Photo
        //     regression this whole assertion exists for.
        XCTAssertEqual(poster.width, 192,
                       "the full-res shutter still must survive as the key photo — 96 here means the poster fell "
                       + "back to a movie frame because movieExtent was taken from the source track")
        XCTAssertEqual(poster.height, 256)

        // …and its blur was scaled onto it, 2x from the derived space.
        let posterCall = try XCTUnwrap(obscurer.calls.first { $0.size == CGSize(width: 192, height: 256) })
        let posterBox = try XCTUnwrap(posterCall.boxes.first)
        XCTAssertEqual(posterBox.minX, 20, accuracy: 0.001)
        XCTAssertEqual(posterBox.minY, 40, accuracy: 0.001)
        XCTAssertEqual(posterBox.width, 60, accuracy: 0.001)
        XCTAssertEqual(posterBox.height, 80, accuracy: 0.001)
    }

    /// THE DEVELOPING PICTURE IS ALREADY THE RIGHT WAY UP, ON BOTH PUBLISH SITES.
    ///
    /// This is the guard for what the Light Table shows WHILE a clip renders. Both surfaces — the strip tile and
    /// the loupe — draw `LightTableSession.latestRenderedFrame` with `orientation: .up` and no transform of their
    /// own, so whatever shape arrives here is the shape Carl sees. A landscape frame published for a portrait clip
    /// is a sideways developing picture, and in the loupe (which aspect-FITS rather than fills) that is a
    /// full-width sideways rectangle.
    ///
    /// IT IS UPRIGHT BECAUSE OF WHERE THE ORIENTATION LIVES, NOT BECAUSE ANYTHING ROTATES IT LATE. `streamFrames`
    /// runs `CaptureGeometry.prepare` — `.oriented(upright)` then crop then scale — on every decoded frame before
    /// the body sees it, so the rotation is IN THE PIXELS from the first frame of Pass 1 onward and the render
    /// writer carries `.identity`. There is deliberately no display transform to apply at the publish point: a
    /// `.deferred` clip has none. That is the invariant this test pins, and the reason a "turn the preview
    /// upright" change must not be written — a second rotation here would turn every portrait clip on its side.
    ///
    /// BOTH SITES, SEPARATELY, BECAUSE THE 4 Hz RATE LIMIT HIDES ONE OF THEM. `lastRenderedFramePublish` starts at
    /// zero so the first frame of a render always publishes, and a 3-frame synthetic clip finishes well inside the
    /// 0.25 s window — so a single render only ever proves whichever pass ran first. A `timelineOverride` skips
    /// Pass 1, which is what makes the Pass-2 site reachable on its own.
    func test_renderMovie_deferredGeometry_publishesTheLiveFrameUpright_onBothPasses() throws {
        let tmp = FileManager.default.temporaryDirectory
        let sourceSize = CGSize(width: 128, height: 96)          // landscape sensor frame
        let derivedSize = CGSize(width: 96, height: 128)         // portrait after `.oriented(.right)` + 4:3 crop

        // Portrait capture: the phone held upright, which is the case where a missing orientation is a
        // 90-degree error rather than a subtle one.
        let geometry = CaptureGeometry.deferred(upright: .right, aspect: .fourByThree,
                                                maxLongEdge: 1920, maxShortEdge: 1440)
        XCTAssertEqual(try XCTUnwrap(geometry.renderedSize(forSourceSize: sourceSize)).width, 96)
        XCTAssertEqual(try XCTUnwrap(geometry.renderedSize(forSourceSize: sourceSize)).height, 128)

        /// One render, returning every frame the worker published to the Light Table.
        func publishedFrames(skippingPass1: Bool) throws -> [CGSize] {
            let inURL = tmp.appendingPathComponent("upright-in-\(UUID().uuidString).mov")
            let outURL = tmp.appendingPathComponent("upright-out-\(UUID().uuidString).mov")
            defer {
                try? FileManager.default.removeItem(at: inURL)
                try? FileManager.default.removeItem(at: outURL)
            }
            try Self.makeSyntheticClip(frames: 3, size: sourceSize).write(to: inURL)
            var published: [CGSize] = []
            _ = try VideoRenderWorker.renderMovie(
                at: inURL, to: outURL,
                engine: RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
                obscurer: RecordingObscurer(),
                roster: [],
                timelineOverride: skippingPass1 ? VideoTrackTimeline(tracks: []) : nil,
                onLatestRenderedFrame: { published.append(CGSize(width: $0.width, height: $0.height)) },
                captureGeometry: geometry)
            return published
        }

        // PASS 2 — the obscured frame, the pixels actually being written into the sealed render.
        let pass2 = try publishedFrames(skippingPass1: true)
        XCTAssertFalse(pass2.isEmpty, "the worker must publish at least one live frame during Pass 2")
        for size in pass2 {
            XCTAssertEqual(size, derivedSize,
                           "a live frame at \(size) means the publish point handed on an unoriented frame — "
                           + "\(sourceSize) is the raw sensor shape and would draw the clip on its side")
        }

        // PASS 1 — the raw frame (no verdicts yet, A50). Same `streamFrames`, so the same orientation must hold;
        // asserted rather than assumed, because it is a second call site and could be fed from elsewhere.
        let pass1 = try publishedFrames(skippingPass1: false)
        XCTAssertFalse(pass1.isEmpty, "the worker must publish at least one live frame during Pass 1")
        for size in pass1 {
            XCTAssertEqual(size, derivedSize,
                           "a Pass-1 live frame at \(size) means the raw-frame publish bypassed the geometry")
        }
    }

    /// THE OTHER BRANCH, WHERE THE PREVIEW GENUINELY COULD DISAGREE WITH THE FINISHED MOVIE.
    ///
    /// A `.legacyPreBaked` clip — a pre-A24 capture, or a Stream recipient re-mask — carries its rotation on the
    /// TRACK, not in its pixels: `renderMovie` reads the source's `preferredTransform` and hands it straight to
    /// `writerInput.transform`, so the sealed movie displays rotated while every frame streamed through Pass 1 and
    /// Pass 2 is in the movie's native, unrotated space. Publish that frame untouched and the developing picture
    /// lies about which way up the clip is, for the whole render, and then snaps upright when it seals.
    ///
    /// So the publish point orients by the render's OWN transform — the same value the writer is about to carry —
    /// and the two can no longer disagree. On a `.deferred` clip that transform is literally `.identity` (the
    /// rotation is already in the pixels), so this is a no-op there and the test above still pins that.
    func test_renderMovie_legacyRotatedTrack_publishesTheLiveFrameAsTheMovieWillDisplayIt() throws {
        let tmp = FileManager.default.temporaryDirectory
        let inURL = tmp.appendingPathComponent("rotated-in-\(UUID().uuidString).mov")
        let outURL = tmp.appendingPathComponent("rotated-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        // Native landscape pixels, quarter-turned on the track — i.e. a clip that DISPLAYS portrait.
        let sourceSize = CGSize(width: 128, height: 96)
        let quarterTurn = CGAffineTransform(rotationAngle: .pi / 2)
        try Self.makeSyntheticClip(frames: 3, size: sourceSize, transform: quarterTurn).write(to: inURL)

        var published: [CGSize] = []
        _ = try VideoRenderWorker.renderMovie(
            at: inURL, to: outURL,
            engine: RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
            obscurer: RecordingObscurer(),
            roster: [],
            timelineOverride: VideoTrackTimeline(tracks: []),
            onLatestRenderedFrame: { published.append(CGSize(width: $0.width, height: $0.height)) },
            captureGeometry: .legacyPreBaked)

        // The sealed movie displays portrait — native landscape, quarter-turned on the track.
        let renderedTrack = try XCTUnwrap(AVURLAsset(url: outURL).tracks(withMediaType: .video).first)
        let displayed = VideoTrackTimeline.displaySize(nativeSize: renderedTrack.naturalSize,
                                                       transform: renderedTrack.preferredTransform)
        XCTAssertEqual(displayed.width, 96, accuracy: 1)
        XCTAssertEqual(displayed.height, 128, accuracy: 1)

        // …and so must the developing picture. A 128x96 here is the defect: the preview showing the clip on its
        // side for the whole render, then snapping upright the instant it seals.
        XCTAssertFalse(published.isEmpty, "the worker must publish at least one live frame")
        for size in published {
            XCTAssertEqual(size, CGSize(width: 96, height: 128),
                           "the developing picture must be oriented as the finished clip will display — \(size) "
                           + "is the movie's NATIVE space, which draws a portrait clip sideways")
        }
    }

    /// THE LEGACY BRANCH IS UNTOUCHED. The same clip with no geometry to apply renders at the SOURCE size, which
    /// is what every already-final movie (the Stream recipient re-mask, every synthetic test fixture) depends on.
    /// Paired with the test above, this is what makes the derived-size assertions mean "because of the geometry"
    /// rather than "because of something else that changed".
    func test_renderMovie_legacyPreBaked_rendersAtTheSourceSize() throws {
        let tmp = FileManager.default.temporaryDirectory
        let inURL = tmp.appendingPathComponent("prebaked-in-\(UUID().uuidString).mov")
        let outURL = tmp.appendingPathComponent("prebaked-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        try Self.makeSyntheticClip(frames: 3, size: CGSize(width: 128, height: 96)).write(to: inURL)

        let obscurer = RecordingObscurer()
        _ = try VideoRenderWorker.renderMovie(
            at: inURL, to: outURL,
            engine: RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
            obscurer: obscurer,
            roster: [],
            timelineOverride: VideoTrackTimeline(tracks: []),
            captureGeometry: .legacyPreBaked)

        let renderedTrack = try XCTUnwrap(AVURLAsset(url: outURL).tracks(withMediaType: .video).first)
        XCTAssertEqual(renderedTrack.naturalSize.width, 128, accuracy: 1)
        XCTAssertEqual(renderedTrack.naturalSize.height, 96, accuracy: 1)
        XCTAssertNotNil(obscurer.calls.first { $0.size == CGSize(width: 128, height: 96) },
                        "an already-final movie must render in its own geometry, unchanged")
    }

    /// A VIDEO ITEM WITH NO GEOMETRY IS REFUSED, AND REFUSED BEFORE ANY CLEARTEXT IS STAGED.
    ///
    /// Since capture stopped baking, the stamp is the only statement of how a clip is framed. There is nothing to
    /// fall back on and guessing would silently re-frame somebody's footage, so `renderOne` throws.
    ///
    /// THE ORDERING IS ASSERTED, NOT ASSUMED, and the fixture is what makes it observable: the item's original
    /// movie blob is DELETED from disk first. If the geometry guard runs first we get `captureGeometryMissing`;
    /// if `decryptOriginalVideo` ran first we would get a `blobMissing` instead. Getting the right error here is
    /// therefore proof that no unobscured original was decrypted onto disk for a clip that could never render.
    func test_renderOne_withNoCaptureGeometry_refusesBeforeStagingAnyCleartext() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 3),
                                             placeholderThumbnail: solid(16, 128))
        XCTAssertNil(try store.captureGeometry(for: id), "the fixture must be an unstamped video item")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).origvid.enc"))

        XCTAssertThrowsError(try VideoRenderWorker(store: store).renderOne(id: id)) { error in
            guard case VideoRenderWorker.VideoRenderError.captureGeometryMissing(let failed) = error else {
                return XCTFail("expected captureGeometryMissing, got \(error) — a blobMissing here means the "
                               + "refusal runs AFTER the original was decrypted to disk")
            }
            XCTAssertEqual(failed, id)
        }
    }

    /// A STAMPED ITEM STILL RENDERS. The mirror of the refusal above: without it, a guard that threw
    /// unconditionally would pass that test and break every clip.
    func test_renderOne_withCaptureGeometry_rendersNormally() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: try Self.makeSyntheticClip(frames: 3),
                                             placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let rendered = try VideoRenderWorker(store: store, obscurer: RecordingObscurer())
            .renderOne(id: id, timelineOverride: VideoTrackTimeline(tracks: []))
        XCTAssertEqual(rendered.id, id)
        XCTAssertFalse(try store.decryptRenderVideo(id).isEmpty)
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

    // MARK: - A12: the audio pump's decision, and the CMTime trap that wedged it

    /// THE REGRESSION TEST FOR THE BUILD-2230 WEDGE, stated as the property that failed rather than as a story.
    ///
    /// On device, `copyNextSampleBuffer()` made its FIRST read past the end of a fully-drained audio track, came
    /// back NON-nil, and carried a NON-NUMERIC presentation timestamp. The pump's ceiling guard rejected it, the
    /// one-sample lookahead PARKED it, and every later iteration skipped the read, re-failed the same compare and
    /// returned — about five thousand times. The audio input was never finished, the video input was never
    /// released, and the ten-second stall guard threw away the whole clip. Every mic-on capture did this.
    ///
    /// The property: a sample the pump cannot reason about must never be HELD. `.unplaceable` is what releases it.
    func test_audioPumpDecision_neverHoldsASampleItCannotReasonAbout() {
        // Every flavour of non-numeric CMTime, against every kind of ceiling. None may hold.
        let unplaceable: [(String, CMTime)] = [
            ("invalid", .invalid),
            ("indefinite", .indefinite),
            ("+infinity", .positiveInfinity),
            ("-infinity", .negativeInfinity),
            // The shape the device actually produced: a zeroed CMTime, whose flags carry no `valid` bit.
            ("zero flags", CMTime(value: 0, timescale: 0, flags: CMTimeFlags(rawValue: 0), epoch: 0))
        ]
        let ceilings: [(String, CMTime?)] = [
            ("no ceiling", nil),
            ("a video PTS", CMTime(seconds: 3.670, preferredTimescale: 600)),
            ("zero", .zero)
        ]
        for (timeLabel, time) in unplaceable {
            XCTAssertFalse(time.isNumeric, "test premise: \(timeLabel) must be non-numeric")
            for (ceilingLabel, ceiling) in ceilings {
                XCTAssertEqual(VideoRenderWorker.audioPumpDecision(samplePTS: time, limit: ceiling), .unplaceable,
                               "a \(timeLabel) PTS against \(ceilingLabel) must be released, never parked in the lookahead")
            }
        }
    }

    /// `nil` IS NOT `.positiveInfinity`, and this is the measurement that proves why the ceiling had to stop being
    /// a `CMTime`. `.positiveInfinity` is a no-op ceiling for every NUMERIC time and a HARD BLOCKING ceiling for
    /// exactly one class: non-numeric. That one asymmetry is the entire defect.
    ///
    /// The first two assertions are on CoreMedia itself, deliberately: the fix rests on this behaviour, so if a
    /// future OS changes it this test says so rather than the next device build saying so.
    func test_positiveInfinityCeiling_blocksExactlyTheNonNumericSample_whichIsWhyTheCeilingIsOptional() {
        let real = CMTime(seconds: 4.011, preferredTimescale: 44_100)
        // CoreMedia, measured: a normal time compares LESS than positive infinity (the sentinel looks harmless)...
        XCTAssertEqual(CMTimeCompare(real, .positiveInfinity), -1)
        // ...and an INVALID time compares GREATER than positive infinity. This is the trap.
        XCTAssertEqual(CMTimeCompare(.invalid, .positiveInfinity), 1)

        // So the OLD ceiling expression would have rejected — and therefore parked — the invalid sample.
        XCTAssertFalse(CMTimeCompare(CMTime.invalid, .positiveInfinity) <= 0,
                       "premise: the old `<= 0` ceiling guard rejects an invalid PTS even at an infinite ceiling")

        // The NEW expression cannot: `nil` skips the compare instead of making it vacuous.
        XCTAssertEqual(VideoRenderWorker.audioPumpDecision(samplePTS: real, limit: nil), .place)
        XCTAssertEqual(VideoRenderWorker.audioPumpDecision(samplePTS: .invalid, limit: nil), .unplaceable)
    }

    /// The ordinary ceiling behaviour the interleave still depends on — a numeric sample past the current video
    /// PTS is HELD for a later pump, and one at or before it is placed. Fixing the wedge must not have turned the
    /// top-of-frame ceiling into a no-op, which would let audio run arbitrarily ahead of video.
    func test_audioPumpDecision_holdsNumericSamplesPastTheCeiling_placesTheRest() {
        let videoPTS = CMTime(seconds: 3.670, preferredTimescale: 600)
        XCTAssertEqual(VideoRenderWorker.audioPumpDecision(
            samplePTS: CMTime(seconds: 4.011, preferredTimescale: 44_100), limit: videoPTS), .holdForCeiling)
        XCTAssertEqual(VideoRenderWorker.audioPumpDecision(
            samplePTS: CMTime(seconds: 3.500, preferredTimescale: 44_100), limit: videoPTS), .place)
        XCTAssertEqual(VideoRenderWorker.audioPumpDecision(samplePTS: videoPTS, limit: videoPTS), .place,
                       "at the ceiling is inside it — the pump drains up to AND INCLUDING the current video PTS")
    }

    /// THE DIAGNOSTIC THAT HID THE BUG. `pendingPTS=none` read as "the lookahead was empty" while the lookahead was
    /// in fact holding one unplaceable sample and re-failing on it thousands of times, because `diagSeconds`
    /// collapsed nil and non-numeric into the same word. A field that reports "nothing is wrong" and "the exact
    /// thing that is wrong" identically is worse than no field.
    func test_diagSeconds_saysInvalid_forANonNumericTime_andNone_onlyForNil() {
        XCTAssertEqual(VideoRenderWorker.diagSeconds(nil), "none")
        XCTAssertEqual(VideoRenderWorker.diagSeconds(.invalid), "invalid")
        XCTAssertEqual(VideoRenderWorker.diagSeconds(.indefinite), "invalid")
        XCTAssertEqual(VideoRenderWorker.diagSeconds(.positiveInfinity), "invalid")
        XCTAssertEqual(VideoRenderWorker.diagSeconds(.negativeInfinity), "invalid")
        XCTAssertEqual(VideoRenderWorker.diagSeconds(CMTime(seconds: 4.011, preferredTimescale: 44_100)), "4.011")
        XCTAssertEqual(VideoRenderWorker.diagSeconds(.zero), "0.000")
    }

    // MARK: - A72: an in-flight render holds background execution, and ends visibly when it runs out
    //
    // WHAT A72 IS. `VideoRenderWorker` had no `UIApplication` reference and no scene-phase awareness, and the app
    // declares only `remote-notification` under `UIBackgroundModes`. A render turning over when the photographer
    // switched apps was SUSPENDED mid-frame and left `.rendering`, and the launch drain re-enqueues every
    // `.rendering` frame on EVERY cold start — so a clip that keeps being interrupted burns a fresh full Pass-1
    // sweep each launch. The assertion buys a grace window; when the OS takes it back the render stops at a frame
    // boundary and says so, instead of going quiet.

    /// EVERY RENDER TAKES AN ASSERTION, AND GIVES IT BACK. A leaked assertion is not a neutral bug: the OS
    /// reclaims an overstayed one by killing the process, which would cost the photographer the clip AND the app.
    func test_a72_render_holdsABackgroundAssertion_andReleasesItWhenTheClipFinishes() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 4)
        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let background = FakeRenderBackgroundTask()
        let worker = VideoRenderWorker(store: store, obscurer: RecordingObscurer(), backgroundTask: background)
        let rendered = DispatchSemaphore(value: 0)
        worker.setOnRendered { _ in rendered.signal() }
        worker.enqueue(id)
        XCTAssertEqual(rendered.wait(timeout: .now() + 180), .success, "the render must actually finish")

        XCTAssertEqual(background.begins, 1,
                       "the render ran without asking iOS for background execution — a backgrounding would "
                       + "suspend it mid-frame, which is the whole defect")
        // POLLED, NOT READ ONCE. The release runs from a `defer` declared ahead of the work, so it fires after
        // the completion handler and after the pump's tail. Reading immediately would be racing the worker
        // queue's unwind rather than asserting on it.
        let deadline = Date().addingTimeInterval(10)
        while background.ends == 0 && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertEqual(background.ends, 1,
                       "the assertion outlived the render — iOS reclaims an overstayed one by killing the app")
    }

    /// WHEN THE OS TAKES THE TIME BACK, THE CLIP IS SET ASIDE — NOT FAILED, AND NOT REPORTED AS A CANCEL.
    ///
    /// The expiry is fired through the closure THE WORKER PASSED to `begin`, so this exercises the real wiring
    /// rather than the test's own idea of what should happen. It fires the instant the assertion is taken, which
    /// lands the stop before the render's first frame boundary — deterministic, and not dependent on a progress
    /// tick arriving at a particular moment.
    ///
    /// THE HALF THAT MATTERS IS WHICH HANDLER FIRES, AND A72'S FIRST CUT PICKED THE WRONG ONE. It routed an
    /// expiry to `_onRenderFailed`, which raises "Couldn't finish this video / Nothing was saved to Photos" with
    /// a Retry. Backgrounding a phone is the most ordinary act there is — a pocket, a call, a glance at a
    /// message — and BEFORE A72 that act merely froze the render, which then completed when the photographer
    /// came back. So the failure tile turned a working behaviour into a chore the user has to clear.
    ///
    /// `_onRenderCancelled` is wrong in the other direction: that route shows nothing at all, which is the
    /// silent suspension A72 exists to end, with extra steps. The clip goes to its own handler, which parks it
    /// in the paused state and lets the next foreground pick it up.
    func test_a72_backgroundTimeExpiring_setsTheClipAside_ratherThanFailingIt() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 6)
        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let background = FakeRenderBackgroundTask(expireOnBegin: true)
        let worker = VideoRenderWorker(store: store, obscurer: RecordingObscurer(), backgroundTask: background)

        let parked = DispatchSemaphore(value: 0)
        let failedInstead = FlagBox()
        let cancelledInstead = FlagBox()
        worker.setOnRenderPausedForBackground { pausedID in
            guard pausedID == id else { return }
            parked.signal()
        }
        worker.setOnRenderFailed { _, _, _ in failedInstead.set() }
        worker.setOnRenderCancelled { _ in cancelledInstead.set() }
        worker.enqueue(id)

        XCTAssertEqual(parked.wait(timeout: .now() + 120), .success,
                       "an expired background window must set the clip aside — that is what makes it resume on "
                       + "the next foreground instead of waiting for somebody to press Retry")
        XCTAssertFalse(failedInstead.value,
                       "the expiry raised the A13 failure tile at a photographer who put their phone in a "
                       + "pocket; before A72 that same act simply froze the render and it finished on the way back")
        XCTAssertFalse(cancelledInstead.value,
                       "the expiry was reported as a user-asked stop — that route shows nothing, so the clip "
                       + "would go quiet exactly as a suspension does")
        XCTAssertEqual(background.begins, 1, "the expiry has to have come from a real assertion")

        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.state, .rendering, "an interrupted render must stay resumable, not flip")
        XCTAssertThrowsError(try store.decryptRenderVideo(id),
                             "a render stopped part-way must seal no render movie")
        XCTAssertEqual(try store.decryptOriginalVideo(id), clip,
                       "the sealed original is untouched, which is what makes the resume a real second attempt")
    }

    /// THE STOP REACHES THE RENDER BEFORE THE ASSERTION IS RELEASED, NOT AFTER.
    ///
    /// This is a two-line ordering and it is the entire substance of what A72 promises the photographer. Ending
    /// the background-task assertion is precisely what permits iOS to suspend the process; A72's first cut ended
    /// it FIRST and told the render second, so across those two statements the app had no execution time and the
    /// render had not been told anything — the published guarantee was false for the length of that window.
    ///
    /// Asserted through `runExpiration` because `beginBackgroundTask`'s own handler is unreachable from a unit
    /// test. The production expiration closure is one call to this function and nothing else, so the ordering
    /// checked here is the ordering that ships.
    func test_a72_expirationTellsTheRender_beforeReleasingTheAssertion() {
        var order: [String] = []
        UIApplicationRenderBackgroundTask.runExpiration({ order.append("stop") },
                                                        thenEnd: { order.append("release") })
        XCTAssertEqual(order, ["stop", "release"],
                       "the assertion was released before the render was told to stop — between those two the "
                       + "app can be suspended with a render that has no idea it is about to be, which is the "
                       + "exact case A72 says it handles")
    }

    /// A STRAY STOP LEFT ON THE GATE MUST NOT SURVIVE INTO THE NEXT RENDER.
    ///
    /// `kick()`'s tail disarms the gate on every outcome, but OUTSIDE the lock that clears `renderingID` — so a
    /// stop request landing in that window arms the gate for a render that has already finished. A user Discard
    /// could always reach it and the window is microseconds; A72 added an OS-driven caller
    /// (`stopForExpiredBackgroundTime`, fired on the main thread by the expiration handler) that can land there
    /// with nobody touching the phone.
    ///
    /// WHAT A STRAY ARM ACTUALLY BREAKS, and it is worth being exact because it is not what it looks like. It
    /// does NOT make the next clip throw: the stop DECISION is read from `cancelRequestedID`, which the tail
    /// clears. It disables the A21 PARK. `waitWhilePaused` refuses to park a render that has been told to stop —
    /// `guard paused, !cancelled` — so an armed gate means the next render grinds straight through a recording,
    /// competing with the capture pipeline for CPU, GPU and the Neural Engine. That is silent, and it is the
    /// exact regression A21 exists to prevent.
    ///
    /// READ FROM INSIDE THE RENDER, through the obscurer, because that is the only place the answer means
    /// anything: by the time the render finishes the tail has disarmed the gate and the reading is the same
    /// either way. The obscurer is called on every Pass-2 frame, so the first call is a guaranteed vantage point
    /// well after `kick()` had its chance to disarm.
    func test_a72_aStrayStopBetweenRenders_doesNotSurviveIntoTheNextRender() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 4)
        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)
        let probe = ProbingObscurer()
        let worker = VideoRenderWorker(store: store, obscurer: probe,
                                       backgroundTask: FakeRenderBackgroundTask())
        probe.sample = { [weak worker] in worker?.isPauseGateArmedForTesting ?? false }

        // The state the unwind race produces: a stop armed on the gate with nothing in flight.
        worker.armPauseGateForTesting()
        XCTAssertTrue(worker.isPauseGateArmedForTesting, "the test's own premise — the gate starts armed")

        let rendered = DispatchSemaphore(value: 0)
        worker.setOnRendered { _ in rendered.signal() }
        worker.enqueue(id)
        XCTAssertEqual(rendered.wait(timeout: .now() + 180), .success, "the render must actually finish")

        XCTAssertTrue(probe.callCount > 0,
                      "the probe never ran, so this test asserted nothing about the gate")
        XCTAssertEqual(probe.armedSamples, 0,
                       "the stray stop survived into this render (\(probe.armedSamples) of \(probe.callCount) "
                       + "frames saw it armed), so `waitWhilePaused` would refuse to park it and the next "
                       + "recording would run on top of a live render — the A21 regression, silently")
    }

    // MARK: - A69: the Pass-2 obscure failure — THROW, never a clear frame
    //
    // WHAT A69 WAS. In Pass 2 the render asked the obscurer for a masked frame and, on nil, coalesced to
    // `frame.image` — the CLEAR frame — and wrote it. No throw, no log. Every face that frame was meant to hide
    // shipped unobscured, and because `VideoStreamSharedCopy` builds the Stream RECIPIENT copy through the same
    // function with a stricter recipient timeline, the same nil could publish a sharing-off child in the clear.
    //
    // WHAT IT IS NOW. Carl's decision: THROW IMMEDIATELY, matching the still twin — `StreamSharedCopy` has always
    // raised `StreamSharedCopyError.obscureFailed` on this exact nil rather than "publish an un-blurred copy".
    // A lost render is recoverable (the A13 tile offers Retry and the sealed original is untouched); a leaked
    // face is not. `p2ObscureFailures` stays, now reading 0 or 1, so a failed render's diag line still names the
    // obscurer as its cause rather than leaving it indistinguishable from a writer stall.

    /// One A69 render, with a caller-owned diag so the counter can be read back. `renderMovieMeasured` rather
    /// than `renderMovie` because only it takes a diag the test can see — `renderMovie` builds one, writes it to
    /// Application Support, and drops it.
    ///
    /// A `timelineOverride` skips Pass 1 outright and `shutterStill: nil` skips the poster call, so EVERY obscure
    /// call in the run is a Pass-2 frame call and the obscurer's call count is a statement about Pass 2 alone.
    @discardableResult
    private func a69Render(source: Data, obscurer: ImageObscuring,
                           diag: VideoRenderWorker.RenderDiag) throws -> Data {
        let tmp = FileManager.default.temporaryDirectory
        let inURL = tmp.appendingPathComponent("a69-in-\(UUID().uuidString).mov")
        let outURL = tmp.appendingPathComponent("a69-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        try source.write(to: inURL)
        _ = try VideoRenderWorker.renderMovieMeasured(
            at: inURL, to: outURL,
            engine: RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
            obscurer: obscurer,
            roster: [],
            style: .mosaic(.square),
            timelineOverride: VideoTrackTimeline(tracks: []),
            shutterStill: nil,
            onProgress: nil,
            pauseGate: nil,
            cancelledRenderID: nil,
            onPass1Complete: nil,
            onLatestRenderedFrame: nil,
            captureGeometry: .legacyPreBaked,
            diag: diag)
        return try Data(contentsOf: outURL)
    }

    /// **THE FIX.** A nil from the obscurer must END the render on the spot — not coalesce, not skip, not cover.
    ///
    /// Asserted on the FIRST frame's terms, which is what makes "immediately" a fact rather than a hope: the
    /// failing obscurer is called exactly ONCE. A render that carried on and threw at the end would leave a
    /// call count equal to the frame count and would already have handed later clear frames to the writer.
    ///
    /// The thrown case carries the frame index and box count, because those two are what say whether this was
    /// one bad frame or a whole render collapsing — and a bare "obscure failed" says neither.
    func test_a69_obscureFailure_throwsOnTheFirstNil_ratherThanWritingTheClearFrame() throws {
        let source = try Self.makeSyntheticClip(frames: 6)
        let diag = VideoRenderWorker.RenderDiag()
        let obscurer = FailingObscurer()

        XCTAssertThrowsError(try a69Render(source: source, obscurer: obscurer, diag: diag),
                             "a render whose obscurer fails must THROW — coalescing to the clear frame publishes "
                             + "every face it was meant to hide") { error in
            guard case VideoRenderWorker.VideoRenderError.obscureFailed(let frameIndex, let boxCount) = error else {
                return XCTFail("expected VideoRenderError.obscureFailed, got \(error)")
            }
            XCTAssertEqual(frameIndex, 0,
                           "the throw must name the frame it died on, and on this fixture that is the first one")
            XCTAssertEqual(boxCount, 0,
                           "this fixture's timeline override has no tracks, so the frame was asked to hide no "
                           + "boxes — the case must report what it was actually handed")
        }

        XCTAssertEqual(obscurer.callCount, 1,
                       "the render must stop at the FIRST nil; \(obscurer.callCount) calls means it carried on "
                       + "and handed the writer clear frames before giving up")
        XCTAssertEqual(diag.p2ObscureFailures, 1,
                       "the counter must still tick, so a failed render's diag line names the obscurer as the "
                       + "cause rather than reading like a writer stall")
    }

    /// **AND IT SEALS NOTHING.** The throw is only half the contract — a render that threw but left a movie
    /// behind would still develop to Photos, which is the whole exposure with an extra log line.
    ///
    /// Driven through the WORKER (`renderOne` + the pocket) rather than the bare renderer, because the sealing
    /// is what is under test: `renderOne` reaches `setVideoRender` only on success, and its `defer` removes both
    /// temps on every exit including a throw. The item stays `.rendering` with its intact original, which is
    /// what makes the A13 tile's Retry a real offer instead of a dead end.
    func test_a69_obscureFailure_sealsNoRenderMovie_andLeavesTheClipRetryable() throws {
        let store = try makeStore()
        let clip = try Self.makeSyntheticClip(frames: 6)
        let id = try store.putRenderingVideo(originalMovie: clip, placeholderThumbnail: solid(16, 128),
                                             captureGeometry: .legacyPreBaked)

        let worker = VideoRenderWorker(store: store, obscurer: FailingObscurer())
        XCTAssertThrowsError(try worker.renderOne(id: id, timelineOverride: VideoTrackTimeline(tracks: [])),
                             "the failure has to reach the caller — `kick()`'s catch is what raises the A13 tile")

        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.state, .rendering, "a failed render must leave the item retryable, not flipped")
        XCTAssertThrowsError(try store.decryptRenderVideo(id),
                             "a render that could not obscure must seal NO render movie — a sealed one would "
                             + "develop to Photos with the faces in the clear")
        XCTAssertThrowsError(try store.decryptRender(id), "and no poster")
        XCTAssertEqual(try store.decryptOriginalVideo(id), clip,
                       "the sealed original is untouched, which is what makes the Retry a real offer")

        // THE CLEARTEXT TEMP IS GONE. `renderOne` stages the decrypted unobscured original at
        // `videorender-in-<id>.mov` and deletes it from a `defer`; a throw path that skipped that would leave the
        // most sensitive file the app writes sitting in the temp directory.
        let tmp = FileManager.default.temporaryDirectory
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: tmp.appendingPathComponent("\(VideoRenderWorker.tempInputFilenamePrefix)\(id).mov").path),
                       "the decrypted original must be removed on the throw path too")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: tmp.appendingPathComponent("\(VideoRenderWorker.tempOutputFilenamePrefix)\(id).mov").path),
                       "and so must the partial obscured output")
    }

    /// THE OTHER HALF, WITHOUT WHICH THE FIRST IS UNREADABLE. A counter that also ticks on healthy renders would
    /// make every device diag line look like a fail-open and the real ones impossible to pick out.
    func test_a69_counter_staysZero_whenTheObscurerSucceeds() throws {
        let source = try Self.makeSyntheticClip(frames: 6)
        let diag = VideoRenderWorker.RenderDiag()
        _ = try a69Render(source: source, obscurer: RecordingObscurer(), diag: diag)

        XCTAssertGreaterThan(diag.p2Frames, 0, "the fixture has to have actually run Pass 2")
        XCTAssertEqual(diag.p2ObscureFailures, 0,
                       "the obscurer returned an image for every frame — a non-zero count here means the counter "
                       + "is tracking something other than the nil")
    }

    // MARK: - A70: STAGE 1 RENDER INSTRUMENTATION (measurement only)
    //
    // WHY THESE EXIST. Two clips in one device diag file differed 3x in obscure cost (1178.4 vs 397.7
    // ms/frame) and NOTHING RECORDED COULD EXPLAIN IT. A prior analysis predicted a signature for the slow
    // clip; the device data showed that signature on the FAST one. So the render architecture gets decided
    // against numbers rather than arguments, and the numbers that were missing are added here.
    //
    // WHAT THEY MUST NOT DO. Not one of these fields may change what gets blurred, how many frames are
    // written, or which branch anything takes. `test_a70_instrumentation_changesNoRenderedByte` is the guard.

    /// One A70 render with a caller-owned diag, a caller-chosen timeline, and Pass 1 optionally REAL. The
    /// A69 helper always passes a `timelineOverride`, which skips Pass 1 outright — fine for the fail-open
    /// count, useless for a recognition split that only exists inside Pass 1.
    private func a70Render(source: Data,
                           obscurer: ImageObscuring,
                           timelineOverride: VideoTrackTimeline?,
                           diag: VideoRenderWorker.RenderDiag) throws -> Data {
        let tmp = FileManager.default.temporaryDirectory
        let inURL = tmp.appendingPathComponent("a70-in-\(UUID().uuidString).mov")
        let outURL = tmp.appendingPathComponent("a70-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        try source.write(to: inURL)
        _ = try VideoRenderWorker.renderMovieMeasured(
            at: inURL, to: outURL,
            engine: RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
            obscurer: obscurer,
            roster: [],
            style: .mosaic(.square),
            timelineOverride: timelineOverride,
            shutterStill: nil,
            onProgress: nil,
            pauseGate: nil,
            cancelledRenderID: nil,
            onPass1Complete: nil,
            onLatestRenderedFrame: nil,
            captureGeometry: .legacyPreBaked,
            diag: diag)
        return try Data(contentsOf: outURL)
    }

    /// A timeline that puts ONE obscure box of a chosen width on every frame of the clip.
    private func obscureEveryFrame(frames: Int, box: CGRect) -> VideoTrackTimeline {
        VideoTrackTimeline(tracks: [
            VideoTrack(id: UUID(),
                       observations: (0..<frames).map {
                           VideoTrackObservation(frameIndex: $0, rect: box, isMatch: false,
                                                 similarity: 0, personID: nil, personName: nil,
                                                 associationAmbiguous: false)
                       },
                       personID: nil, personName: nil, verdict: .obscure),
        ])
    }

    /// THE RESOLUTION — the single biggest gap in this file before A70. Every cost it reports is per-pixel
    /// and video ships at 1080p or 4K, so without this two runs simply are not comparable. Asserted against a
    /// clip built at a NON-DEFAULT, non-square size, so a field that happened to be hard-coded or read off
    /// the wrong image cannot pass.
    func test_a70_frameSize_isRecorded_onBothPassOneAndAResumedRender() throws {
        let size = CGSize(width: 160, height: 112)
        let source = try Self.makeSyntheticClip(frames: 4, size: size)

        // Pass 1 runs (no override): the dimensions come off the first analysed frame.
        let full = VideoRenderWorker.RenderDiag()
        _ = try a70Render(source: source, obscurer: RecordingObscurer(), timelineOverride: nil, diag: full)
        XCTAssertEqual(full.frameWidth, 160)
        XCTAssertEqual(full.frameHeight, 112)

        // A RESUMED render skips Pass 1 entirely. It must still say what resolution it worked at, or the one
        // case somebody re-runs after a pause is the case with no denominator.
        let resumed = VideoRenderWorker.RenderDiag()
        _ = try a70Render(source: source, obscurer: RecordingObscurer(),
                          timelineOverride: VideoTrackTimeline(tracks: []), diag: resumed)
        XCTAssertEqual(resumed.frameWidth, 160)
        XCTAssertEqual(resumed.frameHeight, 112)
    }

    /// THE BOX SIZING — now the prime suspect for the 3x. `SegmentationObscurer.render` EARLY-RETURNS on an
    /// empty box set, so a frame with no boxes is nearly free; and the feather radius scales with the largest
    /// box, driving two full-resolution morphology + Gaussian chains. A render that obscured nothing and one
    /// that obscured everything used to produce the same `P2[frames=]`.
    func test_a70_boxSizing_countsBoxes_theWidestOne_andTheFreeFrames() throws {
        let frames = 5
        let source = try Self.makeSyntheticClip(frames: frames, size: CGSize(width: 128, height: 96))
        let box = CGRect(x: 4, y: 4, width: 61, height: 20)

        let boxed = VideoRenderWorker.RenderDiag()
        _ = try a70Render(source: source, obscurer: RecordingObscurer(),
                          timelineOverride: obscureEveryFrame(frames: frames, box: box), diag: boxed)
        XCTAssertGreaterThan(boxed.p2Frames, 0, "the fixture has to have actually run Pass 2")
        XCTAssertEqual(boxed.p2Boxes, boxed.p2Frames, "one box on every Pass-2 frame")
        XCTAssertEqual(boxed.p2MaxBoxWidth, 61, "the widest box's width, in source pixels")
        XCTAssertEqual(boxed.p2EmptyBoxFrames, 0, "no frame here was free")

        // THE OTHER HALF, without which the first is unreadable: an empty timeline must read as free frames,
        // not as an absent measurement.
        let empty = VideoRenderWorker.RenderDiag()
        _ = try a70Render(source: source, obscurer: RecordingObscurer(),
                          timelineOverride: VideoTrackTimeline(tracks: []), diag: empty)
        XCTAssertEqual(empty.p2Boxes, 0)
        XCTAssertEqual(empty.p2MaxBoxWidth, 0)
        XCTAssertEqual(empty.p2EmptyBoxFrames, empty.p2Frames,
                       "every frame skipped the obscurer's real work and the count must say so")
    }

    /// THE RECOGNITION SPLIT, inside the 690 ms. This is the number that decides how much of Pass 1 a
    /// detection-cadence change could actually recover, so it has to be real elapsed work in the passes it
    /// names — not a field that defaults to zero and looks populated because the run did nothing.
    ///
    /// `embedMatch` is NOT asserted positive: this clip is a flat synthetic frame with no faces, so the
    /// crop -> embed -> match kernel maps over an empty array and honestly costs nothing. Asserting it
    /// non-zero here would be asserting on Vision hallucinating a face.
    func test_a70_recognitionSplit_isPopulated_andBoundedByThePassItSplits() throws {
        let source = try Self.makeSyntheticClip(frames: 3, size: CGSize(width: 128, height: 96))
        let diag = VideoRenderWorker.RenderDiag()
        _ = try a70Render(source: source, obscurer: RecordingObscurer(), timelineOverride: nil, diag: diag)

        XCTAssertTrue(diag.hasPass1, "no override was passed, so Pass 1 must have run")
        XCTAssertGreaterThan(diag.p1Frames, 0)
        XCTAssertGreaterThan(diag.p1DetectFanOut, 0, "the detect fan-out never ran, or is not being timed")
        XCTAssertGreaterThan(diag.p1DetectTiled, 0, "the tiled pass is not being timed")
        XCTAssertGreaterThan(diag.p1DetectRotations, 0, "the rotation passes are not being timed")
        XCTAssertGreaterThanOrEqual(diag.p1Merge, 0)
        XCTAssertGreaterThanOrEqual(diag.p1EmbedMatch, 0)

        // THE SPLIT IS INSIDE THE PASS IT SPLITS. A fan-out wall larger than the whole recognise time would
        // mean the timer is spanning something other than what it claims.
        XCTAssertLessThanOrEqual(diag.p1DetectFanOut, diag.p1Recognize + 0.001,
                                 "fanOut \(diag.p1DetectFanOut)s exceeds the recognise time "
                                 + "\(diag.p1Recognize)s it is supposed to sit inside")
        XCTAssertLessThanOrEqual(diag.p1Recognize, diag.p1Wall + 0.001)
    }

    /// **THE ASSERTION THAT MATTERS FOR A70.** Every field above was added to a LIVE render path on the
    /// explicit condition that it change nothing about what gets blurred. So a render measured through the
    /// instrumented obscurer and one measured through a bare one must seal frame-for-frame identical movies.
    ///
    /// Two independent renders of the SAME source bytes, compared through the writer.
    func test_a70_instrumentation_changesNoRenderedByte() throws {
        let frames = 4
        let source = try Self.makeSyntheticClip(frames: frames, size: CGSize(width: 128, height: 96))
        let timeline = obscureEveryFrame(frames: frames, box: CGRect(x: 10, y: 10, width: 40, height: 30))

        // WITH a sink on the real production obscurer, and WITHOUT one — the only difference between the two.
        let measuredDiag = VideoRenderWorker.RenderDiag()
        let measured = try a70Render(source: source,
                                     obscurer: SegmentationObscurer(stageTimings: ObscureStageTimings()),
                                     timelineOverride: timeline, diag: measuredDiag)
        let bareDiag = VideoRenderWorker.RenderDiag()
        let bare = try a70Render(source: source, obscurer: SegmentationObscurer(),
                                 timelineOverride: timeline, diag: bareDiag)

        XCTAssertEqual(measuredDiag.p2Frames, bareDiag.p2Frames,
                       "a different Pass-2 count is a behaviour change before any pixel is compared")
        XCTAssertEqual(measuredDiag.p2ObscureFailures, bareDiag.p2ObscureFailures,
                       "the instrumented run must not have failed to obscure where the bare one did not")

        let measuredFrames = try Self.movieVideoFrameBytes(measured)
        let bareFrames = try Self.movieVideoFrameBytes(bare)
        XCTAssertFalse(measuredFrames.isEmpty, "the instrumented render must seal a real movie")
        XCTAssertEqual(measuredFrames.count, bareFrames.count)
        for (index, (lhs, rhs)) in zip(measuredFrames, bareFrames).enumerated() {
            XCTAssertTrue(lhs == rhs,
                          "sealed frame \(index) differs in \(differingBytes(lhs, rhs)) bytes — the A70 "
                          + "instrumentation changed the render's output, which it was not allowed to do")
        }

        // And the run that WAS instrumented actually measured something, or the comparison above is between
        // two identical unmeasured renders and proves nothing.
        XCTAssertGreaterThan(measuredDiag.p2Segmentation + measuredDiag.p2Rasterise, 0,
                             "the instrumented render recorded no obscure split — this test would then be "
                             + "comparing two un-instrumented renders")
        XCTAssertEqual(bareDiag.p2Segmentation, 0, "the bare obscurer has no sink and must report zeros")
        XCTAssertEqual(bareDiag.p2Rasterise, 0)
    }

    /// EVERY A70 FIELD REACHES THE LINE, INCLUDING ON A RENDER THAT THREW — the same contract A69 holds to,
    /// and for the same reason: a failed render is exactly when somebody reads this file.
    func test_a70_reachesTheDiagLine_presentOrZero_andOnAFailedRender() {
        let d = VideoRenderWorker.RenderDiag()
        d.frameWidth = 1920; d.frameHeight = 1080
        d.p1FailClosedFrames = 12
        d.p1DetectFanOut = 0.400; d.p1DetectTiled = 0.250; d.p1DetectRotations = 1.100
        d.p1Merge = 0.010; d.p1EmbedMatch = 0.290
        d.p2Boxes = 800; d.p2Frames = 400; d.p2MaxBoxWidth = 1920; d.p2EmptyBoxFrames = 37
        d.p2Segmentation = 0.500; d.p2MaskGraph = 0.002; d.p2Rasterise = 0.670
        let line = VideoRenderWorker.diagLine(d)

        XCTAssertTrue(line.contains(" frame=1920x1080 "), "the resolution must be on the line; got: \(line)")
        XCTAssertTrue(line.contains("A70R[fanOut=400 tiled=250 rot=1100 merge=10 embed=290 failClosedFrames=12]"),
                      "the recognition split is missing or reshaped; got: \(line)")
        XCTAssertTrue(line.contains("A70O[seg=500 graph=2 raster=670 boxes=800 boxesPerFrame=2.00 "
                                    + "maxBoxW=1920 emptyBoxFrames=37]"),
                      "the obscure split + box sizing are missing or reshaped; got: \(line)")
        XCTAssertTrue(line.contains("A69[obscureFailures="), "A70 must not have displaced A69")
        XCTAssertTrue(line.contains("A67[missedTrackFrames="), "A70 must not have displaced A67")

        // A CLEAN DIAG STILL EMITS EVERY FIELD. A line whose fields come and go cannot be diffed between two
        // device runs, and diffing runs is the entire use of this file.
        let clean = VideoRenderWorker.diagLine(VideoRenderWorker.RenderDiag())
        XCTAssertTrue(clean.contains(" frame=0x0 "))
        XCTAssertTrue(clean.contains("A70R[fanOut=0 tiled=0 rot=0 merge=0 embed=0 failClosedFrames=0]"))
        XCTAssertTrue(clean.contains("A70O[seg=0 graph=0 raster=0 boxes=0 boxesPerFrame=- maxBoxW=0 "
                                     + "emptyBoxFrames=0]"))

        let failed = VideoRenderWorker.RenderDiag()
        failed.frameWidth = 3840; failed.frameHeight = 2160
        failed.error = "writerFailed(\"synthetic\")"
        let failedLine = VideoRenderWorker.diagLine(failed)
        XCTAssertTrue(failedLine.contains(" frame=3840x2160 "),
                      "a render that THREW must still say what resolution it died at; got: \(failedLine)")
        XCTAssertTrue(failedLine.contains("A70R["), "the recognition split must survive a failure")
        XCTAssertTrue(failedLine.contains("A70O["), "the obscure split must survive a failure")
        XCTAssertTrue(failedLine.contains("OUTCOME=FAILED"))
    }

    /// One render with a SCRIPTED Pass 1. The tiled detector emits a chosen box set per frame, the rotation
    /// passes and secondary detectors are turned off, and the pipeline calls everyone a stranger — so the
    /// detections the analyser is handed are EXACTLY the ones the test wrote, on a simulator with no faces to
    /// find. Everything downstream of that is the production path: the real `VideoTrackAnalyser`, its real
    /// association / expiry rules, and the real `renderMovieMeasured` doing both passes.
    ///
    /// This is what the A69 and A70 helpers cannot do. `a69Render` always passes a `timelineOverride`, which
    /// skips Pass 1 outright; `a70Render` can run Pass 1 for real but only over a flat synthetic clip with no
    /// faces, so every Pass-1 statistic it produces is zero and any permutation of the fields copied out of
    /// them looks identical.
    ///
    /// Returns the sealed timeline the render produced, so the test can re-derive the statistic from the same
    /// source the render read it from.
    private func a82Render(source: Data, frames: [[CGRect]],
                           diag: VideoRenderWorker.RenderDiag) throws -> VideoTrackTimeline {
        let tmp = FileManager.default.temporaryDirectory
        let inURL = tmp.appendingPathComponent("a82-in-\(UUID().uuidString).mov")
        let outURL = tmp.appendingPathComponent("a82-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        try source.write(to: inURL)
        let (_, _, timeline) = try VideoRenderWorker.renderMovieMeasured(
            at: inURL, to: outURL,
            engine: RecognitionEngine(pipeline: StrangerPipeline(),
                                      tiledDetector: ScriptedTiledDetector(frames: frames),
                                      rotationAngles: [],
                                      secondaryDetectors: []),
            obscurer: RecordingObscurer(),
            roster: [],
            style: .mosaic(.square),
            timelineOverride: nil,          // Pass 1 REALLY runs — that is the entire point of this helper
            shutterStill: nil,
            onProgress: nil,
            pauseGate: nil,
            cancelledRenderID: nil,
            onPass1Complete: nil,
            onLatestRenderedFrame: nil,
            captureGeometry: .legacyPreBaked,
            diag: diag)
        return timeline
    }

    /// **THE WIRE-UP, ON THE REAL RENDER PATH.** Nine assignments copy `MissedFrameStats` into `RenderDiag`,
    /// and until this test they had no coverage at all: the diag-line tests hand-build a `RenderDiag`, and the
    /// only tests that ran Pass 1 for real used a faceless clip where every one of those fields is zero — so
    /// any permutation of the nine (obs2to5 into obs6to30, handoffs into zeroGap, medGap into medObs) was
    /// invisible. On the phone that is a WRONG AFTER NUMBER for the tracker rewrite, printed with a straight
    /// face beside the right ones.
    ///
    /// So the fixture is built to make every field DISTINCT — 6 tracks, obs1=3, obs2to5=2, obs6to30=1,
    /// obs31plus=0, handoffs=5, zeroGap=4, medGap=0.0, medObs=1.5 — and no two of the same type share a value.
    /// Any swap between two of them changes at least one assertion.
    ///
    /// Six mutually disjoint boxes, so association can never continue a track across a handoff (IoU 0 is well
    /// under `continueIoU`), and the clip is far shorter than `trackExpiryFrames`, so nothing expires and the
    /// fragmentation is the script's alone.
    func test_a82f_fieldsAreCopiedFromTheRendersOwnPassOneStatistic() throws {
        let size = CGSize(width: 160, height: 120)
        let a = CGRect(x: 0, y: 0, width: 40, height: 40)
        let b = CGRect(x: 80, y: 0, width: 40, height: 40)
        let c = CGRect(x: 0, y: 80, width: 40, height: 40)
        let d = CGRect(x: 80, y: 80, width: 40, height: 40)
        let e = CGRect(x: 40, y: 40, width: 40, height: 40)
        let f = CGRect(x: 120, y: 40, width: 40, height: 40)
        // 6 obs, then 3, then 2 (all adjacent), one blank frame, then three single-observation tracks.
        let script: [[CGRect]] = [[a], [a], [a], [a], [a], [a],
                                  [b], [b], [b],
                                  [c], [c],
                                  [],
                                  [d], [e], [f]]
        let clip = try Self.makeSyntheticClip(frames: script.count, size: size)

        let diag = VideoRenderWorker.RenderDiag()
        let timeline = try a82Render(source: clip, frames: script, diag: diag)

        // THE FIXTURE HAS TO BE THE FIXTURE before it is evidence about anything. A decode that yielded a
        // different number of frames would silently re-script the whole thing.
        XCTAssertEqual(diag.p1Frames, script.count, "the render must have seen every scripted frame")
        XCTAssertTrue(diag.hasPass1, "no override was passed, so Pass 1 must have run")
        XCTAssertEqual(timeline.tracks.count, 6,
                       "the scripted boxes are mutually disjoint, so each run of them is its own track")

        // WHAT THE RENDER'S OWN TIMELINE SAYS. Re-derived from the sealed timeline the render returned, which
        // is the same object the worker read its numbers off.
        let stats = timeline.missedFrameStats()
        XCTAssertEqual(stats.trackCount, 6)
        XCTAssertEqual(stats.observationCounts, [1, 1, 1, 2, 3, 6])
        XCTAssertEqual(stats.handoffGaps, [0, 0, 0, 0, 1],
                       "four successors began the very next frame; one started after a blank frame")

        // EVERY ONE OF THE NINE, AGAINST A LITERAL AND AGAINST THE STATISTIC. The literals catch a field wired
        // to the wrong source; the cross-check catches a field that stops tracking its source later.
        XCTAssertEqual(diag.p1TrackCount, 6);            XCTAssertEqual(diag.p1TrackCount, stats.trackCount)
        XCTAssertEqual(diag.p1Obs1Tracks, 3)
        XCTAssertEqual(diag.p1Obs1Tracks, stats.singleObservationTracks)
        XCTAssertEqual(diag.p1Obs2to5Tracks, 2)
        XCTAssertEqual(diag.p1Obs2to5Tracks, stats.tracksWith2to5Observations)
        XCTAssertEqual(diag.p1Obs6to30Tracks, 1)
        XCTAssertEqual(diag.p1Obs6to30Tracks, stats.tracksWith6to30Observations)
        XCTAssertEqual(diag.p1Obs31PlusTracks, 0)
        XCTAssertEqual(diag.p1Obs31PlusTracks, stats.tracksWith31PlusObservations)
        XCTAssertEqual(diag.p1HandoffCount, 5);          XCTAssertEqual(diag.p1HandoffCount, stats.handoffCount)
        XCTAssertEqual(diag.p1ZeroGapHandoffs, 4)
        XCTAssertEqual(diag.p1ZeroGapHandoffs, stats.zeroGapHandoffs)
        XCTAssertEqual(try XCTUnwrap(diag.p1MedianHandoffGap), 0, accuracy: 0.0001)
        XCTAssertEqual(diag.p1MedianHandoffGap, stats.medianHandoffGap)
        XCTAssertEqual(try XCTUnwrap(diag.p1MedianObservations), 1.5, accuracy: 0.0001)
        XCTAssertEqual(diag.p1MedianObservations, stats.medianObservations)

        // AND A67 READS ZERO ON IT, which is why A82 had to be added at all — six tracks for one scripted
        // walk, and the instrument that was already on the line sees nothing wrong. It also means none of the
        // nine above could have been sourced from an A67 counter and still shown these numbers.
        XCTAssertEqual(diag.p1MissedTrackFrames, 0)
        XCTAssertEqual(diag.p1LongestGap, 0)

        // ...and the numbers reach the text a device actually hands back.
        XCTAssertTrue(VideoRenderWorker.diagLine(diag).contains(
            "A82F[tracks=6 obs1=3 obs2to5=2 obs6to30=1 obs31plus=0 "
            + "handoffs=5 zeroGap=4 medGap=0.0 medObs=1.5]"),
                      "got: \(VideoRenderWorker.diagLine(diag))")
    }

    /// **EVERY A82F FIELD REACHES THE LINE, INCLUDING ON A RENDER THAT THREW** — the same contract A69 and
    /// A70 hold to, and for the same reason: a failed render is exactly when somebody reads this file, and a
    /// field that comes and goes cannot be diffed between two device runs.
    ///
    /// A82F is the AFTER instrument for the tracker rewrite. The number that matters is `zeroGap`: successors
    /// that began the very frame after their predecessor ended, which is one person cut in two. A67 sits
    /// beside it and reads ZERO on exactly that footage, which is why both are on the line.
    func test_a82f_reachesTheDiagLine_presentOrZero_andOnAFailedRender() {
        let d = VideoRenderWorker.RenderDiag()
        // The real clip 66eb5a5d off the device: 8 tracks of one person, 7 handoffs, 4 of them zero-gap.
        d.p1TrackCount = 8
        d.p1Obs1Tracks = 2; d.p1Obs2to5Tracks = 1; d.p1Obs6to30Tracks = 4; d.p1Obs31PlusTracks = 1
        d.p1HandoffCount = 7; d.p1ZeroGapHandoffs = 4
        d.p1MedianHandoffGap = 0; d.p1MedianObservations = 13.5
        let line = VideoRenderWorker.diagLine(d)

        XCTAssertTrue(line.contains("A82F[tracks=8 obs1=2 obs2to5=1 obs6to30=4 obs31plus=1 "
                                    + "handoffs=7 zeroGap=4 medGap=0.0 medObs=13.5]"),
                      "the fragmentation section is missing or reshaped; got: \(line)")
        XCTAssertTrue(line.contains("A67[missedTrackFrames="), "A82F must not have displaced A67")
        XCTAssertTrue(line.contains("A69[obscureFailures="), "A82F must not have displaced A69")
        XCTAssertTrue(line.contains("A70O["), "A82F must not have displaced A70O")

        // A CLEAN DIAG STILL EMITS EVERY FIELD — and the two medians print "-", not "0.0". A clip that never
        // fragmented and a clip that fragmented constantly with adjacent handoffs would both show a zero
        // median; the whole point of the instrument is that those two are told apart.
        let clean = VideoRenderWorker.diagLine(VideoRenderWorker.RenderDiag())
        XCTAssertTrue(clean.contains("A82F[tracks=0 obs1=0 obs2to5=0 obs6to30=0 obs31plus=0 "
                                     + "handoffs=0 zeroGap=0 medGap=- medObs=-]"),
                      "an unmeasured render must still emit the whole section; got: \(clean)")

        let failed = VideoRenderWorker.RenderDiag()
        failed.p1TrackCount = 18; failed.p1HandoffCount = 13; failed.p1ZeroGapHandoffs = 10
        failed.error = "writerFailed(\"synthetic\")"
        let failedLine = VideoRenderWorker.diagLine(failed)
        XCTAssertTrue(failedLine.contains("A82F["), "the fragmentation section must survive a failure")
        XCTAssertTrue(failedLine.contains("tracks=18 obs1=0 obs2to5=0 obs6to30=0 obs31plus=0 "
                                          + "handoffs=13 zeroGap=10 medGap=- medObs=-]"),
                      "a render that THREW must still say how fragmented its Pass 1 was; got: \(failedLine)")
        XCTAssertTrue(failedLine.contains("OUTCOME=FAILED"))
    }

    /// The decimal separator is a DOT on every device. `String(format:)` with no locale argument formats in
    /// the C locale; a locale-aware formatter on a European phone would write `medObs=13,5` and break every
    /// downstream diff of this file — including the comma-separated field parsing this line invites.
    ///
    /// **THE OBVIOUS SPELLING OF THIS TEST CANNOT BE TRUSTED TO CATCH THE BUG IT IS NAMED FOR**, and that is
    /// why it is written the long way round. Whether a device-locale formatter shows up in the output depends
    /// entirely on the region the HOST happens to be set to: a default en_US simulator (CI's) prints a dot
    /// either way, so "the line contains 13.5" passes just as happily against the bug there, while this
    /// project's own ZA-region simulator prints a comma and catches it. A test whose verdict is a property of
    /// the machine it ran on is not a test. The property is pinned structurally instead:
    ///
    ///   1. the locale is a NAMED constant, so "which locale" is assertable directly rather than through
    ///      output that cannot distinguish the two;
    ///   2. `diagDecimal` must HONOUR the locale it is handed — a body that reached for `Locale.current`
    ///      instead would print a dot for the comma locale below and fail;
    ///   3. the line itself goes through that function.
    ///
    /// Only all three together reject `String(format: "%.1f", locale: Locale.current, v)`.
    func test_a82f_medianUsesADotDecimalSeparator() {
        // 1 — the locale the diag line formats in is NO locale, which is what makes it the C locale.
        XCTAssertNil(VideoRenderWorker.diagDecimalLocale,
                     "the diag line must format in the C locale; a device-locale default writes medObs=13,5 "
                     + "on a European phone and breaks every downstream diff of this file")

        // 2 — and the function honours what it is given, so the assertion above is about a value that is
        // actually used. A comma locale must produce a comma here; if it does not, the body is ignoring its
        // parameter and the C-locale default proves nothing.
        XCTAssertEqual(VideoRenderWorker.diagDecimal(13.5), "13.5")
        XCTAssertEqual(VideoRenderWorker.diagDecimal(nil), "-", "an absent distribution is not a zero")
        XCTAssertEqual(VideoRenderWorker.diagDecimal(13.5, locale: Locale(identifier: "de_DE")), "13,5",
                       "a comma locale must reach the output — otherwise this test is asserting on a "
                       + "parameter the formatter never reads, and would pass under any locale bug")

        // 3 — and the line is formatted by it.
        let d = VideoRenderWorker.RenderDiag()
        d.p1MedianObservations = 13.5
        d.p1MedianHandoffGap = 2.5
        let line = VideoRenderWorker.diagLine(d)
        XCTAssertTrue(line.contains("medGap=2.5 medObs=13.5"), "got: \(line)")
        XCTAssertFalse(line.contains("medObs=13,5"))
    }

    /// THE LINE IS DATED. Everything else on it is relative, so a diag file pulled off a phone could not be
    /// placed in time at all — the last investigation dated its lines from the file's mtime plus which fields
    /// happened to be present, and lost an hour to it.
    ///
    /// The stamp is read from `startedAt`, NOT from the clock at write time, which is what keeps `diagLine`
    /// pure: the same diag must format to the same string however long after the fact it is read.
    func test_a70_diagLine_leadsWithAStableISOTimestampOfTheRendersStart() {
        let d = VideoRenderWorker.RenderDiag()
        let line = VideoRenderWorker.diagLine(d)

        let stamp = String(line.prefix(20))
        XCTAssertEqual(stamp.count, 20)
        let iso = DateFormatter()
        iso.locale = Locale(identifier: "en_US_POSIX")
        iso.timeZone = TimeZone(secondsFromGMT: 0)
        iso.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        let parsed = iso.date(from: stamp)
        XCTAssertNotNil(parsed, "the line must LEAD with an ISO-8601 UTC stamp; got: \(line)")
        if let parsed {
            XCTAssertEqual(parsed.timeIntervalSince1970, d.startedAt.timeIntervalSince1970, accuracy: 1.0,
                           "the stamp must name the render's START, not some other moment")
        }
        XCTAssertTrue(line.dropFirst(20).hasPrefix(" estFrames="),
                      "the stamp must PREFIX the existing line rather than displace its first field")

        // PURE: formatting the same diag twice, a moment apart, must produce the same stamp — a stamp read
        // from the clock at write time would drift and two reads of one render would disagree.
        Thread.sleep(forTimeInterval: 1.1)
        XCTAssertEqual(String(VideoRenderWorker.diagLine(d).prefix(20)), stamp)
    }

    // MARK: - A91: the START line — evidence for a render the process died inside

    /// THE START LINE IS THE SAME FIXED SHAPE AS THE OUTCOME LINE, CLOSED BY `OUTCOME=started`. The outcome
    /// `defer` covers a return and a throw but not a process death — a kill, a Jetsam, a crash mid-render
    /// used to leave NOTHING, and an in-flight render was invisible to the file entirely. The skeleton
    /// comparison is the load-bearing half: a reader diffs runs field-by-field, so the entry line must carry
    /// every section the outcome line carries, zeroed, never a shorter shape of its own.
    func test_a91_diagStartLine_isTheFixedFieldShape_closedByStarted() {
        let d = VideoRenderWorker.RenderDiag()
        let start = VideoRenderWorker.diagLine(d, asStart: true)
        let outcome = VideoRenderWorker.diagLine(d)

        XCTAssertTrue(start.hasSuffix("OUTCOME=started\n"), "got: \(start)")
        XCTAssertFalse(start.contains("error="), "a start line is written before anything can fail")
        XCTAssertTrue(outcome.hasSuffix("OUTCOME=ok\n"),
                      "the outcome pair keeps its exact former shape — `started` displaces nothing")
        XCTAssertEqual(Self.fieldSkeleton(of: start), Self.fieldSkeleton(of: outcome),
                       "the two lines must diff field-by-field;\nstart:   \(start)outcome: \(outcome)")

        // And a start line still LEADS with the dated stamp — it is the line that places an interrupted
        // render in time, which is the whole reason it exists.
        XCTAssertNotNil(Self.isoStampFormatter.date(from: String(start.prefix(20))),
                        "the start line must lead with the ISO-8601 UTC stamp; got: \(start)")
    }

    /// PRESENT AT ENTRY, OUTCOME STILL PRESENT AT EXIT — against the real file. An unreadable input throws
    /// at the first load, the earliest a render can die; even that render leaves its started line followed
    /// by its FAILED line. A started line with NO outcome line after it is the reading this exists to give:
    /// a render was in flight when the process ended.
    ///
    /// COUNTED BY OUTCOME MARKER, NOT BY PHYSICAL LINE. A bridged AVFoundation error prints its userInfo
    /// across several physical lines, so a FAILED entry is one logical line spanning many — splitting on
    /// newlines and expecting "+2" was this test's own first failure. The markers are what a reader greps
    /// for anyway, so they are also the honest thing to assert on.
    func test_a91_renderMovie_appendsAStartedLineAtEntry_andTheOutcomeLineAtExit() {
        let tmp = FileManager.default.temporaryDirectory
        let missing = tmp.appendingPathComponent("a91-missing-\(UUID().uuidString).mov")
        let out = tmp.appendingPathComponent("a91-out-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: out) }
        let beforeStarted = Self.diagFileLines().filter { $0.hasSuffix("OUTCOME=started") }.count
        let beforeFailed = Self.diagFileLines().filter { $0.contains("OUTCOME=FAILED") }.count

        XCTAssertThrowsError(try VideoRenderWorker.renderMovie(
            at: missing, to: out,
            engine: RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)),
            obscurer: RecordingObscurer(),
            roster: []))

        let after = Self.diagFileLines()
        XCTAssertEqual(after.filter { $0.hasSuffix("OUTCOME=started") }.count, beforeStarted + 1,
                       "one attempt writes exactly one entry line")
        XCTAssertEqual(after.filter { $0.contains("OUTCOME=FAILED") }.count, beforeFailed + 1,
                       "and exactly one outcome line — even for a render that died at its first load")
        let lastStarted = after.lastIndex { $0.hasSuffix("OUTCOME=started") }
        let lastFailed = after.lastIndex { $0.contains("OUTCOME=FAILED") }
        XCTAssertNotNil(lastStarted); XCTAssertNotNil(lastFailed)
        if let lastStarted, let lastFailed {
            XCTAssertLessThan(lastStarted, lastFailed,
                              "the entry line lands FIRST, its outcome after — a started line with nothing "
                              + "after it must mean a render the process died inside, never a write-order quirk")
        }
    }

    /// The `key=` skeleton of a diag line, in order — the diffable shape. Values vary run to run; the keys
    /// and their order must not, which is the fixed-field-shape rule every section on the line follows.
    private static func fieldSkeleton(of line: String) -> [String] {
        var keys: [String] = []
        var current = ""
        for ch in line {
            if ch.isLetter || ch.isNumber { current.append(ch) }
            else if ch == "=" { keys.append(current); current = "" }
            else { current = "" }
        }
        return keys
    }

    /// The diag file's current lines (newline-split, no empties) — empty when it does not exist yet.
    private static func diagFileLines() -> [String] {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let text = try? String(contentsOf: dir.appendingPathComponent("videorender-diag.txt"),
                                     encoding: .utf8) else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    /// The line-leading stamp's exact format, shared by the A70 and A91 stamp assertions.
    private static let isoStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f
    }()

    /// How many bytes two decoded buffers disagree on. Exists so a failure above reads as a number instead of two
    /// megabyte-scale array literals; a length mismatch reports the whole longer buffer as differing.
    private func differingBytes(_ lhs: [UInt8], _ rhs: [UInt8]) -> Int {
        guard lhs.count == rhs.count else { return max(lhs.count, rhs.count) }
        return zip(lhs, rhs).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
    }

    /// THE NUMBER HAS TO REACH THE LINE, INCLUDING ON A RENDER THAT FAILED. `appendVideoRenderDiag` runs from a
    /// `defer`, so a throw still writes a line — and a failed render is exactly when somebody will be reading it.
    /// A69 is asserted in the same bracketed shape as A67 so the two read alike in a device file.
    func test_a69_reachesTheDiagLine_onASuccessfulRender_andOnAFailedOne() {
        let ok = VideoRenderWorker.RenderDiag()
        ok.p2Frames = 400
        ok.p2ObscureFailures = 7
        let okLine = VideoRenderWorker.diagLine(ok)
        XCTAssertTrue(okLine.contains("A69[obscureFailures=7]"),
                      "the fail-open count must appear in the diag line; got: \(okLine)")
        XCTAssertTrue(okLine.contains("A67[missedTrackFrames="),
                      "A69 must not have displaced A67 — both are read off the same line")

        let failed = VideoRenderWorker.RenderDiag()
        failed.p2ObscureFailures = 3
        failed.error = "writerFailed(\"synthetic\")"
        let failedLine = VideoRenderWorker.diagLine(failed)
        XCTAssertTrue(failedLine.contains("A69[obscureFailures=3]"),
                      "a render that THREW must still report how many frames it published in the clear before it "
                      + "died; got: \(failedLine)")
        XCTAssertTrue(failedLine.contains("OUTCOME=FAILED"),
                      "the failure outcome must survive alongside it")

        let clean = VideoRenderWorker.diagLine(VideoRenderWorker.RenderDiag())
        XCTAssertTrue(clean.contains("A69[obscureFailures=0]"),
                      "the field is emitted ALWAYS, present-or-zero — a field that comes and goes cannot be "
                      + "diffed between two device runs, which is the entire use of this file")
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
    ///
    /// `audioTailSeconds` extends the AUDIO track that far past the video's end (A39 T2). This is the shape
    /// Pass 2 writes on every mic-on clip — it flushes the whole audio tail after the last video frame — so a
    /// fixture can put the ASSET's duration genuinely past the VIDEO track's and a test can tell which of the
    /// two a consumer read. Requires `includeAudio`; a tail with no audio track is a contradiction, refused loud.
    ///
    /// THE TWO TRACKS ARE INTERLEAVED BY PRESENTATION TIME, exactly as the render worker writes them (A12). This
    /// used to append every video frame first and only then feed the audio, which is the ordering the worker had
    /// and the ordering that DEADLOCKS: `AVAssetWriter` will not let one input run far ahead of an unfed sibling.
    /// The fixture got away with it only because it was 0.4 s long — shorter than the writer's interleave window,
    /// so back-pressure never engaged. So the test did the right thing and asserted the wrong one: it could not
    /// have caught the bug it was standing next to, and lengthening the clip without fixing the ordering would
    /// simply hang the fixture instead. The generator now mirrors the worker: drain audio up to each video frame's
    /// PTS, and drain again inside the ready-wait.
    ///
    /// `transform` is the track's DISPLAY transform — identity unless a test is specifically about a movie whose
    /// rotation lives on the track rather than in its pixels. That is the `.legacyPreBaked` shape (a pre-A24 clip,
    /// or a Stream recipient re-mask), and it is the only branch where the render's pixel space and its displayed
    /// space differ, so it is the only branch where a preview frame can disagree with the finished movie.
    static func makeSyntheticClip(frames: Int, size: CGSize = CGSize(width: 128, height: 96),
                                  includeAudio: Bool = false,
                                  audioTailSeconds: Double = 0,
                                  transform: CGAffineTransform = .identity) throws -> Data {
        precondition(audioTailSeconds >= 0, "an audio tail cannot be negative")
        precondition(audioTailSeconds == 0 || includeAudio,
                     "audioTailSeconds extends the audio track — it needs includeAudio")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                        AVVideoWidthKey: Int(size.width),
                                                        AVVideoHeightKey: Int(size.height)])
        input.expectsMediaDataInRealTime = false
        input.transform = transform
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
        // The audio generator, fed in step with the video below rather than in a block after it. Its duration
        // is the video's plus the requested tail; everything past the last video frame's PTS is placed by the
        // `flush()` after the video input finishes — the render worker's exact tail ordering.
        let feeder: SilentAudioFeeder? = try audioInput.map {
            let videoDuration = CMTime(value: CMTimeValue(frames), timescale: fps)
            let tail = CMTime(seconds: audioTailSeconds, preferredTimescale: 44_100)
            return try SilentAudioFeeder(input: $0, duration: CMTimeAdd(videoDuration, tail))
        }
        for i in 0..<frames {
            let pts = CMTime(value: CMTimeValue(i), timescale: fps)
            try feeder?.feed(upTo: pts)
            while !input.isReadyForMoreMediaData {
                try feeder?.feed(upTo: pts)   // the only thing that releases a two-input writer
                Thread.sleep(forTimeInterval: 0.005)
            }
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
            guard adaptor.append(buffer, withPresentationTime: pts) else {
                throw NSError(domain: "synthetic", code: 4,
                              userInfo: [NSLocalizedDescriptionKey:
                                            "the fixture writer rejected video frame \(i): \(String(describing: writer.error))"])
            }
        }
        // Video first, then the remaining audio, then finish the audio input — the worker's exact ordering.
        input.markAsFinished()
        try feeder?.flush()
        feeder?.finish()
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

    /// Count the VIDEO samples a movie actually presents. The render must not come back shorter than what it read:
    /// a silently dropped or rejected frame is a clip that lost time with nothing said, which is precisely what a
    /// discarded `adaptor.append` result allowed.
    static func movieVideoSampleCount(_ movie: Data) throws -> Int {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("count-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try movie.write(to: url)
        let asset = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        var tracks: [AVAssetTrack] = []
        Task.detached {
            tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            sem.signal()
        }
        sem.wait()
        guard let track = tracks.first else { return 0 }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { return 0 }
        reader.add(out)
        guard reader.startReading() else { return 0 }
        var count = 0
        while let sample = out.copyNextSampleBuffer() {
            count += 1
            CMSampleBufferInvalidate(sample)
        }
        return count
    }

    /// Every video frame of `movie`, decoded to raw 32BGRA bytes with the row padding stripped.
    ///
    /// DECODED, not the file bytes: two renders of the same content are NOT identical as files — the container
    /// carries creation dates — so a `Data ==` would fail for reasons that have nothing to do with the pixels.
    /// Comparing decoded frames asks the only question worth asking, which is whether the same pixels came out.
    static func movieVideoFrameBytes(_ movie: Data) throws -> [[UInt8]] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("frames-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try movie.write(to: url)
        let asset = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        var tracks: [AVAssetTrack] = []
        Task.detached {
            tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            sem.signal()
        }
        sem.wait()
        guard let track = tracks.first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        out.alwaysCopiesSampleData = true
        guard reader.canAdd(out) else { return [] }
        reader.add(out)
        guard reader.startReading() else { return [] }
        var frames: [[UInt8]] = []
        while let sample = out.copyNextSampleBuffer() {
            if let buffer = CMSampleBufferGetImageBuffer(sample) {
                CVPixelBufferLockBaseAddress(buffer, .readOnly)
                let width = CVPixelBufferGetWidth(buffer)
                let height = CVPixelBufferGetHeight(buffer)
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                var bytes = [UInt8]()
                bytes.reserveCapacity(width * height * 4)
                if let base = CVPixelBufferGetBaseAddress(buffer) {
                    let start = base.assumingMemoryBound(to: UInt8.self)
                    // Row by row: `stride` is padded to the decoder's alignment, so copying the whole block would
                    // compare padding bytes that carry no picture and need not agree.
                    for row in 0..<height {
                        bytes.append(contentsOf: UnsafeBufferPointer(start: start + row * stride,
                                                                     count: width * 4))
                    }
                }
                CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
                frames.append(bytes)
            }
            CMSampleBufferInvalidate(sample)
        }
        return frames
    }

    /// The DURATION of a movie's audio track, in seconds; 0 when it has none. The AN4 passthrough test turns on
    /// this as well as track presence — a track that survives the remux but stops a second in is still a clip
    /// whose sound went missing.
    static func movieAudioDurationSeconds(_ movie: Data) throws -> Double {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("adur-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try movie.write(to: url)
        let asset = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        var seconds = 0.0
        Task.detached {
            if let track = try? await asset.loadTracks(withMediaType: .audio).first,
               let duration = try? await track.load(.timeRange).duration {
                seconds = CMTimeGetSeconds(duration)
            }
            sem.signal()
        }
        sem.wait()
        return seconds.isFinite ? seconds : 0
    }
}

/// Generates silent PCM for the fixture's AAC input, INCREMENTALLY — `feed(upTo:)` places only what is due by a
/// given presentation time and returns rather than spinning, so the fixture's video loop can interleave the two
/// tracks exactly as `VideoRenderWorker`'s Pass 2 does. Written as real `CMSampleBuffer`s rather than a canned
/// file so the fixture's audio track is produced by the same machinery a capture produces one with.
///
/// It replaced a `appendSilentAAC(to:duration:)` that fed the WHOLE track in one blocking pass after the video
/// was written. That shape cannot generate a clip long enough to exercise writer back-pressure — it deadlocks on
/// itself first — which is why the audio fixture was 0.4 s and why the audio test could not fail on the bug.
private final class SilentAudioFeeder {
    private let input: AVAssetWriterInput
    private let format: CMAudioFormatDescription
    private let sampleRate = 44_100
    private let framesPerBuffer = 1024
    private var pts = CMTime.zero
    private var remaining: Int
    private var finished = false
    private var silence: [Int16]

    init(input: AVAssetWriterInput, duration: CMTime) throws {
        self.input = input
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(44_100),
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
        self.format = format
        self.remaining = max(1024, Int((duration.seconds * 44_100.0).rounded(.up)))
        self.silence = [Int16](repeating: 0, count: 1024)
    }

    /// Place every buffer due at or before `limit`, while the input will take them. Returns — never spins — so the
    /// video side can advance and release the writer.
    func feed(upTo limit: CMTime) throws {
        guard !finished else { return }
        while remaining > 0 {
            guard CMTimeCompare(pts, limit) <= 0 else { return }
            guard input.isReadyForMoreMediaData else { return }
            try appendOne()
        }
    }

    /// Place everything that is left. Called only after the VIDEO input is finished, so the writer has no sibling
    /// left to hold this back and the spin is a formality.
    func flush() throws {
        guard !finished else { return }
        while remaining > 0 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            try appendOne()
        }
    }

    /// Finish the input exactly once (twice is a crash).
    func finish() {
        guard !finished else { return }
        input.markAsFinished()
        finished = true
    }

    private func appendOne() throws {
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

// MARK: - Test doubles

/// A82 — THE TILED (load-bearing) DETECTOR, SCRIPTED FRAME BY FRAME. Returns `frames[n]` on its nth call and
/// `[]` once the script runs out, so a render's Pass 1 sees exactly the detections a test wrote.
///
/// Call n IS frame n: `renderMovieMeasured` streams frames in decode order and `VideoTrackAnalyser.ingest`
/// numbers them the same way, and with the rotation and secondary passes turned off the engine's fan-out has a
/// single slot, so `recognizeStill` calls this exactly once per frame. Locked anyway because that one call is
/// still made from inside `DispatchQueue.concurrentPerform`.
///
/// It detects rather than recognises: the simulator has no faces in a synthetic clip, so the alternative is
/// asserting on what Vision hallucinates.
private final class ScriptedTiledDetector: TiledFaceDetecting, @unchecked Sendable {
    private let lock = NSLock()
    private let frames: [[CGRect]]
    private var call = 0

    init(frames: [[CGRect]]) { self.frames = frames }

    func detectFaces(in image: CGImage) throws -> [FaceBox] {
        lock.lock()
        let index = call
        call += 1
        lock.unlock()
        guard index < frames.count else { return [] }
        return frames[index].map { FaceBox(rect: $0) }
    }
}

/// A82 — a pipeline that calls every face a stranger, so Pass 1's verdicts are all `.obscure` and the
/// fragmentation under test is the SCRIPT's rather than the matcher's. `detectFaces` is unused (the still path
/// detects through the tiled detector and the rotation passes), and the embedding is a throwaway vector: the
/// match below never looks at it.
private struct StrangerPipeline: RecognitionPipeline {
    func detectFaces(in image: CGImage) -> [FaceBox] { [] }
    func embed(face: CGImage) throws -> Embedding {
        try Embedding(values: Array(repeating: 1, count: Embedding.dimension))
    }
    func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        MatchResult(person: nil, similarity: 0, isMatch: false)
    }
}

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

/// Fails EVERY call — the A69 obscure failure, forced. A real obscurer returns nil when the mask context cannot
/// be built; this one stands in for that without needing to provoke a CoreImage failure, which is not reachable
/// on demand. `callCount` is what makes "throws on the FIRST nil" checkable: a render that kept going and threw
/// at the end would leave a call count equal to the frame count, having already written clear frames.
private final class FailingObscurer: ImageObscuring {
    private(set) var callCount = 0
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        callCount += 1
        return nil
    }
}

/// A72 — an obscurer that SAMPLES WORKER STATE FROM INSIDE THE RENDER, and otherwise passes the frame through.
///
/// It exists because the interesting question — did `kick()` disarm the pause gate before the first frame? — has
/// no answer from outside: by the time the render finishes, the tail has disarmed the gate and the reading is
/// the same whether or not the fix is present. The obscurer is called on every Pass-2 frame, so it is a vantage
/// point INSIDE the render that needs no timing and no sleeping.
private final class ProbingObscurer: ImageObscuring, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    private var _armedSamples = 0
    /// Set after the worker exists (it cannot be captured at init — the worker takes the obscurer).
    var sample: (@Sendable () -> Bool)?

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return _callCount }
    /// How many frames saw a stop still armed on the gate. Zero is the only correct answer.
    var armedSamples: Int { lock.lock(); defer { lock.unlock() }; return _armedSamples }

    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        let armed = sample?() ?? false
        lock.lock(); _callCount += 1; if armed { _armedSamples += 1 }; lock.unlock()
        return image
    }
}

/// A72 — a `RenderBackgroundTasking` a test can drive. Counts assertions taken and released, and keeps the
/// EXPIRATION CLOSURE THE WORKER PASSED, so firing it exercises the real wiring rather than the test's own idea
/// of what should happen. `expireOnBegin` fires it the instant the assertion is taken, which lands the stop
/// before the render's first frame boundary — deterministic, and not dependent on a progress tick arriving.
private final class FakeRenderBackgroundTask: RenderBackgroundTasking, @unchecked Sendable {
    private let lock = NSLock()
    private var _begins = 0
    private var _ends = 0
    private var _expiration: (@Sendable () -> Void)?
    private let expireOnBegin: Bool

    init(expireOnBegin: Bool = false) { self.expireOnBegin = expireOnBegin }

    var begins: Int { lock.lock(); defer { lock.unlock() }; return _begins }
    var ends: Int { lock.lock(); defer { lock.unlock() }; return _ends }

    func begin(name: String, expiration: @escaping @Sendable () -> Void) {
        lock.lock(); _begins += 1; _expiration = expiration; lock.unlock()
        if expireOnBegin { expiration() }
    }

    func end() { lock.lock(); _ends += 1; _expiration = nil; lock.unlock() }

    /// Fire the handler iOS would have fired. No-op when no assertion is held.
    func fireExpiration() {
        lock.lock(); let handler = _expiration; lock.unlock()
        handler?()
    }
}

/// A lock-guarded one-way flag, so a `@Sendable` callback can tell the test body it fired at all.
private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return stored }
    func set() { lock.lock(); stored = true; lock.unlock() }
}

/// A69 — a lock-guarded ordered log of the TERMINAL flag each failure reported, so a test can assert on the
/// sequence (bad luck, then a statement) rather than only on the last value.
private final class TerminalReportBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Bool] = []
    var value: [Bool] { lock.lock(); defer { lock.unlock() }; return stored }
    func append(_ terminal: Bool) { lock.lock(); stored.append(terminal); lock.unlock() }
}

/// A lock-guarded box so the `@Sendable` failure callback can hand its reason back to the test body.
private final class FailureReasonBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = ""
    var value: String { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ reason: String) { lock.lock(); stored = reason; lock.unlock() }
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
