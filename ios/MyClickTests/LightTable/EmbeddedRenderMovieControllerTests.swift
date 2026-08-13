import AVFoundation
import XCTest
@testable import MyClick

/// OCD3 — the film strip's video playback is gated on `EmbeddedRenderMovieController.isReady`: focus autoplay
/// and the centred-plate play/pause tap both read it (`StripVideoFocusPlayback`). It used to gate a play/pause +
/// scrubber row on the control band; C5 removed that row (the loupe owns transport) and left the same readiness
/// gate behind the two surviving gestures. Opening the Light Table fires
/// `syncStripEmbeddedVideo()` from SEVERAL triggers in the same beat — the `.onAppear` warm-up call plus the
/// `session.currentIndex` and `session.negativeFrames` `onChange`s that `loadFromPocketAsync()` sets off — and
/// the surface's re-entrancy guard (`loadedFrameID == frame.id, isReady`) cannot close until the FIRST decrypt
/// has already finished. So overlapping loads of one frame are normal. They used to all resolve to the SAME
/// deterministic temp path (`play-<frame id>.mov`), which is what made the overlap destructive.
///
/// `LightTableSession.writeRenderMovieTemp` now mints a UNIQUE path per decrypt, so production callers no
/// longer collide — but the controller must STILL be idempotent for a repeat load of the URL it already holds,
/// and that is what these tests pin. Nothing in the controller's contract says who minted the path, so the
/// same-URL case is kept deliberately (the tests below construct the shared-path shape by hand). It previously
/// deleted that file inside `tearDown` before `AVPlayerItem` ever opened it; validation then failed,
/// `markLoadFailed` tore the surface down, and the transport sat disabled until the user paged away and back.
/// These tests pin both halves of the fix: the file survives a repeat load, and a superseded load's failure
/// cannot disable the load that replaced it.
///
/// Hardware-free: the clip is a real AVAssetWriter-written `.mov`, so `AVAsset.load` genuinely validates it.
@MainActor
final class EmbeddedRenderMovieControllerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("embedded-movie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// Write a real playable clip. `name` reproduces the SHARED per-frame path the session used to hand out, so
    /// the controller's same-URL idempotency is exercised directly rather than depending on how the session
    /// happens to mint paths today.
    @discardableResult
    private func writeClip(named name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try VideoRenderWorkerTests.makeSyntheticClip(frames: 6).write(to: url, options: .atomic)
        return url
    }

    /// Wait for the async `AVAsset.load` validation to settle. `nativeVideoSize` is written only on success and
    /// `loadFailure` only on failure, so the pair is an unambiguous settled-state signal.
    private func settle(_ controller: EmbeddedRenderMovieController) async {
        for _ in 0..<200 {
            if controller.nativeVideoSize != .zero || controller.loadFailure != nil { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("the render-movie validation never settled")
    }

    // MARK: - The regression

    /// THE PIN: a duplicate load of the path the controller is already holding must leave the transport LIVE.
    /// This is the exact shape the Light Table open used to take, when several sync triggers raced on one temp
    /// path — and the contract the controller owes any caller that re-hands it a URL it already holds.
    func test_repeatLoadOfSameURL_keepsTheTempFileAndStaysReady() async throws {
        let id = UUID()
        let controller = EmbeddedRenderMovieController()
        let url = try writeClip(named: "play-\(id).mov")

        controller.load(url: url, frameID: id)
        // The second decrypt rewrites the same path, then loads it — exactly what a duplicate sync trigger does.
        try writeClip(named: "play-\(id).mov")
        controller.load(url: url, frameID: id)

        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path),
                      "the repeat load deleted the very file it was about to play")

        await settle(controller)
        XCTAssertNil(controller.loadFailure)
        XCTAssertTrue(controller.isReady, "the band's play/pause + scrubber would be dead on arrival")
        XCTAssertEqual(controller.loadedFrameID, id)
        XCTAssertGreaterThan(controller.durationSeconds, 0)
        XCTAssertNotEqual(controller.nativeVideoSize, .zero)
    }

    // MARK: - AN4 Part 2: the audio-track probe behind the three-state sound control

    /// The probe rides the existing async validation, so it is checkable exactly the way the duration is —
    /// headless, on a real `AVAssetWriter`-written clip, with no device and no audio hardware.
    @discardableResult
    private func writeClip(named name: String, includeAudio: Bool) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try VideoRenderWorkerTests.makeSyntheticClip(frames: 6, includeAudio: includeAudio)
            .write(to: url, options: .atomic)
        return url
    }

    /// A SOUND-BEARING clip resolves `hasAudioTrack == true`, which is what lets the control offer an unmute.
    /// The fixture is the same one the render worker's audio tests use, so "has audio" means the same thing on
    /// both sides of the pipeline.
    func test_probe_reportsAnAudioTrackOnAMicOnClip() async throws {
        let controller = EmbeddedRenderMovieController()
        let url = try writeClip(named: "play-\(UUID()).mov", includeAudio: true)

        controller.load(url: url, frameID: UUID())
        await settle(controller)

        XCTAssertNil(controller.loadFailure)
        XCTAssertEqual(controller.hasAudioTrack, true)
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: controller.hasAudioTrack,
                                                 userWantsSound: controller.soundOn),
                       .mutedByUser, "a sound-bearing clip must open muted with a live unmute available")
    }

    /// The other direction, and it is the one that matters for every clip recorded before AN4 Part 1: a
    /// video-only asset resolves `false`, so the control shows the no-sound state rather than offering an
    /// unmute that would do nothing.
    func test_probe_reportsNoAudioTrackOnAMutedClip() async throws {
        let controller = EmbeddedRenderMovieController()
        let url = try writeClip(named: "play-\(UUID()).mov", includeAudio: false)

        controller.load(url: url, frameID: UUID())
        await settle(controller)

        XCTAssertNil(controller.loadFailure)
        XCTAssertEqual(controller.hasAudioTrack, false)
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: controller.hasAudioTrack,
                                                 userWantsSound: controller.soundOn),
                       .noAudio)
    }

    /// THE GATE THAT `isReady` COULD NOT PROVIDE. `load` sets `isReady` SYNCHRONOUSLY, before the async probe
    /// has run, so immediately after a load the transport row is already interactive while the audio answer is
    /// still unknown. This asserts that gap exists and that the control resolves to `.unknown` inside it —
    /// which is why the control gates on `hasAudioTrack != nil` and not on `isReady`.
    func test_probe_isUnknownWhileInFlight_eventhoughTheTransportIsAlreadyReady() async throws {
        let controller = EmbeddedRenderMovieController()
        let url = try writeClip(named: "play-\(UUID()).mov", includeAudio: true)

        controller.load(url: url, frameID: UUID())

        XCTAssertTrue(controller.isReady, "isReady is synchronous — that is the whole point of this test")
        XCTAssertNil(controller.hasAudioTrack, "the probe cannot have resolved in the same turn")
        XCTAssertEqual(PlaybackSoundState.resolve(hasAudio: controller.hasAudioTrack,
                                                 userWantsSound: controller.soundOn),
                       .unknown)

        await settle(controller)
        XCTAssertEqual(controller.hasAudioTrack, true)
    }

    /// Tearing down must forget the answer, not leave a stale verdict behind for the next clip. A torn-down
    /// surface reporting "this has sound" would have the next silent clip offering an unmute for one beat.
    func test_tearDown_forgetsTheAudioAnswer() async throws {
        let controller = EmbeddedRenderMovieController()
        let url = try writeClip(named: "play-\(UUID()).mov", includeAudio: true)

        controller.load(url: url, frameID: UUID())
        await settle(controller)
        XCTAssertEqual(controller.hasAudioTrack, true)

        controller.tearDown()
        XCTAssertNil(controller.hasAudioTrack)
        XCTAssertFalse(controller.soundOn, "teardown returns the surface to the muted default")
    }

    // MARK: - A39 T2: the measured movie truth reads the VIDEO TRACK, never the asset

    /// THE T2 PIN, AT THE PRODUCTION SITE. `movieTiming` is the denominator the marker mapping runs against
    /// on a legacy clip, and Pass 2 flushes the whole audio tail after the last video frame, so on a mic-on
    /// clip the ASSET outlives the VIDEO. The controller must measure the truth off the video TRACK's
    /// duration — fed the asset's instead, fps cancels so mid-clip indices barely move, but the clamp bound
    /// walks past the video's last frame in the tail: `faces(onFrame:)` reads empty and the markers VANISH
    /// over the frozen last frame instead of holding on it. The law-level audio-tail test cannot see WHICH
    /// duration this controller feeds it; this one loads the tail shape for real and reads the answer off
    /// the production object.
    func test_movieTiming_measuresTheVideoTrack_neverTheAsset() async throws {
        let controller = EmbeddedRenderMovieController()
        let url = dir.appendingPathComponent("play-\(UUID()).mov")
        // 15 frames at the fixture's 15 fps = a 1.0 s video track; the audio runs 0.9 s past it.
        try VideoRenderWorkerTests.makeSyntheticClip(frames: 15, includeAudio: true, audioTailSeconds: 0.9)
            .write(to: url, options: .atomic)

        controller.load(url: url, frameID: UUID())
        await settle(controller)
        XCTAssertNil(controller.loadFailure)

        // The transport keeps the ASSET's duration — the scrubber must keep covering the audio tail.
        XCTAssertGreaterThan(controller.durationSeconds, 1.5,
                             "the fixture's audio did not outlive its video — the shape under test is gone")

        let timing = try XCTUnwrap(controller.movieTiming,
                                   "a playable clip with a healthy video track must resolve a measured truth")
        XCTAssertEqual(timing.videoDurationSeconds, 1.0, accuracy: 0.1,
                       "the measured truth must be the video track's 1.0 s, not the asset's "
                       + "\(controller.durationSeconds) s")
        XCTAssertLessThan(timing.videoDurationSeconds, controller.durationSeconds - 0.5,
                          "the whole point of the tail fixture: asset and video track genuinely disagree here")
        XCTAssertLessThanOrEqual(abs(timing.frameCount - 15), 1,
                                 "nominal 15 fps x 1.0 s video track — got \(timing.frameCount)")
    }

    // MARK: - lifecycle honesty around the fix

    /// A load that is SUPERSEDED before its validation lands must not tear down the load that replaced it.
    /// The two loads are issued in one MainActor turn, so the stale validation is guaranteed to resolve late.
    func test_supersededFailingLoad_doesNotDisableTheLoadThatReplacedIt() async throws {
        let id = UUID()
        let controller = EmbeddedRenderMovieController()
        let missing = dir.appendingPathComponent("play-\(id).mov")   // never written — validation must fail

        controller.load(url: missing, frameID: id)
        let good = try writeClip(named: "play-\(UUID()).mov")
        controller.load(url: good, frameID: id)

        await settle(controller)
        XCTAssertNil(controller.loadFailure, "a superseded load's failure disabled the live transport")
        XCTAssertTrue(controller.isReady)
        XCTAssertNotEqual(controller.nativeVideoSize, .zero)
    }

    /// A genuinely unreadable asset must STILL fail loud — the fix must not turn the honest failure path into a
    /// silent fallback that leaves a black player behind a live-looking transport.
    func test_unreadableAsset_failsLoudAndDisablesTheTransport() async throws {
        let controller = EmbeddedRenderMovieController()
        let junk = dir.appendingPathComponent("play-\(UUID()).mov")
        try Data("not a movie".utf8).write(to: junk)

        controller.load(url: junk, frameID: UUID())
        await settle(controller)

        XCTAssertNotNil(controller.loadFailure)
        XCTAssertFalse(controller.isReady)
    }

    /// Replacing the asset with a DIFFERENT path must still shred the previous temp — the privacy contract
    /// (a decrypted obscured render never outlives its use) has to survive the idempotency fix.
    func test_loadOfDifferentURL_deletesThePreviousTemp() async throws {
        let controller = EmbeddedRenderMovieController()
        let first = try writeClip(named: "play-\(UUID()).mov")
        let second = try writeClip(named: "play-\(UUID()).mov")

        controller.load(url: first, frameID: UUID())
        controller.load(url: second, frameID: UUID())

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path),
                       "the superseded decrypted temp was left on disk")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    /// `tearDown` shreds the temp it holds. Pinned alongside the above so the two deletion paths stay honest.
    func test_tearDown_shredsTheTemp() async throws {
        let controller = EmbeddedRenderMovieController()
        let url = try writeClip(named: "play-\(UUID()).mov")

        controller.load(url: url, frameID: UUID())
        controller.tearDown()

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(controller.isReady)
    }

    /// AN35 — explicit play() drives isPlaying so focus-autoplay can start without toggle gymnastics.
    func test_play_setsIsPlaying_andPauseClearsIt() async throws {
        let controller = EmbeddedRenderMovieController()
        let url = try writeClip(named: "play-\(UUID()).mov")
        controller.load(url: url, frameID: UUID())
        await settle(controller)
        XCTAssertTrue(controller.isReady)
        XCTAssertFalse(controller.isPlaying)
        controller.play()
        XCTAssertTrue(controller.isPlaying)
        controller.pause()
        XCTAssertFalse(controller.isPlaying)
    }

}
