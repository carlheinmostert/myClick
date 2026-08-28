import XCTest
import CoreGraphics
@testable import MyClick

/// G10 — what the "Who is this?" menu offers for a face under the identification floor, on BOTH surfaces
/// (the strip and the loupe read the same `StripFaceMenuOffer` seam).
///
/// RULING R4, pinned: the roster names are WITHHELD at the offer (a face the pipeline refused to score
/// cannot be identified, so a name is a control that cannot work) and refused again at the service
/// (`CorrectionService.TeachOutcome.tooSmallToLearn` — pinned in `CorrectionServiceTests`); the message
/// carries the "Too far away to recognise." line — REPLACING the generic clip message on a clip,
/// PREPENDED (with the tail matched to the narrowed offer) on a still; and the blur toggle is untouched
/// in both directions — an explicit reveal is not gated by the floor.
final class StripFaceMenuSizeFloorTests: XCTestCase {

    // MARK: - The offer

    func test_rosterNames_withheldForASubFloorFace_onAStill() {
        XCTAssertTrue(StripFaceMenuOffer.photo.offersRosterNames(belowSizeFloor: false),
                      "the flag-less answer is the photo rule, unchanged")
        XCTAssertFalse(StripFaceMenuOffer.photo.offersRosterNames(belowSizeFloor: true),
                       "a face the pipeline refused to score cannot be identified from this menu")
        // Clips never offered names; the flag cannot un-withhold them.
        XCTAssertFalse(StripFaceMenuOffer.clip.offersRosterNames(belowSizeFloor: false))
        XCTAssertFalse(StripFaceMenuOffer.clip.offersRosterNames(belowSizeFloor: true))
        XCTAssertFalse(StripFaceMenuOffer.clipWithoutTracks.offersRosterNames(belowSizeFloor: true))
    }

    func test_blurToggle_isUntouchedByTheFloor() {
        // `offersBlurToggle` takes no flag on purpose: the explicit reveal / re-blur works regardless of
        // whether the face was scoreable, on a photo and on a tracked clip alike.
        XCTAssertTrue(StripFaceMenuOffer.photo.offersBlurToggle)
        XCTAssertTrue(StripFaceMenuOffer.clip.offersBlurToggle)
    }

    // MARK: - The message (ruling R4's per-surface wording)

    func test_message_onAClip_theLineREPLACESTheGenericClipMessage() {
        XCTAssertEqual(StripFaceMenuOffer.clip.message(currentName: nil, belowSizeFloor: true),
                       "Too far away to recognise.")
    }

    func test_message_onAStill_theLineIsPrepended_withTheTailMatchingTheNarrowedOffer() {
        let message = StripFaceMenuOffer.photo.message(currentName: nil, belowSizeFloor: true)
        XCTAssertTrue(message.hasPrefix("Too far away to recognise."), "the line comes first; got: \(message)")
        XCTAssertEqual(message, "Too far away to recognise. Unblur to reveal them.")
        XCTAssertFalse(message.lowercased().contains("identify"),
                       "the names are withheld, so the message must not describe identifying — a message "
                       + "may never offer an action the menu does not")
    }

    func test_message_withoutTheFlag_isByteForByteTheOldCopy() {
        // The parameter defaults to false, so every flag-less caller (and every pre-G10 pin) reads the
        // exact previous sentences.
        XCTAssertEqual(StripFaceMenuOffer.photo.message(currentName: nil),
                       "Identify this person, or unblur to reveal them.")
        XCTAssertEqual(StripFaceMenuOffer.photo.message(currentName: "mary anne"),
                       "Identified as mary anne. Pick a different name, or blur / unblur.")
        XCTAssertTrue(StripFaceMenuOffer.clip.message(currentName: nil)
            .hasPrefix("Showing someone unblurs them in this clip"))
    }

    func test_message_onALegacyClip_isUntouchedByTheFlag() {
        // A timeline-less clip has no sealed flags to read, so the flag cannot be true there in practice;
        // the copy is total anyway and must keep the honest legacy reason.
        XCTAssertEqual(StripFaceMenuOffer.clipWithoutTracks.message(currentName: nil, belowSizeFloor: true),
                       StripFaceMenuOffer.clipWithoutTracks.message(currentName: nil))
    }

    // MARK: - The whole-track mint carries the track-level flag

    private func track(id: UUID, flags: [Bool?]) -> VideoTrack {
        VideoTrack(id: id,
                   observations: flags.enumerated().map { i, flag in
                       VideoTrackObservation(frameIndex: i,
                                             rect: CGRect(x: 8, y: 6, width: 4, height: 4),
                                             isMatch: false, similarity: 0, personID: nil,
                                             personName: nil, associationAmbiguous: false,
                                             belowSizeFloor: flag)
                   },
                   personID: nil, personName: nil, verdict: .obscure)
    }

    /// `StripFaceMenuState.wholeTrackTarget` derives track-level sub-floor as "no observation of the
    /// track at/above the floor" (`VideoTrack.belowSizeFloor` — the ONE derivation, shared with
    /// `faces(onFrame:)`), so a no-poster mid-clip arrival words the same refusal the poster entry would.
    func test_wholeTrackTarget_derivesTrackLevelSubFloor() {
        let refusedID = UUID(), mixedID = UUID()
        let timeline = VideoTrackTimeline(tracks: [track(id: refusedID, flags: [true, true]),
                                                   track(id: mixedID, flags: [true, nil])])
        let hit = CGRect(x: 8, y: 6, width: 4, height: 4)

        let refused = StripFaceMenuState.wholeTrackTarget(trackID: refusedID, rect: hit,
                                                          timeline: timeline)
        XCTAssertEqual(refused?.belowSizeFloor, true,
                       "never once at/above the floor: the mint carries the refusal")

        let mixed = StripFaceMenuState.wholeTrackTarget(trackID: mixedID, rect: hit,
                                                        timeline: timeline)
        XCTAssertNil(mixed?.belowSizeFloor ?? nil,
                     "one scoreable observation anywhere in the span keeps the mint unflagged — the menu "
                     + "asks a whole-person question")
    }

    // MARK: - The bridge persists the flag both ways

    func test_faceBridge_carriesTheFlagBothWays() {
        let flagged = ReviewFace(rect: CGRect(x: 1, y: 1, width: 30, height: 30),
                                 isMatch: false, isHidden: true, belowSizeFloor: true)
        let record = FaceBridge.record(from: flagged)
        XCTAssertEqual(record.belowSizeFloor, true)
        XCTAssertTrue(FaceBridge.face(from: record).belowSizeFloor,
                      "the sealed refusal must survive persist + reopen (ruling R6: never re-derived)")

        let unflagged = ReviewFace(rect: CGRect(x: 1, y: 1, width: 60, height: 60),
                                   isMatch: false, isHidden: true)
        XCTAssertNil(FaceBridge.record(from: unflagged).belowSizeFloor,
                     "true-only persistence (the isRemoved idiom): an unflagged face's sidecar is unchanged")
        XCTAssertFalse(FaceBridge.face(from: FaceBridge.record(from: unflagged)).belowSizeFloor)
    }
}
