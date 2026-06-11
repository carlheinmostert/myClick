import XCTest
import CoreGraphics
@testable import MyClick

/// Permanent regression gate for the Light Table's PURE layout seams (issue #18). The darkroom surface's
/// geometry — the law of the strip (heal + rest position), the laser feed, the fit-to-width drying line, the
/// loupe clamps, and the take-back lift — was lifted out of the SwiftUI view bodies into stateless namespaces
/// (`LightTableLayout.swift`) precisely so a future wave can check the maths without a running view. The view
/// bodies delegate to these byte-for-byte, so these tests pin the behaviour the rig just filmed: nothing
/// user-visible moves, and any drift in the geometry fails here instead of on Carl's phone.
///
/// The named tunables below (plate size, page step, line insets, thresholds, zoom limits) are passed in by the
/// views from their own constants; the tests use the SAME values the views ship so the assertions describe the
/// real surface, not a toy.
final class LightTableLayoutTests: XCTestCase {

    // The strip's shipped geometry (LightTableView): the plate is ~320pt wide, the plates butt FLUSH
    // (filmGap 0), so the centre-to-centre page step is exactly the plate width.
    private let plateWidth: CGFloat = 320
    private let plateHeight: CGFloat = 444
    private var pageStep: CGFloat { plateWidth }   // filmGap == 0

    // MARK: - heal geometry (the law of the strip)

    func test_heal_successorSideStepsFullStep_nonSuccessorSideZero() {
        // Centre is index 2 in a 5-frame strip (a successor exists to the RIGHT). At full heal the right tail
        // advances a FULL page step left (-pageStep); the left side never moves; the centre never moves.
        let cur = 2, n = 5
        XCTAssertEqual(StripGeometry.healShift(index: 3, currentIndex: cur, frameCount: n, pageStep: pageStep, heal: 1),
                       -pageStep, accuracy: 0.001)                                   // successor side: full step in
        XCTAssertEqual(StripGeometry.healShift(index: 1, currentIndex: cur, frameCount: n, pageStep: pageStep, heal: 1),
                       0, accuracy: 0.001)                                            // non-successor side: zero
        XCTAssertEqual(StripGeometry.healShift(index: 2, currentIndex: cur, frameCount: n, pageStep: pageStep, heal: 1),
                       0, accuracy: 0.001)                                            // the centre holds still
    }

    func test_heal_isProportionalToHealProgress() {
        // The shift scales linearly with heal — half a step at heal 0.5 on the successor side.
        XCTAssertEqual(StripGeometry.healShift(index: 3, currentIndex: 2, frameCount: 5, pageStep: pageStep, heal: 0.5),
                       -pageStep * 0.5, accuracy: 0.001)
    }

    func test_heal_lastFrameFlip_leftTailStepsIn() {
        // The LAST negative is leaving (currentIndex == count-1): the successor is now to the LEFT, so the left
        // tail steps IN by a full step (+pageStep) and the (absent) right side contributes nothing.
        let cur = 4, n = 5
        XCTAssertEqual(StripGeometry.healShift(index: 3, currentIndex: cur, frameCount: n, pageStep: pageStep, heal: 1),
                       pageStep, accuracy: 0.001)                                     // left tail steps in
        XCTAssertEqual(StripGeometry.healShift(index: 2, currentIndex: cur, frameCount: n, pageStep: pageStep, heal: 1),
                       pageStep, accuracy: 0.001)                                     // and rigidly with it
    }

    func test_heal_singleFrame_theOnlyMountedFrameNeverMoves() {
        // One frame in the strip: the ONLY frame the window mounts is the centre (index 0), and a centre never
        // heals (delta == 0). There is no neighbour to move; the strip is rigid. (The phantom right slot at
        // index 1 is on the non-successor side here — `successorIsRight` is false at the last frame — and is
        // never mounted anyway, so the surface is provably still at a single-frame keep/cut.)
        let cur = 0, n = 1
        XCTAssertEqual(StripGeometry.healShift(index: 0, currentIndex: cur, frameCount: n, pageStep: pageStep, heal: 1),
                       0, accuracy: 0.001)                                            // the only mounted frame holds still
        XCTAssertEqual(StripGeometry.healShift(index: 1, currentIndex: cur, frameCount: n, pageStep: pageStep, heal: 1),
                       0, accuracy: 0.001)                                            // the (unmounted) right side never moves
    }

    func test_heal_zeroProgress_isZero() {
        // No heal in progress -> no shift, regardless of side.
        XCTAssertEqual(StripGeometry.healShift(index: 3, currentIndex: 2, frameCount: 5, pageStep: pageStep, heal: 0),
                       0, accuracy: 0.001)
    }

    func test_heal_tailRigidity_successorAndBeyondMoveIdentically() {
        // The whole connected tail on the moving side shifts by the SAME amount — c+1 and c+2 are pixel-equal
        // (the rigidity that makes the post-tear strip settle with no extra recentre roll).
        let cur = 1, n = 6, heal = 0.7
        let s1 = StripGeometry.healShift(index: 2, currentIndex: cur, frameCount: n, pageStep: pageStep, heal: heal)
        let s2 = StripGeometry.healShift(index: 3, currentIndex: cur, frameCount: n, pageStep: pageStep, heal: heal)
        XCTAssertEqual(s1, s2, accuracy: 0.0001)
        XCTAssertEqual(s1, -pageStep * CGFloat(heal), accuracy: 0.001)
    }

    // MARK: - strip rest position

    func test_restX_centreFrame_isPureOffset() {
        // The centred frame sits at exactly the paging offset (its slot distance from centre is zero).
        XCTAssertEqual(StripGeometry.restX(index: 3, currentIndex: 3, pageStep: pageStep, stripOffsetX: 0),
                       0, accuracy: 0.001)
        XCTAssertEqual(StripGeometry.restX(index: 3, currentIndex: 3, pageStep: pageStep, stripOffsetX: 25),
                       25, accuracy: 0.001)                                           // paging carries the centre
    }

    func test_restX_neighboursStepByPageStep_includingNegativeIndices() {
        // Each slot away from centre is one page step; the right neighbour is +pageStep, the left -pageStep.
        XCTAssertEqual(StripGeometry.restX(index: 4, currentIndex: 3, pageStep: pageStep, stripOffsetX: 0),
                       pageStep, accuracy: 0.001)
        XCTAssertEqual(StripGeometry.restX(index: 2, currentIndex: 3, pageStep: pageStep, stripOffsetX: 0),
                       -pageStep, accuracy: 0.001)
        // A NEGATIVE absolute index (a frame left of slot 0) flows through the same arithmetic.
        XCTAssertEqual(StripGeometry.restX(index: -1, currentIndex: 1, pageStep: pageStep, stripOffsetX: 0),
                       -2 * pageStep, accuracy: 0.001)
    }

    func test_restX_pagingOffsetAddsToEveryFrame() {
        // The live horizontal strip translation shifts every frame uniformly on top of its slot distance.
        let off: CGFloat = -140
        XCTAssertEqual(StripGeometry.restX(index: 4, currentIndex: 3, pageStep: pageStep, stripOffsetX: off),
                       pageStep + off, accuracy: 0.001)
    }

    // MARK: - laser feed fraction (geographic cut progress)

    func test_feedFraction_zeroWhilePlateTopBelowBeam() {
        // A beam well above the plate's resting top, with no lift (dragY 0): the plate top is below the beam,
        // so nothing has fed through -> 0.
        let beam: CGFloat = -plateHeight / 2 - 90      // the pre-measure fallback beam, comfortably above the plate
        XCTAssertEqual(LaserFeed.feedFraction(dragY: 0, beamYLocal: beam, plateHeight: plateHeight),
                       0, accuracy: 0.0001)
    }

    func test_feedFraction_zeroWhenPlateTopExactlyAtBeam() {
        // The plate top exactly AT the beam: the top edge is just arriving — NOTHING has fed past yet -> 0.
        // plateTop = dragY - plateHeight/2; setting that equal to the beam gives dragY = beam + plateHeight/2.
        let beam: CGFloat = -120
        let dragY = beam + plateHeight / 2
        XCTAssertEqual(LaserFeed.feedFraction(dragY: dragY, beamYLocal: beam, plateHeight: plateHeight),
                       0, accuracy: 0.0001)
    }

    func test_feedFraction_halfWhenPlateCentreAtBeam() {
        // Half the plate has fed through when its CENTRE sits at the beam — i.e. the finger has lifted the
        // centre (which follows `dragY`) to the beam y -> 0.5.
        let beam: CGFloat = -120
        XCTAssertEqual(LaserFeed.feedFraction(dragY: beam, beamYLocal: beam, plateHeight: plateHeight),
                       0.5, accuracy: 0.0001)
    }

    func test_feedFraction_clampsToOne_whenPlateFullyFedThrough() {
        // Lift the plate far past the beam — the whole plate (and then some) has crossed; the clamp holds at 1.
        let beam: CGFloat = -120
        XCTAssertEqual(LaserFeed.feedFraction(dragY: -2000, beamYLocal: beam, plateHeight: plateHeight),
                       1, accuracy: 0.0001)
    }

    func test_feedFraction_clampsToZero_whenDraggedDown() {
        // A downward drag pushes the plate top further below the beam — the fraction floors at 0 (no negative).
        let beam: CGFloat = -120
        XCTAssertEqual(LaserFeed.feedFraction(dragY: 300, beamYLocal: beam, plateHeight: plateHeight),
                       0, accuracy: 0.0001)
    }

    // MARK: - drying line fit-to-width (the scrubber)

    // The shipped DryingLine constants (issue #153 item 3): the print is a fixed 64pt-wide thumb; the run is
    // centred and bounded to the measured width; the pitch caps at the resting 74 and compresses below the
    // thumb width as the count grows.
    private let edgeInset: CGFloat = 40
    private let restingPitch: CGFloat = 74
    private let thumbWidth: CGFloat = 64
    private let lineWidth: CGFloat = 393   // a representative iPhone glass width

    func test_pitch_singlePrint_isRestingPitch_noDivByZero() {
        // One print (and the empty-line placeholder, which passes count 1): the count<=1 guard returns the
        // resting pitch with no division — the (count-1) denominator is never reached.
        XCTAssertEqual(DryingLineLayout.compressedPitch(count: 1, width: lineWidth,
                                                        edgeInset: edgeInset, restingPitch: restingPitch),
                       restingPitch, accuracy: 0.001)
        XCTAssertEqual(DryingLineLayout.compressedPitch(count: 0, width: lineWidth,
                                                        edgeInset: edgeInset, restingPitch: restingPitch),
                       restingPitch, accuracy: 0.001)
    }

    func test_pitch_uncrowded_respectsRestingPitch() {
        // 5 prints over a 393pt line: the even-span division ((393 - 80)/4 ≈ 78) is capped at the resting 74.
        let p = DryingLineLayout.compressedPitch(count: 5, width: lineWidth, edgeInset: edgeInset, restingPitch: restingPitch)
        XCTAssertEqual(p, restingPitch, accuracy: 0.001)
    }

    func test_pitch_crowded_compressesBelowThumbIntoOverlap() {
        // 20 prints over the same line: the span divides far below the resting pitch AND below the thumb width,
        // so the prints OVERLAP into the fanned stack — the whole point of the fit-to-width line.
        let p = DryingLineLayout.compressedPitch(count: 20, width: lineWidth, edgeInset: edgeInset, restingPitch: restingPitch)
        XCTAssertLessThan(p, restingPitch)
        XCTAssertLessThan(p, thumbWidth)                                  // genuinely overlapping
        XCTAssertEqual(p, (lineWidth - 2 * edgeInset) / 19, accuracy: 0.001)
    }

    func test_pitch_boundaryAtSix_isExactEvenSpan() {
        // 6 prints: the even span ((393 - 80)/5 = 62.6) is below the resting cap, so the line is just starting
        // to compress — the pitch is exactly the even-span division, not the cap.
        let p = DryingLineLayout.compressedPitch(count: 6, width: lineWidth, edgeInset: edgeInset, restingPitch: restingPitch)
        XCTAssertEqual(p, (lineWidth - 2 * edgeInset) / 5, accuracy: 0.001)
        XCTAssertLessThan(p, restingPitch)
    }

    func test_centreX_runIsCentred_andMonotonicAndInBounds() {
        // For every count in {1, 5, 6, 20} the centres are: monotonically increasing, symmetric about the line
        // mid (first + last == width), and all within the line bounds.
        for count in [1, 5, 6, 20] {
            let pitch = DryingLineLayout.compressedPitch(count: count, width: lineWidth,
                                                         edgeInset: edgeInset, restingPitch: restingPitch)
            let centres = (0..<count).map {
                DryingLineLayout.centreX($0, count: count, pitch: pitch, width: lineWidth)
            }
            // Monotone ordering.
            for i in 1..<centres.count {
                XCTAssertGreaterThan(centres[i], centres[i - 1], "centres must increase (count \(count))")
            }
            // Centred: first + last straddle the mid line evenly.
            if let first = centres.first, let last = centres.last {
                XCTAssertEqual((first + last) / 2, lineWidth / 2, accuracy: 0.001, "run off-centre (count \(count))")
            }
            // In bounds: every centre on the glass.
            for c in centres {
                XCTAssertGreaterThanOrEqual(c, 0, "centre off the left edge (count \(count))")
                XCTAssertLessThanOrEqual(c, lineWidth, "centre off the right edge (count \(count))")
            }
        }
    }

    func test_index_focusFromScrubX_roundsToNearestCentre() {
        // A scrub x lands on the print whose centre it is nearest. With 5 prints, a touch right at print 2's
        // centre focuses index 2; a touch just left of it still rounds to 2; the far edges clamp.
        let count = 5
        let pitch = DryingLineLayout.compressedPitch(count: count, width: lineWidth,
                                                     edgeInset: edgeInset, restingPitch: restingPitch)
        let c2 = DryingLineLayout.centreX(2, count: count, pitch: pitch, width: lineWidth)
        XCTAssertEqual(DryingLineLayout.index(forX: c2, count: count, pitch: pitch, width: lineWidth), 2)
        XCTAssertEqual(DryingLineLayout.index(forX: c2 - pitch * 0.3, count: count, pitch: pitch, width: lineWidth), 2)
        XCTAssertEqual(DryingLineLayout.index(forX: -1000, count: count, pitch: pitch, width: lineWidth), 0)   // clamp lo
        XCTAssertEqual(DryingLineLayout.index(forX: 1_000_000, count: count, pitch: pitch, width: lineWidth), 4)  // clamp hi
    }

    func test_index_degenerate_returnsZero() {
        // No prints, or a zero pitch, yields index 0 with no crash (the empty-line / single-print guards).
        XCTAssertEqual(DryingLineLayout.index(forX: 200, count: 0, pitch: 74, width: lineWidth), 0)
        XCTAssertEqual(DryingLineLayout.index(forX: 200, count: 5, pitch: 0, width: lineWidth), 0)
    }

    // MARK: - loupe inspect clamps (zoom / dismiss / pan)

    // The shipped inspect constants (LightTableInspectEditor): photo zoom fit..8x; the below-fit dismiss frame
    // scale floors at 0.5 and caps at 1; release below 0.78 exits.
    private let fitZoom: CGFloat = 1
    private let maxZoom: CGFloat = 8
    private let dismissFloor: CGFloat = 0.5
    private let fitScale: CGFloat = 1
    private let dismissReleaseThreshold: CGFloat = 0.78

    func test_zoomClamp_holdsWithinFitToEightX() {
        XCTAssertEqual(InspectClamp.clampedZoom(0.3, fitZoom: fitZoom, maxZoom: maxZoom), fitZoom, accuracy: 0.0001)   // floored at fit
        XCTAssertEqual(InspectClamp.clampedZoom(3, fitZoom: fitZoom, maxZoom: maxZoom), 3, accuracy: 0.0001)          // passthrough in range
        XCTAssertEqual(InspectClamp.clampedZoom(50, fitZoom: fitZoom, maxZoom: maxZoom), maxZoom, accuracy: 0.0001)   // capped at 8x
    }

    func test_dismissFrameScale_mapsResidualPinch_flooredAndCapped() {
        // Below fit the residual pinch drives the frame scale, floored at 0.5 (can't vanish) and capped at 1.
        XCTAssertEqual(InspectClamp.dismissFrameScale(0.7, floor: dismissFloor, fitScale: fitScale), 0.7, accuracy: 0.0001)
        XCTAssertEqual(InspectClamp.dismissFrameScale(0.2, floor: dismissFloor, fitScale: fitScale), dismissFloor, accuracy: 0.0001)
        XCTAssertEqual(InspectClamp.dismissFrameScale(1.4, floor: dismissFloor, fitScale: fitScale), fitScale, accuracy: 0.0001)
    }

    func test_dismissReleaseVerdict_belowThresholdExits() {
        // Released most of the way closed (below 0.78) -> exit; released short -> spring back to full frame.
        XCTAssertTrue(InspectClamp.dismissShouldExit(0.6, releaseThreshold: dismissReleaseThreshold))
        XCTAssertFalse(InspectClamp.dismissShouldExit(0.9, releaseThreshold: dismissReleaseThreshold))
        XCTAssertFalse(InspectClamp.dismissShouldExit(dismissReleaseThreshold, releaseThreshold: dismissReleaseThreshold))  // at the line -> spring back
    }

    func test_panClamp_isZeroAtFit() {
        // At (or below) fit the photo fills the aperture exactly, so there is nothing to pan -> zero.
        let aperture = CGSize(width: 300, height: 400)
        let clamped = InspectClamp.clampedPan(CGSize(width: 80, height: -40), aperture: aperture, zoom: 1, fitZoom: fitZoom)
        XCTAssertEqual(clamped, .zero)
    }

    func test_panClamp_boundsToHalfTheOverflowAtZoom() {
        // At 2x the grown photo overflows the aperture by one aperture width/height; the pan is clamped to HALF
        // that overflow each side, so the content can't be dragged off its own edges.
        let aperture = CGSize(width: 300, height: 400)
        let overflowX = (aperture.width * 2 - aperture.width) / 2   // 150
        let overflowY = (aperture.height * 2 - aperture.height) / 2 // 200
        // A pan well past the overflow is clamped back to the overflow bound.
        let clamped = InspectClamp.clampedPan(CGSize(width: 1000, height: -1000), aperture: aperture, zoom: 2, fitZoom: fitZoom)
        XCTAssertEqual(clamped.width, overflowX, accuracy: 0.001)
        XCTAssertEqual(clamped.height, -overflowY, accuracy: 0.001)
        // A pan inside the bound passes through untouched.
        let inside = InspectClamp.clampedPan(CGSize(width: 40, height: 30), aperture: aperture, zoom: 2, fitZoom: fitZoom)
        XCTAssertEqual(inside.width, 40, accuracy: 0.001)
        XCTAssertEqual(inside.height, 30, accuracy: 0.001)
    }

    // MARK: - take-back lift mapping

    // The shipped DryingLine take-back threshold (issue #153 item 4): 50pt of upward travel commits.
    private let takeBackThreshold: CGFloat = 50

    func test_liftFraction_normalisesTowardThreshold_andClampsAtOne() {
        // The lift is clamped non-positive in the gesture; the fraction is the upward travel over the threshold.
        XCTAssertEqual(TakeBackLift.liftFraction(lift: 0, threshold: takeBackThreshold), 0, accuracy: 0.0001)        // at rest
        XCTAssertEqual(TakeBackLift.liftFraction(lift: -25, threshold: takeBackThreshold), 0.5, accuracy: 0.0001)    // halfway up
        XCTAssertEqual(TakeBackLift.liftFraction(lift: -50, threshold: takeBackThreshold), 1, accuracy: 0.0001)     // at the threshold
        XCTAssertEqual(TakeBackLift.liftFraction(lift: -120, threshold: takeBackThreshold), 1, accuracy: 0.0001)    // clamped past it
    }

    func test_liftFraction_reversesAsFingerDropsBack() {
        // Dropping back down the lift drives the fraction down with the hand (the gap closes reversibly).
        let deep = TakeBackLift.liftFraction(lift: -45, threshold: takeBackThreshold)
        let shallow = TakeBackLift.liftFraction(lift: -10, threshold: takeBackThreshold)
        XCTAssertGreaterThan(deep, shallow)
    }

    func test_takeBack_commitVerdictOnRelease() {
        // Released past the threshold (more than 50pt up) commits; short of it springs back.
        XCTAssertTrue(TakeBackLift.shouldCommit(translationHeight: -60, threshold: takeBackThreshold))
        XCTAssertFalse(TakeBackLift.shouldCommit(translationHeight: -40, threshold: takeBackThreshold))
        XCTAssertFalse(TakeBackLift.shouldCommit(translationHeight: -50, threshold: takeBackThreshold))   // at the line -> spring back
        XCTAssertFalse(TakeBackLift.shouldCommit(translationHeight: 80, threshold: takeBackThreshold))    // a downward drag never commits
    }

    // MARK: - LineMatchID structural guarantee (the artifact fix)

    func test_lineMatchID_flightAndParkedNeverEqual_forSameUUID() {
        // WHY the enum exists (issue #153 item 1): a take-back's returning print rides the overlay path, not
        // matched geometry, so every non-in-flight strip plate carries a `.parked` id while drying-line
        // destinations carry `.flight`. The two cases must NEVER collide for the same frame id, or an unpaired
        // `.parked` source could mis-resolve against a `.flight` destination and snap a stray plate in from the
        // upper-left anchor — exactly the artifact this enum kills. One cheap test documents the structural law.
        let id = UUID()
        XCTAssertNotEqual(LineMatchID.flight(id), LineMatchID.parked(id))
        // Same case, same id -> equal (the in-flight source pairs with itself's destination).
        XCTAssertEqual(LineMatchID.flight(id), LineMatchID.flight(id))
        XCTAssertEqual(LineMatchID.parked(id), LineMatchID.parked(id))
        // Different ids never collide either way.
        XCTAssertNotEqual(LineMatchID.flight(id), LineMatchID.flight(UUID()))
        XCTAssertNotEqual(LineMatchID.parked(id), LineMatchID.parked(UUID()))
        // Hash agreement: distinct cases hash apart in a Set (the matched-geometry graph keys on Hashable).
        let set: Set<LineMatchID> = [.flight(id), .parked(id)]
        XCTAssertEqual(set.count, 2)
    }
}
