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
                                                canIdentify: true)
        XCTAssertEqual(action, .identify(id))
    }

    func test_identify_doesNotToggleOffWhenAlreadySelected() {
        // Identify is NOT a toggle. The paused still path opens the menu on every tap on a detected face, and
        // this branch reproduces that outcome — a second tap must not swallow the menu.
        let id = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: id,
                                                identifiableStillFaceIDs: [id],
                                                selectedID: id,
                                                canIdentify: true)
        XCTAssertEqual(action, .identify(id))
    }

    func test_hitWithNoStillEntry_selectsAndOpensNothing() {
        // A track FIRST OBSERVED MID-CLIP — someone who walks in after the shutter fired. They are in the movie
        // and absent from the kept photo, so there is no still entry to name them against. Highlight, no menu.
        // Not `.none`: a tap that did nothing visible is indistinguishable from a broken one.
        let walkedIn = UUID()
        let onPoster = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: walkedIn,
                                                identifiableStillFaceIDs: [onPoster],
                                                selectedID: nil,
                                                canIdentify: true)
        XCTAssertEqual(action, .select(walkedIn))
    }

    func test_hitWithNoStillEntry_tappedAgain_deselects() {
        // Select-only keeps toggle semantics, so the highlight can be dismissed the way it was raised.
        let walkedIn = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: walkedIn,
                                                identifiableStillFaceIDs: [],
                                                selectedID: walkedIn,
                                                canIdentify: true)
        XCTAssertEqual(action, .deselect)
    }

    func test_embeddedVideo_neverIdentifies_evenWithMatchingStillEntry() {
        // An embedded video's original is a movie: `seed()` leaves it nil, so there is no in-memory still to
        // crop a teach against. Select-only, deliberately — unchanged by this fix.
        let id = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: id,
                                                identifiableStillFaceIDs: [id],
                                                selectedID: nil,
                                                canIdentify: false)
        XCTAssertEqual(action, .select(id))
    }

    func test_erasedFaceExcludedByCaller_fallsToSelectNotADeadMenu() {
        // The caller filters `isRemoved` entries out of the still set: their rect marks an inpainted hole, and
        // `tapDetected` would drop the menu on its own guard — a silently dead tap. Excluded, it highlights.
        let erased = UUID()
        let action = TrackMarkerTapRouter.route(hitTrackID: erased,
                                                identifiableStillFaceIDs: [],   // erased id filtered out
                                                selectedID: nil,
                                                canIdentify: true)
        XCTAssertEqual(action, .select(erased))
    }

    func test_emptyPicture_withSelection_deselects() {
        let action = TrackMarkerTapRouter.route(hitTrackID: nil,
                                                identifiableStillFaceIDs: [UUID()],
                                                selectedID: UUID(),
                                                canIdentify: true)
        XCTAssertEqual(action, .deselect)
    }

    func test_emptyPicture_withNoSelection_isNone() {
        let action = TrackMarkerTapRouter.route(hitTrackID: nil,
                                                identifiableStillFaceIDs: [UUID()],
                                                selectedID: nil,
                                                canIdentify: true)
        XCTAssertEqual(action, TrackMarkerTapRouter.Action.none)
    }

    func test_everyCombination_staysInsideTheRouter_andNeverPlacesAMask() {
        // THE REGRESSION THIS FIX IS ABOUT. No input may resolve to "add a mask" — the enum has no such case,
        // and no path returns to the caller undecided. Walk the whole matrix and prove every tap ends here.
        let onPoster = UUID(), walkedIn = UUID()
        for hit in [Optional(onPoster), Optional(walkedIn), nil] {
            for still in [Set<UUID>(), Set([onPoster])] {
                for selected in [Optional(onPoster), Optional(walkedIn), nil] {
                    for canIdentify in [true, false] {
                        let action = TrackMarkerTapRouter.route(hitTrackID: hit,
                                                                identifiableStillFaceIDs: still,
                                                                selectedID: selected,
                                                                canIdentify: canIdentify)
                        switch action {
                        case .identify(let id):
                            // Only ever for a face that is BOTH under the finger and in the still set.
                            XCTAssertTrue(canIdentify)
                            XCTAssertEqual(id, hit)
                            XCTAssertTrue(still.contains(id))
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

    func test_trackFirstObservedMidClip_hasNoPosterEntry() {
        // The honest gap the `.select` branch serves: someone who walks in after the shutter. The poster frame
        // is the earliest observation ACROSS ALL TRACKS, so a later arrival is simply absent from it.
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

        // Tapping the late arrival mid-clip therefore highlights rather than opening a menu it cannot serve.
        let midClipIDs = Set(timeline.faces(onFrame: 45, nativeSize: size, transform: .identity).compactMap(\.id))
        XCTAssertEqual(midClipIDs, [late])
        XCTAssertEqual(TrackMarkerTapRouter.route(hitTrackID: late,
                                                  identifiableStillFaceIDs: posterIDs,
                                                  selectedID: nil,
                                                  canIdentify: true),
                       .select(late))
        // While the track that WAS on the poster resolves to the identity menu from the very same frame.
        XCTAssertEqual(TrackMarkerTapRouter.route(hitTrackID: early,
                                                  identifiableStillFaceIDs: posterIDs,
                                                  selectedID: nil,
                                                  canIdentify: true),
                       .identify(early))
    }

    func test_legacySidecarWithNoPersistedIDs_degradesToSelect_neverToAStrayMask() {
        // `FaceRecord.id` is optional so sidecars written before the field decode cleanly, and `FaceBridge.face`
        // mints a FRESH UUID for a nil one. A legacy frame's `editFaces` ids are therefore unrelated to its
        // track ids, and nothing can match. The point of this test is WHAT THAT DEGRADES TO: select-only, the
        // same as a mid-clip arrival — never a fall-through to the still router, which is where the stray mask
        // came from. Losing the menu on an ancient clip is acceptable; silently painting on the photo is not.
        let trackID = UUID()
        let freshlyMintedLegacyID = UUID()   // what `FaceBridge` substitutes for a nil persisted id
        let action = TrackMarkerTapRouter.route(hitTrackID: trackID,
                                                identifiableStillFaceIDs: [freshlyMintedLegacyID],
                                                selectedID: nil,
                                                canIdentify: true)
        XCTAssertEqual(action, .select(trackID))
    }
}
