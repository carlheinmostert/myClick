import XCTest
import CoreGraphics
@testable import MyClick

/// THE "Who is this?" MENU ON A CLIP (A35, widened by A64) — what it offers, and what the session allows.
///
/// IT IS NO LONGER ONLY THE STRIP'S. Since A64 the LOUPE draws its menu from the same `StripFaceMenuOffer`, and
/// its track-marker router asks the same value whether a face tap opens anything at all. The two presenters stay
/// separate — each closes over its own private state — so this suite is where the shared rule is pinned, and the
/// A64 section below covers what the loupe added: the derived `offersAnyAction`, the Live Photo withdrawal, and
/// the stale toggle label.
///
/// THE DEFECT. Tapping a roster name on a clip ran `identifyDetectedFace`, which decrypts a STILL original a
/// video does not have (`originalBlob` is a phantom name for a video item — `putRenderingVideo` never writes it),
/// so it threw and the user read "Couldn't open that photo to identify that face." about a video. Naming a person
/// in a clip is separate, unbuilt work, so the names are no longer offered there at all: a visibly broken control
/// is worse than not offering one.
///
/// WHY THIS SUITE IS MOSTLY ABOUT THE **LEGACY** CLIP. Withholding the names is the easy half. The trap is that
/// the menu is assembled from several independent reads — the names, the toggle's presence, the toggle's wording,
/// the message — and a clip is not one thing but two: a clip WITH a Pass-1 track timeline, and a legacy clip
/// without one. Gate the names on one question and word the toggle off another and you get a menu with no names,
/// a message describing an action it no longer offers, and a button that cannot work. So every part of the dialog
/// now reads ONE value, `StripFaceMenuOffer`, derived once from the frame; these tests pin all four reads for all
/// three cases, and pin the session's independent refusals underneath them.
///
/// THE LIVE PHOTO IS THE CASE THAT DISPROVES THE OBVIOUS SHORTCUT. It is a video that DOES have a decryptable
/// still original (`setLivePhotoShutterStill` seals the full-res shutter frame), so any predicate shaped like
/// "would the still path throw?" calls it a photo — and then the identity teach lands on the poster while the
/// movie's timeline, the only thing that decides who is blurred in a clip, ignores it and overwrites the poster
/// faces on the next re-render. A wrong write, not a wrong word. The predicate is the frame's media kind.
@MainActor
final class StripFaceMenuOnClipsTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sfmc-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: - fixtures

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

    private func session(_ s: EncryptedPocketStore) throws -> LightTableSession {
        let session = LightTableSession(store: s, obscurer: StripMenuPassthroughObscurer())
        try session.load()
        return session
    }

    private func frame(_ session: LightTableSession, _ id: UUID) throws -> LightTableFrame {
        try XCTUnwrap(session.visibleFrames.first { $0.id == id })
    }

    private func track(rect: CGRect) -> VideoTrack {
        VideoTrack(id: UUID(),
                   observations: [VideoTrackObservation(frameIndex: 0, rect: rect, isMatch: false,
                                                       similarity: 0, personID: nil, personName: nil,
                                                       associationAmbiguous: false)],
                   personID: nil, personName: nil, verdict: .obscure)
    }

    /// A STILL pocket item with one detected face.
    private func makePhoto(in s: EncryptedPocketStore) throws -> UUID {
        try s.putUndecided(original: img(64), render: img(64),
                           faces: [FaceRecord(rect: CGRect(x: 1, y: 1, width: 4, height: 4),
                                              isMatch: false, isHidden: true,
                                              source: "detected", shape: "rect")])
    }

    /// A rendered VIDEO item carrying a Pass-1 track timeline — the modern clip. Poster faces are minted the
    /// production way (from the timeline), so each carries its track's id.
    private func makeClip(in s: EncryptedPocketStore, isLivePhoto: Bool = false) throws -> UUID {
        let timeline = VideoTrackTimeline(tracks: [track(rect: CGRect(x: 2, y: 2, width: 8, height: 8))])
        let id = try s.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                         placeholderThumbnail: img(), isLivePhoto: isLivePhoto)
        if isLivePhoto { try s.setLivePhotoShutterStill(id: id, shutterStill: img(64)) }
        try s.setVideoRender(id: id, renderMovie: Data(repeating: 2, count: 32), posterRender: img(),
                             faces: timeline.posterFaces(nativeSize: CGSize(width: 16, height: 16),
                                                         transform: .identity),
                             videoTracks: timeline)
        return id
    }

    /// A LEGACY clip: a rendered video item with poster faces but NO track timeline — the shape written before
    /// Pass-1 tracking existed (`setVideoRender` leaves `videoTracks` untouched when passed nil). There is no way
    /// to produce one of these on a current device, which is exactly why it is pinned here.
    private func makeLegacyClip(in s: EncryptedPocketStore, isLivePhoto: Bool = false) throws -> UUID {
        let id = try s.putRenderingVideo(originalMovie: Data(repeating: 1, count: 32),
                                         placeholderThumbnail: img(), isLivePhoto: isLivePhoto)
        if isLivePhoto { try s.setLivePhotoShutterStill(id: id, shutterStill: img(64)) }
        try s.setVideoRender(id: id, renderMovie: Data(repeating: 2, count: 32), posterRender: img(),
                             faces: [FaceRecord(rect: CGRect(x: 2, y: 2, width: 8, height: 8),
                                                isMatch: false, isHidden: true,
                                                source: "detected", shape: "rect")],
                             videoTracks: nil)
        return id
    }

    // MARK: - what the dialog offers, per predicate branch

    /// A PHOTO is untouched by all of this: the roster names, the plain Unblur / Blur wording, and the
    /// identity-first message all stay exactly as they were.
    func test_photo_offersNamesAndThePlainBlurWording() throws {
        let s = try store()
        let id = try makePhoto(in: s)
        let offer = StripFaceMenuOffer.of(try frame(try session(s), id))

        XCTAssertEqual(offer, .photo)
        XCTAssertTrue(offer.offersRosterNames)
        XCTAssertTrue(offer.offersBlurToggle)
        XCTAssertEqual(offer.toggleLabel(isHidden: true), "Unblur")
        XCTAssertEqual(offer.toggleLabel(isHidden: false), "Blur")
        XCTAssertEqual(offer.message(currentName: nil), "Identify this person, or unblur to reveal them.")
        XCTAssertEqual(offer.message(currentName: "mary anne"),
                       "Identified as mary anne. Pick a different name, or blur / unblur.")
    }

    /// A CLIP WITH A TIMELINE offers the reveal and nothing else. No names — naming a person in a clip is not
    /// built — and the toggle keeps the narrow editorial wording the reveal actually delivers.
    func test_clipWithTimeline_offersTheRevealButNoNames() throws {
        let s = try store()
        let id = try makeClip(in: s)
        let offer = StripFaceMenuOffer.of(try frame(try session(s), id))

        XCTAssertEqual(offer, .clip)
        XCTAssertFalse(offer.offersRosterNames, "a roster name on a clip is the broken control this change removes")
        XCTAssertTrue(offer.offersBlurToggle, "the whole-track reveal works and must stay reachable")
        XCTAssertEqual(offer.toggleLabel(isHidden: true), "Show them in this clip")
        XCTAssertEqual(offer.toggleLabel(isHidden: false), "Blur them again")
        XCTAssertTrue(offer.message(currentName: nil).hasPrefix("Showing someone unblurs them in this clip"))
    }

    /// A LEGACY CLIP offers NOTHING — not a name, not the toggle. Its reveal is a whole-TRACK decision and there
    /// are no tracks, so the only honest menu is the reason. The message must therefore carry that reason: an
    /// action-free dialog that also said nothing would just look broken.
    func test_legacyClipWithoutTimeline_offersNothing_andSaysWhy() throws {
        let s = try store()
        let id = try makeLegacyClip(in: s)
        let f = try frame(try session(s), id)
        XCTAssertTrue(f.isVideo)
        XCTAssertNil(f.videoTracks, "the fixture must genuinely have no timeline or this tests nothing")

        let offer = StripFaceMenuOffer.of(f)
        XCTAssertEqual(offer, .clipWithoutTracks)
        XCTAssertFalse(offer.offersRosterNames)
        XCTAssertFalse(offer.offersBlurToggle, "a reveal with no track to act on must not be offered")
        XCTAssertEqual(offer.message(currentName: nil),
                       "This clip was made before myClick could follow people through a video, so there's "
                       + "nothing to change here. Everyone in it stays blurred.")
    }

    /// A LIVE PHOTO WITH A TIMELINE is a CLIP, even though its still original decrypts fine. This is the case a
    /// "would the still path throw?" predicate gets wrong — and getting it wrong here is not a wrong word but a
    /// wrong write: the teach would stamp an identity onto the poster that the movie never honours.
    func test_livePhotoWithTimeline_isAClip_notAPhoto() throws {
        let s = try store()
        let id = try makeClip(in: s, isLivePhoto: true)
        XCTAssertNoThrow(try s.decryptOriginal(id),
                         "a Live Photo's sealed shutter still DOES decrypt — that is the whole trap")

        let offer = StripFaceMenuOffer.of(try frame(try session(s), id))
        XCTAssertEqual(offer, .clip)
        XCTAssertFalse(offer.offersRosterNames)
    }

    /// NO COPY THE MENU CAN SHOW ON A CLIP MAY CALL IT A PHOTO. Checked case-sensitively and deliberately so:
    /// the clip message does say "develop to Photos", which is the name of Apple's app, not a description of the
    /// item the user tapped. The lowercase noun is the one that would be a lie.
    func test_noClipCopyEverCallsTheItemAPhoto() throws {
        for offer in [StripFaceMenuOffer.clip, .clipWithoutTracks] {
            for text in [offer.message(currentName: nil), offer.message(currentName: "mary anne"),
                         offer.toggleLabel(isHidden: true), offer.toggleLabel(isHidden: false)] {
                XCTAssertFalse(text.contains("photo"), "a clip must never be described as a photo: \(text)")
            }
        }
    }

    // MARK: - A64: the LOUPE reads this same offer now

    /// THE PREDICATE A FACE TAP ASKS. `offersAnyAction` is what the loupe's track-marker router is handed, and
    /// the whole A64 defect was handing it the wrong question: it used to receive `editable` — "did the still
    /// original decrypt?" — which on a clip is always NO. Every tap on a clip's face therefore routed to
    /// select-only, and `MarkerShape` draws a DETECTED face identically selected or not, so nothing happened at
    /// all (A-T73).
    ///
    /// Pinned for all three cases rather than just the clip, because the value is DERIVED and a future case that
    /// answered this one way and the buttons another would put the router and the dialog back out of step.
    func test_offersAnyAction_isTrueExactlyWhenTheMenuHasSomethingInIt() throws {
        let s = try store()
        // Seed all three BEFORE loading: the session snapshots the pocket at `load()`, so a fixture written
        // afterwards is simply not in `visibleFrames`.
        let photoID = try makePhoto(in: s)
        let clipID = try makeClip(in: s)
        let legacyID = try makeLegacyClip(in: s)
        let session = try self.session(s)
        let photo = StripFaceMenuOffer.of(try frame(session, photoID))
        let clip = StripFaceMenuOffer.of(try frame(session, clipID))
        let legacy = StripFaceMenuOffer.of(try frame(session, legacyID))

        // Guard against a vacuous pass: the fixtures must genuinely be three different offers.
        XCTAssertEqual([photo, clip, legacy], [.photo, .clip, .clipWithoutTracks])

        XCTAssertTrue(photo.offersAnyAction)
        XCTAssertTrue(clip.offersAnyAction, "a clip's whole-track reveal is a real action and needs no still")
        XCTAssertFalse(legacy.offersAnyAction, "nothing to name, nothing to reveal — opening a menu would lie")

        // And it must stay DERIVED from the two things the dialog actually draws, never re-decided.
        for offer in [photo, clip, legacy] {
            XCTAssertEqual(offer.offersAnyAction, offer.offersRosterNames || offer.offersBlurToggle)
        }
    }

    /// THE WITHDRAWAL CARL APPROVED (A64). The LOUPE used to list roster names on a Live Photo and teach through
    /// `session.identify(faceRect:in:asPersonID:)` — which, unlike the strip's `identifyDetectedFace`, has NO
    /// media guard, so the teach SUCCEEDED and stamped an identity onto the poster that the movie's timeline
    /// ignores and overwrites on the next re-render. Adopting the shared offer withdraws that affordance.
    ///
    /// This is the user-visible half of the change and the reason the help contract moved with it.
    func test_livePhotoInTheLoupe_nolongerOffersRosterNames_butKeepsTheReveal() throws {
        let s = try store()
        let id = try makeClip(in: s, isLivePhoto: true)
        let offer = StripFaceMenuOffer.of(try frame(try session(s), id))

        XCTAssertFalse(offer.offersRosterNames,
                       "the loupe's poster-teach on a Live Photo is withdrawn: it appeared to work and did not")
        XCTAssertTrue(offer.offersBlurToggle, "the reveal still works and must not be withdrawn with it")
        XCTAssertTrue(offer.offersAnyAction, "so the tap must still open the menu, not resolve to a dead select")
    }

    /// THE STALE TOGGLE LABEL. A clip's reveal is a SESSION edit: `showAnywayTrack` rewrites `frames[i].faces`.
    /// The loupe's `editFaces` is seeded ONCE and only re-seeds on a page or an undo pop, so a label read off it
    /// went stale WITHIN one loupe session — reveal a person, tap the same face, and the button still said "Show
    /// them in this clip" about someone already showing.
    ///
    /// Pinned at the seam the label is computed from: the session's own post-reveal face state, fed to
    /// `toggleLabel`. That is exactly what the view now reads (`whoIsThisFace` consults the live sources before
    /// the working copy), so this catches the class without needing the SwiftUI body.
    func test_afterAReveal_theLiveFaceWordsTheToggleAsBlurAgain() throws {
        let s = try store()
        let id = try makeClip(in: s)
        let session = try self.session(s)
        let before = try XCTUnwrap(try frame(session, id).faces.first)
        XCTAssertTrue(before.isHidden, "the fixture must start blurred or the flip below proves nothing")

        let offer = StripFaceMenuOffer.of(try frame(session, id))
        XCTAssertEqual(offer.toggleLabel(isHidden: before.isHidden), "Show them in this clip")

        XCTAssertTrue(session.setDetectedFaceHidden(false, faceRect: before.rect, faceID: before.id, on: id),
                      "the whole-track reveal must actually land, or the staleness below is untested")

        let after = try XCTUnwrap(try frame(session, id).faces.first)
        XCTAssertFalse(after.isHidden, "the SESSION's copy moved — this is the state the loupe must now read")
        XCTAssertEqual(offer.toggleLabel(isHidden: after.isHidden), "Blur them again")
        // The defect, stated: reading the SEEDED value instead still says the old thing.
        XCTAssertEqual(offer.toggleLabel(isHidden: before.isHidden), "Show them in this clip",
                       "which is what a label read off the once-seeded editFaces would keep saying")
    }

    // MARK: - the session refuses independently (defence in depth)

    /// IDENTIFY ON A PLAIN CLIP refuses BEFORE the still decrypt, so the photo-worded decrypt error can never be
    /// emitted for a video. This is the original defect, pinned at the session: nothing offers this path now, but
    /// an unreachable path that would emit photo-worded copy for a clip is how the same bug comes back.
    func test_identifyOnClip_refusesLoudly_withNoPhotoWording() throws {
        let s = try store()
        let id = try makeClip(in: s)
        let session = try self.session(s)

        let outcome = session.identifyDetectedFace(faceRect: try frame(session, id).faces[0].rect,
                                                   on: id, asPersonID: UUID())
        XCTAssertEqual(outcome, .noop)
        XCTAssertEqual(session.lastError,
                       "Naming someone in a clip isn't something myClick can do yet. Nothing was changed.")
    }

    /// IDENTIFY ON A LIVE PHOTO refuses the same way. Without the media-kind guard this one does NOT throw — it
    /// succeeds at exactly the wrong thing — so a decrypt-shaped guard would leave it wide open.
    func test_identifyOnLivePhoto_refusesLoudly_eventhoughTheStillDecrypts() throws {
        let s = try store()
        let id = try makeClip(in: s, isLivePhoto: true)
        let session = try self.session(s)

        let outcome = session.identifyDetectedFace(faceRect: try frame(session, id).faces[0].rect,
                                                   on: id, asPersonID: UUID())
        XCTAssertEqual(outcome, .noop)
        XCTAssertEqual(session.lastError,
                       "Naming someone in a clip isn't something myClick can do yet. Nothing was changed.")
    }

    /// IDENTIFY ON A LEGACY CLIP refuses too — the guard asks the media kind, not the timeline, so a clip with no
    /// tracks is still a clip.
    func test_identifyOnLegacyClip_refusesLoudly() throws {
        let s = try store()
        let id = try makeLegacyClip(in: s)
        let session = try self.session(s)

        XCTAssertEqual(session.identifyDetectedFace(faceRect: try frame(session, id).faces[0].rect,
                                                    on: id, asPersonID: UUID()), .noop)
        XCTAssertFalse(session.lastError?.contains("photo") ?? false,
                       "a clip must never be described as a photo: \(session.lastError ?? "")")
    }

    /// THE BLUR TOGGLE ON A LEGACY CLIP refuses OUT LOUD and changes nothing. It used to fall through to the
    /// still path (photo-worded error on a plain clip; a poster-only write the movie ignores on a legacy Live
    /// Photo), and before that it returned false in silence. The strip no longer offers the toggle here at all —
    /// this pins the floor underneath that.
    func test_blurToggleOnLegacyClip_refusesLoudly_withNoPhotoWording() throws {
        let s = try store()
        let id = try makeLegacyClip(in: s)
        let session = try self.session(s)

        XCTAssertFalse(session.setDetectedFaceHidden(false, faceRect: try frame(session, id).faces[0].rect,
                                                     faceID: try frame(session, id).faces[0].id, on: id))
        XCTAssertEqual(session.lastError,
                       "This clip was made before myClick could follow people through a video, "
                       + "so nothing was changed.")
    }

    /// A LEGACY LIVE PHOTO is the one the still path would have SUCCEEDED on, writing a poster-only blur change
    /// the movie never honours. It must refuse, and the frame's faces must be untouched.
    func test_blurToggleOnLegacyLivePhoto_refuses_andWritesNothing() throws {
        let s = try store()
        let id = try makeLegacyClip(in: s, isLivePhoto: true)
        let session = try self.session(s)
        let before = try frame(session, id).faces

        XCTAssertFalse(session.setDetectedFaceHidden(false, faceRect: before[0].rect,
                                                     faceID: before[0].id, on: id))
        XCTAssertFalse(session.lastError?.contains("photo") ?? false,
                       "a clip must never be described as a photo: \(session.lastError ?? "")")
        XCTAssertEqual(try frame(session, id).faces.map(\.isHidden), before.map(\.isHidden),
                       "the still path must not have written a poster-only blur change")
    }

    // MARK: - G1/A96: the NO-POSTER track is worded from its whole-clip state, on BOTH surfaces

    /// A two-track timeline shaped like the device symptom: one person on the poster frame, one who walks in
    /// mid-clip and is absent from it. Every test below words a menu for the LATE track.
    private func walkInTimeline(earlyID: UUID, lateID: UUID,
                                lateVerdict: VideoTrackVerdict = .obscure) -> VideoTrackTimeline {
        VideoTrackTimeline(tracks: [
            VideoTrack(id: earlyID,
                       observations: [VideoTrackObservation(frameIndex: 0,
                                                            rect: CGRect(x: 1, y: 1, width: 4, height: 4),
                                                            isMatch: false, similarity: 0, personID: nil,
                                                            personName: nil, associationAmbiguous: false)],
                       personID: nil, personName: nil, verdict: .obscure),
            VideoTrack(id: lateID,
                       observations: [VideoTrackObservation(frameIndex: 45,
                                                            rect: CGRect(x: 8, y: 6, width: 4, height: 4),
                                                            isMatch: false, similarity: 0, personID: nil,
                                                            personName: nil, associationAmbiguous: false)],
                       personID: nil, personName: nil, verdict: lateVerdict)
        ])
    }
    private static let movieSize = CGSize(width: 16, height: 16)

    /// The distinguishing fixture: a KEPT no-poster track whose only observation is association-ambiguous, so
    /// the per-frame drawn hit reads HIDDEN while the whole-clip answer is SHOWING. Any resolver that answers
    /// from the frame box instead of the mint fails against this.
    private func ambiguousKeepWalkIn(earlyID: UUID, lateID: UUID) -> VideoTrackTimeline {
        var timeline = walkInTimeline(earlyID: earlyID, lateID: lateID, lateVerdict: .keep)
        timeline.tracks = timeline.tracks.map { track in
            guard track.id == lateID else { return track }
            var late = track
            late.observations = [VideoTrackObservation(frameIndex: 45,
                                                       rect: CGRect(x: 8, y: 6, width: 4, height: 4),
                                                       isMatch: true, similarity: 0.8, personID: nil,
                                                       personName: nil, associationAmbiguous: true)]
            return late
        }
        return timeline
    }

    /// THE STRIP'S HALF. A mid-clip arrival's drawn hit used to fall back to ITSELF — the per-frame box — and
    /// the menu was worded from one frame's state. With the timeline handed to the seam, the no-poster case is
    /// MINTED from the track's whole-clip state instead: an obscured track reads hidden whatever single frame
    /// the finger happened to land on, and after a whole-track reveal the same tap reads showing — the verb the
    /// timeline (the thing the toggle actually rewrites) agrees with.
    func test_stripSeam_wordsANoPosterTrackFromItsWholeClipState() throws {
        let early = UUID(), late = UUID()
        let timeline = walkInTimeline(earlyID: early, lateID: late)
        let poster = timeline.posterFaces(nativeSize: Self.movieSize, transform: .identity)
        XCTAssertFalse(poster.contains { $0.id == late }, "the fixture's late track must miss the poster")
        let hit = try XCTUnwrap(timeline.faces(onFrame: 45, nativeSize: Self.movieSize,
                                               transform: .identity).first { $0.id == late })

        let resolved = StripFaceMenuState.resolve(hit: hit, posterFaces: poster, timeline: timeline)
        XCTAssertEqual(resolved.id, late)
        XCTAssertEqual(resolved.isHidden, true)
        XCTAssertEqual(StripFaceMenuOffer.clip.toggleLabel(isHidden: resolved.isHidden),
                       "Show them in this clip")

        // Reveal the whole track (the real session op) and the SAME tap words the other verb.
        let revealed = timeline.applyingEditorialReveal(trackID: late)
        let afterHit = try XCTUnwrap(revealed.faces(onFrame: 45, nativeSize: Self.movieSize,
                                                    transform: .identity).first { $0.id == late })
        let after = StripFaceMenuState.resolve(
            hit: afterHit,
            posterFaces: revealed.posterFaces(nativeSize: Self.movieSize, transform: .identity),
            timeline: revealed)
        XCTAssertEqual(after.isHidden, false)
        XCTAssertEqual(StripFaceMenuOffer.clip.toggleLabel(isHidden: after.isHidden), "Blur them again")
        XCTAssertNil(after.name, "an editorial reveal asserts no identity — the mint must not invent one")
        XCTAssertNil(after.personID)
    }

    /// THE LOUPE'S HALF, through its own ladder — live misses (no poster entry), the drawn rung DELEGATES to
    /// the same seam, and both surfaces speak one answer. The ambiguous-keep fixture is what makes this a real
    /// pin: the drawn hit itself reads HIDDEN, so a ladder that returned the drawn record (the pre-G1 shape)
    /// fails here, and only the whole-track mint answers SHOWING.
    func test_loupeLadder_delegatesTheNoPosterTrackToTheSameSeam() throws {
        let early = UUID(), late = UUID()
        let timeline = ambiguousKeepWalkIn(earlyID: early, lateID: late)
        let live = timeline.posterFaces(nativeSize: Self.movieSize, transform: .identity).map(FaceBridge.face)
        let drawn = timeline.faces(onFrame: 45, nativeSize: Self.movieSize,
                                   transform: .identity).map(FaceBridge.face)
        XCTAssertEqual(drawn.first { $0.id == late }?.isHidden, true,
                       "the drawn hit must read hidden, or this cannot tell the mint from the hit")
        XCTAssertFalse(live.contains { $0.id == late }, "the fixture's late track must miss the poster")

        let resolved = LoupeFaceMenuTarget.resolve(id: late, drawn: drawn, live: live,
                                                   working: live, timeline: timeline)
        XCTAssertEqual(resolved?.id, late)
        XCTAssertEqual(resolved?.isHidden, false,
                       "the loupe must word the menu from the whole-clip state, not the frame under the finger")
        XCTAssertEqual(StripFaceMenuOffer.clip.toggleLabel(isHidden: resolved?.isHidden ?? true),
                       "Blur them again")

        // And the strip, given the same timeline, says the same thing — one law, one seam.
        let stripHit = try XCTUnwrap(timeline.faces(onFrame: 45, nativeSize: Self.movieSize,
                                                    transform: .identity).first { $0.id == late })
        let strip = StripFaceMenuState.resolve(
            hit: stripHit,
            posterFaces: timeline.posterFaces(nativeSize: Self.movieSize, transform: .identity),
            timeline: timeline)
        XCTAssertEqual(strip.isHidden, resolved?.isHidden)
    }

    /// THE MINT IS WHOLE-CLIP, NOT PER-FRAME — the reason it exists. A KEPT track that walks in mid-clip can
    /// read HIDDEN on the very frame under the finger (`shouldObscure`'s per-frame `associationAmbiguous`
    /// term). The drawn hit says hidden; the whole-track answer says showing; the menu must say showing, or it
    /// offers to show someone already shown — the exact strip defect (`StripFaceMenuState`'s type note) arriving
    /// on the no-poster path. NOTE the honest residual stays where it was: a POSTER-PRESENT kept track whose
    /// poster-frame observation is ambiguous still reads hidden from its poster entry, on both surfaces —
    /// pre-existing, shared, and deliberately not papered over here.
    func test_mint_readsTheWholeClip_notTheAmbiguousFrameUnderTheFinger() throws {
        let early = UUID(), late = UUID()
        let timeline = ambiguousKeepWalkIn(earlyID: early, lateID: late)

        let hit = try XCTUnwrap(timeline.faces(onFrame: 45, nativeSize: Self.movieSize,
                                               transform: .identity).first { $0.id == late })
        XCTAssertEqual(hit.isHidden, true, "the fixture frame must be ambiguous or this proves nothing")

        let resolved = StripFaceMenuState.resolve(
            hit: hit,
            posterFaces: timeline.posterFaces(nativeSize: Self.movieSize, transform: .identity),
            timeline: timeline)
        XCTAssertEqual(resolved.isHidden, false, "kept whole-clip; one unsure frame must not invert the verb")
    }

    /// THE HONEST FALLBACKS SURVIVE THE EXTENSION. A timeline that cannot resolve the id (a legacy clip has
    /// none at all) leaves both surfaces exactly where they were: the strip falls back to the hit, the loupe's
    /// drawn rung answers for itself.
    func test_seamWithoutAResolvableTrack_fallsBackAsBefore() {
        let orphan = FaceRecord(id: UUID(), rect: CGRect(x: 8, y: 6, width: 4, height: 4),
                                isMatch: false, isHidden: true, source: "detected", shape: "rect")
        let resolved = StripFaceMenuState.resolve(hit: orphan, posterFaces: [],
                                                  timeline: VideoTrackTimeline(tracks: []))
        XCTAssertEqual(resolved.id, orphan.id)
        XCTAssertEqual(resolved.rect, orphan.rect)
    }

    /// THE TWO HALVES AGREE. What the menu offers and what the session allows are decided independently — that
    /// is the point of the defence in depth — so this pins them to the same answer for the case where they most
    /// recently disagreed.
    func test_offerAndSessionAgree_onTheLegacyClip() throws {
        let s = try store()
        let id = try makeLegacyClip(in: s)
        let session = try self.session(s)
        let f = try frame(session, id)

        XCTAssertFalse(StripFaceMenuOffer.of(f).offersBlurToggle)
        XCTAssertFalse(session.setDetectedFaceHidden(false, faceRect: f.faces[0].rect,
                                                     faceID: f.faces[0].id, on: id))
        XCTAssertFalse(StripFaceMenuOffer.of(f).offersRosterNames)
        XCTAssertEqual(session.identifyDetectedFace(faceRect: f.faces[0].rect, on: id, asPersonID: UUID()), .noop)
    }
}

/// A trivial obscurer so the STILL fixtures can exist without the CoreImage segmentation pipeline. No test here
/// reaches a re-obscure: every clip case refuses before one, and the photo case only reads the offer.
private struct StripMenuPassthroughObscurer: ImageObscuring {
    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
}
