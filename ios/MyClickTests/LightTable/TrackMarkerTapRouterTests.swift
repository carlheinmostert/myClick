import XCTest
import CoreGraphics
@testable import MyClick

/// THE MID-SCRUB IDENTITY TAP. A tap on a face marker while a render movie drives the loupe picture — a Live
/// Photo being scrubbed or played, or an embedded video.
///
/// WHY THESE TESTS CARRY THE WHOLE FIX. A simulator cannot produce a real Live Photo, so the surface this
/// governs is unreachable off-device. `TrackMarkerTapRouter` exists precisely so the decision can be proven
/// here instead: the geometry (which marker is under the finger) is the caller's `onScreenHit`, and everything
/// left is this routing law.
///
/// The defect being locked out: mid-scrub the DRAWN markers are current-frame track boxes, while the still
/// router hit-tests the POSTER's first-observed boxes. Once a subject moves, a tap on a marker the user can see
/// matched nothing, fell through to `PhotoTapRouter`, and with Blur mode ON dropped a stray manual mask on the
/// photo. The second half of the file pins the premise that makes the fix possible at all — that a track box's
/// id and its poster entry's id are THE SAME id.
final class TrackMarkerTapRouterTests: XCTestCase {

    // MARK: - the routing law

    func test_hitWithMatchingStillEntry_identifies() {
        // The ordinary Live Photo case: the tapped track was on the poster frame too, so it has a working-copy
        // entry to teach against. This is the tap that used to fall through and place a stray mask.
        let id = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: id,
                                                identifiableStillFaceIDs: [id],
                                                selectedID: nil,
                                                canOpenFaceMenu: true)
        XCTAssertEqual(action, .identify(id))
    }

    func test_identify_doesNotToggleOffWhenAlreadySelected() {
        // Identify is NOT a toggle. The paused still path opens the menu on every tap on a detected face, and
        // this branch reproduces that outcome — a second tap must not swallow the menu.
        let id = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: id,
                                                identifiableStillFaceIDs: [id],
                                                selectedID: id,
                                                canOpenFaceMenu: true)
        XCTAssertEqual(action, .identify(id))
    }

    func test_hitWithNoStillEntry_butOnTheTimeline_identifies() {
        // INVERTED (G1/A96). This was `test_hitWithNoStillEntry_selectsAndOpensNothing`, and its rationale —
        // "there is no still entry to name them against" — was the expired A64 premise wearing new clothes: a
        // clip's menu does not name, it REVEALS, whole-track, by track id, and a track first observed mid-clip
        // (someone who walks in after the shutter fired) has exactly that id. The old `.select` answer was the
        // second of the two dead gates in the device symptom: an invisible highlight on a marker the user could
        // see, on a menu that would have worked.
        let walkedIn = UUID()
        let onPoster = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: walkedIn,
                                                identifiableStillFaceIDs: [onPoster],
                                                selectedID: nil,
                                                canOpenFaceMenu: true,
                                                trackIDs: [walkedIn, onPoster])
        XCTAssertEqual(action, .identify(walkedIn))
    }

    func test_hitOnTheTimeline_tappedAgain_stillIdentifies() {
        // INVERTED (G1/A96). This was `test_hitWithNoStillEntry_tappedAgain_deselects` — the toggle semantics
        // belonged to the select-only highlight, and the highlight is gone for a timeline track. Identify is
        // NOT a toggle (the pin above this section already says so for the still term): a second tap re-opens
        // the menu, exactly as the paused still path re-opens it on every tap on a detected face.
        let walkedIn = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: walkedIn,
                                                identifiableStillFaceIDs: [],
                                                selectedID: walkedIn,
                                                canOpenFaceMenu: true,
                                                trackIDs: [walkedIn])
        XCTAssertEqual(action, .identify(walkedIn))
    }

    func test_clipWithAMenuBehindIt_opensIt_eventhoughNoStillEverDecrypts() {
        // A64 — THIS TEST USED TO PIN THE OPPOSITE ANSWER, and inverting it is the fix.
        //
        // It was `test_embeddedVideo_neverIdentifies_evenWithMatchingStillEntry`, and its rationale was entirely
        // about TEACHING: "an embedded video's original is a movie, `seed()` leaves it nil, so there is no
        // in-memory still to crop a teach against — select-only, deliberately." That was RIGHT WHEN WRITTEN. At
        // the time the only thing behind this menu was naming someone, naming needed a crop, and a clip has no
        // crop to give. Since A31 a clip's menu carries a real, working action that needs no still at all: the
        // whole-track editorial reveal. So the premise expired, and the pin outlived it.
        //
        // What it cost while it stood: the caller passed `editable` for this parameter, every tap on a clip's
        // face marker resolved to `.select`, and `MarkerShape` draws a DETECTED face identically selected or
        // not — so the tap did nothing observable. "Nothing happens when I tap the face" (A-T73, build 2358).
        //
        // The parameter now asks about the MEDIA's menu (`StripFaceMenuOffer.offersAnyAction`), not about the
        // decrypt, so a clip with tracks answers true here even though its original never decrypts.
        let id = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: id,
                                                identifiableStillFaceIDs: [id],
                                                selectedID: nil,
                                                canOpenFaceMenu: true)
        XCTAssertEqual(action, .identify(id))
    }

    func test_mediaWithNoMenuBehindIt_staysSelectOnly() {
        // The case that legitimately survives: a frame whose menu has nothing in it at all — a legacy clip with
        // no track timeline (`.clipWithoutTracks`), which can neither name nor reveal. Opening a menu there
        // would show a title, a message and Cancel over a face the user just tapped expecting an action.
        //
        // This is what stops the fix from being "always identify". The distinction it guards is the one the old
        // test got wrong: NOT "can we crop a still?" but "is there anything behind the menu?". The hit rides in
        // BOTH admitting sets (still and track) on purpose: with the G1 `trackIDs` term in the router, a pin
        // that left `trackIDs` empty would no longer prove the OFFER gate withholds — it would pass even if the
        // gate were deleted, because the track term alone... would admit. Both terms open; the gate still says no.
        let id = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: id,
                                                identifiableStillFaceIDs: [id],
                                                selectedID: nil,
                                                canOpenFaceMenu: false,
                                                trackIDs: [id])
        XCTAssertEqual(action, .select(id))
    }

    func test_erasedStillEntry_onTheTimeline_stillOpensTheWholeTrackMenu() {
        // INVERTED (G1/A96). This was `test_erasedFaceExcludedByCaller_fallsToSelectNotADeadMenu`. The caller's
        // `isRemoved` filter still stands — but it governs the STILLS term only, and that is now a decision
        // recorded at the filter itself: a video track has no `isRemoved` concept on this path (person removal
        // is stills-only), so a hit the timeline resolves opens the whole-track menu regardless. The menu that
        // opens acts on the TIMELINE, not on the inpainted hole, and its wording comes from the whole-track
        // mint — never from the erased poster entry, which the shared seam refuses on its own `isRemoved`
        // check. The still-set collision is theoretical today (no video frame carries an erased face); the pin
        // records which term wins if it ever stops being theoretical.
        let erased = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: erased,
                                                identifiableStillFaceIDs: [],   // erased id filtered out
                                                selectedID: nil,
                                                canOpenFaceMenu: true,
                                                trackIDs: [erased])
        XCTAssertEqual(action, .identify(erased))
    }

    func test_emptyPicture_withSelection_deselects() {
        let action = TrackMarkerTapRouter.route(hitTrackID: nil,
                                                identifiableStillFaceIDs: [UUID()],
                                                selectedID: UUID(),
                                                canOpenFaceMenu: true)
        XCTAssertEqual(action, .deselect)
    }

    func test_emptyPicture_withNoSelection_isNone() {
        let action = TrackMarkerTapRouter.route(hitTrackID: nil,
                                                identifiableStillFaceIDs: [UUID()],
                                                selectedID: nil,
                                                canOpenFaceMenu: true)
        XCTAssertEqual(action, TrackMarkerTapRouter.Action.none)
    }

    func test_everyCombination_staysInsideTheRouter_andNeverPlacesAMask() {
        // THE REGRESSION THIS FIX IS ABOUT. No input may resolve to "add a mask" — the enum has no such case,
        // and no path returns to the caller undecided. Walk the whole matrix and prove every tap ends here.
        // The matrix gained the `trackIDs` axis with the G1/A96 term, and the identify invariant widened with
        // it: under the finger, offer open, and in EITHER admitting set — still entry or timeline track.
        let onPoster = UUID(), walkedIn = UUID()
        for hit in [Optional(onPoster), Optional(walkedIn), nil] {
            for still in [Set<UUID>(), Set([onPoster])] {
                for trackIDs in [Set<UUID>(), Set([walkedIn]), Set([onPoster, walkedIn])] {
                    for selected in [Optional(onPoster), Optional(walkedIn), nil] {
                        for canOpenFaceMenu in [true, false] {
                            let action = TrackMarkerTapRouter.route(hitTrackID: hit,
                                                                    identifiableStillFaceIDs: still,
                                                                    selectedID: selected,
                                                                    canOpenFaceMenu: canOpenFaceMenu,
                                                                    trackIDs: trackIDs)
                            switch action {
                            case .identify(let id):
                                // Only ever for a face that is under the finger AND in an admitting set,
                                // with the offer gate open — two gates in series, both proven open here.
                                XCTAssertTrue(canOpenFaceMenu)
                                XCTAssertEqual(id, hit)
                                XCTAssertTrue(still.contains(id) || trackIDs.contains(id))
                            case .select(let id):
                                XCTAssertEqual(id, hit)
                                XCTAssertNotEqual(id, selected)   // a re-tap deselects instead
                            case .deselect:
                                XCTAssertTrue(hit == nil ? selected != nil : hit == selected)
                            case .none:
                                XCTAssertNil(hit)
                                XCTAssertNil(selected)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - A64: which copy of the tapped face the menu's wording is read from

    private func face(_ id: UUID, hidden: Bool) -> ReviewFace {
        ReviewFace(rect: CGRect(x: 0, y: 0, width: 10, height: 10), isMatch: false, isHidden: hidden,
                   source: .detected, id: id)
    }

    /// THE DEFECT, PINNED. The loupe seeds `editFaces` once; a clip's reveal rewrites the SESSION's faces. Read
    /// the seeded copy and the toggle keeps offering "Show them in this clip" about someone already showing.
    /// The live set must win.
    func test_liveFaceBeatsTheSeededWorkingCopy() {
        let id = UUID()
        let resolved = LoupeFaceMenuTarget.resolve(id: id,
                                                   drawn: nil,
                                                   live: [face(id, hidden: false)],   // revealed by the session
                                                   working: [face(id, hidden: true)]) // stale seed
        XCTAssertEqual(resolved?.isHidden, false)
        XCTAssertEqual(StripFaceMenuOffer.clip.toggleLabel(isHidden: resolved?.isHidden ?? true),
                       "Blur them again", "the wording the user must see on the second tap")
    }

    /// INVERTED (G1/A96). This pinned "drawn outranks everything", borrowing what-you-see-is-what-you-act-on
    /// from the identity branch — but the menu is a WHOLE-PERSON question, and the drawn box is a per-frame
    /// projection whose `isHidden` carries the frame's `associationAmbiguous` term: on an unsure frame it
    /// reads hidden about someone already revealed and the verb inverts. The LIVE poster set is the
    /// whole-person answer the STRIP words this same menu from (restated by `refreshedPosterFaces` on every
    /// reveal), so it wins, and the two surfaces read one law. The drawn rung survives BELOW it, for the
    /// track with no poster entry — where it delegates to the shared whole-track mint (pinned in
    /// `StripFaceMenuOnClipsTests`) rather than answering from the frame box.
    func test_theLivePosterSet_outranksTheDrawnBox_whileAMovieDrivesThePicture() {
        let id = UUID()
        let resolved = LoupeFaceMenuTarget.resolve(id: id,
                                                   drawn: [face(id, hidden: false)],
                                                   live: [face(id, hidden: true)],
                                                   working: [face(id, hidden: false)])
        XCTAssertEqual(resolved?.isHidden, true)
    }

    /// A STILL passes nil for both live sources — nothing edits its faces behind the loupe's back — so the
    /// working copy is the answer, exactly as before. This half must not regress: the loupe OWNS a still's edits
    /// and `toggleDetected` mutates that copy in memory, so preferring anything else would show a stale label in
    /// the other direction.
    func test_aStillStillReadsItsWorkingCopy() {
        let id = UUID()
        let resolved = LoupeFaceMenuTarget.resolve(id: id, drawn: nil, live: nil,
                                                   working: [face(id, hidden: false)])
        XCTAssertEqual(resolved?.isHidden, false)
        XCTAssertEqual(StripFaceMenuOffer.photo.toggleLabel(isHidden: resolved?.isHidden ?? true), "Blur")
    }

    /// A live source that does not carry the tapped id falls THROUGH rather than resolving to nil. That is the
    /// legacy-sidecar shape: `FaceRecord.id` is optional and `FaceBridge.face` mints a fresh one, so a mapped
    /// live set can genuinely miss. Dropping to nil there would blank the menu's wording on a frame whose
    /// working copy has the answer.
    func test_aLiveSetThatMissesTheID_fallsThroughToTheWorkingCopy() {
        let id = UUID()
        let resolved = LoupeFaceMenuTarget.resolve(id: id,
                                                   drawn: [face(UUID(), hidden: false)],
                                                   live: [face(UUID(), hidden: false)],
                                                   working: [face(id, hidden: true)])
        XCTAssertEqual(resolved?.isHidden, true)
    }

    func test_noOpenMenu_resolvesToNothing() {
        XCTAssertNil(LoupeFaceMenuTarget.resolve(id: nil, drawn: nil, live: nil,
                                                 working: [face(UUID(), hidden: true)]))
    }

    // MARK: - the premise: a track box and its poster entry share ONE id

    /// The merged code declined to route track ids into the still surface on the stated grounds that the lookup
    /// "finds nothing". That was wrong, and the whole fix rests on it being wrong: `posterFaces` is literally
    /// `faces(onFrame: firstObserved)`, and both mint `FaceRecord(id: track.id)`. If that ever stops being true
    /// the identity branch silently degrades to select-only, so it is pinned here rather than assumed.
    private func observation(frame: Int, rect: CGRect) -> VideoTrackObservation {
        VideoTrackObservation(frameIndex: frame, rect: rect, isMatch: true, similarity: 0.8,
                              personID: nil, personName: nil, associationAmbiguous: false)
    }

    func test_posterFaceAndMidClipFace_ofTheSameTrack_shareOneID() {
        // One track, present on frame 0 and still present at frame 60 — having MOVED a long way. The rects
        // disagree (that is the defect); the ids must not.
        let trackID = UUID()
        let track = VideoTrack(id: trackID,
                               observations: [observation(frame: 0, rect: CGRect(x: 10, y: 10, width: 50, height: 50)),
                                              observation(frame: 60, rect: CGRect(x: 400, y: 300, width: 50, height: 50))],
                               personID: nil, personName: nil, verdict: .obscure)
        let timeline = VideoTrackTimeline(tracks: [track])
        let size = CGSize(width: 1000, height: 800)

        let poster = timeline.posterFaces(nativeSize: size, transform: .identity)
        let midClip = timeline.faces(onFrame: 60, nativeSize: size, transform: .identity)

        XCTAssertEqual(poster.map(\.id), [trackID])
        XCTAssertEqual(midClip.map(\.id), [trackID])
        // And the rects genuinely differ — otherwise this test would pass for the wrong reason (a still
        // subject would make the old `editFaces` hit-test work by accident).
        XCTAssertNotEqual(poster[0].rect, midClip[0].rect)
    }

    func test_trackFirstObservedMidClip_hasNoPosterEntry_andIdentifiesByItsTrackID() {
        // ROUTING HALF INVERTED (G1/A96). The premise stands untouched — the poster frame is the earliest
        // observation ACROSS ALL TRACKS, so a later arrival is simply absent from it, and that is exactly the
        // device symptom's shape: a two-person clip where the second person walks in mid-clip. What flipped is
        // what the absence COSTS. It used to cost the menu (`.select`, the invisible highlight). Now the
        // arrival's own track id — which `faces(onFrame:)` mints straight onto the drawn box — rides the
        // router's `trackIDs` term to the SAME `.identify` the poster track gets, because the whole-track
        // reveal resolves by that id and never needed a poster entry.
        let early = UUID(), late = UUID()
        let timeline = VideoTrackTimeline(tracks: [
            VideoTrack(id: early,
                       observations: [observation(frame: 0, rect: CGRect(x: 10, y: 10, width: 40, height: 40))],
                       personID: nil, personName: nil, verdict: .obscure),
            VideoTrack(id: late,
                       observations: [observation(frame: 45, rect: CGRect(x: 200, y: 90, width: 40, height: 40))],
                       personID: nil, personName: nil, verdict: .obscure)
        ])
        let size = CGSize(width: 1000, height: 800)

        // `compactMap`, not `map`: `FaceRecord.id` is OPTIONAL (nil in legacy sidecars written before the field
        // existed), which is exactly what the still set is keyed on downstream.
        let posterIDs = Set(timeline.posterFaces(nativeSize: size, transform: .identity).compactMap(\.id))
        XCTAssertEqual(posterIDs, [early])
        XCTAssertFalse(posterIDs.contains(late))

        // The caller's second term is the timeline's own track ids — both tracks, poster entry or not.
        let trackIDs = Set(timeline.tracks.map(\.id))

        // Tapping the late arrival mid-clip now opens the whole-track menu on its bare track id.
        let midClipIDs = Set(timeline.faces(onFrame: 45, nativeSize: size, transform: .identity).compactMap(\.id))
        XCTAssertEqual(midClipIDs, [late])
        XCTAssertEqual(TrackMarkerTapRouter.route(hitTrackID: late,
                                                  identifiableStillFaceIDs: posterIDs,
                                                  selectedID: nil,
                                                  canOpenFaceMenu: true,
                                                  trackIDs: trackIDs),
                       .identify(late))
        // And the track that WAS on the poster resolves to the identity menu from the very same frame.
        XCTAssertEqual(TrackMarkerTapRouter.route(hitTrackID: early,
                                                  identifiableStillFaceIDs: posterIDs,
                                                  selectedID: nil,
                                                  canOpenFaceMenu: true,
                                                  trackIDs: trackIDs),
                       .identify(early))
    }

    func test_legacySidecarWithNoPersistedIDs_gainsTheWorkingMenu_neverAStrayMask() {
        // INVERTED (G1/A96). `FaceRecord.id` is optional so sidecars written before the field decode cleanly,
        // and `FaceBridge.face` mints a FRESH UUID for a nil one — a legacy frame's `editFaces` ids are
        // unrelated to its track ids, so the STILLS term can never match. The old pin accepted select-only as
        // the safe degradation; the track term makes that a false economy: the hit IS a live track id, the
        // whole-track menu resolves by it, and there was never a discriminator at the router between "legacy
        // sidecar" and "mid-clip arrival" anyway. So a clip that old now gains a WORKING menu instead of a
        // dead highlight. The half that must never move stays: no input falls through to the still router,
        // where the stray mask came from — the matrix above proves it for every combination.
        let trackID = UUID()
        let freshlyMintedLegacyID = UUID()   // what `FaceBridge` substitutes for a nil persisted id
        let action = TrackMarkerTapRouter.route(hitTrackID: trackID,
                                                identifiableStillFaceIDs: [freshlyMintedLegacyID],
                                                selectedID: nil,
                                                canOpenFaceMenu: true,
                                                trackIDs: [trackID])
        XCTAssertEqual(action, .identify(trackID))
    }
}
