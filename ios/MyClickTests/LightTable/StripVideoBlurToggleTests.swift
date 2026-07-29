import XCTest
import CoreGraphics
@testable import MyClick

/// THE STRIP'S BLUR / UNBLUR ON A **CLIP** — `setDetectedFaceHidden`'s video branch.
///
/// Before this branch existed the strip menu ran the STILL orchestration against every frame: it asked the store
/// for `decryptOriginal`, which a video item does not have (only `decryptOriginalVideo`), so the call threw on
/// every clip and the user got photo-worded copy — "Couldn't open that photo to change the blur" — on a video.
/// Revealing a person in a clip was therefore unreachable from the strip, and unreachable from the loupe too
/// (the loupe's `editable` needs a decrypted still), which made it unreachable full stop.
///
/// THE SAFETY PROPERTY THESE TESTS EXIST FOR is not "the reveal works" — it is "the reveal lands on EXACTLY the
/// track the user tapped, and asserts nothing about who they are". A clip reveal is EDITORIAL: it clears the
/// person in this phone's copy and in a develop-to-Photos export while `DestinationRender` keeps them obscured
/// in any Stream publish, and it must never mint or restore a `personID`. Overlapping poster rects are the case
/// that would expose a rect-matching shortcut, so the fixture builds one deliberately.
@MainActor
final class StripVideoBlurToggleTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("svbt-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func img(_ s: Int = 16) -> CGImage {
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        return ctx.makeImage()!
    }

    private func store() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: key)
    }

    private func track(rect: CGRect, verdict: VideoTrackVerdict) -> VideoTrack {
        VideoTrack(id: UUID(),
                   observations: [VideoTrackObservation(frameIndex: 0, rect: rect, isMatch: verdict == .keep,
                                                        similarity: 0, personID: nil, personName: nil,
                                                        associationAmbiguous: false)],
                   personID: nil, personName: nil, verdict: verdict)
    }

    /// A rendered video pocket item whose POSTER FACES are minted the production way — from the timeline itself
    /// (`posterFaces`), so each face carries its track's id. That equality is the whole mechanism under test; a
    /// hand-rolled face set with invented ids would test nothing.
    private func makeVideoFrame(tracks: [VideoTrack],
                                in s: EncryptedPocketStore) throws -> (id: UUID, faces: [FaceRecord]) {
        let timeline = VideoTrackTimeline(tracks: tracks)
        let id = try s.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                         placeholderThumbnail: img())
        let faces = timeline.posterFaces(nativeSize: CGSize(width: 16, height: 16), transform: .identity)
        try s.setVideoRender(id: id, renderMovie: Data(repeating: 2, count: 32), posterRender: img(),
                             faces: faces, videoTracks: timeline)
        return (id, faces)
    }

    private func session(_ s: EncryptedPocketStore) throws -> LightTableSession {
        let session = LightTableSession(store: s, obscurer: StripVideoPassthroughObscurer())
        try session.load()
        return session
    }

    private func timeline(of session: LightTableSession, _ id: UUID) throws -> VideoTrackTimeline {
        try XCTUnwrap(session.visibleFrames.first { $0.id == id }?.videoTracks)
    }

    // MARK: - the safety property: only the tapped track, and never an identity

    /// TWO TRACKS WHOSE POSTER RECTS OVERLAP. A rect-matching implementation would be free to pick either one;
    /// only the id can tell them apart. Exactly the tapped track ends editorially revealed, the other is
    /// untouched, and the revealed track asserts NO identity (`personID == nil`) — a reveal says "show them",
    /// never "this is who they are".
    func test_revealOnOverlappingTracks_touchesOnlyTheTappedTrack_andAssertsNoIdentity() throws {
        let s = try store()
        let a = track(rect: CGRect(x: 2, y: 2, width: 8, height: 8), verdict: .obscure)
        let b = track(rect: CGRect(x: 3, y: 3, width: 8, height: 8), verdict: .obscure)   // overlaps a
        let (id, faces) = try makeVideoFrame(tracks: [a, b], in: s)
        XCTAssertTrue(faces.contains { $0.id == a.id } && faces.contains { $0.id == b.id },
                      "poster faces must carry the track ids — the whole mechanism under test")
        let session = try self.session(s)

        XCTAssertTrue(session.setDetectedFaceHidden(false, faceRect: faces[0].rect, faceID: a.id, on: id))

        let after = try timeline(of: session, id)
        let revealed = try XCTUnwrap(after.tracks.first { $0.id == a.id })
        let other = try XCTUnwrap(after.tracks.first { $0.id == b.id })
        XCTAssertEqual(revealed.editorialReveal, true)       // the tapped track, revealed
        XCTAssertNil(revealed.personID)                      // a reveal NEVER asserts who someone is
        XCTAssertNil(revealed.personName)
        XCTAssertNotEqual(other.editorialReveal, true)       // the overlapping neighbour is untouched
        XCTAssertEqual(other.verdict, .obscure)
        XCTAssertNil(session.lastError)
    }

    /// The reveal survives a reopen — it is persisted to the sidecar timeline, not just held in the session.
    func test_reveal_persistsToThePocket() throws {
        let s = try store()
        let a = track(rect: CGRect(x: 1, y: 1, width: 6, height: 6), verdict: .obscure)
        let (id, faces) = try makeVideoFrame(tracks: [a], in: s)
        let session = try self.session(s)
        XCTAssertTrue(session.setDetectedFaceHidden(false, faceRect: faces[0].rect, faceID: a.id, on: id))

        let reopened = LightTableSession(store: s, obscurer: StripVideoPassthroughObscurer())
        try reopened.load()
        let after = try timeline(of: reopened, id)
        XCTAssertEqual(after.tracks.first?.editorialReveal, true)
        XCTAssertNil(after.tracks.first?.personID)
    }

    // MARK: - fail loud, never a guess

    /// NO TRACK RESOLVES (a legacy sidecar face whose `FaceRecord.id` is nil, or an id from another frame): the
    /// call changes NOTHING and says so. There is deliberately no rect fallback — a nil-id face rect-matching a
    /// track it has nothing to do with would reveal the wrong person, which in this product is the worst
    /// possible outcome.
    func test_noTrackResolves_failsLoud_andChangesNothing() throws {
        let s = try store()
        let a = track(rect: CGRect(x: 2, y: 2, width: 8, height: 8), verdict: .obscure)
        let (id, faces) = try makeVideoFrame(tracks: [a], in: s)
        let session = try self.session(s)

        // A rect that DOES match the only track's poster box, but an id that belongs to nothing.
        XCTAssertFalse(session.setDetectedFaceHidden(false, faceRect: faces[0].rect, faceID: UUID(), on: id))
        XCTAssertNotNil(session.lastError)
        XCTAssertNotEqual(try timeline(of: session, id).tracks.first?.editorialReveal, true)

        session.lastError = nil
        // A legacy face with no id at all — same refusal, same silence on the timeline.
        XCTAssertFalse(session.setDetectedFaceHidden(false, faceRect: faces[0].rect, faceID: nil, on: id))
        XCTAssertNotNil(session.lastError)
        XCTAssertNotEqual(try timeline(of: session, id).tracks.first?.editorialReveal, true)
    }

    /// The video branch must be taken BEFORE the still decrypt, and the message must not talk about a photo.
    /// This is the user-visible half of the defect: the old path threw in `decryptOriginal` and said
    /// "Couldn't open that photo to change the blur" about a video.
    func test_videoBranch_neverEmitsThePhotoWordedDecryptError() throws {
        let s = try store()
        let a = track(rect: CGRect(x: 2, y: 2, width: 8, height: 8), verdict: .obscure)
        let (id, faces) = try makeVideoFrame(tracks: [a], in: s)
        let session = try self.session(s)

        _ = session.setDetectedFaceHidden(false, faceRect: faces[0].rect, faceID: UUID(), on: id)
        XCTAssertFalse(session.lastError?.contains("photo") ?? false,
                       "a clip must never be described as a photo: \(session.lastError ?? "")")
    }

    /// A STILL is untouched by all of this: no timeline, so the rect-matched still path still runs and still
    /// persists. The branch must not have stolen the stills' behaviour.
    func test_stillFrame_stillUsesTheRectMatchedPath() throws {
        let s = try store()
        let rect = CGRect(x: 1, y: 1, width: 4, height: 4)
        let id = try s.putUndecided(original: img(64), render: img(64),
                                    faces: [FaceRecord(rect: rect, isMatch: false, isHidden: false,
                                                       source: "detected", shape: "rect")])
        let session = try self.session(s)
        XCTAssertTrue(session.setDetectedFaceHidden(true, faceRect: rect, on: id))
        XCTAssertTrue(session.visibleFrames.first { $0.id == id }?.faces.first?.isHidden ?? false)
        XCTAssertNil(session.lastError)
    }
}

/// A trivial obscurer so the STILL control test can drive the real persist path without the CoreImage
/// segmentation pipeline. The video branch never reaches an obscurer at all — a clip's re-render is the
/// background `VideoRenderWorker`, not an in-session re-obscure.
private struct StripVideoPassthroughObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
}
