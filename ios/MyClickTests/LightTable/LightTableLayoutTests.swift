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

    // MARK: - room staging (the switch-on park / throw-in offset, issue #153 item 18)

    func test_rollIn_atRest_isDeadCentre() {
        // Thrown in (`filmIn`): the whole reel sits at dead-centre (no container offset).
        XCTAssertEqual(RoomStaging.rollInOffsetX(filmIn: true, screenWidth: 393, pageStep: pageStep),
                       0, accuracy: 0.001)
    }

    func test_rollIn_duringWarmUp_parksOneScreenPlusStepOffRight() {
        // During the warm-up (`!filmIn`): the reel parks a full screen-width past dead-centre PLUS one page step,
        // so the left-spilling neighbour also clears the glass. This is the constant the throw-in animates FROM.
        let w: CGFloat = 393
        XCTAssertEqual(RoomStaging.rollInOffsetX(filmIn: false, screenWidth: w, pageStep: pageStep),
                       w + pageStep, accuracy: 0.001)
    }

    func test_rollIn_parkedReelIsCompletelyOffScreen_acrossDeviceWidths() {
        // The whole point of item 18: the parked reel — INCLUDING its left-spilling neighbour — is entirely off
        // the right edge, so the warm-up shows NO film through the outer cross-dissolve, on any device width.
        for w in [320, 375, 390, 393, 430, 440] as [CGFloat] {
            XCTAssertTrue(RoomStaging.isReelFullyOffScreen(screenWidth: w, pageStep: pageStep, plateWidth: plateWidth),
                          "parked reel must be fully off-screen at width \(w)")
        }
    }

    func test_rollIn_parkIsBeyondThePlate_soNothingPeeks() {
        // Direct geometry check: the parked reel centre is at least one screen-width to the right of the glass's
        // own right edge, so even the centred plate's left edge is well past it (a stronger, simpler invariant
        // than the neighbour check, kept as a guard against the park distance ever being trimmed).
        let w: CGFloat = 393
        let park = RoomStaging.rollInOffsetX(filmIn: false, screenWidth: w, pageStep: pageStep)
        let centredPlateLeftEdge = w / 2 + park - plateWidth / 2
        XCTAssertGreaterThanOrEqual(centredPlateLeftEdge, w, "the centred plate must itself be off the glass")
    }

    // MARK: - undo capsule visibility (the loupe-stands-alone gate, issue #153 item 21)

    func test_undoCapsule_shownOnlyWhenPendingAndLoupeClosed() {
        // The capsule shows iff a shred is pending AND the loupe is closed — the steady state where the undo
        // window is live on the table.
        XCTAssertTrue(RoomStaging.undoCapsuleVisible(hasPendingUndo: true, inspecting: false),
                      "a pending shred with the loupe closed must show the capsule")
    }

    func test_undoCapsule_absentWhileInspecting_evenWithPendingShred() {
        // THE REGRESSION GUARD (issue #153 item 21): even with a shred pending, the capsule must be ABSENT while
        // the loupe is up — the inspect surface stands alone, and an `inspecting`-gateless overlay would float the
        // capsule over the loupe AND leave its `cancelShred` reachable into the reel the loupe reads from.
        XCTAssertFalse(RoomStaging.undoCapsuleVisible(hasPendingUndo: true, inspecting: true),
                       "a pending shred must NOT show the capsule while the loupe is up")
    }

    func test_undoCapsule_absentWithNoPendingShred_loupeOpenOrClosed() {
        // No pending shred: nothing to undo, so the capsule is absent regardless of the loupe.
        XCTAssertFalse(RoomStaging.undoCapsuleVisible(hasPendingUndo: false, inspecting: false))
        XCTAssertFalse(RoomStaging.undoCapsuleVisible(hasPendingUndo: false, inspecting: true))
    }

    // MARK: - undo draining ring (the top-right disc's window stroke, issue #153 item 32)

    // The shipped take-back window length: the disc's ring drains over exactly this many seconds, the same span
    // the auto-confirm task waits (LightTableView.undoWindowSeconds).
    private let undoWindow: Double = 4

    func test_undoRing_fullAtArming_drainsToEmptyAtWindowEnd() {
        // The ring is FULL the instant the shred is armed (the whole window ahead) and EMPTY exactly as the window
        // closes — so the stroke reaching zero and the auto-confirm firing are the same instant.
        XCTAssertEqual(RoomStaging.undoWindowRemaining(elapsed: 0, window: undoWindow), 1, accuracy: 1e-9,
                       "the ring must be full the moment the shred is armed")
        XCTAssertEqual(RoomStaging.undoWindowRemaining(elapsed: undoWindow, window: undoWindow), 0, accuracy: 1e-9,
                       "the ring must be empty exactly as the window closes")
    }

    func test_undoRing_drainsLinearly_halfAtHalfway() {
        // Linear drain: at the window's midpoint exactly half the ring remains — the stroke reads the time left.
        XCTAssertEqual(RoomStaging.undoWindowRemaining(elapsed: undoWindow / 2, window: undoWindow), 0.5,
                       accuracy: 1e-9, "half the window elapsed must leave half the ring drawn")
        XCTAssertEqual(RoomStaging.undoWindowRemaining(elapsed: undoWindow / 4, window: undoWindow), 0.75,
                       accuracy: 1e-9, "a quarter elapsed must leave three-quarters drawn")
    }

    func test_undoRing_clampsBeyondTheWindow_neverNegativeNeverOverFull() {
        // A late tick (the task already fired, or the timeline overshot) must never draw a ring shorter than empty,
        // and a pre-arm/negative elapsed never draws longer than full — the stroke is bounded 0…1.
        XCTAssertEqual(RoomStaging.undoWindowRemaining(elapsed: undoWindow + 1, window: undoWindow), 0,
                       accuracy: 1e-9, "past the window the ring stays empty, never negative")
        XCTAssertEqual(RoomStaging.undoWindowRemaining(elapsed: -1, window: undoWindow), 1,
                       accuracy: 1e-9, "before/at arming the ring stays full, never over-full")
    }

    func test_undoRing_degenerateWindow_isEmpty_noDivideByZero() {
        // A non-positive window (a misconfigured zero/negative duration) returns empty rather than dividing by zero —
        // a dead window shows no draining ring, fail-safe.
        XCTAssertEqual(RoomStaging.undoWindowRemaining(elapsed: 0, window: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(RoomStaging.undoWindowRemaining(elapsed: 1, window: -4), 0, accuracy: 1e-9)
    }

    // MARK: - Mode B attended import grid

    func test_modeBImportGrid_mapsSealedFailuresActiveAndQueuedCells() {
        let states = ModeBImportGrid.cellStates(total: 6, done: 3, failed: 1, sealedCount: 2)
        XCTAssertEqual(states, [.ready, .ready, .failed, .active, .queued, .queued])
    }

    func test_modeBImportGrid_activeCellTracksCurrentWork_thenLastCellAtCompletion() {
        XCTAssertEqual(ModeBImportGrid.activeCellIndex(total: 24, done: 0), 0)
        XCTAssertEqual(ModeBImportGrid.activeCellIndex(total: 24, done: 7), 7)
        XCTAssertEqual(ModeBImportGrid.activeCellIndex(total: 24, done: 24), 23)
        XCTAssertNil(ModeBImportGrid.activeCellIndex(total: 0, done: 0))
    }

    func test_modeBImportGrid_edgeFractionsRunClockwiseAroundCell() {
        let half = ModeBImportGrid.edgeFractions(progress: 0.5)
        XCTAssertEqual(half.top, 1, accuracy: 1e-9)
        XCTAssertEqual(half.right, 1, accuracy: 1e-9)
        XCTAssertEqual(half.bottom, 0, accuracy: 1e-9)
        XCTAssertEqual(half.left, 0, accuracy: 1e-9)

        let full = ModeBImportGrid.edgeFractions(progress: 2)
        XCTAssertEqual(full.top, 1, accuracy: 1e-9)
        XCTAssertEqual(full.right, 1, accuracy: 1e-9)
        XCTAssertEqual(full.bottom, 1, accuracy: 1e-9)
        XCTAssertEqual(full.left, 1, accuracy: 1e-9)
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

    // MARK: - laser curtain glass placement (build 2070 sprocket-row regression)

    func test_laserCurtain_matchedGlassAndOffset_sitsAtDynamicIslandBottom() {
        // Idle lasers must hug the DI, not the filmstrip. When the curtain frame height and the beam math
        // share one glass height — and centreOffset cancels the strip lift — screen-y == DI bottom.
        let glassH: CGFloat = 874
        let safeTop: CGFloat = 59
        let beamBelow: CGFloat = 4
        let centreOffset: CGFloat = -93   // typical X55 strip lift on this glass
        let diBottom = LaserCurtainGeometry.dynamicIslandBottomY(glassHeight: glassH, safeTop: safeTop,
                                                                 beamBelow: beamBelow)
        let screenY = LaserCurtainGeometry.beamScreenY(glassHeight: glassH, centreOffset: centreOffset,
                                                       safeTop: safeTop, beamBelow: beamBelow,
                                                       plateHeight: plateHeight)
        XCTAssertEqual(screenY, diBottom, accuracy: 0.0001)
        XCTAssertEqual(diBottom, safeTop + beamBelow, accuracy: 0.0001)
    }

    func test_laserCurtain_staleShorterSnapshot_shiftsBeamDownOntoStripTop() {
        // The 2070 miss: deferred `@State` kept a shorter height while the curtain framed to the full glass +
        // live strip lift. Screen-y drops from the DI onto the X55 strip top / sprocket row.
        let glassH: CGFloat = 874
        // Chosen so glassH/2 - staleH/2 + diBottom == stripTop (No Man's Land 7% + B1 7%).
        let staleH: CGFloat = 756
        let safeTop: CGFloat = 59
        let beamBelow: CGFloat = 4
        let centreOffset: CGFloat = -93
        let stripTop = glassH * 0.14
        let liveY = LaserCurtainGeometry.beamScreenY(glassHeight: glassH, centreOffset: centreOffset,
                                                     safeTop: safeTop, beamBelow: beamBelow,
                                                     plateHeight: plateHeight)
        // Emulate the broken pairing: Canvas uses glassH/2 + live centreOffset, beamYLocal used staleH.
        let staleLocal = LaserCurtainGeometry.beamYLocal(glassHeight: staleH, centreOffset: centreOffset,
                                                         safeTop: safeTop, beamBelow: beamBelow,
                                                         plateHeight: plateHeight)
        let brokenScreenY = glassH / 2 + centreOffset + staleLocal
        XCTAssertEqual(liveY, safeTop + beamBelow, accuracy: 0.0001)
        XCTAssertGreaterThan(brokenScreenY, liveY + 40, "stale shorter height must push the beam down")
        XCTAssertEqual(brokenScreenY, stripTop, accuracy: 0.5,
                       "broken pairing lands on the filmstrip top (sprocket row)")
    }

    // MARK: - aperture-passed cutoff (the empty-band fix, issue #153 item 2)

    // The shipped plate rebate band — `NegativeTrimGeometry.rebate`, the single source (NegativeTrimFrame.swift;
    // LightTableView.plateRebate forwards to the same symbol): a 26pt black sprocket band top AND bottom, with
    // the picture aperture between them. Read from the shared symbol so this suite can never drift from the render.
    private let rebate: CGFloat = NegativeTrimGeometry.rebate

    // DUPC-3: the Carl-passed 35mm plate geometry, pinned at its ONE definition site. Every other holder
    // (LightTableView.plateRebate/plateGutter, LightTableInspectEditor.frameHoleHeight, this suite's mirrors)
    // forwards to these symbols, so this is the only place a value change can originate — and it must be a
    // deliberate decision, not drift.
    func test_negativeTrimGeometry_pinsTheShippedPlateNumbers() {
        XCTAssertEqual(NegativeTrimGeometry.rebate, 26)
        XCTAssertEqual(NegativeTrimGeometry.holeSize, CGSize(width: 11, height: 14))
        XCTAssertEqual(NegativeTrimGeometry.gutter, 6)
    }

    func test_aperturePassed_isJustShyOfOne_byTheRebateFraction() {
        // The picture aperture's bottom edge clears the beam at progress 1 - rebate/height — i.e. once all but
        // the bottom rebate band has fed through. Past this point the below-beam render is a pictureless black
        // sprocket band (the empty film band the rig caught), so the cut stops drawing it on the release leg.
        let expected = Double((plateHeight - rebate) / plateHeight)   // 1 - 26/444 ≈ 0.9414
        XCTAssertEqual(LaserFeed.aperturePassedFraction(plateHeight: plateHeight, rebate: rebate),
                       expected, accuracy: 0.0001)
        // It is strictly LESS THAN 1 (the cutoff fires before the very end) and strictly GREATER THAN the bulk
        // of the feed (we don't clear the picture early — only the trailing rebate sliver).
        XCTAssertLessThan(LaserFeed.aperturePassedFraction(plateHeight: plateHeight, rebate: rebate), 1)
        XCTAssertGreaterThan(LaserFeed.aperturePassedFraction(plateHeight: plateHeight, rebate: rebate), 0.9)
    }

    func test_aperturePassed_zeroRebate_isOne_noEarlyCutoff() {
        // A frameless plate (no rebate) has picture all the way to the bottom edge, so there is no pictureless
        // sliver to clear — the cutoff sits at 1 (it never fires early). The guard keeps it in [0,1].
        XCTAssertEqual(LaserFeed.aperturePassedFraction(plateHeight: plateHeight, rebate: 0),
                       1, accuracy: 0.0001)
    }

    func test_aperturePassed_degeneratePlate_clampsToOne_noCrash() {
        // A zero/negative plate height (never real, but the guard must hold) returns 1 — the below-beam sliver
        // is simply never cleared early, and there is no div-by-zero.
        XCTAssertEqual(LaserFeed.aperturePassedFraction(plateHeight: 0, rebate: rebate), 1, accuracy: 0.0001)
        XCTAssertEqual(LaserFeed.aperturePassedFraction(plateHeight: -10, rebate: rebate), 1, accuracy: 0.0001)
    }

    // MARK: - laser kerf (12 edge-inset beams cut 13 narrower shreds, issue #153 item 24)

    // The shipped kerf constants (LightTableView): 12 beams (laserDotCount), the far beams inset 16pt from the
    // plate edges (laserBeamEdgeInset), each beam vaporising a channel the width of the beam diameter
    // (laserKerfWidth == laserDotRadius * 2 == 10).
    private let beamCount = 12
    private let beamEdgeInset: CGFloat = 16
    private let kerfWidth: CGFloat = 10   // laserDotRadius (5) * 2

    func test_kerf_beamCentres_areEdgeInset_andEvenlySpaced() {
        // The 12 beams span [edgeInset, plateWidth - edgeInset]: the far-left at exactly `edgeInset`, the
        // far-right at exactly `plateWidth - edgeInset`, the rest evenly between — NEVER on the very edge (item
        // 24b: the outermost beams must not trim the picture's edge).
        let centres = Kerf.beamCentresX(plateWidth: plateWidth, beamCount: beamCount, edgeInset: beamEdgeInset)
        XCTAssertEqual(centres.count, beamCount)
        XCTAssertEqual(centres.first!, beamEdgeInset, accuracy: 0.001)                       // far-left inset
        XCTAssertEqual(centres.last!, plateWidth - beamEdgeInset, accuracy: 0.001)           // far-right inset
        XCTAssertGreaterThan(centres.first!, 0)                                              // not on the edge
        XCTAssertLessThan(centres.last!, plateWidth)                                         // not on the edge
        // Evenly spaced: every adjacent gap is the same span/(count-1).
        let expectedStep = (plateWidth - 2 * beamEdgeInset) / CGFloat(beamCount - 1)
        for i in 1..<centres.count {
            XCTAssertEqual(centres[i] - centres[i - 1], expectedStep, accuracy: 0.001)
        }
    }

    func test_kerf_beamCentres_degenerateCounts() {
        // A single beam sits dead-centre; zero beams returns empty (no div-by-zero on count-1).
        XCTAssertEqual(Kerf.beamCentresX(plateWidth: plateWidth, beamCount: 1, edgeInset: beamEdgeInset),
                       [plateWidth / 2])
        XCTAssertTrue(Kerf.beamCentresX(plateWidth: plateWidth, beamCount: 0, edgeInset: beamEdgeInset).isEmpty)
    }

    func test_kerf_thirteenShreds_twelveChannels() {
        // 12 beams cut 12 channels strictly INSIDE the plate → 13 shreds (item 24b). The counts are the
        // structural invariant the renderer relies on.
        let shreds = Kerf.shredRects(plateWidth: plateWidth, plateHeight: plateHeight,
                                     beamCount: beamCount, edgeInset: beamEdgeInset, kerfWidth: kerfWidth)
        let channels = Kerf.channelRects(plateWidth: plateWidth, plateHeight: plateHeight,
                                         beamCount: beamCount, edgeInset: beamEdgeInset, kerfWidth: kerfWidth)
        XCTAssertEqual(shreds.count, beamCount + 1)    // 13
        XCTAssertEqual(channels.count, beamCount)      // 12
    }

    func test_kerf_widthConservation_shredsPlusChannelsTileThePlate() {
        // CONSERVATION (item 24c): the 13 shreds + 12 channels exactly tile the plate width — nothing invented,
        // nothing lost. Each channel is exactly `kerfWidth` wide; the shreds make up the rest.
        let shreds = Kerf.shredRects(plateWidth: plateWidth, plateHeight: plateHeight,
                                     beamCount: beamCount, edgeInset: beamEdgeInset, kerfWidth: kerfWidth)
        let channels = Kerf.channelRects(plateWidth: plateWidth, plateHeight: plateHeight,
                                         beamCount: beamCount, edgeInset: beamEdgeInset, kerfWidth: kerfWidth)
        let shredSum = shreds.reduce(0) { $0 + $1.width }
        let channelSum = channels.reduce(0) { $0 + $1.width }
        XCTAssertEqual(channelSum, CGFloat(beamCount) * kerfWidth, accuracy: 0.001)          // 12 * 10 == 120
        XCTAssertEqual(shredSum + channelSum, plateWidth, accuracy: 0.001)                   // tile exactly
        // Every shred and every channel is full plate height.
        for r in shreds + channels { XCTAssertEqual(r.height, plateHeight, accuracy: 0.001) }
    }

    func test_kerf_eachShredNarrowerThanCleanSplit_byTheKerfItLost() {
        // Item 24c: each shred is PHYSICALLY NARROWER than a clean geometric split by the kerf it lost on each
        // cut side. The two OUTER shreds lose kerf on ONE side only (their outer edge is uncut — item 24b); the
        // inner shreds lose kerf on BOTH sides. Verify directly against the beam geometry.
        let centres = Kerf.beamCentresX(plateWidth: plateWidth, beamCount: beamCount, edgeInset: beamEdgeInset)
        let shreds = Kerf.shredRects(plateWidth: plateWidth, plateHeight: plateHeight,
                                     beamCount: beamCount, edgeInset: beamEdgeInset, kerfWidth: kerfWidth)
        let half = kerfWidth / 2
        // Shred 0: plate left edge … first beam's left kerf wall. Outer (left) edge UNCUT.
        XCTAssertEqual(shreds.first!.minX, 0, accuracy: 0.001)
        XCTAssertEqual(shreds.first!.maxX, centres.first! - half, accuracy: 0.001)
        // Last shred: last beam's right kerf wall … plate right edge. Outer (right) edge UNCUT.
        XCTAssertEqual(shreds.last!.maxX, plateWidth, accuracy: 0.001)
        XCTAssertEqual(shreds.last!.minX, centres.last! + half, accuracy: 0.001)
        // An inner shred (k) runs between beam k-1's right wall and beam k's left wall — lost a full `half` on
        // each side, so it is exactly `kerfWidth` narrower than the clean centre-to-centre span between the beams.
        for k in 1..<shreds.count - 1 {
            let cleanSpan = centres[k] - centres[k - 1]              // clean geometric slice (beam to beam)
            XCTAssertEqual(shreds[k].width, cleanSpan - kerfWidth, accuracy: 0.001)
            XCTAssertEqual(shreds[k].minX, centres[k - 1] + half, accuracy: 0.001)
            XCTAssertEqual(shreds[k].maxX, centres[k] - half, accuracy: 0.001)
        }
    }

    func test_kerf_shredsAndChannelsAlternate_withNoOverlapNoGap() {
        // The shreds and channels strictly alternate left-to-right and meet edge-to-edge: shred 0, channel 0,
        // shred 1, channel 1, …, channel 11, shred 12. Each channel's left edge is the previous shred's right
        // edge and its right edge is the next shred's left edge — the kerf and the slices interlock with no
        // overlap and no gap (the tiling the conservation test sums).
        let shreds = Kerf.shredRects(plateWidth: plateWidth, plateHeight: plateHeight,
                                     beamCount: beamCount, edgeInset: beamEdgeInset, kerfWidth: kerfWidth)
        let channels = Kerf.channelRects(plateWidth: plateWidth, plateHeight: plateHeight,
                                         beamCount: beamCount, edgeInset: beamEdgeInset, kerfWidth: kerfWidth)
        for i in 0..<channels.count {
            XCTAssertEqual(channels[i].minX, shreds[i].maxX, accuracy: 0.001, "channel \(i) starts where shred \(i) ends")
            XCTAssertEqual(channels[i].maxX, shreds[i + 1].minX, accuracy: 0.001, "channel \(i) ends where shred \(i+1) starts")
        }
    }

    func test_kerf_isSymmetric_aboutThePlateCentre() {
        // The whole cut is mirror-symmetric about the plate's vertical centre line (item 24 — the edge insets and
        // even spacing are symmetric, so shred k and shred (12-k) are mirror images, same width).
        let shreds = Kerf.shredRects(plateWidth: plateWidth, plateHeight: plateHeight,
                                     beamCount: beamCount, edgeInset: beamEdgeInset, kerfWidth: kerfWidth)
        let n = shreds.count
        for k in 0..<n {
            let mirror = shreds[n - 1 - k]
            XCTAssertEqual(shreds[k].width, mirror.width, accuracy: 0.001, "shred \(k) width != mirror")
            // The mirror's centre is reflected across plateWidth/2.
            XCTAssertEqual(shreds[k].midX, plateWidth - mirror.midX, accuracy: 0.001, "shred \(k) not mirror-positioned")
        }
    }

    func test_kerf_degenerateBeamCount_returnsWholePlateAsOneShred() {
        // Zero beams = no cut: the whole plate is a single shred (the guard the renderer falls back to so a
        // misconfigured count can never produce an empty composition).
        let shreds = Kerf.shredRects(plateWidth: plateWidth, plateHeight: plateHeight,
                                     beamCount: 0, edgeInset: beamEdgeInset, kerfWidth: kerfWidth)
        XCTAssertEqual(shreds.count, 1)
        XCTAssertEqual(shreds[0].minX, 0, accuracy: 0.001)
        XCTAssertEqual(shreds[0].width, plateWidth, accuracy: 0.001)
    }

    // MARK: - shred pass-through formation (the straight-through feed, no wave, issue #153 item 26)

    // The shipped shred-feed constant (LaserCurtainCut): the extra past-the-beam over-travel that carries every
    // shred off the screen top once the picture has fed through.
    private let shredExtraLift: CGFloat = 520

    func test_shredFormation_liftIsIndependentOfShredIndex_sameHeightAcrossTheComb() {
        // THE WHOLE POINT OF ITEM 26 (Carl: "the shreds would move to the other side at the same height, literally
        // across the screen, not in this wave pattern"). The lift is a pure function of the GLOBAL progress with no
        // `i`, so at any single instant EVERY shred — the far-left, the far-right, every one between — lifts by the
        // SAME amount and emerges at the SAME height. We assert the law directly: the lift takes only `progress`.
        // (The old per-index `staggeredProgress(i)` made shred 12 lag shred 0 by `12 * 0.012`; that wave is gone.)
        for p in stride(from: 0.0, through: 1.0, by: 0.1) {
            let lift = ShredFormation.extraLift(progress: p, extraLift: shredExtraLift)
            // Same value for the whole comb at this progress — there is no index to vary it. A second call with the
            // same progress is byte-equal (the function is total over `progress` alone).
            XCTAssertEqual(lift, ShredFormation.extraLift(progress: p, extraLift: shredExtraLift))
            XCTAssertEqual(lift, CGFloat(p) * shredExtraLift, accuracy: 0.0001)
        }
    }

    func test_shredFormation_liftIsLinearAndMonotonic_zeroAtRest_fullAtEnd() {
        // The comb feeds straight up: lift 0 at first beam contact (`progress == 0`), `extraLift` at full feed
        // (`progress == 1`), linear and strictly increasing between — a rigid translation, no easing wave.
        XCTAssertEqual(ShredFormation.extraLift(progress: 0, extraLift: shredExtraLift), 0, accuracy: 0.0001)
        XCTAssertEqual(ShredFormation.extraLift(progress: 1, extraLift: shredExtraLift), shredExtraLift, accuracy: 0.0001)
        XCTAssertEqual(ShredFormation.extraLift(progress: 0.5, extraLift: shredExtraLift), shredExtraLift / 2, accuracy: 0.0001)
        var previous = ShredFormation.extraLift(progress: 0, extraLift: shredExtraLift)
        for p in stride(from: 0.05, through: 1.0, by: 0.05) {
            let lift = ShredFormation.extraLift(progress: p, extraLift: shredExtraLift)
            XCTAssertGreaterThan(lift, previous, "lift must rise monotonically with progress (rigid feed)")
            previous = lift
        }
    }

    func test_shredFormation_knitIsPixelEqual_zeroLiftAndFullOpacityAtRest() {
        // THE PULL-BACK KNIT (item 26 constraint: "Pull-back knit must remain pixel-equal"). At `progress == 0`
        // the comb is at rest — zero lift, full opacity — pixel-identical to before the wave was removed (the old
        // path was `0 * extraLift == 0` and `1 - 0 == 1`, the same). So pulling the plate back below the beam
        // rejoins the strip exactly, and the parent's heal closes it whole. This is the regression that guarantees
        // retiring the stagger touched only the IN-FLIGHT distribution, never the rest state.
        XCTAssertEqual(ShredFormation.extraLift(progress: 0, extraLift: shredExtraLift), 0, accuracy: 0.0001)
        XCTAssertEqual(ShredFormation.opacity(progress: 0), 1, accuracy: 0.0001)
    }

    func test_shredFormation_opacityFadesUniformly_clampedZeroToOne() {
        // The fade is `1 - progress`, the SAME for every shred (no per-index wave), clamped to [0,1]. Opaque at
        // rest, gone at full feed, and a degenerate out-of-range progress can't drive opacity past the legal band.
        XCTAssertEqual(ShredFormation.opacity(progress: 0), 1, accuracy: 0.0001)
        XCTAssertEqual(ShredFormation.opacity(progress: 0.25), 0.75, accuracy: 0.0001)
        XCTAssertEqual(ShredFormation.opacity(progress: 1), 0, accuracy: 0.0001)
        XCTAssertEqual(ShredFormation.opacity(progress: 1.5), 0, accuracy: 0.0001)   // clamped, no negative alpha
        XCTAssertEqual(ShredFormation.opacity(progress: -0.5), 1, accuracy: 0.0001)  // clamped, no >1 alpha
    }

    func test_shredFormation_negativeProgress_doesNotPushCombDownward() {
        // A degenerate negative progress (a pull-back overshoot below first contact) must not invert the lift and
        // shove the comb DOWN past its rest line — it floors at 0 (the rest comb), so the knit can't be breached
        // from below.
        XCTAssertEqual(ShredFormation.extraLift(progress: -0.3, extraLift: shredExtraLift), 0, accuracy: 0.0001)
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

    // MARK: - the loupe pan DOCK on both axes (issue #153 item 34 — the vertical-peel fix)

    // THE DOCK LAW (item 34): at any zoom/pan the photo's visible edges may never retreat INSIDE the aperture on
    // EITHER axis. The clamp's content extent is the PHOTO's aspect-fit rect (`fitContent`), magnified by zoom —
    // NOT the aperture. On a LETTERBOXED axis (`fitContent.dim < aperture.dim`) the old aperture-as-content clamp
    // overstated the photo's extent and let its edge drift in off the aperture wall; these pin that it can't.

    func test_panClamp_letterboxedAxis_zeroPanUntilContentExceedsAperture() {
        // A WIDTH-FIT photo (the photo is wider-aspect than the aperture, so `fit.width == aperture.width` and
        // `fit.height < aperture.height` — letterboxed top/bottom; Carl's vertical-peel case). At 1x the photo
        // does not fill the aperture's HEIGHT, so the vertical pan MUST be pinned to 0 (docked). The old clamp
        // reported a positive vertical overflow here and let the top edge peel in — the exact bug.
        let aperture = CGSize(width: 400, height: 400)
        let fitContent = CGSize(width: 400, height: 250)   // width-fit, letterboxed vertically
        // Just above fit so the zoom gate opens, but the content height (250 * 1.2 = 300) is still < 400 -> dock.
        let clamped = InspectClamp.clampedPan(CGSize(width: 0, height: -200),
                                              fitContent: fitContent, aperture: aperture, zoom: 1.2, fitZoom: fitZoom)
        XCTAssertEqual(clamped.height, 0, accuracy: 0.001, "letterboxed axis must not pan until content exceeds the aperture")
        // The horizontal axis at the same zoom DOES exceed (400 * 1.2 = 480 > 400) -> it can pan to half the overflow.
        let overflowX = (fitContent.width * 1.2 - aperture.width) / 2   // 40
        let wide = InspectClamp.clampedPan(CGSize(width: 999, height: 0),
                                           fitContent: fitContent, aperture: aperture, zoom: 1.2, fitZoom: fitZoom)
        XCTAssertEqual(wide.width, overflowX, accuracy: 0.001)
    }

    func test_panClamp_letterboxedAxis_docksToContentExtentOnceItExceeds() {
        // Same width-fit photo, now zoomed enough that the content HEIGHT finally exceeds the aperture. The
        // vertical bound is HALF the (content - aperture) overflow, measured against the PHOTO's extent
        // (`fit.height * zoom`), never the aperture's — so the top/bottom edge docks flush, never inside.
        let aperture = CGSize(width: 400, height: 400)
        let fitContent = CGSize(width: 400, height: 250)
        let zoom: CGFloat = 2                                   // content height 250*2 = 500 > 400
        let overflowY = (fitContent.height * zoom - aperture.height) / 2   // 50
        let clampedDown = InspectClamp.clampedPan(CGSize(width: 0, height: -999),
                                                  fitContent: fitContent, aperture: aperture, zoom: zoom, fitZoom: fitZoom)
        XCTAssertEqual(clampedDown.height, -overflowY, accuracy: 0.001)
        let clampedUp = InspectClamp.clampedPan(CGSize(width: 0, height: 999),
                                                fitContent: fitContent, aperture: aperture, zoom: zoom, fitZoom: fitZoom)
        XCTAssertEqual(clampedUp.height, overflowY, accuracy: 0.001)
        // And the WRONG (aperture-extent) bound would have been (400*2-400)/2 = 200 — four times too far. Prove
        // the new bound is the content one, not the aperture one.
        XCTAssertNotEqual(overflowY, (aperture.height * zoom - aperture.height) / 2)
    }

    func test_panClamp_tallFitPhoto_horizontalIsTheLetterboxedAxis() {
        // The mirror case: a TALL-aspect photo height-fits the aperture (`fit.height == aperture.height`,
        // `fit.width < aperture.width` — letterboxed LEFT/RIGHT). Now the HORIZONTAL is the docked axis and the
        // vertical the free one; the same law applies, so neither edge ever retreats inside.
        let aperture = CGSize(width: 400, height: 600)
        let fitContent = CGSize(width: 300, height: 600)   // height-fit, letterboxed horizontally
        let zoom: CGFloat = 1.2
        // Horizontal content 300*1.2 = 360 < 400 -> docked (zero pan), the letterboxed axis.
        let h = InspectClamp.clampedPan(CGSize(width: -200, height: 0),
                                        fitContent: fitContent, aperture: aperture, zoom: zoom, fitZoom: fitZoom)
        XCTAssertEqual(h.width, 0, accuracy: 0.001)
        // Vertical content 600*1.2 = 720 > 600 -> pans to half the (content - aperture) overflow.
        let overflowY = (fitContent.height * zoom - aperture.height) / 2   // 60
        let v = InspectClamp.clampedPan(CGSize(width: 0, height: -999),
                                        fitContent: fitContent, aperture: aperture, zoom: zoom, fitZoom: fitZoom)
        XCTAssertEqual(v.height, -overflowY, accuracy: 0.001)
    }

    func test_panClamp_noLetterbox_isByteIdenticalToTheApertureExtent() {
        // When the photo EXACTLY fills the aperture (`fitContent == aperture`, no letterbox) the new content-extent
        // clamp is byte-identical to the historical aperture-extent formula — so the no-letterbox baseline the
        // suite already pins is unchanged. Cross-check at 2x and 8x, both axes.
        let aperture = CGSize(width: 300, height: 400)
        for zoom in [CGFloat(2), 8] {
            let viaContent = InspectClamp.clampedPan(CGSize(width: 9_999, height: -9_999),
                                                     fitContent: aperture, aperture: aperture, zoom: zoom, fitZoom: fitZoom)
            let viaForward = InspectClamp.clampedPan(CGSize(width: 9_999, height: -9_999),
                                                     aperture: aperture, zoom: zoom, fitZoom: fitZoom)
            XCTAssertEqual(viaContent, viaForward)
            XCTAssertEqual(viaContent.width, (aperture.width * zoom - aperture.width) / 2, accuracy: 0.001)
            XCTAssertEqual(viaContent.height, -(aperture.height * zoom - aperture.height) / 2, accuracy: 0.001)
        }
    }

    func test_panClamp_atFit_bothAxesZero_evenLetterboxed() {
        // At (or below) fit there is nothing to pan on EITHER axis, letterbox or not — the gate returns .zero.
        let aperture = CGSize(width: 400, height: 400)
        let fitContent = CGSize(width: 400, height: 250)
        XCTAssertEqual(InspectClamp.clampedPan(CGSize(width: 80, height: -40),
                                               fitContent: fitContent, aperture: aperture, zoom: 1, fitZoom: fitZoom), .zero)
    }

    // MARK: - the loupe film-frame region (the overscan fix, wave-4 item 13 / Carl test item 11)

    // The loupe's safe-edge margin (LightTableInspectEditor.safeEdgeMargin): the perforation rows clear the
    // Dynamic Island / home indicator by this much beyond the raw safe insets.
    private let loupeEdgeMargin: CGFloat = 4
    // The film rebate band + its punched sprocket-hole row — `NegativeTrimGeometry.rebate` / `.holeSize.height`,
    // the single source (NegativeTrimFrame.swift): each rebate is a 26pt black band, with a 14pt-tall hole row
    // centred in it (so the holes span band-local 6…20pt). The bottom rebate (and its holes) must land STRICTLY
    // inside the screen, not clipped at the glass edge. Read from the shared symbols so this suite can never
    // drift from the render (a prior drift in exactly this class is documented at `loupeGutter` below).
    private let loupeRebate: CGFloat = NegativeTrimGeometry.rebate
    private let loupeHoleHeight: CGFloat = NegativeTrimGeometry.holeSize.height
    // The loupe's left/right picture gutter (LightTableInspectEditor.frameGutter): the aperture is the region
    // inset by this on each side, so the aperture width is `region.width - 2 * gutter`.
    //
    // ZERO, because the loupe renders FULL-BLEED (K1): every loupe call site builds its `NegativeTrimFrame` with
    // `trimHidden: true`, so there is no film rebate and no inter-frame gutter to inset by — "the aperture IS the
    // whole region and the photo fills the screen width edge to edge". This constant duplicates production's
    // `frameGutter` and had drifted: it still read 6 long after production went to 0. The gutter is a SYMMETRIC
    // inset, so the centring assertion below held either way and never caught the drift — which is exactly why
    // it is worth stating the real value rather than a plausible-looking one.
    private let loupeGutter: CGFloat = 0
    // The top-right corner chrome geometry (LightTableInspectEditor.chromeControlSize / chromeCornerInset): the
    // exit disc is a `chromeControlSize`-pt circle sitting `chromeCornerInset` in from the trailing glass edge.
    private let loupeChromeControlSize: CGFloat = 46
    private let loupeChromeCornerInset: CGFloat = 18

    func test_loupeRegion_clearsRealInsets_soBothRebateBandsAreFullyOnScreen() {
        // The rig sim insets that DEFEATED the old (nested-GeometryReader) loupe: the table's top-level reader
        // measures top 101 / bottom 34 on an 862pt screen, but the loupe's nested reader reported (0, 0), so the
        // film inset by only the 4pt margin and the bottom hole row clipped at the glass. With the MEASURED insets
        // threaded in, the region must clear them entirely.
        let screen = CGSize(width: 390, height: 862)
        let safeTop: CGFloat = 101
        let safeBottom: CGFloat = 34
        let region = LoupeFrame.region(screen: screen, safeTop: safeTop, safeBottom: safeBottom, edgeMargin: loupeEdgeMargin)

        // The region is full width and inset top/bottom by the real insets + the margin (NOT by the margin alone).
        XCTAssertEqual(region.minX, 0, accuracy: 0.0001)
        XCTAssertEqual(region.width, screen.width, accuracy: 0.0001)
        XCTAssertEqual(region.minY, safeTop + loupeEdgeMargin, accuracy: 0.0001)      // 105, not 4
        XCTAssertEqual(region.maxY, screen.height - safeBottom - loupeEdgeMargin, accuracy: 0.0001)  // 824, not 858

        // THE BUG GATE. The full BOTTOM rebate band — and the bottom edge of its hole row — must sit strictly
        // inside the screen with margin to the glass edge. The holes are centred in the band, so the row's bottom
        // edge is `region.maxY - (rebate - holeHeight)/2`. Both clear the screen height (the old region's maxY was
        // 858 on a 862pt screen — a 4pt sliver — so the 26pt band ran off; here maxY is 824 with a full 38pt below).
        XCTAssertLessThan(region.maxY, screen.height)
        let bottomRebateTop = region.maxY - loupeRebate
        XCTAssertGreaterThan(bottomRebateTop, safeBottom)                              // band starts above the home indicator
        let holeRowBottom = region.maxY - (loupeRebate - loupeHoleHeight) / 2
        XCTAssertLessThan(holeRowBottom, screen.height - safeBottom)                   // the punched holes clear the safe edge

        // And symmetrically at the top: the top rebate band + its hole row clear the Dynamic Island inset.
        XCTAssertGreaterThan(region.minY, safeTop)
        let topRebateBottom = region.minY + loupeRebate
        let topHoleRowTop = region.minY + (loupeRebate - loupeHoleHeight) / 2
        XCTAssertGreaterThan(topHoleRowTop, safeTop)                                   // top holes clear the island
        XCTAssertLessThan(topRebateBottom, screen.height - safeBottom)
    }

    func test_loupeRegion_nestedZeroInsets_wouldOverscan_provingTheThreadingMatters() {
        // The DEFEATED path, pinned as a negative: had the loupe kept reading its nested GeometryReader's zeros,
        // the region would inset by only the 4pt margin and the 26pt bottom rebate (maxY 858 on 862pt) would
        // overrun the safe bottom — the exact overscan Carl reported. This documents WHY the insets must be
        // threaded: with (0, 0) the bottom rebate band crosses into the home-indicator zone.
        let screen = CGSize(width: 390, height: 862)
        let safeBottom: CGFloat = 34
        let zeroRegion = LoupeFrame.region(screen: screen, safeTop: 0, safeBottom: 0, edgeMargin: loupeEdgeMargin)
        let bottomRebateTop = zeroRegion.maxY - loupeRebate
        XCTAssertGreaterThan(bottomRebateTop, screen.height - safeBottom)              // band intrudes into the safe bottom — the bug
    }

    func test_loupeRegion_degenerateInsets_clampHeightNonNegative() {
        // Pathological insets larger than the screen must not yield a negative height (no crash / inverted rect).
        let region = LoupeFrame.region(screen: CGSize(width: 390, height: 100),
                                       safeTop: 200, safeBottom: 200, edgeMargin: loupeEdgeMargin)
        XCTAssertEqual(region.height, 0, accuracy: 0.0001)
        XCTAssertEqual(region.width, 390, accuracy: 0.0001)
    }

    // MARK: - the loupe safe-area preference (issue #153 items 12 + 14 — device-zero insets)

    func test_loupeSafeArea_prefersHostInsets_whenHostHasRealTop() {
        // On a real device the nested reader is zero but the host captured the true insets at the viewfinder root;
        // the loupe must inset by the HOST values (top 59 / bottom 34), not the device-zero nested reader — the
        // fix for the invisible exit / chip / collapsed handle region (the chrome under the Dynamic Island).
        let chosen = LoupeFrame.loupeSafeArea(hostTop: 59, hostBottom: 34, nestedTop: 0, nestedBottom: 0)
        XCTAssertEqual(chosen.top, 59, accuracy: 0.0001)
        XCTAssertEqual(chosen.bottom, 34, accuracy: 0.0001)
    }

    func test_loupeSafeArea_fallsBackToNested_whenHostPassedNothing() {
        // The sim path (and any non-host caller / preview): the host passed `.zero`, so fall back to the nested
        // reader, which on the SIM reports the real insets — so the sim keeps rendering the loupe correctly.
        let chosen = LoupeFrame.loupeSafeArea(hostTop: 0, hostBottom: 0, nestedTop: 62, nestedBottom: 34)
        XCTAssertEqual(chosen.top, 62, accuracy: 0.0001)
        XCTAssertEqual(chosen.bottom, 34, accuracy: 0.0001)
    }

    func test_loupeSafeArea_chromeClearsTheStatusBar_onlyWithTheHostInsets() {
        // The load-bearing consequence: the loupe chrome pads its 46pt exit disc from `safeTop + edgeMargin`. With
        // the device-zero nested top the disc top sits at 4pt — UNDER the Dynamic Island (Carl's invisible exit).
        // With the host's real top the whole 46pt hit area clears the status-bar band. This pins WHY the
        // preference order matters, in the same terms as the device repro.
        let edgeMargin: CGFloat = 4
        let discHeight: CGFloat = 46
        let statusBarApproxBottom: CGFloat = 59      // iPhone 17 Pro status-bar / Island band, ~59pt
        let deviceZero = LoupeFrame.loupeSafeArea(hostTop: 0, hostBottom: 0, nestedTop: 0, nestedBottom: 0)
        let withHost = LoupeFrame.loupeSafeArea(hostTop: 59, hostBottom: 34, nestedTop: 0, nestedBottom: 0)
        XCTAssertLessThan(deviceZero.top + edgeMargin, statusBarApproxBottom,
                          "device-zero: the disc top falls inside the status-bar band — invisible (the bug)")
        XCTAssertGreaterThanOrEqual(withHost.top + edgeMargin + discHeight, statusBarApproxBottom,
                                    "host insets: the whole 46pt disc clears the status-bar band — visible (the fix)")
    }

    // MARK: - the loupe TRUE-SCREEN-SIZE preference + the width fix (issue #153 item 22 — device overflow)

    func test_loupeScreenSize_prefersHostSize_whenItDisagreesWithNested() {
        // DEVICE TRUTH (build-394 `-LoupeDiagnostic` dump, iPhone 17 Pro): the loupe's own nested GeometryReader
        // reported the screen as 583.5 x 892, where the REAL glass the host captured at the viewfinder root is
        // ~402 x 874 — width inflated ~45%. The loupe must lay out against the HOST size; the nested reader is
        // lying. (The 181.5pt width divergence clears any sane agreement tolerance by a mile.)
        let host = CGSize(width: 402, height: 874)
        let nested = CGSize(width: 583.5, height: 892)
        let chosen = LoupeFrame.loupeScreenSize(hostSize: host, nestedSize: nested)
        XCTAssertEqual(chosen.width, 402, accuracy: 0.0001)
        XCTAssertEqual(chosen.height, 874, accuracy: 0.0001)
    }

    func test_loupeScreenSize_fallsBackToNested_whenHostPassedZero() {
        // The sim path (and any non-host caller / preview / repro harness): the host passed `.zero`, so the loupe
        // falls back to its own nested reader — which on the SIM reports the real glass, so the sim renders
        // correctly. A zero host is never positively sized, so it can never win.
        let chosen = LoupeFrame.loupeScreenSize(hostSize: .zero, nestedSize: CGSize(width: 390, height: 844))
        XCTAssertEqual(chosen.width, 390, accuracy: 0.0001)
        XCTAssertEqual(chosen.height, 844, accuracy: 0.0001)
    }

    func test_loupeScreenSize_keepsNested_whenHostAgreesWithinTolerance() {
        // On a device where the two readers AGREE (a sub-point float wobble between two honest readers of the same
        // glass), the host must NOT be preferred over a rounding difference — otherwise a future device that
        // reports honestly through both paths would flip-flop. Within `agreeTolerance` the nested reader stands.
        let host = CGSize(width: 402.4, height: 874.2)
        let nested = CGSize(width: 402, height: 874)
        let chosen = LoupeFrame.loupeScreenSize(hostSize: host, nestedSize: nested, agreeTolerance: 1)
        XCTAssertEqual(chosen.width, 402, accuracy: 0.0001)     // the nested reader stands within tolerance
        XCTAssertEqual(chosen.height, 874, accuracy: 0.0001)
    }

    func test_loupeWidthFix_chosenGeometry_centresPhotoAndSeatsExitDiscInsideTheTrueGlass() {
        // THE WHOLE WIDTH FIX, end to end, in the device's measured numbers (issue #153 item 22). Host 402 x 874
        // with safe insets top 62 / bottom 34; the nested reader's lie is 583.5 x 892 with zero insets. The loupe
        // resolves the TRUE size (host, since it disagrees) and lays the region/aperture/fit/chrome out against it.
        let host = CGSize(width: 402, height: 874)
        let nested = CGSize(width: 583.5, height: 892)
        let hostSafeTop: CGFloat = 62
        let hostSafeBottom: CGFloat = 34

        let screen = LoupeFrame.loupeScreenSize(hostSize: host, nestedSize: nested)
        XCTAssertEqual(screen.width, 402, accuracy: 0.0001, "the loupe must lay out against the TRUE width")

        // The film region is full TRUE width; the aperture is the region inset by the gutter each side.
        let region = LoupeFrame.region(screen: screen, safeTop: hostSafeTop, safeBottom: hostSafeBottom,
                                       edgeMargin: loupeEdgeMargin)
        let apertureWidth = region.width - loupeGutter * 2
        let apertureMidX = region.minX + loupeGutter + apertureWidth / 2

        // CENTRING (item 22): `aspectFitRect` centres the photo inside the aperture, so the drawn photo's midX is
        // the aperture midX exactly. The acceptance bar is |photoMid - apertureMid| < 0.5.
        let portrait = CGSize(width: 3024, height: 4032)        // a real portrait capture — width-limited fit here
        let fit = aspectFitRect(imageSize: portrait, in: CGSize(width: apertureWidth, height: region.height))
        let photoMidXInAperture = fit.midX                      // fit is in aperture-local space, centred
        let photoMidXOnScreen = region.minX + loupeGutter + photoMidXInAperture
        XCTAssertLessThan(abs(photoMidXOnScreen - apertureMidX), 0.5,
                          "the photo must be centred on the real glass, not 43pt left (the overflow)")

        // EXIT DISC SEATED INSIDE THE TRUE GLASS (item 22 + 12): the trailing-aligned disc's right edge sits
        // `chromeCornerInset` in from the TRUE right edge, its left a further `chromeControlSize` in; both inside.
        let discRight = screen.width - loupeChromeCornerInset
        let discLeft = discRight - loupeChromeControlSize
        let discTop = hostSafeTop + loupeEdgeMargin              // the chrome pads from the host safe top + margin
        XCTAssertLessThan(discRight, screen.width, "the exit disc's right edge is inside the true glass")
        XCTAssertGreaterThan(discLeft, 0, "the whole disc is on the glass, not clipped at the left")
        XCTAssertGreaterThanOrEqual(discTop, hostSafeTop, "the disc top sits below the safe top (below the Island)")
    }

    func test_loupeWidthFix_nestedLie_wouldRunTheExitDiscOffTheRightEdge_provingTheFixMatters() {
        // THE DEFEATED PATH, pinned as a negative (issue #153 item 22). Had the loupe kept laying out against its
        // nested reader's inflated 583.5pt width, the trailing exit disc would sit at right-edge 565.5 — 163.5pt
        // PAST the real 402pt glass edge, off-screen (the device symptom: exit disc x 562…608). This documents WHY
        // the true size must be threaded: against the lie the disc is unreachable.
        let lieWidth: CGFloat = 583.5
        let trueWidth: CGFloat = 402
        let discRightAgainstLie = lieWidth - loupeChromeCornerInset
        XCTAssertGreaterThan(discRightAgainstLie, trueWidth,
                             "against the inflated width the disc runs off the real right edge — the bug")
    }

    func test_loupeWidthFix_trueGlassCentredOnGeoCentre_landsReelOnPhysicalCentre() {
        // THE CENTRING CONTRACT (issue #153 item 22 robustness — the review's unverified-centring concern). The
        // view pins the true-glass container's CENTRE at the nested reader's centre (`.position(geo/2)`) instead of
        // trusting SwiftUI to implicitly centre a smaller `.frame` inside the inflated `geo.size`. The diagnostic
        // hypothesis is that only the WIDTH scalar is inflated — the geo CENTRE still maps to the physical screen
        // centre — so this lands the reel + chrome on the real glass deterministically. Pin the arithmetic that the
        // `.position` enforces: the true-glass container's mid-x, placed at the geo mid-x, coincides with the geo
        // centre; and the reel's own `region.midX` (its internal centre) equals the true-glass half-width, so the
        // reel sits at the physical centre regardless of how wide the nested reader claimed to be.
        let geo = CGSize(width: 583.5, height: 892)          // the inflated nested reading
        let screen = LoupeFrame.loupeScreenSize(hostSize: CGSize(width: 402, height: 874), nestedSize: geo)
        XCTAssertEqual(screen.width, 402, accuracy: 0.0001)

        // `.position(geo/2)` places the true-glass container's centre at the geo centre. The reel centres on the
        // true glass internally (`region.midX == screen.width/2`), so on screen the reel's centre == geo centre.
        let region = LoupeFrame.region(screen: screen, safeTop: 62, safeBottom: 34, edgeMargin: loupeEdgeMargin)
        XCTAssertEqual(region.midX, screen.width / 2, accuracy: 0.0001,
                       "the reel centres on the true glass, not the inflated geo width")
        let reelCentreInGeo = geo.width / 2 + (region.midX - screen.width / 2)   // container centre (geo/2) + reel offset (0)
        XCTAssertEqual(reelCentreInGeo, geo.width / 2, accuracy: 0.0001,
                       "the reel lands on the geo centre — the physical screen centre under the width-scalar hypothesis")
    }

    // MARK: - A66: the 546-vs-375 phantom, at the seam that reconciles it

    func test_loupeScreenSize_reconcilesThe546Phantom_fromTheBuild2412Dump() {
        // THE SECOND DEVICE, AND THE SECOND SOURCE (A66, Carl 2026-08-13 on build 2412). The `-LoupeDiagnostic`
        // dump on an iPhone 12 mini recorded `screen 546 x 820` against `resolvedScreen 375 x 812` — the same
        // phantom the 17 Pro showed at 583.5, on a narrower glass. 546 is not arbitrary: it is 728 * 3/4, an
        // un-pinned `scaledToFill` of a 3:4 camera frame reporting its overflow as its layout size, which is
        // what `FrostedViewfinderBackdrop` did before it was contained.
        //
        // This resolver is the CATCH, and it held: handed the lie it still returns the real glass. What it could
        // not do is stop the lie reaching everything that does NOT consult it.
        let host = CGSize(width: 375, height: 812)
        let nested = CGSize(width: 546, height: 820)
        let chosen = LoupeFrame.loupeScreenSize(hostSize: host, nestedSize: nested)
        XCTAssertEqual(chosen.width, 375, accuracy: 0.0001, "the resolver must reject the 546 phantom")
        XCTAssertEqual(chosen.height, 812, accuracy: 0.0001)
    }

    func test_loupeScreenSize_withTheBackdropContained_theTwoReadersAgree_andTheAnswerIsUnchanged() {
        // THE STATE A66 PUTS THE APP IN. With the backdrop's fill pinned + clipped
        // (`FrostedBackdropContainmentTests`), the nested reader is no longer fed an inflated container, so it
        // reports the same glass the host captured. The resolver then takes its agreement path — and must land
        // on the SAME answer it reached by correcting the lie. This is what makes the containment monotone: the
        // loupe's geometry is identical whether the phantom is corrected downstream or never created upstream.
        let host = CGSize(width: 375, height: 812)
        let contained = CGSize(width: 375, height: 812)
        let chosen = LoupeFrame.loupeScreenSize(hostSize: host, nestedSize: contained)
        XCTAssertEqual(chosen.width, 375, accuracy: 0.0001)
        XCTAssertEqual(chosen.height, 812, accuracy: 0.0001)

        let corrected = LoupeFrame.loupeScreenSize(hostSize: host, nestedSize: CGSize(width: 546, height: 820))
        XCTAssertEqual(chosen.width, corrected.width, accuracy: 0.0001,
                       "contained and corrected must resolve to one geometry")
        XCTAssertEqual(chosen.height, corrected.height, accuracy: 0.0001)
    }

    func test_thePhantomGeo_slidesTheTrueGlassContainerOffTheRealGlass_bothOfCarlsSymptoms() {
        // WHY THE RESOLVER ALONE WAS NOT ENOUGH — the mechanism behind the two photographs. The loupe sizes its
        // true-glass container correctly (375, via the resolver above) and then pins its CENTRE at the ENCLOSING
        // geo's centre (`.position(x: geo.size.width / 2, …)`). That `.position` reads the phantom, which the
        // resolver never gets to touch: with geo 546 the centre lands at 273 instead of 187.5, so the whole
        // correctly-sized frame slides 85.5pt right.
        let trueWidth: CGFloat = 375
        let phantomWidth: CGFloat = 546

        let containerCentre = phantomWidth / 2
        let frameLeft = containerCentre - trueWidth / 2
        let frameRight = containerCentre + trueWidth / 2

        XCTAssertEqual(frameLeft, 85.5, accuracy: 0.0001,
                       "symptom 1: the frame is inset from the left edge instead of flush")
        XCTAssertGreaterThan(frameRight, trueWidth,
                             "symptom 2: the right edge — and the render-progress ring's vertical segments that "
                             + "ride it — hang off the glass")
        XCTAssertEqual(frameRight - trueWidth, 85.5, accuracy: 0.0001, "by exactly half the inflation")

        // And with the phantom gone the same arithmetic seats the frame flush on the glass, which is the
        // acceptance Carl reads off the device: frame edges at 0 and 375, nothing off-glass either side.
        let honestCentre = trueWidth / 2
        XCTAssertEqual(honestCentre - trueWidth / 2, 0, accuracy: 0.0001, "flush left")
        XCTAssertEqual(honestCentre + trueWidth / 2, trueWidth, accuracy: 0.0001, "flush right")
    }

    // MARK: - the loupe BOTTOM CHROME (the SCREEN-BOTTOM STACK — two overlays, zero reserve)

    /// The picture's aspect-fit RECT in screen space, computed exactly as
    /// `LightTableInspectEditor.loupePictureRect` does: the aperture is the region minus `chromeBottomReserve`
    /// (the loupe's own rebate/gutter are 0), the photo fits inside THAT, and the fit is shifted by the region's
    /// origin. The WHOLE rect, because the band is seated by the picture's left edge and width, and the scrim
    /// and the overlap reports come off its vertical span.
    ///
    /// `reserve` is a parameter so the invariance tests can ask "what would this be if the reserve came back?"
    /// without hand-copying the fit maths. Production — and the default here — is
    /// `LoupeChromeStack.apertureReserve`, which is ZERO.
    private func picture(imageSize: CGSize, region: CGRect, reserve: CGFloat? = nil) -> CGRect {
        let aperture = CGSize(width: region.width,
                              height: max(0, region.height - (reserve ?? loupeApertureReserve)))
        let fit = aspectFitRect(imageSize: imageSize, in: aperture)
        guard fit.width > 0, fit.height > 0 else { return .zero }
        return fit.offsetBy(dx: region.minX, dy: region.minY)
    }

    /// The production reserve, read through the live-gated signature so these tests exercise the same call the
    /// editor makes.
    private var loupeApertureReserve: CGFloat {
        LoupeChromeStack.apertureReserve(hasTransport: true, hasBand: true)
    }

    /// Carl's iPhone 17 Pro, portrait — the glass every loupe chrome defect has been measured on. Region
    /// `(0, 63, 402, 773)`, floor at 836.
    private var chromeRegionPortrait: CGRect {
        LoupeFrame.region(screen: CGSize(width: 402, height: 874), safeTop: 59, safeBottom: 34,
                          edgeMargin: loupeEdgeMargin)
    }

    /// The same phone rotated. Region `(0, 4, 874, 373)`, floor at 377. Landscape is where every one of these
    /// laws is hardest — the region is short, so a fit is height-limited and the picture is much narrower than
    /// the glass.
    private var chromeRegionLandscape: CGRect {
        LoupeFrame.region(screen: CGSize(width: 874, height: 402), safeTop: 0, safeBottom: 21,
                          edgeMargin: loupeEdgeMargin)
    }

    private var wide16x9: CGSize { CGSize(width: 1920, height: 1080) }
    private var tall9x16: CGSize { CGSize(width: 1080, height: 1920) }

    // MARK: THE REGRESSION GUARD — the reserve is zero, so the photo cannot resize OR shrink

    /// THE FOUNDER'S TWO COMPLAINTS, IN ONE ASSERTION.
    ///
    /// First he filmed the loupe photo CHANGING SIZE: it shrank when a video's transport mounted, shrank again a
    /// third of a point when the clip's row finished measuring, and grew when a pinch past fit took the
    /// Lens/Provenance band away. C3 fixed that by making the reserve an unconditional 65pt. Then he tested THAT
    /// on device and rejected it too: a still permanently lost 65pt to an empty strip.
    ///
    /// So the reserve is zero, and the flags stay on the signature (with the editor still passing its live
    /// state) precisely so this test can be written. If anyone re-gates it, or re-introduces a constant, this is
    /// what fails.
    func test_apertureReserve_isZero_inEveryChromeState() {
        for hasTransport in [true, false] {
            for hasBand in [true, false] {
                XCTAssertEqual(LoupeChromeStack.apertureReserve(hasTransport: hasTransport, hasBand: hasBand), 0,
                               accuracy: 0.0001,
                               "transport=\(hasTransport) band=\(hasBand): the picture reserves nothing")
            }
        }
    }

    /// The reserve must not follow the MEASURED row either. The measurement lands when the row mounts, so a
    /// reserve that tracked it would shrink the picture exactly as a clip finished loading — 0.33pt at default
    /// Dynamic Type, 7.33pt at large. The SEAT tracks it; nothing else does.
    func test_apertureReserve_doesNotFollowAMeasuredTallerTransport() {
        XCTAssertEqual(LoupeChromeStack.apertureReserve(hasTransport: true, hasBand: true,
                                                        transportHeight: 72.33), 0, accuracy: 0.0001)
        XCTAssertEqual(LoupeChromeStack.effectiveTransportHeight(measured: 72.33), 72.33, accuracy: 0.0001,
                       "the SEAT does follow the measurement — that is the AN-T4 half of the contract")
    }

    /// THE PICTURE IS THE SAME SIZE IN EVERY CHROME STATE, in both orientations, at both aspects.
    ///
    /// The four gate combinations ARE the four states the founder filmed: a still (no transport) vs a ready
    /// video, and fit (band shown) vs zoomed (`showsBottomBand` is the loupe's zoom gate, so `hasBand: false` IS
    /// the zoomed case). Zoom itself cannot enter the aperture maths at all — the loupe magnifies the drawn
    /// content INSIDE a fixed aperture with `scaleEffect` — so pinning the aperture across the band gate pins
    /// the whole zoom axis.
    func test_loupePicture_isIdenticalInEveryChromeState_inBothOrientations_atBothAspects() {
        for (label, region) in [("portrait", chromeRegionPortrait), ("landscape", chromeRegionLandscape)] {
            for (aspect, image) in [("16:9", wide16x9), ("9:16", tall9x16)] {
                var seen: [CGRect] = []
                for hasTransport in [true, false] {
                    for hasBand in [true, false] {
                        let reserve = LoupeChromeStack.apertureReserve(hasTransport: hasTransport,
                                                                       hasBand: hasBand)
                        seen.append(picture(imageSize: image, region: region, reserve: reserve))
                    }
                }
                for rect in seen {
                    XCTAssertEqual(rect, seen[0],
                                   "\(label)/\(aspect): the picture must not change size or position with the chrome")
                }
                XCTAssertGreaterThan(seen[0].height, 0, "\(label)/\(aspect): sanity — a real fit")
            }
        }
    }

    /// WHAT DROPPING C3's RESERVE GAVE BACK, stated in points so the change has a number rather than a story.
    /// A height-limited fit gets the whole 65pt back (and the width that goes with it); a width-limited fit was
    /// never shortened by the reserve, only pushed 32.5pt down the glass, so it recovers its position.
    func test_loupePicture_usesTheWholeRegion_recordingWhatTheC3ReserveCost() {
        let c3Reserve = LoupeTransportRow.height          // the 65pt strip C3 took unconditionally

        // LANDSCAPE 16:9 — height-limited, so the reserve cost real picture.
        let landscapeNow = picture(imageSize: wide16x9, region: chromeRegionLandscape)
        let landscapeUnderC3 = picture(imageSize: wide16x9, region: chromeRegionLandscape, reserve: c3Reserve)
        XCTAssertEqual(landscapeNow.height, 373, accuracy: 0.001, "the full region height")
        XCTAssertEqual(landscapeUnderC3.height, 308, accuracy: 0.001, "region minus C3's 65pt strip")
        XCTAssertEqual(landscapeNow.width, 663.1111, accuracy: 0.001)
        XCTAssertEqual(landscapeUnderC3.width, 547.5556, accuracy: 0.001,
                       "115.6pt of width went with the 65pt of height")

        // PORTRAIT 9:16 — C3's reserve flipped this fit from width-limited to height-limited.
        let portraitNow = picture(imageSize: tall9x16, region: chromeRegionPortrait)
        let portraitUnderC3 = picture(imageSize: tall9x16, region: chromeRegionPortrait, reserve: c3Reserve)
        XCTAssertEqual(portraitNow.height, 714.6667, accuracy: 0.001)
        XCTAssertEqual(portraitNow.width, 402, accuracy: 0.001, "width-limited: the picture spans the glass")
        XCTAssertEqual(portraitUnderC3.height, 708, accuracy: 0.001)
        XCTAssertEqual(portraitUnderC3.width, 398.25, accuracy: 0.001)

        // PORTRAIT 16:9 — width-limited either way, so the SIZE was never the complaint here; only the vertical
        // centre moved, by half the reserve.
        let wideNow = picture(imageSize: wide16x9, region: chromeRegionPortrait)
        let wideUnderC3 = picture(imageSize: wide16x9, region: chromeRegionPortrait, reserve: c3Reserve)
        XCTAssertEqual(wideNow.size, wideUnderC3.size)
        XCTAssertEqual(wideNow.midY - wideUnderC3.midY, c3Reserve / 2, accuracy: 0.001)
    }

    // MARK: placement — both rows on the screen's floor, band nearest the edge

    /// THE ORDER AND THE ANCHOR, in one test. The band's bottom edge is the region's floor (already inside the
    /// real safe inset, so it clears the home indicator); the transport's bottom edge is the band's TOP edge, so
    /// the two are stacked with the band nearest the glass. That replaces C3's "band on the picture's bottom
    /// edge, transport in a reserved strip below it".
    func test_chromeStack_bothRowsSeatOnTheScreenFloor_bandNearestTheEdge() {
        let region = chromeRegionPortrait
        let s = LoupeChromeStack.placement(pictureRect: picture(imageSize: wide16x9, region: region),
                                           region: region)

        XCTAssertEqual(s.bandBottomY, region.maxY, accuracy: 0.0001,
                       "the band's bottom edge IS the screen's safe floor")
        XCTAssertEqual(s.bandBottomY, 836, accuracy: 0.0001, "874 glass minus a 34 inset minus the 4pt margin")
        XCTAssertEqual(s.transportBottomY, region.maxY - LoupeChromeStack.bandHeight, accuracy: 0.0001,
                       "the transport is stacked directly on top of the band — no gap, nothing between them")
        XCTAssertLessThan(s.transportBottomY, s.bandBottomY, "band nearest the screen edge, transport above it")
    }

    /// NEITHER SEAT READS THE PICTURE. Three wildly different fits — a letterboxed 16:9, a nearly-full-height
    /// 9:16, and the degenerate mid-render case — must all place the rows on exactly the same two lines. This is
    /// the "no movement" half of the founder's instruction: paging between a landscape and a portrait photo
    /// cannot slide the chrome.
    func test_chromeStack_rowSeatsDoNotMoveWithThePicture() {
        let region = chromeRegionPortrait
        let seats = [wide16x9, tall9x16].map {
            LoupeChromeStack.placement(pictureRect: picture(imageSize: $0, region: region), region: region)
        } + [LoupeChromeStack.placement(pictureRect: .zero, region: region)]

        for s in seats {
            XCTAssertEqual(s.bandBottomY, seats[0].bandBottomY, accuracy: 0.0001)
            XCTAssertEqual(s.transportBottomY, seats[0].transportBottomY, accuracy: 0.0001)
        }
    }

    /// NOR DOES EITHER SEAT READ THE MEASURED TRANSPORT HEIGHT. Under large Dynamic Type the mounted row
    /// measures 72.33 against a composed 65; the seat has to fit it, but a row whose BOTTOM edge moved when that
    /// measurement landed would visibly jump as a clip finished loading. Bottom-pinned means the surplus grows
    /// UPWARD over the picture and nothing else changes — including the band below it.
    func test_chromeStack_rowSeatsDoNotMoveWhenTheTransportMeasuresTaller() {
        let region = chromeRegionPortrait
        let pic = picture(imageSize: wide16x9, region: region)
        let composed = LoupeChromeStack.placement(pictureRect: pic, region: region)
        let tall = LoupeChromeStack.placement(pictureRect: pic, region: region,
                                              transportHeight: LoupeTransportRow.height(extraStackedChildren: [19]))

        XCTAssertEqual(tall.transportBottomY, composed.transportBottomY, accuracy: 0.0001)
        XCTAssertEqual(tall.bandBottomY, composed.bandBottomY, accuracy: 0.0001)
        XCTAssertEqual(tall.bandWidth, composed.bandWidth, accuracy: 0.0001)
        XCTAssertEqual(tall.bandScrim, composed.bandScrim, "a taller transport cannot change the band's scrim")
    }

    /// LANDSCAPE (the repo rule: every affordance works in both orientations). Rotated, the region is only 373pt
    /// tall and a 16:9 photo fills it top to bottom, so this is the shape where the stack really does lie on the
    /// picture — the founder's accepted case. The anchor law is identical.
    func test_chromeStack_landscape_sameAnchor_sameOrder() {
        let region = chromeRegionLandscape
        let s = LoupeChromeStack.placement(pictureRect: picture(imageSize: wide16x9, region: region),
                                           region: region)

        XCTAssertEqual(s.bandBottomY, region.maxY, accuracy: 0.0001)
        XCTAssertEqual(s.bandBottomY, 377, accuracy: 0.0001)
        XCTAssertEqual(s.transportBottomY, 343, accuracy: 0.0001, "the band's top edge, 34pt up")
        XCTAssertLessThan(s.transportBottomY, s.bandBottomY, "still band-below-transport when rotated")
        XCTAssertGreaterThan(s.transportBottomY - LoupeChromeStack.transportHeight, region.minY,
                             "and the whole stack still fits inside the region")
    }

    func test_chromeStack_degenerateImageSize_fallsBackToTheRegion_neverOverTheHomeIndicator() {
        // FAIL-SAFE: mid-render `displayedImageSize` can be zero, so `loupePictureRect` returns `.zero` and the
        // placement falls back to the REGION — a band spanning the region rather than a zero-width sliver, and a
        // scrim that behaves as it would over a full-bleed photo. The rows' Ys were never picture-derived, so
        // they are unaffected by definition.
        let region = chromeRegionPortrait
        let s = LoupeChromeStack.placement(pictureRect: .zero, region: region)
        XCTAssertEqual(s.bandBottomY, region.maxY, accuracy: 0.0001)
        XCTAssertEqual(s.transportBottomY, region.maxY - LoupeChromeStack.bandHeight, accuracy: 0.0001)
        XCTAssertEqual(s.bandMinX, region.minX, accuracy: 0.0001)
        XCTAssertEqual(s.bandWidth, region.width, accuracy: 0.0001)
        XCTAssertEqual(s.bandScrim, .full, "a full-bleed assumption, not a random gradient in mid-air")
    }

    // MARK: how much picture the chrome covers (AN-T4, reported rather than prevented)

    /// THE AN-T4 NUMBER, MEASURED RATHER THAN ASSUMED ZERO. Carl rejected the play/scrub capsule cutting across
    /// a subject when the capsule was seated on the PICTURE's bottom edge — on a letterboxed photo that rides UP
    /// into the image. Anchored to the SCREEN, the stack lands in the letterbox on most shapes and touches no
    /// pixels at all; where the picture does reach the floor he accepted the overlap in terms ("if the
    /// photo/video needs to go underneath them it can"). So the overlap is a measurement, and this states it.
    func test_chromeStack_reportsHowMuchPictureEachRowCovers() {
        let portrait = chromeRegionPortrait

        // PORTRAIT 16:9 — a heavily letterboxed picture ending 273pt above the floor: both rows are entirely
        // over the frosted backdrop and cover no photo whatsoever.
        let letterboxed = LoupeChromeStack.placement(
            pictureRect: picture(imageSize: wide16x9, region: portrait), region: portrait)
        XCTAssertEqual(letterboxed.bandPictureOverlap, 0, accuracy: 0.0001)
        XCTAssertEqual(letterboxed.transportPictureOverlap, 0, accuracy: 0.0001)

        // PORTRAIT 9:16 — the picture ends 29.17pt above the floor, so the band STRADDLES its bottom edge
        // (4.83pt of the 34pt row on the photo) and the transport sits wholly on it.
        let tall = LoupeChromeStack.placement(
            pictureRect: picture(imageSize: tall9x16, region: portrait), region: portrait)
        XCTAssertEqual(tall.bandPictureOverlap, 4.8333, accuracy: 0.001)
        XCTAssertEqual(tall.transportPictureOverlap, LoupeChromeStack.transportHeight, accuracy: 0.0001)

        // LANDSCAPE 16:9 — the picture reaches the floor, so both rows lie entirely on it. This is the shape the
        // founder was shown and accepted.
        let landscape = LoupeChromeStack.placement(
            pictureRect: picture(imageSize: wide16x9, region: chromeRegionLandscape),
            region: chromeRegionLandscape)
        XCTAssertEqual(landscape.bandPictureOverlap, LoupeChromeStack.bandHeight, accuracy: 0.0001)
        XCTAssertEqual(landscape.transportPictureOverlap, LoupeChromeStack.transportHeight, accuracy: 0.0001)
    }

    // MARK: the loupe band is PICTURE-wide, in both orientations (the C3 screen-wide-scrim defect)

    /// THE DEFECT, IN ONE TABLE, AND IT MUST SURVIVE THE MOVE TO THE SCREEN FLOOR. C3's contract — "the band's
    /// WIDTH is the picture's width on both surfaces, so the scrim's vertical edges land on the photo's edges
    /// and are invisible" — was true on the filmstrip (`bandWidth(plateSize:gutter:)` IS the aperture, which the
    /// strip photo fills) and FALSE in the loupe, where the seat used `screen.width` and the photo is
    /// aspect-FIT. Every height-limited fit therefore painted the scrim's black onto the
    /// `FrostedViewfinderBackdrop`, which this codebase documents as never opaque black. Re-anchoring the row
    /// vertically changed nothing about that: the seat is still the picture's.
    ///
    /// Both orientations, both aspect ratios, because the repo rule is that every affordance works in both and
    /// LANDSCAPE is where this is worst.
    func test_loupeBand_isTheFittedPictureWidth_inBothOrientations_atBothAspects() {
        for (label, region, image) in [("portrait/16:9", chromeRegionPortrait, wide16x9),
                                       ("portrait/9:16", chromeRegionPortrait, tall9x16),
                                       ("landscape/16:9", chromeRegionLandscape, wide16x9),
                                       ("landscape/9:16", chromeRegionLandscape, tall9x16)] {
            let pic = picture(imageSize: image, region: region)
            let s = LoupeChromeStack.placement(pictureRect: pic, region: region)
            XCTAssertEqual(s.bandWidth, pic.width, accuracy: 0.0001, "\(label): band width == picture width")
            XCTAssertEqual(s.bandMinX, pic.minX, accuracy: 0.0001, "\(label): band left edge == picture's")
            XCTAssertEqual(s.bandMinX + s.bandWidth, pic.maxX, accuracy: 0.0001,
                           "\(label): and its right edge lands on the picture's right edge")
            XCTAssertLessThanOrEqual(s.bandWidth, region.width + 0.0001,
                                     "\(label): a band wider than the region would overhang the glass")
        }
    }

    /// The HEIGHT-LIMITED cases specifically — the ones where a screen-wide seat is visibly wrong. Each records
    /// the measured surplus a screen-wide band would paint onto the backdrop, per side, so a regression states
    /// its own cost rather than just failing. The numbers moved when the reserve went to zero (the pictures got
    /// taller, so the height-limited ones got wider); the law did not.
    func test_loupeBand_heightLimitedFits_areNarrowerThanTheGlass_byTheMeasuredSurplus() {
        // Landscape, 16:9: 663.11 of an 874pt glass — ~105pt of scrim per side if the band were screen-wide.
        let landscapeWide = LoupeChromeStack.placement(
            pictureRect: picture(imageSize: wide16x9, region: chromeRegionLandscape),
            region: chromeRegionLandscape)
        XCTAssertEqual(landscapeWide.bandWidth, 663.1111, accuracy: 0.01)
        XCTAssertEqual((chromeRegionLandscape.width - landscapeWide.bandWidth) / 2, 105.4444, accuracy: 0.01)

        // Landscape, 9:16: 209.81 of an 874pt glass — the worst case, ~332pt of scrim per side.
        let landscapeTall = LoupeChromeStack.placement(
            pictureRect: picture(imageSize: tall9x16, region: chromeRegionLandscape),
            region: chromeRegionLandscape)
        XCTAssertEqual(landscapeTall.bandWidth, 209.8125, accuracy: 0.01)
        XCTAssertEqual((chromeRegionLandscape.width - landscapeTall.bandWidth) / 2, 332.0938, accuracy: 0.01)

        // PORTRAIT is width-limited at BOTH aspects now, so there the band legitimately spans the glass. Under
        // C3's reserve the 9:16 case was height-limited (398.25 of 402) — dropping the reserve made the picture
        // tall enough to be width-limited, which is why the portrait numbers in the old table are gone.
        for image in [wide16x9, tall9x16] {
            let s = LoupeChromeStack.placement(pictureRect: picture(imageSize: image, region: chromeRegionPortrait),
                                               region: chromeRegionPortrait)
            XCTAssertEqual(s.bandWidth, chromeRegionPortrait.width, accuracy: 0.0001)
            XCTAssertEqual(s.bandMinX, chromeRegionPortrait.minX, accuracy: 0.0001)
        }
    }

    // MARK: the band's SCRIM darkens the picture and nothing else

    /// THE HORIZONTAL HALF, restated as a scrim assertion rather than a seat assertion — because the scrim is
    /// what the guarantee is actually about. The band's gradient spans the seat, so a seat no wider than the
    /// picture is a scrim no wider than the picture. Both orientations, both aspects.
    func test_bandScrim_neverReachesWiderThanThePicture_inBothOrientations_atBothAspects() {
        for (label, region, image) in [("portrait/16:9", chromeRegionPortrait, wide16x9),
                                       ("portrait/9:16", chromeRegionPortrait, tall9x16),
                                       ("landscape/16:9", chromeRegionLandscape, wide16x9),
                                       ("landscape/9:16", chromeRegionLandscape, tall9x16)] {
            let pic = picture(imageSize: image, region: region)
            let s = LoupeChromeStack.placement(pictureRect: pic, region: region)
            XCTAssertLessThanOrEqual(s.bandWidth, pic.width + 0.0001, "\(label): scrim never overhangs the photo")
            XCTAssertGreaterThanOrEqual(s.bandMinX, pic.minX - 0.0001, "\(label): nor starts left of it")
        }
    }

    /// THE VERTICAL HALF — the hole the move to the screen floor opened. Anchored to the screen, the row usually
    /// sits BELOW the aspect-fit picture, over the frosted backdrop. A gradient there would be C3's black bar
    /// relocated, so nothing paints at all: the backdrop plus the band's own text shadow carry the labels.
    func test_bandScrim_paintsNothingWhenTheRowSitsEntirelyOverTheBackdrop() {
        let region = chromeRegionPortrait
        let pic = picture(imageSize: wide16x9, region: region)
        let s = LoupeChromeStack.placement(pictureRect: pic, region: region)

        XCTAssertGreaterThan(region.maxY - pic.maxY, LightTableControlBandLayout.scrimHeight,
                             "sanity: this picture ends more than a full ramp above the floor")
        XCTAssertEqual(s.bandScrim, .unpainted)
        XCTAssertEqual(s.bandScrim.height, 0, accuracy: 0.0001)
        XCTAssertEqual(s.bandPictureOverlap, 0, accuracy: 0.0001,
                       "no scrim and no overlap must agree — one without the other is the contradiction")
    }

    /// THE STRADDLING CASE. The picture's bottom edge falls inside the scrim's reach, so the gradient paints
    /// down to that edge and stops: `bottomInset` is exactly the gap between the photo's bottom and the screen
    /// floor, and the painted height is what is left of the designed ramp.
    func test_bandScrim_stopsExactlyAtThePicturesBottomEdge_whenTheRampStraddlesIt() {
        let region = chromeRegionPortrait
        let pic = picture(imageSize: tall9x16, region: region)
        let s = LoupeChromeStack.placement(pictureRect: pic, region: region)
        let gap = region.maxY - pic.maxY                                  // 29.1667

        XCTAssertEqual(gap, 29.1667, accuracy: 0.001)
        XCTAssertEqual(s.bandScrim.bottomInset, gap, accuracy: 0.0001,
                       "the scrim's bottom edge is the photo's bottom edge, not the band's")
        XCTAssertEqual(s.bandScrim.height, LightTableControlBandLayout.scrimHeight - gap, accuracy: 0.0001)
        XCTAssertEqual(s.bandScrim.height + s.bandScrim.bottomInset,
                       LightTableControlBandLayout.scrimHeight, accuracy: 0.0001,
                       "the ramp is CLIPPED, never compressed — its shape is the same on both surfaces")
    }

    /// AND THE FULL CASE. When the picture reaches the screen floor (any fit that is height-limited in the
    /// loupe's own region — every landscape shape here) the whole designed ramp lands on the photo, exactly as
    /// it does on the filmstrip.
    func test_bandScrim_isTheWholeRamp_whenThePictureReachesTheScreenFloor() {
        for (label, image) in [("landscape/16:9", wide16x9), ("landscape/9:16", tall9x16)] {
            let pic = picture(imageSize: image, region: chromeRegionLandscape)
            let s = LoupeChromeStack.placement(pictureRect: pic, region: chromeRegionLandscape)
            XCTAssertEqual(pic.maxY, chromeRegionLandscape.maxY, accuracy: 0.0001, "\(label): sanity")
            XCTAssertEqual(s.bandScrim, .full, "\(label): the whole ramp, nothing trimmed")
            XCTAssertEqual(s.bandScrim.height, LightTableControlBandLayout.scrimHeight, accuracy: 0.0001)
        }
    }

    /// The scrim's painted rect can never leave the picture, in any orientation at any aspect — the two halves
    /// above stated as one containment check, so a future change to either axis has to satisfy both.
    func test_bandScrim_paintedRect_isAlwaysInsideThePicture() {
        for (label, region, image) in [("portrait/16:9", chromeRegionPortrait, wide16x9),
                                       ("portrait/9:16", chromeRegionPortrait, tall9x16),
                                       ("landscape/16:9", chromeRegionLandscape, wide16x9),
                                       ("landscape/9:16", chromeRegionLandscape, tall9x16)] {
            let pic = picture(imageSize: image, region: region)
            let s = LoupeChromeStack.placement(pictureRect: pic, region: region)
            guard s.bandScrim.height > 0 else { continue }
            let painted = CGRect(x: s.bandMinX,
                                 y: s.bandBottomY - s.bandScrim.bottomInset - s.bandScrim.height,
                                 width: s.bandWidth,
                                 height: s.bandScrim.height)
            XCTAssertTrue(pic.insetBy(dx: -0.0001, dy: -0.0001).contains(painted),
                          "\(label): painted \(painted) escaped the picture \(pic)")
        }
    }

    // MARK: A63 — the LOUPE's taller ramp, and the transport seated to the picture

    /// THE RAMP IS DERIVED, NOT A NEW MAGIC NUMBER. The band's designed ramp is its own 34pt row plus 38pt of
    /// fade above it; in the loupe the transport row now sits directly on the band's top edge, so a 72pt ramp
    /// died 38pt above the band and left the transport on undarkened picture — which is what made a hard black
    /// capsule feel necessary there. Extending by exactly the transport's height keeps the SAME fade headroom
    /// above the topmost thing the chrome draws.
    func test_loupeScrimRamp_extendsTheBandsOwnRampByTheTransportRow() {
        XCTAssertEqual(LoupeChromeStack.scrimRampHeight,
                       LightTableControlBandLayout.scrimHeight + LoupeTransportRow.height,
                       accuracy: 0.0001)
        // It must clear the whole stack it is drawn behind, with the band's own 38pt of fade left over.
        let stackHeight = LoupeChromeStack.bandHeight + LoupeTransportRow.height
        XCTAssertGreaterThan(LoupeChromeStack.scrimRampHeight, stackHeight,
                             "a ramp shorter than the chrome it backs is the bar C3 removed, upside down")
        XCTAssertEqual(LoupeChromeStack.scrimRampHeight - stackHeight,
                       LightTableControlBandLayout.scrimHeight - LoupeChromeStack.bandHeight, accuracy: 0.0001,
                       "the fade above the top row is exactly the fade the band was tuned with")
    }

    /// THE SHARED CONSTANT MUST NOT MOVE. The FILMSTRIP reads `LightTableControlBandLayout.scrimHeight` too and
    /// has nothing stacked above its band, so raising it to get the loupe's ramp would wash 65 more points of
    /// every centred photo for a row that surface does not have. The loupe's is strictly a per-mount override.
    func test_theStripsRampIsUntouchedByTheLoupes() {
        XCTAssertEqual(LightTableControlBandLayout.scrimHeight, 72, accuracy: 0.0001,
                       "the strip's ramp is the shared constant and A63 did not move it")
        XCTAssertGreaterThan(LoupeChromeStack.scrimRampHeight, LightTableControlBandLayout.scrimHeight)
    }

    /// THE GUARANTEE SURVIVES THE TALLER RAMP. `7a888a36`'s rule — the scrim darkens the PICTURE, never the
    /// frosted backdrop — is a containment property, and a longer ramp is exactly the change most likely to
    /// break it. Re-run the painted-rect check against the number production now passes in.
    func test_bandScrim_paintedRect_isStillInsideThePicture_atTheLoupesTallerRamp() {
        for (label, region, image) in [("portrait/16:9", chromeRegionPortrait, wide16x9),
                                       ("portrait/9:16", chromeRegionPortrait, tall9x16),
                                       ("landscape/16:9", chromeRegionLandscape, wide16x9),
                                       ("landscape/9:16", chromeRegionLandscape, tall9x16)] {
            let pic = picture(imageSize: image, region: region)
            let s = LoupeChromeStack.placement(pictureRect: pic, region: region,
                                               scrimHeight: LoupeChromeStack.scrimRampHeight)
            guard s.bandScrim.height > 0 else { continue }
            let painted = CGRect(x: s.bandMinX,
                                 y: s.bandBottomY - s.bandScrim.bottomInset - s.bandScrim.height,
                                 width: s.bandWidth,
                                 height: s.bandScrim.height)
            XCTAssertTrue(pic.insetBy(dx: -0.0001, dy: -0.0001).contains(painted),
                          "\(label): painted \(painted) escaped the picture \(pic)")
        }
    }

    /// AND IT STILL PAINTS NOTHING WHEN THE ROW MISSES THE PICTURE ALTOGETHER. A 16:9 clip in the portrait loupe
    /// ends 273pt above the floor — far past even the taller ramp — so the transport there is on bare frosted
    /// glass and has to carry itself (`LoupeTransportShade`). Raising the ramp does not and must not change that.
    func test_theTallerRampStillPaintsNothingOverTheBackdrop() {
        let region = chromeRegionPortrait
        let pic = picture(imageSize: wide16x9, region: region)
        let s = LoupeChromeStack.placement(pictureRect: pic, region: region,
                                           scrimHeight: LoupeChromeStack.scrimRampHeight)
        XCTAssertGreaterThan(region.maxY - pic.maxY, LoupeChromeStack.scrimRampHeight,
                             "sanity: this picture ends more than the taller ramp above the floor")
        XCTAssertEqual(s.bandScrim, .unpainted)
    }

    /// THE TWO ROWS LINE UP. The band insets its text by `contentInset` from the picture's edge; the transport
    /// pads itself by `LoupeTransportRow.horizontalPadding` inside the same seat, so its outer pad has to be the
    /// remainder or its sound glyph sits inboard of the Lens label directly below it.
    func test_theTransportsGlyphsLandOnTheBandsTextLine() {
        XCTAssertEqual(LoupeChromeStack.transportOuterInset + LoupeTransportRow.horizontalPadding,
                       LoupeChromeStack.contentInset, accuracy: 0.0001)
    }

    /// MUTATION GUARD on that arithmetic's floor: an inner pad wider than the inset must clamp to zero rather
    /// than produce a negative `.padding`, which SwiftUI reads as an outward bleed.
    func test_transportOuterInset_neverNegative() {
        XCTAssertGreaterThanOrEqual(LoupeChromeStack.transportOuterInset, 0)
    }

    /// A63 — THE TRANSPORT IS SEATED TO THE PICTURE NOW, like the band. It used to be seated SCREEN-wide, which
    /// was justified entirely by its own capsule bounding its darkening; with the capsule gone it is chrome over
    /// an unbounded shade, so on a narrow picture a screen-wide seat would put its controls outside the scrim on
    /// the frosted backdrop — the defect `7a888a36` already fixed once for the band. Both rows read ONE seat.
    func test_bothBottomRowsAreSeatedAtTheSamePictureEdges() {
        for (label, region, image) in [("portrait/16:9", chromeRegionPortrait, wide16x9),
                                       ("portrait/9:16", chromeRegionPortrait, tall9x16),
                                       ("landscape/16:9", chromeRegionLandscape, wide16x9),
                                       ("landscape/9:16", chromeRegionLandscape, tall9x16)] {
            let pic = picture(imageSize: image, region: region)
            let s = LoupeChromeStack.placement(pictureRect: pic, region: region)
            // The editor hands BOTH `seatChromeRow` calls `bandMinX` / `bandWidth`; there is no second seat.
            XCTAssertEqual(s.bandMinX, pic.minX, accuracy: 0.0001, "\(label)")
            XCTAssertEqual(s.bandWidth, pic.width, accuracy: 0.0001, "\(label)")
        }
        // AND THE SHAPE THE DEFECT ACTUALLY LIVES ON. A 16:9 photo in PORTRAIT is width-limited, so the picture
        // fills the glass and a screen-wide seat happened to be right there; rotate the phone and the same photo
        // is ~663pt inside an 874pt region. That ~105pt each side is where a screen-wide transport would have
        // put its sound glyph and its play button — outside the picture, on the frosted backdrop.
        let landscape = picture(imageSize: wide16x9, region: chromeRegionLandscape)
        let seat = LoupeChromeStack.placement(pictureRect: landscape, region: chromeRegionLandscape)
        XCTAssertEqual(seat.bandWidth, 663.111, accuracy: 0.01,
                       "sanity: the landscape 16:9 fit is height-limited and much narrower than the glass")
        XCTAssertGreaterThan((chromeRegionLandscape.width - seat.bandWidth) / 2, 100,
                             "over 100pt of backdrop each side — the margin a screen-wide seat would have used")
    }

    // MARK: the band's tap targets follow the row to the screen floor

    /// THE SWALLOW GATE MUST TRACK THE MOVE. `7a888a36` gave the Lens / Provenance labels and the Status chip
    /// full-row hit rects and registered them with `LightTableBandHitGate`, because `LoupeTapCatcher` is a
    /// WINDOW-level recogniser that a `contentShape` cannot outrank — without the gate, a tap 13pt above "As
    /// Taken" opened the popover AND placed a manual mask. Those rects are REPORTED from the band's seat, so
    /// moving the seat to the screen floor moves them; this pins that the gate still swallows there, and that it
    /// no longer swallows up at the picture's bottom edge where the row used to be.
    func test_bandHitTargets_followTheRowToTheScreenFloor() {
        let region = chromeRegionPortrait
        let pic = picture(imageSize: wide16x9, region: region)     // ends 273pt above the floor
        let s = LoupeChromeStack.placement(pictureRect: pic, region: region)

        // The Lens label as the band draws it: `contentInset` in from the seat's leading edge, full row height.
        let hit = LightTableControlBandLayout.labelHitSize(textSize: CGSize(width: 92, height: 13.5))
        let label = CGRect(x: s.bandMinX + 22 - LightTableControlBandLayout.labelHitSlop,
                           y: s.bandBottomY - hit.height,
                           width: hit.width, height: hit.height)
        let targets = [label]

        XCTAssertTrue(LightTableBandHitGate.swallowsTap(CGPoint(x: label.midX, y: label.midY),
                                                        targets: targets, bandVisible: true),
                      "a tap on the label at its NEW screen-floor position is swallowed")
        XCTAssertEqual(label.maxY, region.maxY, accuracy: 0.0001,
                       "and that position is the screen's safe floor, not the picture's bottom edge")
        XCTAssertFalse(LightTableBandHitGate.swallowsTap(CGPoint(x: label.midX, y: pic.maxY - hit.height / 2),
                                                         targets: targets, bandVisible: true),
                       "the picture's old band strip is plain photo again — taps there reach the image")
        XCTAssertFalse(LightTableBandHitGate.swallowsTap(CGPoint(x: label.maxX + 40, y: label.midY),
                                                         targets: targets, bandVisible: true),
                       "and the gaps between elements still pass through, by design")
    }

    // MARK: - the transport row fits its composed height (the device-confirmed overflow, 2026-07-21)

    /// THE DEFECT THESE GUARD. `LoupeChromeStack` seats the transport row into a 65pt slot and nothing
    /// constrains the row to that height. `EmbeddedVideoPlaybackControls` is exactly 65pt, so a plain video never
    /// floated. `LivePhotoKeyPhotoScrub` grew a SECOND stacked child — a permanent "Use shutter still" button —
    /// taking the row to ~84pt, which (bottom-seated) extended UP over the picture. Carl confirmed it on device
    /// by tapping the button; with it gone the scrubber snapped down flush. Deleting it is therefore the fix,
    /// and these pin that it stays deleted.
    func test_transportRow_isExactlyTheComposedHeight() {
        // The composed height and the seat constant are the same arithmetic, so they cannot drift apart
        // silently: change the slider height or the padding and BOTH move.
        XCTAssertEqual(LoupeTransportRow.height, LoupeChromeStack.transportHeight, accuracy: 0.0001)
        XCTAssertEqual(LoupeTransportRow.height, 65, accuracy: 0.0001,
                       "65pt is the measured row: a 36pt slider + 4pt spacing + a 13pt caption inside 6pt padding")
    }

    func test_transportRow_composition_matchesTheCapsuleItDescribes() {
        // Spelled out so a change to any one term is visible here rather than only as a magic total.
        XCTAssertEqual(LoupeTransportRow.sliderHeight
                        + LoupeTransportRow.rowSpacing
                        + LoupeTransportRow.captionRowHeight
                        + LoupeTransportRow.verticalPadding * 2,
                       LoupeTransportRow.height, accuracy: 0.0001)
    }

    func test_transportRow_withNoStackedChildren_isTheComposedHeight() {
        // Production passes nothing — the row is the capsule and nothing else.
        XCTAssertEqual(LoupeTransportRow.height(extraStackedChildren: []),
                       LoupeChromeStack.transportHeight, accuracy: 0.0001)
    }

    func test_aStackedChild_overflowsTheRow_whichIsWhyThePromptIsASibling() {
        // The defect, expressed. A ~19pt button plus the 6pt stack spacing put the row 25pt past the composed
        // height — the measured ~84-90pt. This is precisely why the replacement prompt mounts as a POSITIONED
        // SIBLING of the row instead of a child of it: it sits above the slider and over the picture without
        // touching the row's height. Re-parent it into the row and this test states what breaks.
        let withButton = LoupeTransportRow.height(extraStackedChildren: [19])
        XCTAssertGreaterThan(withButton, LoupeChromeStack.transportHeight)
        XCTAssertEqual(withButton, 90, accuracy: 0.0001)
    }

    /// AND WHERE THE SURPLUS GOES NOW. Bottom-pinned on a fixed line, a taller row reaches UP over the picture —
    /// which is what an overlay does and is no longer a layout defect, but it does eat picture, so it is stated.
    /// What matters is that it moves nothing: not the band below it, not the picture behind it.
    func test_anOverflowingRow_growsUpwardOverThePicture_movingNeitherSeat() {
        let region = chromeRegionLandscape                       // the shape where the picture reaches the floor
        let pic = picture(imageSize: wide16x9, region: region)
        let composed = LoupeChromeStack.placement(pictureRect: pic, region: region)
        let overflowing = LoupeChromeStack.placement(
            pictureRect: pic, region: region,
            transportHeight: LoupeTransportRow.height(extraStackedChildren: [19]))

        XCTAssertEqual(overflowing.transportBottomY, composed.transportBottomY, accuracy: 0.0001,
                       "the seat's bottom edge is a constant off the region floor")
        XCTAssertEqual(overflowing.bandBottomY, composed.bandBottomY, accuracy: 0.0001,
                       "and the band below it does not move")
        XCTAssertEqual(overflowing.transportPictureOverlap - composed.transportPictureOverlap, 25,
                       accuracy: 0.0001, "the surplus lands on the picture, upward, and is reported")
    }

    // MARK: - measured transport widens the SEAT, not anything else (AN-T4 A, device 2072/2074)

    func test_effectiveTransportHeight_usesMeasuredWhenTallerThanTheFloor() {
        // Dump: composed 65, measured 72.33 — the seat must widen or the surplus lands somewhere unaccounted.
        XCTAssertEqual(LoupeChromeStack.effectiveTransportHeight(measured: 72.33), 72.33, accuracy: 0.0001)
        XCTAssertEqual(LoupeChromeStack.effectiveTransportHeight(measured: 65),
                       LoupeChromeStack.transportHeight, accuracy: 0.0001)
        XCTAssertEqual(LoupeChromeStack.effectiveTransportHeight(measured: nil),
                       LoupeChromeStack.transportHeight, accuracy: 0.0001)
        XCTAssertEqual(LoupeChromeStack.effectiveTransportHeight(measured: 0),
                       LoupeChromeStack.transportHeight, accuracy: 0.0001)
    }

    func test_promptFrame_hangsOffMeasuredTransportHeight() {
        // With a taller capsule the prompt must clear the REAL top, not the 65pt floor (else it overlaps scrub).
        let transportBottomY: CGFloat = 729
        let measured: CGFloat = 72.33
        let rect = LoupeKeyPhotoPrompt.frame(transportBottomY: transportBottomY, screenWidth: 402,
                                             transportHeight: measured)
        XCTAssertEqual(rect.maxY, transportBottomY - measured - LoupeKeyPhotoPrompt.gapAboveTransport,
                       accuracy: 0.0001)
    }

    // MARK: - the inter-frame divider reaches the perforations (issue #153 item 13)

    func test_interFrameBandInset_reachesPerforations_butStopsFlushAgainstHoles() {
        // ITEM 13: the inter-frame black band insets to the perforation row's INNER edge, so the divider between
        // photos reaches up to the sprocket holes (the external-strip style) — NOT stopping at the rebate inset.
        let inset = LoupeFrame.interFrameBandInset(rebate: loupeRebate, holeHeight: loupeHoleHeight)
        // For the production 26/14 geometry the band reaches 20pt in from each edge (vs 26pt at the old rebate inset).
        XCTAssertEqual(inset, 20, accuracy: 0.0001)
        // It reaches DEEPER than the old picture-band inset (so the divider visibly extends into the rebate)...
        XCTAssertLessThan(inset, loupeRebate, "the band must reach past the rebate inset, toward the holes")
        // ...but stops EXACTLY at the hole row's inner edge — flush against the holes, never behind them. The hole
        // row is centred in the rebate, so its inner edge sits `(rebate - holeHeight)/2 + holeHeight` from the edge.
        let holeRowInnerEdge = (loupeRebate - loupeHoleHeight) / 2 + loupeHoleHeight
        XCTAssertEqual(inset, holeRowInnerEdge, accuracy: 0.0001,
                       "the band must stop flush at the hole row's inner edge, so the holes still reveal the backdrop")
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

    // MARK: - persistent strip order arithmetic (issue #153 item 2)

    func test_appendOrder_landsPastTheLatest() throws {
        // An append lands one stride past the largest effective order present, so a fresh capture is last.
        XCTAssertEqual(PocketOrder.appendOrder(after: [10, 30, 20], now: 5), 30 + PocketOrder.appendStride, accuracy: 0.0001)
        // Empty pocket: the first capture sits at `now` plus the stride (in the shared timestamp space).
        XCTAssertEqual(PocketOrder.appendOrder(after: [], now: 1_000), 1_000 + PocketOrder.appendStride, accuracy: 0.0001)
    }

    func test_spliceOrder_midpointBetweenNeighbours() throws {
        // A splice between two neighbours lands at their midpoint — strictly between, so it sorts in order.
        let o = PocketOrder.spliceOrder(between: 10, and: 20, fallback: 0)
        XCTAssertEqual(o, 15, accuracy: 0.0001)
        XCTAssertGreaterThan(o, 10)
        XCTAssertLessThan(o, 20)
    }

    func test_spliceOrder_openEnds_stepOffThePresentSide() throws {
        // Only a lower neighbour (splice after the last): a full stride past it.
        XCTAssertEqual(PocketOrder.spliceOrder(between: 40, and: nil, fallback: 0),
                       40 + PocketOrder.appendStride, accuracy: 0.0001)
        // Only an upper neighbour (splice before the first): a full stride below it.
        XCTAssertEqual(PocketOrder.spliceOrder(between: nil, and: 40, fallback: 0),
                       40 - PocketOrder.appendStride, accuracy: 0.0001)
        // No neighbours at all (empty strip): the fallback (the centre's own order).
        XCTAssertEqual(PocketOrder.spliceOrder(between: nil, and: nil, fallback: 7), 7, accuracy: 0.0001)
    }

    func test_effectiveOrder_keyedUsesKey_legacyFallsBackToCreatedAt() throws {
        // A keyed record sorts by its displayOrder; a legacy (nil) record falls back to its createdAt timestamp
        // — and because new keys are minted in that same timestamp space, the two compare with no seam.
        let keyed = PocketRecord(id: UUID(), state: .undecided, createdAt: Date(timeIntervalSince1970: 999),
                                 decidedAt: nil, savedToPhotos: false, wrappedContentKey: Data(),
                                 originalBlob: "o", renderBlob: "r", faces: [], displayOrder: 123)
        XCTAssertEqual(keyed.effectiveOrder, 123, accuracy: 0.0001)             // uses the key
        let legacy = PocketRecord(id: UUID(), state: .undecided, createdAt: Date(timeIntervalSince1970: 456),
                                  decidedAt: nil, savedToPhotos: false, wrappedContentKey: Data(),
                                  originalBlob: "o", renderBlob: "r", faces: [], displayOrder: nil)
        XCTAssertEqual(legacy.effectiveOrder, 456, accuracy: 0.0001)            // falls back to createdAt
    }

    // MARK: - take-back splice side-steer (issue #153 item 1)

    // The shipped splice-steer threshold (LightTableView): horizontal drift past this many points during the
    // lift steers the splice to that side of the current centre.
    private let spliceSteerThreshold: CGFloat = 40

    func test_spliceSteer_centredByDefault_insertsBeforeCentre() throws {
        // Straight up (no horizontal drift): the print splices just before the current centre and becomes the
        // new centre — so the returning print lands dead-centre and the old centre becomes its right neighbour.
        XCTAssertEqual(TakeBackLift.spliceSlot(currentIndex: 3, driftX: 0, threshold: spliceSteerThreshold), 3)
        XCTAssertEqual(TakeBackLift.spliceSlot(currentIndex: 3, driftX: -10, threshold: spliceSteerThreshold), 3)
        XCTAssertEqual(TakeBackLift.spliceSlot(currentIndex: 3, driftX: 25, threshold: spliceSteerThreshold), 3)
    }

    func test_spliceSteer_driftLeftSplicesLeftOfCentre() throws {
        // Drifting toward the LEFT peeking plate past the threshold splices left-of-centre (the print becomes
        // centre, the old centre slides right) — the insertion slot is the centre's own index.
        XCTAssertEqual(TakeBackLift.spliceSlot(currentIndex: 3, driftX: -60, threshold: spliceSteerThreshold), 3)
    }

    func test_spliceSteer_driftRightSplicesRightOfCentre() throws {
        // Drifting RIGHT past the threshold splices right-of-centre: the insertion slot is one past the centre,
        // so the print lands to the right of the old centre.
        XCTAssertEqual(TakeBackLift.spliceSlot(currentIndex: 3, driftX: 60, threshold: spliceSteerThreshold), 4)
    }

    func test_spliceSteer_clampsAtZero_forLeftDriftAtHead() throws {
        // At the head of the strip a left drift can't go below 0 (no slot to the left of the first).
        XCTAssertEqual(TakeBackLift.spliceSlot(currentIndex: 0, driftX: -100, threshold: spliceSteerThreshold), 0)
    }

    // MARK: - scrub-to-fetch pivot (issue #153 item 3)

    // The shipped pivot hysteresis (DryingLine): 26pt sustained up-travel, 240 pt/s up-velocity, horizontal
    // velocity calm below 180 pt/s. All three must hold or a wobbly scrub never lifts.
    private let pivotTravel: CGFloat = 26
    private let pivotUpVel: CGFloat = 240
    private let pivotHCalm: CGFloat = 180

    func test_pivot_firesOnDeliberateUpwardFlick() throws {
        // A genuine fetch: lifted well past the travel threshold, fast up, horizontally calm -> pivot.
        XCTAssertTrue(TakeBackLift.shouldPivotToTakeBack(
            upTravel: -40, upVelocity: -400, horizontalVelocity: 20,
            travelThreshold: pivotTravel, upVelocityThreshold: pivotUpVel, horizontalCalm: pivotHCalm))
    }

    func test_pivot_doesNotFire_whileStillSweepingSideways() throws {
        // Fast up but the finger is STILL sliding sideways (a scrub in progress) -> no pivot, keep scrubbing.
        XCTAssertFalse(TakeBackLift.shouldPivotToTakeBack(
            upTravel: -40, upVelocity: -400, horizontalVelocity: 500,
            travelThreshold: pivotTravel, upVelocityThreshold: pivotUpVel, horizontalCalm: pivotHCalm))
    }

    func test_pivot_doesNotFire_onSlowOrShallowLift() throws {
        // Calm and a touch up, but too SLOW (below the velocity gate) -> no pivot (wobble protection).
        XCTAssertFalse(TakeBackLift.shouldPivotToTakeBack(
            upTravel: -40, upVelocity: -100, horizontalVelocity: 10,
            travelThreshold: pivotTravel, upVelocityThreshold: pivotUpVel, horizontalCalm: pivotHCalm))
        // Fast and calm, but hasn't TRAVELLED far enough up yet -> no pivot.
        XCTAssertFalse(TakeBackLift.shouldPivotToTakeBack(
            upTravel: -10, upVelocity: -400, horizontalVelocity: 10,
            travelThreshold: pivotTravel, upVelocityThreshold: pivotUpVel, horizontalCalm: pivotHCalm))
    }

    func test_pivot_doesNotFire_onDownwardMotion() throws {
        // A downward drift never pivots (the finger is sinking, not lifting), even if horizontally calm.
        XCTAssertFalse(TakeBackLift.shouldPivotToTakeBack(
            upTravel: 40, upVelocity: 400, horizontalVelocity: 10,
            travelThreshold: pivotTravel, upVelocityThreshold: pivotUpVel, horizontalCalm: pivotHCalm))
    }

    // MARK: - loupe projection round-trip (face-fix coordinates under zoom, issue #153 item 17)

    // A representative loupe geometry: a landscape photo (4000x3000) aspect-fit inside an aperture roughly the
    // size of the screen-shaped frame's picture window (381 x 760, the region inset by gutter 6 / rebate 26).
    private var loupeImageSize: CGSize { CGSize(width: 4000, height: 3000) }
    private var loupeAperture: CGSize { CGSize(width: 381, height: 760) }
    private var loupeFit: CGRect { aspectFitRect(imageSize: loupeImageSize, in: loupeAperture) }

    /// The core promise: an image point projected to the display and un-projected back must land on the SAME
    /// image pixel, at fit AND at every zoom/pan/anchor the gesture can produce. If this round-trip drifts, a
    /// tap on a blur region misses it — exactly the item-17 bug. Swept across a grid of zoom/pan/anchor combos.
    func test_loupeProjection_roundTripsImagePoint_atEveryZoomPanAnchor() {
        let img = loupeImageSize, fit = loupeFit
        // Sample image points across the picture (corners + centre + an off-centre face).
        let imagePts = [CGPoint(x: 0, y: 0), CGPoint(x: 4000, y: 3000),
                        CGPoint(x: 2000, y: 1500), CGPoint(x: 800, y: 2200), CGPoint(x: 3600, y: 400)]
        // A grid of live transforms: fit, 2x, 8x; several pans; anchors at centre, a corner, off-centre.
        let zooms: [CGFloat] = [1, 2, 8]
        let pans: [CGSize] = [.zero, CGSize(width: 40, height: -30), CGSize(width: -120, height: 90)]
        let anchors: [CGPoint] = [CGPoint(x: loupeAperture.width / 2, y: loupeAperture.height / 2),
                                  .zero,
                                  CGPoint(x: loupeAperture.width * 0.8, y: loupeAperture.height * 0.2)]
        for z in zooms {
            for pan in pans {
                for anchorPt in anchors {
                    for p in imagePts {
                        let disp = LoupeProjection.displayPoint(fromImage: p, imageSize: img, fit: fit,
                                                                zoom: z, pan: pan, anchorPt: anchorPt)
                        let back = LoupeProjection.fitPoint(fromDisplay: disp, zoom: z, pan: pan, anchorPt: anchorPt)
                        let img2 = LoupeProjection.imagePoint(fromFit: back, fit: fit, imageSize: img)
                        // The forward target is inside the picture (it came from an image point), so the inverse
                        // must resolve and land back on the same pixel.
                        XCTAssertNotNil(img2, "round-trip lost the picture (z=\(z) pan=\(pan) anchor=\(anchorPt))")
                        if let img2 {
                            XCTAssertEqual(img2.x, p.x, accuracy: 0.5, "x drift (z=\(z) pan=\(pan) anchor=\(anchorPt))")
                            XCTAssertEqual(img2.y, p.y, accuracy: 0.5, "y drift (z=\(z) pan=\(pan) anchor=\(anchorPt))")
                        }
                    }
                }
            }
        }
    }

    func test_loupeProjection_tapOnExistingRegion_hitsItAtZoom_notAMiss() {
        // The product-critical case: a blur region in image space, projected to its on-screen rect at 8x, must
        // be hit when the un-projection of a tap inside that rect lands back inside the region. (At fit a tap on
        // the region trivially hits; the bug was that ZOOM broke the un-projection so the tap missed and added a
        // new region.) We project the region's centre to the display at 8x, then un-project that display point
        // and assert it falls inside the ORIGINAL region — the exact check `handlePhotoTap` runs.
        let img = loupeImageSize, fit = loupeFit
        let region = CGRect(x: 2600, y: 900, width: 300, height: 380)   // an existing blur, off-centre
        let z: CGFloat = 8
        let pan = CGSize(width: -200, height: 140)
        let anchorPt = CGPoint(x: loupeAperture.width * 0.7, y: loupeAperture.height * 0.35)
        let centre = CGPoint(x: region.midX, y: region.midY)
        let disp = LoupeProjection.displayPoint(fromImage: centre, imageSize: img, fit: fit,
                                                zoom: z, pan: pan, anchorPt: anchorPt)
        let hit = LoupeProjection.imagePoint(fromDisplay: disp, fit: fit, imageSize: img,
                                             zoom: z, pan: pan, anchorPt: anchorPt)
        XCTAssertNotNil(hit)
        if let hit { XCTAssertTrue(region.contains(hit), "tap on the region's centre un-projected OUTSIDE it at \(z)x — the item-17 miss") }
    }

    func test_loupeProjection_tapInLetterboxMargin_returnsNil_forDeselectNotAdd() {
        // A tap in the letterbox margin (above the fit rect on a wide photo) un-projects to OUTSIDE the picture,
        // so `imagePoint(fromDisplay:)` returns nil — the router deselects rather than adding a stray face there.
        let img = loupeImageSize, fit = loupeFit
        // A point well above the fit rect (the top letterbox band), at fit so the display == fit-space.
        let aboveFit = CGPoint(x: loupeAperture.width / 2, y: max(0, fit.minY - 10))
        // Only meaningful when there IS a top letterbox band (the photo is wider than the aperture aspect).
        if fit.minY > 0 {
            let hit = LoupeProjection.imagePoint(fromDisplay: aboveFit, fit: fit, imageSize: img,
                                                 zoom: 1, pan: .zero,
                                                 anchorPt: CGPoint(x: loupeAperture.width / 2, y: loupeAperture.height / 2))
            XCTAssertNil(hit, "a tap in the letterbox margin must miss the picture (deselect, not add)")
        }
    }

    // MARK: - the photo tap router (issue #153 item 33 — the detected-toggle-dead fix)

    // Build a router region quickly: an image-space rect + source.
    private func detectedRegion(_ rect: CGRect, id: UUID = UUID()) -> PhotoTapRouter.Region {
        PhotoTapRouter.Region(id: id, rect: rect, isManual: false)
    }
    private func manualRegion(_ rect: CGRect, id: UUID = UUID()) -> PhotoTapRouter.Region {
        PhotoTapRouter.Region(id: id, rect: rect, isManual: true)
    }

    func test_tapRouter_tapInsideDetectedRegion_togglesIt() {
        // THE ITEM-33 CORE: a tap whose un-projected image point lands inside a DETECTED region routes to
        // `.toggleDetected(id)` — the branch Carl found dead. (Carl: "a face was obscured because it was unknown
        // … I cannot select it.") This is the decision the rig will real-tap; pinning it here makes the dead
        // toggle a hard regression, independent of any zoom/projection drift (the un-projection is the caller's).
        let id = UUID()
        let detected = detectedRegion(CGRect(x: 100, y: 100, width: 200, height: 200), id: id)
        let action = PhotoTapRouter.route(imagePoint: CGPoint(x: 150, y: 150),
                                          regions: [detected], hasSelection: false)
        XCTAssertEqual(action, .toggleDetected(id))
    }

    func test_tapRouter_removedFace_doesNotOpenWhoIsThis() {
        // Build 1616: erased/removed faces keep their rect for re-render, but a tap on the hole must NOT
        // route to `.toggleDetected` (strip/loupe "Who is this?"). Treat as empty picture instead.
        let id = UUID()
        let removed = PhotoTapRouter.Region(id: id,
                                            rect: CGRect(x: 100, y: 100, width: 200, height: 200),
                                            isManual: false,
                                            isRemoved: true)
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: CGPoint(x: 150, y: 150),
                                            regions: [removed], hasSelection: false),
                       .addManual)
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: CGPoint(x: 150, y: 150),
                                            regions: [removed], hasSelection: true),
                       .deselect)
        // Placement clearance must not magnetize onto an erased hole either.
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: CGPoint(x: 50, y: 50),
                                            regions: [removed], hasSelection: false,
                                            hitSlop: 0, placementClearance: 200),
                       .addManual)
    }

    func test_tapRouter_removedFace_doesNotBlockLiveNeighbour() {
        // An erased hole under a still-live neighbour must not steal the tap — live region wins.
        let removedId = UUID(), liveId = UUID()
        let removed = PhotoTapRouter.Region(id: removedId,
                                            rect: CGRect(x: 0, y: 0, width: 300, height: 300),
                                            isManual: false,
                                            isRemoved: true)
        let live = detectedRegion(CGRect(x: 100, y: 100, width: 100, height: 100), id: liveId)
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: CGPoint(x: 150, y: 150),
                                            regions: [removed, live], hasSelection: false),
                       .toggleDetected(liveId))
    }

    func test_tapRouter_tapInsideManualRegion_selectsIt_unchanged() {
        // The manual branch is BYTE-UNCHANGED: a tap inside a manual ellipse selects it (its handle row appears).
        let id = UUID()
        let manual = manualRegion(CGRect(x: 100, y: 100, width: 200, height: 200), id: id)
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: CGPoint(x: 150, y: 150), regions: [manual], hasSelection: false),
                       .selectManual(id))
        // A selection already present does not change the select routing (the view's `select` toggles re-tap).
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: CGPoint(x: 150, y: 150), regions: [manual], hasSelection: true),
                       .selectManual(id))
    }

    func test_tapRouter_topmostWins_manualOverDetected() {
        // Overlapping regions: `editFaces` is oldest-first and the router walks topmost-first (reversed), so a
        // later-added manual ellipse over an older detected box takes the tap (select), not the detected toggle.
        let detectedId = UUID(), manualId = UUID()
        let detected = detectedRegion(CGRect(x: 0, y: 0, width: 300, height: 300), id: detectedId)
        let manual = manualRegion(CGRect(x: 100, y: 100, width: 100, height: 100), id: manualId)
        // Order: detected first (older), manual second (newer). Tap inside BOTH -> the newer manual wins.
        let action = PhotoTapRouter.route(imagePoint: CGPoint(x: 150, y: 150),
                                          regions: [detected, manual], hasSelection: false)
        XCTAssertEqual(action, .selectManual(manualId))
    }

    func test_tapRouter_topmostWins_detectedOverOlderDetected() {
        // Two detected regions overlapping: the LATER one in the list wins, and the action is still a toggle of
        // THAT region (the detected branch is reachable even when stacked).
        let olderId = UUID(), newerId = UUID()
        let older = detectedRegion(CGRect(x: 0, y: 0, width: 300, height: 300), id: olderId)
        let newer = detectedRegion(CGRect(x: 120, y: 120, width: 80, height: 80), id: newerId)
        let action = PhotoTapRouter.route(imagePoint: CGPoint(x: 150, y: 150),
                                          regions: [older, newer], hasSelection: false)
        XCTAssertEqual(action, .toggleDetected(newerId))
    }

    func test_tapRouter_tapOffPicture_deselectsOrNoOps() {
        // A tap that missed the picture (un-projection returned nil — the letterbox margin): deselect if
        // something is selected, else no-op (never adds a stray face off the photo).
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: nil, regions: [], hasSelection: true), .deselect)
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: nil, regions: [], hasSelection: false), .none)
    }

    func test_tapRouter_hitSlop_selectsANearMissMask_K16() {
        // K16 — a tap just OUTSIDE a small manual mask still SELECTS it when a hit slop is supplied (the fit/
        // level-1 case where taps land coarsely), but with no slop the same near-miss falls through to add/deselect.
        let manual = manualRegion(CGRect(x: 100, y: 100, width: 40, height: 40))   // rect maxX/maxY = 140
        let nearMiss = CGPoint(x: 150, y: 120)                                     // 10pt right of the rect
        // No slop: the near-miss is off the region -> add (nothing selected).
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: nearMiss, regions: [manual], hasSelection: false, hitSlop: 0),
                       .addManual)
        // With 20pt slop the grown rect (80…160) contains the point -> select the existing mask.
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: nearMiss, regions: [manual], hasSelection: false, hitSlop: 20),
                       .selectManual(manual.id))
    }

    func test_tapRouter_emptyPictureTap_addsOrDeselects() {
        // A tap on the picture but on NO region: with a selection present it deselects first (swallow the add);
        // with nothing selected it adds a new manual blur at the point.
        let detected = detectedRegion(CGRect(x: 0, y: 0, width: 50, height: 50))
        let pointOffAnyRegion = CGPoint(x: 500, y: 500)
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: pointOffAnyRegion, regions: [detected], hasSelection: true),
                       .deselect)
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: pointOffAnyRegion, regions: [detected], hasSelection: false),
                       .addManual)
    }

    func test_tapRouter_detectedToggle_firesAcrossAZoomGridViaTheProjection() {
        // END-TO-END at the seam boundary (item 33): un-project a tap at a detected region's centre through the
        // SAME projection the loupe draws with, at fit AND several zoom/pan/anchor combos, then route it. The
        // detected toggle must fire at EVERY combo — proving the fixed projection feeds a valid image point into
        // the router so the branch is alive zoomed, not just at fit (Carl's "in zoomed-in mode … I cannot").
        let img = loupeImageSize, fit = loupeFit
        let id = UUID()
        let region = CGRect(x: 1600, y: 1200, width: 360, height: 300)   // a detected blur, off-centre
        let regions = [detectedRegion(region, id: id)]
        let centre = CGPoint(x: region.midX, y: region.midY)
        let zooms: [CGFloat] = [1, 2, 8]
        let pans: [CGSize] = [.zero, CGSize(width: 60, height: -40)]
        let anchors: [CGPoint] = [CGPoint(x: loupeAperture.width / 2, y: loupeAperture.height / 2),
                                  CGPoint(x: loupeAperture.width * 0.75, y: loupeAperture.height * 0.3)]
        for z in zooms {
            for pan in pans {
                for anchorPt in anchors {
                    // Forward-project the region centre to its on-screen point, exactly as the photo is drawn.
                    let disp = LoupeProjection.displayPoint(fromImage: centre, imageSize: img, fit: fit,
                                                            zoom: z, pan: pan, anchorPt: anchorPt)
                    // Un-project that tap (the router's input) and route it.
                    let imgPt = LoupeProjection.imagePoint(fromDisplay: disp, fit: fit, imageSize: img,
                                                           zoom: z, pan: pan, anchorPt: anchorPt)
                    let action = PhotoTapRouter.route(imagePoint: imgPt, regions: regions, hasSelection: false)
                    XCTAssertEqual(action, .toggleDetected(id),
                                   "detected toggle did not fire at z=\(z) pan=\(pan) anchor=\(anchorPt)")
                }
            }
        }
    }

    // MARK: - the horizontal-fit guarantee (issue #153 item 22 — the complete photo sits inside the aperture)

    /// THE ITEM-22 LAW: at fit the COMPLETE photo sits INSIDE the picture aperture — the aspect-fit rect never
    /// spills past the aperture on EITHER axis, for landscape OR portrait orientations, so there is never an
    /// off-screen photo edge the user must pan to find. Aspect-fit makes overflow geometrically impossible;
    /// this pins it against a future regression (e.g. a stray `scaledToFill`, or a size read from the wrong
    /// image) across both orientations. The loupe draws with the SAME `aspectFitRect`, so what this asserts is
    /// exactly what the screen shows.
    func test_loupeFit_completePhotoInsideAperture_landscapeAndPortrait() {
        let aperture = loupeAperture                                   // 381 x 760 (tall picture window)
        // Real device camera shapes, both orientations, plus a wide panorama and a square.
        let sizes = [CGSize(width: 4032, height: 3024),               // 4:3 landscape (back camera)
                     CGSize(width: 3024, height: 4032),               // 3:4 portrait (back camera, upright)
                     CGSize(width: 4000, height: 1800),               // ultra-wide panorama
                     CGSize(width: 3000, height: 3000)]               // square
        for s in sizes {
            let fit = aspectFitRect(imageSize: s, in: aperture)
            // The fit rect is fully inside the aperture (origin >= 0, far edges <= aperture), with a tiny
            // tolerance for float noise. No horizontal (or vertical) overflow -> no edge to pan to find.
            XCTAssertGreaterThanOrEqual(fit.minX, -0.001, "left edge overflows for \(s)")
            XCTAssertGreaterThanOrEqual(fit.minY, -0.001, "top edge overflows for \(s)")
            XCTAssertLessThanOrEqual(fit.maxX, aperture.width + 0.001, "right edge overflows for \(s)")
            XCTAssertLessThanOrEqual(fit.maxY, aperture.height + 0.001, "bottom edge overflows for \(s)")
            // And it is centred: equal letterbox margins on the limiting axis.
            XCTAssertEqual(fit.minX, aperture.width - fit.maxX, accuracy: 0.01, "not horizontally centred for \(s)")
            XCTAssertEqual(fit.minY, aperture.height - fit.maxY, accuracy: 0.01, "not vertically centred for \(s)")
        }
    }

    /// THE DEVICE-SHAPED FILL-CROP GUARD (issue #153 item 22, build-393 device feedback). The actual bug was a
    /// SwiftUI COMPOSITION fault — the loupe drew its `.scaledToFit()` image at the OUTER aperture height (a
    /// FILL) when that image shared a ZStack with the fixed-size marker layer, even though `aspectFitRect`
    /// (the marker / pan / projection basis) measured a width-limited FIT. The two disagreed and the portrait's
    /// left/right flanks cropped off-screen. The view fix forces the image to the SAME `fit` frame the markers
    /// use; this test pins the NUMERIC contract that fix must honour: for the DEVICE-PERSISTED portrait shape, a
    /// height-FILL is materially larger than the width-FIT, so a future drift back to fill is caught here, and it
    /// couples the rig's `DeviceShapedImage` to the loupe aperture so "device-shaped" stays one thing.
    func test_deviceShapedPortrait_fitIsWidthLimited_andFillWouldCropTheFlanks() {
        // The EXACT pixels the rig seeds and the camera persists: a tall 3:4 portrait via `.oriented(.right)`.
        let img = DeviceShapedImage.portrait()
        let s = CGSize(width: img.width, height: img.height)
        XCTAssertEqual(s.width, 3024, "device-shaped portrait must be upright-tall (3024 wide)")
        XCTAssertEqual(s.height, 4032, "device-shaped portrait must be upright-tall (4032 high)")

        let aperture = loupeAperture                                  // 381 x 760 (the loupe picture window)
        let fit = aspectFitRect(imageSize: s, in: aperture)
        // FIT is WIDTH-limited here (portrait photo narrower than the portrait aperture): the photo fills the
        // aperture WIDTH and letterboxes top/bottom — never the other way round.
        XCTAssertEqual(fit.width, aperture.width, accuracy: 0.5, "fit must use the full aperture width")
        XCTAssertLessThan(fit.height, aperture.height - 1, "fit must letterbox top/bottom, not fill height")

        // A height-FILL (the bug) would scale by the height ratio, overflowing the aperture width and cropping
        // the flanks. Pin that it is materially bigger than the fit — the ~1.5x Carl measured on device — so a
        // regression that draws fill instead of fit is numerically distinguishable, not a rounding wobble.
        let fitScale = min(aperture.width / s.width, aperture.height / s.height)
        let fillScale = max(aperture.width / s.width, aperture.height / s.height)
        XCTAssertGreaterThan(fillScale / fitScale, 1.3,
                             "the device portrait's fill-vs-fit divergence must be the large crop the fix removes")
        // The fill width overflows the aperture (the cropped flanks); the fit width does not.
        XCTAssertGreaterThan(s.width * fillScale, aperture.width + 1, "a fill WOULD crop the flanks (the bug)")
        XCTAssertLessThanOrEqual(fit.width, aperture.width + 0.5, "the fit keeps both flanks inside (the fix)")
    }

    /// THE SINGLE-HONEST-SIZE LAW (issue #153 item 22 root cause): the projection round-trips ONLY when the
    /// `fit` rect and the `imageSize` passed to the un-projection describe the SAME image. If `fit` is built
    /// from one size (the drawn render) but the tap un-projects against a DIFFERENT size (a separately-fetched
    /// `original.width/height` that disagrees under an orientation transpose), the round-trip drifts and the
    /// face-fix tap lands on the wrong pixel. This pins that a mismatched pair drifts (the bug) while the
    /// matched pair the editor now always uses round-trips exactly (the fix), with a LANDSCAPE-oriented size.
    func test_loupeProjection_requiresOneHonestSize_mismatchDrifts_matchHolds() {
        let aperture = loupeAperture
        let drawn = CGSize(width: 4032, height: 3024)                 // the image actually drawn (landscape)
        let transposed = CGSize(width: 3024, height: 4032)            // a WRONG, transposed size
        let fit = aspectFitRect(imageSize: drawn, in: aperture)       // fit built from the DRAWN size
        let p = CGPoint(x: 2800, y: 700)                             // an off-centre face in drawn pixels
        let z: CGFloat = 4
        let pan = CGSize(width: -90, height: 60)
        let anchorPt = CGPoint(x: aperture.width * 0.6, y: aperture.height * 0.3)
        let disp = LoupeProjection.displayPoint(fromImage: p, imageSize: drawn, fit: fit,
                                                zoom: z, pan: pan, anchorPt: anchorPt)
        // MATCHED (the editor's path now): un-project against the SAME drawn size -> lands back on the pixel.
        let matched = LoupeProjection.imagePoint(fromDisplay: disp, fit: fit, imageSize: drawn,
                                                 zoom: z, pan: pan, anchorPt: anchorPt)
        XCTAssertNotNil(matched)
        if let matched {
            XCTAssertEqual(matched.x, p.x, accuracy: 0.5, "matched size must round-trip (the fix)")
            XCTAssertEqual(matched.y, p.y, accuracy: 0.5, "matched size must round-trip (the fix)")
        }
        // MISMATCHED (the old `original`-vs-`shown` divergence): un-project against the TRANSPOSED size ->
        // the y-pixel drifts well past tolerance, proving why the editor must read ONE honest size everywhere.
        let mismatched = LoupeProjection.imagePoint(fromDisplay: disp, fit: fit, imageSize: transposed,
                                                    zoom: z, pan: pan, anchorPt: anchorPt)
        if let mismatched {
            XCTAssertGreaterThan(abs(mismatched.y - p.y), 1.0,
                                 "a transposed size MUST drift — that is the item-22 'lying about dimensions' bug")
        }
    }

    func test_loupeProjection_atFit_isPlainFitMapping_identityZoom() {
        // At fit (zoom 1, no pan, centre anchor) the projection collapses to the bare fit-rect mapping — the
        // image centre lands at the fit-rect centre, with no zoom/pan terms left over.
        let img = loupeImageSize, fit = loupeFit
        let anchorPt = CGPoint(x: loupeAperture.width / 2, y: loupeAperture.height / 2)
        let disp = LoupeProjection.displayPoint(fromImage: CGPoint(x: 2000, y: 1500), imageSize: img, fit: fit,
                                                zoom: 1, pan: .zero, anchorPt: anchorPt)
        XCTAssertEqual(disp.x, fit.midX, accuracy: 0.01)
        XCTAssertEqual(disp.y, fit.midY, accuracy: 0.01)
    }

    // MARK: - marker drag: move/resize handles under live zoom (item 14)

    // A representative full-res photo + the SAME aperture-shaped fit the loupe round-trip uses, so the drag
    // math is exercised against the real loupe geometry (a landscape 4000x3000 aspect-fit into 381x760).
    private var dragImageSize: CGSize { CGSize(width: 4000, height: 3000) }
    private var dragAperture: CGSize { CGSize(width: 381, height: 760) }
    private var dragFit: CGRect { aspectFitRect(imageSize: dragImageSize, in: dragAperture) }
    private let manualMinSide: CGFloat = 24

    func test_markerDrag_imageDelta_dividesByZoom_neverMultiplies() {
        // The core mapping: a fixed SCREEN translation maps to a SMALLER image delta as the zoom rises — the
        // content is magnified, so a finger step covers fewer image pixels. At 8x the delta is 1/8 of the fit
        // delta; it must never GROW with zoom (the multiply bug would fling the region off the photo).
        let fit = dragFit, img = dragImageSize
        let t = CGSize(width: 80, height: 60)
        let atFit = MarkerDrag.imageDelta(screenTranslation: t, zoom: 1, fit: fit, imageSize: img)
        let at2x = MarkerDrag.imageDelta(screenTranslation: t, zoom: 2, fit: fit, imageSize: img)
        let at8x = MarkerDrag.imageDelta(screenTranslation: t, zoom: 8, fit: fit, imageSize: img)
        // The fit mapping is pixels-per-point through the fit rect.
        XCTAssertEqual(atFit.width, t.width * img.width / fit.width, accuracy: 0.001)
        XCTAssertEqual(atFit.height, t.height * img.height / fit.height, accuracy: 0.001)
        // Dividing by zoom: 2x is half, 8x is an eighth — strictly shrinking, never multiplying.
        XCTAssertEqual(at2x.width, atFit.width / 2, accuracy: 0.001)
        XCTAssertEqual(at8x.width, atFit.width / 8, accuracy: 0.001)
        XCTAssertEqual(at8x.height, atFit.height / 8, accuracy: 0.001)
        XCTAssertLessThan(at8x.width, at2x.width)
        XCTAssertLessThan(at2x.width, atFit.width)
    }

    func test_markerDrag_imageDelta_degenerateFitOrZoom_isSafe() {
        // A zero-size fit rect maps to a zero delta (nothing to project onto); a zero zoom is floored so it
        // can't divide-by-zero (a degenerate transform must not crash the face-fix surface).
        XCTAssertEqual(MarkerDrag.imageDelta(screenTranslation: CGSize(width: 50, height: 50),
                                             zoom: 1, fit: .zero, imageSize: dragImageSize), .zero)
        let finite = MarkerDrag.imageDelta(screenTranslation: CGSize(width: 50, height: 50),
                                           zoom: 0, fit: dragFit, imageSize: dragImageSize)
        XCTAssertTrue(finite.width.isFinite && finite.height.isFinite, "zero zoom must not divide-by-zero")
    }

    func test_markerDrag_move_followsDelta_atFit() {
        // A move at fit translates the anchor rect by the full image delta and stays inside the image.
        let img = dragImageSize, fit = dragFit
        let anchor = CGRect(x: 1000, y: 800, width: 400, height: 400)
        let d = MarkerDrag.imageDelta(screenTranslation: CGSize(width: 30, height: -20), zoom: 1, fit: fit, imageSize: img)
        let moved = MarkerDrag.movedRect(anchorRect: anchor, imageDelta: d, imageSize: img)
        XCTAssertEqual(moved.minX, anchor.minX + d.width, accuracy: 0.001)
        XCTAssertEqual(moved.minY, anchor.minY + d.height, accuracy: 0.001)
        XCTAssertEqual(moved.size.width, anchor.size.width, accuracy: 0.001)   // size preserved on a move
        XCTAssertEqual(moved.size.height, anchor.size.height, accuracy: 0.001)
    }

    func test_markerDrag_move_continuousFromAnchor_noCompounding() {
        // The whole point of the anchor: applying the cumulative translation to the SAME anchor every tick
        // tracks the finger 1:1, with no per-tick compounding. Two cumulative translations along one drag land
        // exactly where the second translation says — not the sum of incremental deltas.
        let img = dragImageSize, fit = dragFit
        let anchor = CGRect(x: 1500, y: 1000, width: 300, height: 300)
        let d1 = MarkerDrag.imageDelta(screenTranslation: CGSize(width: 20, height: 20), zoom: 2, fit: fit, imageSize: img)
        let d2 = MarkerDrag.imageDelta(screenTranslation: CGSize(width: 50, height: 50), zoom: 2, fit: fit, imageSize: img)
        let afterFirst = MarkerDrag.movedRect(anchorRect: anchor, imageDelta: d1, imageSize: img)
        let afterSecond = MarkerDrag.movedRect(anchorRect: anchor, imageDelta: d2, imageSize: img)
        // afterSecond is anchor + d2 (NOT afterFirst + d2) — the anchor never moves mid-drag.
        XCTAssertEqual(afterSecond.minX, anchor.minX + d2.width, accuracy: 0.001)
        XCTAssertNotEqual(afterSecond.minX, afterFirst.minX + d2.width, accuracy: 0.001)
    }

    func test_markerDrag_move_clampsInsideImage_atEdge() {
        // A move that would push the rect off the top-left clamps back flush to the image origin (shift-in,
        // size preserved) — the region can never leave the photo.
        let img = dragImageSize
        let anchor = CGRect(x: 30, y: 20, width: 200, height: 200)
        let moved = MarkerDrag.movedRect(anchorRect: anchor, imageDelta: CGSize(width: -500, height: -500), imageSize: img)
        XCTAssertEqual(moved.minX, 0, accuracy: 0.001)
        XCTAssertEqual(moved.minY, 0, accuracy: 0.001)
        XCTAssertEqual(moved.width, 200, accuracy: 0.001)
        XCTAssertEqual(moved.height, 200, accuracy: 0.001)
    }

    func test_markerDrag_resize_growsFromTopLeft_withMinFloor() {
        // A resize grows the size from the held top-left (origin fixed); a shrink past the floor clamps to the
        // minimum side so the ellipse can't collapse under the finger.
        let img = dragImageSize, fit = dragFit
        let anchor = CGRect(x: 1000, y: 800, width: 300, height: 300)
        let grow = MarkerDrag.imageDelta(screenTranslation: CGSize(width: 40, height: 40), zoom: 1, fit: fit, imageSize: img)
        let grown = MarkerDrag.resizedRect(anchorRect: anchor, imageDelta: grow, minSide: manualMinSide, imageSize: img)
        XCTAssertEqual(grown.minX, anchor.minX, accuracy: 0.001)   // origin held
        XCTAssertEqual(grown.minY, anchor.minY, accuracy: 0.001)
        XCTAssertEqual(grown.width, anchor.width + grow.width, accuracy: 0.001)
        XCTAssertEqual(grown.height, anchor.height + grow.height, accuracy: 0.001)
        // A huge negative delta floors at the minimum side, never inverts.
        let collapsed = MarkerDrag.resizedRect(anchorRect: anchor, imageDelta: CGSize(width: -10_000, height: -10_000),
                                               minSide: manualMinSide, imageSize: img)
        XCTAssertEqual(collapsed.width, manualMinSide, accuracy: 0.001)
        XCTAssertEqual(collapsed.height, manualMinSide, accuracy: 0.001)
    }

    func test_markerDrag_resize_clampsInsideImage() {
        // A resize that grows past the image's right/bottom edge is clamped to fit inside (size capped to the
        // image, shifted in) — the region stays wholly on the photo.
        let img = dragImageSize
        let anchor = CGRect(x: 3800, y: 2800, width: 100, height: 100)
        let huge = MarkerDrag.resizedRect(anchorRect: anchor, imageDelta: CGSize(width: 1000, height: 1000),
                                          minSide: manualMinSide, imageSize: img)
        XCTAssertLessThanOrEqual(huge.maxX, img.width + 0.001)
        XCTAssertLessThanOrEqual(huge.maxY, img.height + 0.001)
        XCTAssertGreaterThanOrEqual(huge.minX, -0.001)
        XCTAssertGreaterThanOrEqual(huge.minY, -0.001)
    }

    func test_markerDrag_8xNearEdge_smallPreciseNudge_staysOnPhoto() {
        // THE 8x-NEAR-EDGE CASE (item 14): zoomed deep, a region near the photo's right edge, a big finger
        // sweep. The image delta is tiny (÷8), so the move is a small precise nudge — and the clamp keeps the
        // region on the photo even when the raw translation would have carried it off the right edge.
        let img = dragImageSize, fit = dragFit
        let anchor = CGRect(x: 3600, y: 1400, width: 200, height: 200)   // near the right edge
        // A 240pt screen sweep to the right at 8x maps to only 30pt of UNZOOMED display, then to image pixels.
        let sweep = CGSize(width: 240, height: 0)
        let d = MarkerDrag.imageDelta(screenTranslation: sweep, zoom: 8, fit: fit, imageSize: img)
        let dAtFit = MarkerDrag.imageDelta(screenTranslation: sweep, zoom: 1, fit: fit, imageSize: img)
        let moved = MarkerDrag.movedRect(anchorRect: anchor, imageDelta: d, imageSize: img)
        // The nudge is PRECISE: at 8x the same 240pt sweep covers an EIGHTH of the image pixels it would at fit
        // — that ÷8 is the whole point of editing zoomed in (a big finger sweep is a fine image adjustment).
        XCTAssertEqual(d.width, dAtFit.width / 8, accuracy: 0.001, "at 8x the sweep must be an eighth of the fit delta")
        // The rightward nudge moves the region right, and the clamp keeps its right edge ON the photo (the raw
        // delta would have carried the 200-wide region's right edge past 4000, so the clamp pins it flush).
        XCTAssertGreaterThan(moved.minX, anchor.minX, "an 8x rightward nudge moves the region right")
        XCTAssertLessThanOrEqual(moved.maxX, img.width + 0.001, "the clamp keeps the right edge on the photo")
        XCTAssertEqual(moved.maxX, img.width, accuracy: 0.001, "near-edge: the region pins flush to the right edge")
    }

    func test_markerDrag_hitsHandle_insideWithSlop_outsideMisses() {
        // The container drag grabs a handle when its start point lands inside the handle's screen rect inflated
        // by the slop; a point well outside (the pan/slide territory) misses, and a null rect never matches.
        let handle = CGRect(x: 100, y: 200, width: 32, height: 32)
        let slop: CGFloat = 14
        XCTAssertTrue(MarkerDrag.hitsHandle(CGPoint(x: 116, y: 216), handleRect: handle, slop: slop))   // dead centre
        XCTAssertTrue(MarkerDrag.hitsHandle(CGPoint(x: 90, y: 195), handleRect: handle, slop: slop))     // just outside, within slop
        XCTAssertFalse(MarkerDrag.hitsHandle(CGPoint(x: 60, y: 200), handleRect: handle, slop: slop))    // clearly outside
        XCTAssertFalse(MarkerDrag.hitsHandle(CGPoint(x: 116, y: 216), handleRect: .null, slop: slop))    // no handle rendered
    }

    // MARK: - the single-owner routing decision (item 14 — start-in-handle vs pan/slide)

    // The shipped routing geometry: the handle glyphs are a 32pt circle each (MarkerHandles.handleSize), laid
    // out side by side under the selected ellipse; the container drag grabs one if its START location lands in
    // the handle's container-space rect inflated by the slop cushion (LightTableInspectEditor.handleHitSlop 14).
    // These rects are in the LOUPE CONTAINER space (above the aperture's zoom/pan), so the routing decision is
    // the SAME at every zoom — the tests pin that invariant by routing the identical point at fit, 2x, and 8x.
    private let routeHandleSize: CGFloat = 32
    private let routeSlop: CGFloat = 14

    /// A representative selected-handle row in container space: move on the left, resize to its right, the two
    /// 32pt circles `rowGap` (10pt) apart — the geometry `MarkerHandles` reports up via `HandleFramePreference`.
    private var routeMoveRect: CGRect { CGRect(x: 150, y: 600, width: routeHandleSize, height: routeHandleSize) }
    private var routeResizeRect: CGRect { CGRect(x: 192, y: 600, width: routeHandleSize, height: routeHandleSize) } // 150+32+10

    func test_routedHandle_startInMove_routesMove_startInResize_routesResize() {
        // A drag that STARTS dead-centre on the move glyph routes to move; one that starts dead-centre on the
        // resize glyph routes to resize. This is the whole un-starving fix as one geometry call: the owner is
        // decided by WHERE the touch began, not by gesture priority.
        let moveCentre = CGPoint(x: routeMoveRect.midX, y: routeMoveRect.midY)
        let resizeCentre = CGPoint(x: routeResizeRect.midX, y: routeResizeRect.midY)
        XCTAssertEqual(MarkerDrag.routedHandle(start: moveCentre, moveRect: routeMoveRect,
                                               resizeRect: routeResizeRect, slop: routeSlop), .move)
        XCTAssertEqual(MarkerDrag.routedHandle(start: resizeCentre, moveRect: routeMoveRect,
                                               resizeRect: routeResizeRect, slop: routeSlop), .resize)
    }

    func test_routedHandle_startElsewhere_routesNone_forPanSlideFallThrough() {
        // A drag that begins anywhere OFF both handles routes to `.none` — the existing pan/slide behaviour runs
        // byte-for-byte (the brief's "else -> existing behaviour"). The aperture centre, a far corner, and a
        // point just outside both slop cushions all fall through.
        XCTAssertEqual(MarkerDrag.routedHandle(start: CGPoint(x: 200, y: 300), moveRect: routeMoveRect,
                                               resizeRect: routeResizeRect, slop: routeSlop), .none) // mid-photo
        XCTAssertEqual(MarkerDrag.routedHandle(start: CGPoint(x: 10, y: 10), moveRect: routeMoveRect,
                                               resizeRect: routeResizeRect, slop: routeSlop), .none) // top-left corner
        // Just left of the move rect, past the slop cushion (move minX 150 - slop 14 == 136; 134 is outside).
        XCTAssertEqual(MarkerDrag.routedHandle(start: CGPoint(x: 134, y: 616), moveRect: routeMoveRect,
                                               resizeRect: routeResizeRect, slop: routeSlop), .none)
    }

    func test_routedHandle_overlapZone_resolvesResizeFirst() {
        // RESIZE-FIRST PRECEDENCE: the two slop-inflated rects OVERLAP between them (move maxX 182 + slop 14 ==
        // 196; resize minX 192 - slop 14 == 178 — so 178…196 is in BOTH). A start in that overlap band must
        // resolve to resize (the more specific intent), never ambiguously to move.
        let overlapMid = CGPoint(x: 187, y: 616)                 // inside both inflated rects
        XCTAssertTrue(MarkerDrag.hitsHandle(overlapMid, handleRect: routeMoveRect, slop: routeSlop),
                      "the overlap point must be inside the inflated MOVE rect (precondition)")
        XCTAssertTrue(MarkerDrag.hitsHandle(overlapMid, handleRect: routeResizeRect, slop: routeSlop),
                      "the overlap point must be inside the inflated RESIZE rect (precondition)")
        XCTAssertEqual(MarkerDrag.routedHandle(start: overlapMid, moveRect: routeMoveRect,
                                               resizeRect: routeResizeRect, slop: routeSlop), .resize,
                       "an ambiguous start in the overlap band must grab RESIZE, not MOVE")
    }

    func test_routedHandle_isZoomIndependent_sameDecisionAtFit2x8x() {
        // THE ZOOM-INDEPENDENCE INVARIANT (item 14). The handle rects and the drag-start location both live in
        // the loupe CONTAINER space, ABOVE the aperture's `scaleEffect(zoom)`/`offset(pan)` — so the SAME screen
        // point routes the SAME way regardless of the photo zoom. The routing function takes no zoom argument by
        // design; this pins that a future change can't sneak a zoom dependence into the decision. We route a grid
        // of points and assert the decision is identical "at fit, 2x, 8x" — i.e. invariant under any zoom, since
        // the rects passed in are already container-space and never change with zoom.
        let points = [CGPoint(x: routeMoveRect.midX, y: routeMoveRect.midY),     // on move
                      CGPoint(x: routeResizeRect.midX, y: routeResizeRect.midY), // on resize
                      CGPoint(x: 187, y: 616),                                    // overlap -> resize
                      CGPoint(x: 200, y: 300)]                                    // off both -> none
        let expected: [MarkerDrag.HandleTarget] = [.move, .resize, .resize, .none]
        // The rects are container-space and identical across zooms; routing them is the same call each time, so
        // the decision is provably zoom-independent. (We label the loop "fit/2x/8x" to mirror the device feel.)
        for (label, _) in [("fit", 1.0), ("2x", 2.0), ("8x", 8.0)] {
            for (p, want) in zip(points, expected) {
                let got = MarkerDrag.routedHandle(start: p, moveRect: routeMoveRect,
                                                  resizeRect: routeResizeRect, slop: routeSlop)
                XCTAssertEqual(got, want, "routing drifted at \(label) for \(p)")
            }
        }
    }

    func test_routedHandle_nullRects_routeNone_whenNothingSelected() {
        // No manual face selected -> no handles render -> both rects are `.null`. Every start routes to `.none`,
        // so the drag pans/slides exactly as it did before any selection (the handles never steal a touch when
        // they aren't on screen).
        XCTAssertEqual(MarkerDrag.routedHandle(start: CGPoint(x: 166, y: 616), moveRect: .null,
                                               resizeRect: .null, slop: routeSlop), .none)
        // One rect present, one null: only the present one can be grabbed. A start on the present MOVE handle
        // routes to move; a start over where the (absent) RESIZE handle WOULD be — well clear of move's inflated
        // rect (move right edge 196, resize centre 208) — falls through to `.none`.
        XCTAssertEqual(MarkerDrag.routedHandle(start: CGPoint(x: routeMoveRect.midX, y: routeMoveRect.midY),
                                               moveRect: routeMoveRect, resizeRect: .null, slop: routeSlop), .move)
        XCTAssertEqual(MarkerDrag.routedHandle(start: CGPoint(x: routeResizeRect.midX, y: routeResizeRect.midY),
                                               moveRect: routeMoveRect, resizeRect: .null, slop: routeSlop), .none,
                       "with resize absent, a start where resize WOULD be (clear of move) falls through to none")
    }

    func test_routedHandle_screenEdgeClippedHandle_stillRoutesByGeometricRect() {
        // SCREEN-EDGE EDGE CASE (the brief's "edge cases at screen edges"). When the selected ellipse sits near
        // a glass edge the handle row's reported rect can straddle the screen boundary — but `frame(in:)` reports
        // the GEOMETRIC rect regardless of clipping, so the routing still grabs the handle for a start inside that
        // true rect even if part of the glyph is visually off-glass. A resize handle pushed hard against the right
        // edge (its rect partly past the screen width) is still routable at its on-glass half.
        let screenWidth: CGFloat = 402
        // A resize handle whose right half runs past the right edge: rect x 390…422 on a 402-wide glass.
        let edgeResize = CGRect(x: screenWidth - 12, y: 700, width: routeHandleSize, height: routeHandleSize)
        let onGlassPoint = CGPoint(x: screenWidth - 6, y: 716)          // inside the rect AND on the glass
        XCTAssertEqual(MarkerDrag.routedHandle(start: onGlassPoint, moveRect: .null,
                                               resizeRect: edgeResize, slop: routeSlop), .resize,
                       "a start on the on-glass half of an edge-clipped handle still routes to it")
        // A handle pinned to the very TOP edge (rect y -8…24, half above the glass) is likewise routable at its
        // on-glass lower half — the negative-origin rect must not defeat the slop-inflated containment.
        let topResize = CGRect(x: 150, y: -8, width: routeHandleSize, height: routeHandleSize)
        XCTAssertEqual(MarkerDrag.routedHandle(start: CGPoint(x: 166, y: 16), moveRect: .null,
                                               resizeRect: topResize, slop: routeSlop), .resize,
                       "a start below the top edge but inside the clipped handle rect still routes to it")
    }

    // MARK: - the re-obscure deferral law (item 14 Lane A — the Jetsam fix)

    func test_shouldReObscure_onlyAtDragEnd_neverOnAChangedTick() {
        // THE WHOLE LANE-A FIX AS ONE PURE LAW. The expensive re-obscure — a full-res Vision segmentation + Core
        // Image blur composite + a fresh 3024×4032 CGImage off the decrypted original — must run EXACTLY ONCE per
        // handle drag, at the END (release), and NEVER on a continuous `.changed` tick. Running it per tick under a
        // continuous gesture piled full-res buffers at finger speed while the runloop never drained, until Jetsam
        // killed the app (device JetsamEvent 2026-06-11, MyClick rpages ~1.7GB). The outline/marker/handle layer
        // tracks the finger every tick via pure view transforms; only the pixels are deferred to release.
        XCTAssertFalse(MarkerDrag.shouldReObscure(phase: .changed),
                       "a live tick must NOT re-obscure — only the geometry tracks the finger")
        XCTAssertTrue(MarkerDrag.shouldReObscure(phase: .end),
                      "the heavy re-obscure runs exactly once, on release")
    }

    func test_shouldReObscure_acrossASyntheticDrag_runsExactlyOnce() {
        // Simulate the call sequence of a real continuous drag: many `.changed` ticks then ONE `.end`. Counting the
        // ticks the predicate green-lights pins the invariant directly — the heavy pipeline would be invoked once,
        // not once-per-tick (the count that crashed the phone). This is the unit-level mirror of the rig's
        // `ObscureInvocationCounter` assertion ("rises by exactly one across the drag").
        let dragTicks: [MarkerDrag.DragPhase] = Array(repeating: .changed, count: 120) + [.end]
        let reObscureCount = dragTicks.filter { MarkerDrag.shouldReObscure(phase: $0) }.count
        XCTAssertEqual(reObscureCount, 1,
                       "120 live ticks + 1 release must re-obscure exactly once, never 121 times")
    }

    // MARK: - the shared per-tick handle-drag step (the ONE law the editor + the memory rig both drive)

    func test_handleStep_moveTracksEveryTick_reObscuresOnlyOnEnd() {
        // The editor's `applyHandleDrag` and the DRAG-MEMORY rig both call `MarkerDrag.handleStep`, so this pins the
        // shared law: a `.changed` tick MOVES the rect (pure geometry, tracks the finger) but does NOT re-obscure;
        // the `.end` tick re-obscures exactly once. Driving a synthetic ramp proves the rect changes monotonically
        // across ticks while `reObscure` stays false until release — the unit-level mirror of the rig's live run.
        let img = CGSize(width: 3024, height: 4032)
        let fit = CGRect(x: 0, y: 0, width: 600, height: 800)
        let anchor = CGRect(x: 900, y: 1200, width: 540, height: 540)
        var lastRect = anchor
        var changedReObscures = 0
        for tick in 1...10 {
            let t = CGSize(width: CGFloat(tick) * 12, height: CGFloat(tick) * 8)
            let step = MarkerDrag.handleStep(kind: .move, anchorRect: anchor, screenTranslation: t,
                                             zoom: 1, fit: fit, imageSize: img, minSide: 24, phase: .changed)
            XCTAssertNotEqual(step.rect.origin, lastRect.origin, "tick \(tick): the move rect must advance")
            XCTAssertEqual(step.rect.size, anchor.size, "a move preserves size")
            if step.reObscure { changedReObscures += 1 }
            lastRect = step.rect
        }
        XCTAssertEqual(changedReObscures, 0, "NO `.changed` tick may re-obscure")
        let end = MarkerDrag.handleStep(kind: .move, anchorRect: anchor,
                                        screenTranslation: CGSize(width: 120, height: 80),
                                        zoom: 1, fit: fit, imageSize: img, minSide: 24, phase: .end)
        XCTAssertTrue(end.reObscure, "the `.end` tick re-obscures exactly once")
    }

    func test_handleStep_resizeGrowsFromTopLeft_flooredAndClamped() {
        // RESIZE from the held top-left: the origin stays, the size grows by the image delta, floored at `minSide`,
        // clamped inside the image — byte-identical to `resizedRect`, just packaged into the shared step.
        let img = CGSize(width: 3024, height: 4032)
        let fit = CGRect(x: 0, y: 0, width: 600, height: 800)
        let anchor = CGRect(x: 100, y: 100, width: 200, height: 200)
        let grow = MarkerDrag.handleStep(kind: .resize, anchorRect: anchor,
                                         screenTranslation: CGSize(width: 60, height: 60),
                                         zoom: 1, fit: fit, imageSize: img, minSide: 24, phase: .changed)
        XCTAssertEqual(grow.rect.origin, anchor.origin, "resize anchors at the top-left origin")
        XCTAssertGreaterThan(grow.rect.width, anchor.width, "a grow resize widens")
        XCTAssertGreaterThan(grow.rect.height, anchor.height, "a grow resize heightens")
        XCTAssertFalse(grow.reObscure, "a `.changed` resize tick does not re-obscure")
        // A massive shrink floors at minSide and never collapses.
        let collapse = MarkerDrag.handleStep(kind: .resize, anchorRect: anchor,
                                             screenTranslation: CGSize(width: -100_000, height: -100_000),
                                             zoom: 1, fit: fit, imageSize: img, minSide: 24, phase: .end)
        XCTAssertEqual(collapse.rect.width, 24, accuracy: 0.001, "floored at minSide")
        XCTAssertEqual(collapse.rect.height, 24, accuracy: 0.001, "floored at minSide")
        XCTAssertTrue(collapse.reObscure, "the `.end` tick re-obscures")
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

    // MARK: - the take-back HAND-CARRY (Carl item 27 — carry in both axes; gap opens on the hover side)

    // The shipped carry constants (LightTableView): the deadband of stillness around dead-centre below which a
    // lift reads as a straight-up centre splice (byte-true), the maximum horizontal reach of the rise overlay
    // (one slot each way), and the width over which the gap-open crosses from the left to the right part as the
    // carry passes the deadband (the SMOOTH swap). Mirrors `carryDeadband` / `carryMaxStep` / `carryTransition`.
    private let carryDeadband: CGFloat = 40
    private let carryMaxStep: CGFloat = 1
    private let carryTransition: CGFloat = 60

    func test_carrySide_straightUp_isCentre_withinDeadband() throws {
        // Straight up (no horizontal drift) and a small wobble inside the deadband both read `.centre` — the
        // byte-true straight-up case. The deadband EDGES are inclusive of `.centre` (no flip until clearly past).
        XCTAssertEqual(TakeBackCarry.side(carryX: 0, deadband: carryDeadband), .centre)
        XCTAssertEqual(TakeBackCarry.side(carryX: 25, deadband: carryDeadband), .centre)
        XCTAssertEqual(TakeBackCarry.side(carryX: -25, deadband: carryDeadband), .centre)
        XCTAssertEqual(TakeBackCarry.side(carryX: carryDeadband, deadband: carryDeadband), .centre)   // edge -> still centre
        XCTAssertEqual(TakeBackCarry.side(carryX: -carryDeadband, deadband: carryDeadband), .centre)
    }

    func test_carrySide_pastDeadband_readsLeftAndRight() throws {
        // Carried clearly right of centre -> `.right`; clearly left -> `.left`. The hover side is what steers the
        // gap, mirrored about the centre line.
        XCTAssertEqual(TakeBackCarry.side(carryX: 120, deadband: carryDeadband), .right)
        XCTAssertEqual(TakeBackCarry.side(carryX: -120, deadband: carryDeadband), .left)
    }

    func test_carrySpliceSlot_straightUpAndLeft_insertAtCentre_rightInsertsAfter() throws {
        // `.centre` and `.left` splice BEFORE the current centre (slot == currentIndex) — the print becomes the
        // new centre. `.right` splices AFTER (slot == currentIndex + 1). The head clamps at 0 on a left/centre.
        XCTAssertEqual(TakeBackCarry.spliceSlot(currentIndex: 3, carryX: 0, deadband: carryDeadband), 3)      // centre
        XCTAssertEqual(TakeBackCarry.spliceSlot(currentIndex: 3, carryX: -120, deadband: carryDeadband), 3)   // left
        XCTAssertEqual(TakeBackCarry.spliceSlot(currentIndex: 3, carryX: 120, deadband: carryDeadband), 4)    // right
        XCTAssertEqual(TakeBackCarry.spliceSlot(currentIndex: 0, carryX: -500, deadband: carryDeadband), 0)   // head clamp
    }

    func test_carrySpliceSlot_byteTrueWithTakeBackLift_forStraightUp() throws {
        // BYTE-TRUE GUARD: a straight-up lift must produce EXACTLY the same splice slot as the legacy
        // `TakeBackLift.spliceSlot` (the centre splice) — the constraint "no drift = centre splice exactly as
        // today". With zero drift both resolve to the current centre, across a range of centres.
        for cur in [0, 1, 3, 7] {
            XCTAssertEqual(TakeBackCarry.spliceSlot(currentIndex: cur, carryX: 0, deadband: carryDeadband),
                           TakeBackLift.spliceSlot(currentIndex: cur, driftX: 0, threshold: carryDeadband),
                           "straight-up carry slot must equal the legacy centre splice at currentIndex \(cur)")
        }
    }

    func test_carryGapOpenShift_centre_isByteTrueToTodaysRightPart() throws {
        // The `.centre` branch must be byte-identical to today's `takeBackOpenShift`: frames at/after the centre
        // slide RIGHT by `open * pageStep`; everything left of the centre holds. This is the straight-up open the
        // rig already filmed and Carl PASSED — Lane C must not move it a pixel.
        let cur = 3, open: CGFloat = 0.6
        XCTAssertEqual(TakeBackCarry.gapOpenShift(index: 3, currentIndex: cur, side: .centre, open: open, pageStep: pageStep),
                       open * pageStep, accuracy: 0.001)    // the centre slot vacates (parts right)
        XCTAssertEqual(TakeBackCarry.gapOpenShift(index: 5, currentIndex: cur, side: .centre, open: open, pageStep: pageStep),
                       open * pageStep, accuracy: 0.001)    // the whole right tail moves with it (rigid)
        XCTAssertEqual(TakeBackCarry.gapOpenShift(index: 2, currentIndex: cur, side: .centre, open: open, pageStep: pageStep),
                       0, accuracy: 0.001)                  // the left side holds still
    }

    func test_carryGapOpenShift_left_matchesCentre_partsRight() throws {
        // "print left of centre -> parts right": a `.left` carry opens the gap on the LEFT by parting the centre +
        // its right tail RIGHTWARD — geometrically the SAME shift as `.centre` (both vacate the centre/left slot),
        // so a near-straight lift never jolts as the side settles from centre to left.
        let cur = 4, open: CGFloat = 1
        for idx in [2, 3, 4, 5, 6] {
            XCTAssertEqual(
                TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, side: .left, open: open, pageStep: pageStep),
                TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, side: .centre, open: open, pageStep: pageStep),
                accuracy: 0.001, "left and centre must part identically (both part the right tail right) at idx \(idx)")
        }
    }

    func test_carryGapOpenShift_right_mirrorsLeft_partsLeft() throws {
        // "print right of centre -> the centre picture parts LEFT": a `.right` carry slides the centre + its LEFT
        // tail LEFT by `open * pageStep`, vacating the slot just right of centre; everything right of the centre
        // holds. This is the exact reflection of the centre/left case about the centre line.
        let cur = 3, open: CGFloat = 0.6
        XCTAssertEqual(TakeBackCarry.gapOpenShift(index: 3, currentIndex: cur, side: .right, open: open, pageStep: pageStep),
                       -open * pageStep, accuracy: 0.001)   // the centre itself parts left
        XCTAssertEqual(TakeBackCarry.gapOpenShift(index: 1, currentIndex: cur, side: .right, open: open, pageStep: pageStep),
                       -open * pageStep, accuracy: 0.001)   // the whole left tail moves with it (rigid)
        XCTAssertEqual(TakeBackCarry.gapOpenShift(index: 4, currentIndex: cur, side: .right, open: open, pageStep: pageStep),
                       0, accuracy: 0.001)                  // the right side holds still
        // The magnitude mirrors the centre case exactly, opposite sign.
        let leftPart = TakeBackCarry.gapOpenShift(index: 3, currentIndex: cur, side: .centre, open: open, pageStep: pageStep)
        let rightPart = TakeBackCarry.gapOpenShift(index: 3, currentIndex: cur, side: .right, open: open, pageStep: pageStep)
        XCTAssertEqual(rightPart, -leftPart, accuracy: 0.001, "right carry must mirror the centre/left part, opposite sign")
    }

    func test_carryGapOpenShift_closedOrLowered_isZeroEverywhere() throws {
        // ITEM 9 PRESERVED: lowering the print back (open driven to 0, or below) closes the gap fully — every
        // frame returns to rest on every side. The reversible close.
        for side in [TakeBackCarry.Side.left, .centre, .right] {
            for idx in [1, 3, 5] {
                XCTAssertEqual(TakeBackCarry.gapOpenShift(index: idx, currentIndex: 3, side: side, open: 0, pageStep: pageStep),
                               0, accuracy: 0.001, "closed open must rest frame \(idx) on side \(side)")
                XCTAssertEqual(TakeBackCarry.gapOpenShift(index: idx, currentIndex: 3, side: side, open: -0.3, pageStep: pageStep),
                               0, accuracy: 0.001, "a negative open must never invert the part")
            }
        }
    }

    func test_carryGapOpenShift_handsOffToRestX_pixelIdentical_atFullOpen_bothSides() throws {
        // THE SEAMLESS-SWAP LAW (issue #153 item 27 + the existing hand-off discipline). At full open the parting
        // tail must sit EXACTLY where `restX` will place it once `unkeepSplice` makes the print the new centre, so
        // clearing the live open and letting `restX` take over is a no-op slide on BOTH sides.
        let cur = 3, pageStep = self.pageStep
        // LEFT/CENTRE: splice at currentIndex; the print becomes the new centre (currentIndex unchanged), the old
        // centre (now at the same absolute index) and its right tail are pushed one slot up by the insert. Live:
        // old centre (idx 3) sits at restX(3,cur=3)=0 + open-shift(+pageStep) = +pageStep. After insert the new
        // centre is at 3, the old centre at 4, so restX(4, newCur=3) = +pageStep. Pixel-identical.
        let liveCentre = StripGeometry.restX(index: 3, currentIndex: cur, pageStep: pageStep, stripOffsetX: 0)
            + TakeBackCarry.gapOpenShift(index: 3, currentIndex: cur, side: .centre, open: 1, pageStep: pageStep)
        let restAfterCentre = StripGeometry.restX(index: 4, currentIndex: cur, pageStep: pageStep, stripOffsetX: 0)
        XCTAssertEqual(liveCentre, restAfterCentre, accuracy: 0.001, "left/centre hand-off must be pixel-identical at full open")

        // RIGHT: splice at currentIndex+1 (== 4); the print becomes the new centre at 4, the old centre stays at
        // absolute index 3. Live: old centre (idx 3) sits at restX(3,cur=3)=0 + open-shift(-pageStep) = -pageStep.
        // After insert restX(3, newCur=4) = (3-4)*pageStep = -pageStep. Pixel-identical.
        let liveRight = StripGeometry.restX(index: 3, currentIndex: cur, pageStep: pageStep, stripOffsetX: 0)
            + TakeBackCarry.gapOpenShift(index: 3, currentIndex: cur, side: .right, open: 1, pageStep: pageStep)
        let restAfterRight = StripGeometry.restX(index: 3, currentIndex: cur + 1, pageStep: pageStep, stripOffsetX: 0)
        XCTAssertEqual(liveRight, restAfterRight, accuracy: 0.001, "right hand-off must be pixel-identical at full open")
    }

    func test_carryCrossingCentre_swapsSideSmoothly_noSnap() throws {
        // THE CROSSING CASE (issue #153 item 27 — "crossing the centre line mid-carry SWAPS the gap side
        // smoothly"). Sweep the carry from a left hover, through the deadband, to a right hover. The discrete
        // splice side progresses left -> centre -> right with NO skipped state (it drives WHICH slot the print
        // inserts into), and — the part that snapped — the gap-open shift on a FIXED frame crosses CONTINUOUSLY.
        let cur = 3, open: CGFloat = 0.5, step = pageStep
        let sweep: [CGFloat] = [-200, -120, -41, -40, 0, 40, 41, 120, 200]
        var sides: [TakeBackCarry.Side] = []
        for x in sweep {
            let side = TakeBackCarry.side(carryX: x, deadband: carryDeadband)
            sides.append(side)
            // The part on ANY frame is bounded by one step at this open — no carry position produces a jump
            // beyond a single page-step of parting (the smoothness ceiling).
            for idx in [1, 3, 5] {
                let shift = abs(TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, carryX: x,
                                                           deadband: carryDeadband, transition: carryTransition,
                                                           open: open, pageStep: step))
                XCTAssertLessThanOrEqual(shift, open * step + 0.001, "part magnitude jumped past one step at carryX \(x)")
            }
        }
        // The discrete side sequence crosses cleanly: it starts `.left`, passes through a `.centre` band, ends
        // `.right`, and never jumps `.left` -> `.right` without a `.centre` between (the splice-side decision).
        XCTAssertEqual(sides.first, .left)
        XCTAssertEqual(sides.last, .right)
        XCTAssertTrue(sides.contains(.centre), "the sweep must pass through a centre band, never snap side to side")
        for i in 1..<sides.count {
            let prev = sides[i - 1], cur = sides[i]
            let jumped = (prev == .left && cur == .right) || (prev == .right && cur == .left)
            XCTAssertFalse(jumped, "the side flipped left<->right without a centre band — a snap")
        }

        // CROSS-BOUNDARY CONTINUITY (the fix for the review's snap). Sweep the carry in FINE steps straight across
        // the deadband edge and assert that a SINGLE FIXED frame's gap-open shift changes by less than one full
        // page-step between adjacent samples — i.e. it never teleports `2·open·step` as it crosses (the old hard
        // side-flip did exactly that on the held centre frame). The held centre frame is the worst case: under the
        // old switch it jumped from `+open·step` to `-open·step` in one tick.
        let fine = stride(from: CGFloat(-120), through: 200, by: 4).map { $0 }
        for idx in [1, 3, 5] {     // a left-tail frame, the held centre, a right-tail frame
            var prevShift = TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, carryX: fine[0],
                                                       deadband: carryDeadband, transition: carryTransition,
                                                       open: open, pageStep: step)
            for x in fine.dropFirst() {
                let shift = TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, carryX: x,
                                                       deadband: carryDeadband, transition: carryTransition,
                                                       open: open, pageStep: step)
                XCTAssertLessThan(abs(shift - prevShift), open * step,
                                  "frame \(idx) jumped \(abs(shift - prevShift)) between adjacent carry samples near carryX \(x) — a snap")
                prevShift = shift
            }
        }

        // THE HELD CENTRE FRAME passes through 0 at the band midpoint — "0 at the instant it is exactly mirrored"
        // (the test comment's own claim, now actually produced). At the deadband edge it is still the full left
        // part; at the far edge it is the full right part; halfway it is zero.
        let mid = carryDeadband + carryTransition / 2
        XCTAssertEqual(TakeBackCarry.gapOpenShift(index: cur, currentIndex: cur, carryX: mid,
                                                  deadband: carryDeadband, transition: carryTransition,
                                                  open: open, pageStep: step),
                       0, accuracy: 0.001, "the held centre frame must pass through 0 at the mirror midpoint")
    }

    func test_carryGapOpenShift_carryX_endpointsAreByteTrueToSideSwitch() throws {
        // BYTE-TRUE GUARD for the continuous overload: left of (and through) the deadband it equals the
        // `.centre`/`.left` part exactly (straight-up and left carries unchanged — the cases Carl PASSED); at and
        // past the far transition edge it equals the `.right` part exactly. Only the in-between crossing is new.
        let cur = 3, open: CGFloat = 0.6, step = pageStep
        for idx in [1, 2, 3, 4, 5] {
            // Deep left / straight-up / at the deadband edge: byte-true to the centre part.
            for x in [CGFloat(-200), 0, carryDeadband] {
                XCTAssertEqual(
                    TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, carryX: x, deadband: carryDeadband,
                                               transition: carryTransition, open: open, pageStep: step),
                    TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, side: .centre, open: open, pageStep: step),
                    accuracy: 0.001, "left/centre carry must be byte-true to the centre part at idx \(idx), carryX \(x)")
            }
            // At and past the far transition edge: byte-true to the right part.
            for x in [carryDeadband + carryTransition, CGFloat(400)] {
                XCTAssertEqual(
                    TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, carryX: x, deadband: carryDeadband,
                                               transition: carryTransition, open: open, pageStep: step),
                    TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, side: .right, open: open, pageStep: step),
                    accuracy: 0.001, "fully-right carry must be byte-true to the right part at idx \(idx), carryX \(x)")
            }
        }
        // ITEM 9 PRESERVED on the continuous overload too: a closed / lowered open rests every frame.
        for idx in [1, 3, 5] {
            XCTAssertEqual(TakeBackCarry.gapOpenShift(index: idx, currentIndex: cur, carryX: 120,
                                                      deadband: carryDeadband, transition: carryTransition,
                                                      open: 0, pageStep: step),
                           0, accuracy: 0.001, "closed open must rest frame \(idx) on the continuous overload")
        }
    }

    func test_carryOverlayX_tracksFinger_clampedToOneStepEachWay() throws {
        // THE CARRY ITSELF (issue #153 item 27 — "the lifted print FOLLOWS THE FINGER IN BOTH AXES"). The rise
        // overlay's x tracks the finger 1:1 within reach, clamped to one page step each way so a wild fling can't
        // carry the print past the slot it splices into.
        let step = pageStep
        XCTAssertEqual(TakeBackCarry.overlayX(carryX: 0, pageStep: step, maxStep: carryMaxStep), 0, accuracy: 0.001)   // straight up: dead-centre
        XCTAssertEqual(TakeBackCarry.overlayX(carryX: 90, pageStep: step, maxStep: carryMaxStep), 90, accuracy: 0.001) // tracks 1:1 within reach
        XCTAssertEqual(TakeBackCarry.overlayX(carryX: -90, pageStep: step, maxStep: carryMaxStep), -90, accuracy: 0.001)
        XCTAssertEqual(TakeBackCarry.overlayX(carryX: 5000, pageStep: step, maxStep: carryMaxStep), step, accuracy: 0.001)   // clamped to +1 step
        XCTAssertEqual(TakeBackCarry.overlayX(carryX: -5000, pageStep: step, maxStep: carryMaxStep), -step, accuracy: 0.001) // clamped to -1 step
    }

    func test_carryOverlayX_straightUpIsByteTrueDeadCentre() throws {
        // BYTE-TRUE GUARD for the carry: a straight-up lift (carryX == 0) keeps the overlay at dead-centre x == 0,
        // exactly as the slot-snapped overlay did at slotX == 0 for the centre splice today.
        XCTAssertEqual(TakeBackCarry.overlayX(carryX: 0, pageStep: pageStep, maxStep: carryMaxStep), 0, accuracy: 0.0001)
    }

    // MARK: - the laser-cut haptic decision (issue #153 item 29 — the prolonged feed buzz)

    // The shipped CutHaptics tunables (CutHaptics): the knit calm band (30 pt/s), the intensity/sharpness bases
    // and the velocity gain. The tests use the SAME values the engine ships so the assertions describe the real
    // feel curve, not a toy.
    private let cutKnitCalm: CGFloat = 30
    private let cutBaseIntensity: Float = 0.45
    private let cutBaseSharpness: Float = 0.35
    private let cutVelocityGain: Float = 0.001

    func test_cutHaptic_velocityMapping_floorsAtBase_risesWithVelocity_clampsAtOne() {
        // The bite rises with the up-feed velocity (Carl: "faster feed = the lasers bite harder"). At zero up-feed
        // it sits at the base (a just-contacted, barely-moving feed still feels the laser); a downward (negative)
        // velocity contributes nothing past the base (the knit is silenced by the decision, not by a sub-base
        // value); a brisk feed reaches the [0,1] ceiling.
        XCTAssertEqual(CutHaptics.intensity(upVelocity: 0), cutBaseIntensity, accuracy: 0.0001)            // floor at rest-in-contact
        XCTAssertEqual(CutHaptics.intensity(upVelocity: -500), cutBaseIntensity, accuracy: 0.0001)         // downward adds nothing
        XCTAssertEqual(CutHaptics.intensity(upVelocity: 200),
                       min(1, cutBaseIntensity + cutVelocityGain * 200), accuracy: 0.0001)                 // rises with velocity
        XCTAssertEqual(CutHaptics.intensity(upVelocity: 100_000), 1, accuracy: 0.0001)                     // clamped at 1
        // Sharpness has the same shape off its own base (a quicker feed is both stronger AND crisper).
        XCTAssertEqual(CutHaptics.sharpness(upVelocity: 0), cutBaseSharpness, accuracy: 0.0001)
        XCTAssertEqual(CutHaptics.sharpness(upVelocity: 200),
                       min(1, cutBaseSharpness + cutVelocityGain * 200), accuracy: 0.0001)
        XCTAssertEqual(CutHaptics.sharpness(upVelocity: 100_000), 1, accuracy: 0.0001)
    }

    func test_cutHaptic_velocityMapping_isMonotonicInUpVelocity() {
        // Faster feed never feels weaker — the mapping rises monotonically with up-velocity until it saturates.
        var previous = CutHaptics.intensity(upVelocity: 0)
        for v in stride(from: CGFloat(50), through: 800, by: 50) {
            let i = CutHaptics.intensity(upVelocity: v)
            XCTAssertGreaterThanOrEqual(i, previous, "intensity must not drop as the feed quickens (v \(v))")
            previous = i
        }
    }

    func test_cutHaptic_belowBeam_isSilent_andStopsAPlayingBuzz() {
        // BELOW THE BEAM there is nothing to cut: a fresh feed below the beam emits nothing (`.none`), and if a
        // buzz was somehow playing (the plate just dropped back below the beam) it is stopped — never left
        // sustaining over empty air.
        XCTAssertEqual(CutHaptics.action(feedFraction: 0, velocity: 300, playing: false), .none)
        XCTAssertEqual(CutHaptics.action(feedFraction: -0.2, velocity: 300, playing: false), .none)
        XCTAssertEqual(CutHaptics.action(feedFraction: 0, velocity: 300, playing: true), .stop)
    }

    func test_cutHaptic_firstBeamContactWhileFeedingUp_startsTheBuzz() {
        // START AT FIRST BEAM CONTACT (Carl: "once it hits the lasers… give haptic feedback"). The instant the
        // plate's leading edge crosses the beam (`feedFraction > 0`) while feeding up and nothing is yet playing,
        // the decision is `.start` with the velocity-derived intensity/sharpness.
        let action = CutHaptics.action(feedFraction: 0.01, velocity: 250, playing: false)
        XCTAssertEqual(action, .start(intensity: CutHaptics.intensity(upVelocity: 250),
                                      sharpness: CutHaptics.sharpness(upVelocity: 250)))
    }

    func test_cutHaptic_sustainsWhileFeedingUp_updatesWithVelocity() {
        // SUSTAIN CONTINUOUSLY (Carl: "as long as I'm sliding up, it needs to be felt"). While already playing and
        // still in the beam feeding up, every tick is an `.update` riding the new velocity — never a re-`start`
        // (no double-buzz) and never a `.stop`.
        let slow = CutHaptics.action(feedFraction: 0.4, velocity: 120, playing: true)
        XCTAssertEqual(slow, .update(intensity: CutHaptics.intensity(upVelocity: 120),
                                     sharpness: CutHaptics.sharpness(upVelocity: 120)))
        let fast = CutHaptics.action(feedFraction: 0.7, velocity: 600, playing: true)
        XCTAssertEqual(fast, .update(intensity: CutHaptics.intensity(upVelocity: 600),
                                     sharpness: CutHaptics.sharpness(upVelocity: 600)))
        // Faster feed = the lasers bite harder: the fast update carries a higher intensity than the slow one.
        if case let .update(slowI, _) = slow, case let .update(fastI, _) = fast {
            XCTAssertGreaterThan(fastI, slowI, "a faster feed must bite harder")
        } else { XCTFail("both ticks must be updates while feeding up") }
    }

    func test_cutHaptic_heldInBeam_keepsBuzzing_notSilent() {
        // A momentary HOLD in the beam (velocity within the calm band) is NOT the knit — the paper is still in
        // the laser, so the buzz sustains (an `.update` at the base bite), it does not stop. Only LEAVING the beam
        // (release, owned by the view) or pulling DOWN stops it.
        let held = CutHaptics.action(feedFraction: 0.5, velocity: 0, playing: true, knitCalm: cutKnitCalm)
        XCTAssertEqual(held, .update(intensity: CutHaptics.intensity(upVelocity: 0),
                                     sharpness: CutHaptics.sharpness(upVelocity: 0)))
        // A tiny downward jitter still inside the calm band also sustains (no flicker-off on micro-motion).
        let jitter = CutHaptics.action(feedFraction: 0.5, velocity: -(cutKnitCalm - 1), playing: true, knitCalm: cutKnitCalm)
        if case .update = jitter {} else { XCTFail("a jitter within the calm band must sustain, not stop") }
    }

    func test_cutHaptic_pullBackKnit_isSilent_stopsInstantly() {
        // THE KNIT IS SILENT (the spec's hard constraint: un-cutting must not feel like cutting). Pulling the
        // plate back DOWN through the beam past the calm band stops a playing buzz instantly; and a knit that
        // begins with nothing playing simply stays silent (`.none`).
        XCTAssertEqual(CutHaptics.action(feedFraction: 0.6, velocity: -(cutKnitCalm + 50), playing: true, knitCalm: cutKnitCalm),
                       .stop)
        XCTAssertEqual(CutHaptics.action(feedFraction: 0.6, velocity: -300, playing: false, knitCalm: cutKnitCalm),
                       .none)
    }

    func test_cutHaptic_reCrossUpAfterKnit_restartsTheBuzz() {
        // After a silent knit dropped the buzz, feeding the plate back UP through the beam re-`start`s it (the
        // re-cross clicks back to life), exactly as a fresh contact would.
        let action = CutHaptics.action(feedFraction: 0.3, velocity: 200, playing: false, knitCalm: cutKnitCalm)
        XCTAssertEqual(action, .start(intensity: CutHaptics.intensity(upVelocity: 200),
                                      sharpness: CutHaptics.sharpness(upVelocity: 200)))
    }

    // MARK: - the CutHapticsDriving call-sequence (the seam the sim can pin, issue #153 item 29)

    /// A spy `CutHapticsDriving` that records the exact verb sequence dispatched into the engine seam. The sim
    /// cannot PLAY haptics, so the seam is the testable surface (the spec's design): we drive the spy from the
    /// pure `CutHaptics.action` decisions exactly as the view does, and assert the recorded calls match Carl's
    /// law — start at beam contact, velocity updates while feeding, stop on release, silent on pull-back.
    private final class CutHapticsSpy: CutHapticsDriving {
        enum Call: Equatable { case prepare, warm, start(Float, Float), update(Float, Float), stop }
        private(set) var calls: [Call] = []
        func prepare() { calls.append(.prepare) }
        func warm() { calls.append(.warm) }
        func start(intensity: Float, sharpness: Float) { calls.append(.start(intensity, sharpness)) }
        func update(intensity: Float, sharpness: Float) { calls.append(.update(intensity, sharpness)) }
        func stop() { calls.append(.stop) }
    }

    /// Replays a sequence of feed ticks through the SAME decision + dispatch the view runs (`CutHaptics.action`
    /// → `playing` tracking → `apply`), so the spy records the sequence the production wiring would produce.
    /// Returns the spy for assertions. `ticks` are `(feedFraction, velocity)` pairs; the run starts not-playing.
    private func driveCutHaptics(_ ticks: [(feed: Double, velocity: CGFloat)]) -> CutHapticsSpy {
        let spy = CutHapticsSpy()
        var playing = false
        for tick in ticks {
            let action = CutHaptics.action(feedFraction: tick.feed, velocity: tick.velocity, playing: playing)
            switch action {
            case .start:  playing = true
            case .stop:   playing = false
            case .update, .none: break
            }
            spy.apply(action)
        }
        return spy
    }

    func test_seam_fullFeed_startsOnceAtContact_thenUpdates_noStopUntilTold() {
        // THE HAPPY PATH (Carl item 29): the plate approaches below the beam (silent), crosses it feeding up
        // (ONE start), then sustains up through the beam (updates only — never a second start, never a stop). The
        // view stops on release separately; within the feed there is exactly one start and a run of updates.
        let spy = driveCutHaptics([
            (feed: 0.0, velocity: 150),   // below the beam — silent
            (feed: 0.05, velocity: 200),  // first beam contact — START
            (feed: 0.3, velocity: 250),   // feeding up — UPDATE
            (feed: 0.6, velocity: 400),   // feeding up faster — UPDATE
            (feed: 0.9, velocity: 300),   // still feeding up — UPDATE
        ])
        // Exactly one start, no stop, and the rest updates (the below-beam tick emitted nothing).
        let starts = spy.calls.filter { if case .start = $0 { return true }; return false }
        let updates = spy.calls.filter { if case .update = $0 { return true }; return false }
        let stops = spy.calls.filter { $0 == .stop }
        XCTAssertEqual(starts.count, 1, "the buzz must start exactly once, at first beam contact")
        XCTAssertEqual(updates.count, 3, "every in-beam feeding tick after the start is an update")
        XCTAssertEqual(stops.count, 0, "the buzz must not stop on its own while feeding up")
        // The first recorded call is the start (the below-beam tick was a silent no-op, recorded nothing).
        XCTAssertEqual(spy.calls.first, .start(CutHaptics.intensity(upVelocity: 200),
                                               CutHaptics.sharpness(upVelocity: 200)))
    }

    func test_seam_pullBackMidFeed_isSilent_thenReCrossRestarts() {
        // THE KNIT, end to end: feed up (start + updates), pull the plate back down through the beam (STOP, the
        // silent knit), then feed up again (a fresh START). The recorded sequence is start … stop … start, with
        // no buzz over the pull-back.
        let spy = driveCutHaptics([
            (feed: 0.1, velocity: 200),    // contact — START
            (feed: 0.4, velocity: 250),    // up — UPDATE
            (feed: 0.2, velocity: -300),   // pulling back down through the beam — STOP (silent knit)
            (feed: 0.05, velocity: -200),  // still below-feed, knit — already stopped, no-op
            (feed: 0.3, velocity: 220),    // feeding up again — START
        ])
        XCTAssertEqual(spy.calls.filter { $0 == .stop }.count, 1, "the knit stops the buzz exactly once")
        let starts = spy.calls.filter { if case .start = $0 { return true }; return false }
        XCTAssertEqual(starts.count, 2, "the re-cross restarts the buzz")
        // Order: the first call is a start, a stop appears before the second start, and nothing is recorded for
        // the already-stopped knit tick.
        if case .start = spy.calls.first {} else { XCTFail("first call must be a start") }
        let stopIndex = spy.calls.firstIndex(of: .stop)
        let secondStartIndex = spy.calls.lastIndex { if case .start = $0 { return true }; return false }
        XCTAssertNotNil(stopIndex)
        XCTAssertNotNil(secondStartIndex)
        if let s = stopIndex, let s2 = secondStartIndex { XCTAssertLessThan(s, s2, "the stop precedes the re-start") }
    }

    func test_seam_dropBelowBeam_stopsTheBuzz() {
        // Feeding up off the beam and then the plate dropping fully below it (feedFraction back to 0) stops the
        // buzz — the same silent-when-off-the-beam guarantee, here via leaving the beam rather than reversing
        // direction.
        let spy = driveCutHaptics([
            (feed: 0.2, velocity: 200),   // contact — START
            (feed: 0.5, velocity: 250),   // up — UPDATE
            (feed: 0.0, velocity: -400),  // fully below the beam — STOP
        ])
        XCTAssertEqual(spy.calls.last, .stop, "leaving the beam stops the buzz")
        XCTAssertEqual(spy.calls.filter { $0 == .stop }.count, 1)
    }

    func test_seam_neverFedThroughBeam_recordsNothing() {
        // A vertical drag that never reaches the beam (all below-beam ticks) records NOTHING — no start, no stop,
        // no stray buzz. The buzz is bound to the cut geography, not to the mere act of dragging.
        let spy = driveCutHaptics([
            (feed: 0.0, velocity: 100),
            (feed: 0.0, velocity: 300),
            (feed: 0.0, velocity: -200),
        ])
        XCTAssertTrue(spy.calls.isEmpty, "a drag that never crosses the beam must emit no haptic calls")
    }

    // MARK: - loupe coordinate invariant at FULL-RES extent (item 22 / wave-lazy-render)

    /// The loupe projects a face rect (stored in FULL-RES pixels) to display points and un-projects taps back,
    /// using `aspectFitRect` against the displayed image's size. With lazy hydration the displayed image MUST be
    /// the full-res extent — never the 512-capped thumbnail. This pins the round-trip: projecting a full-res face
    /// rect through the FULL-RES fit and un-projecting it returns the original rect; doing the same against the
    /// THUMBNAIL extent (the bug the invariant forbids) drifts. The loupe's `displayRect` is exactly this scale
    /// (`fit.size / imageSize`), so the pure `aspectFitRect` basis is the load-bearing seam.
    func test_loupe_fullResExtent_roundTripsFaceRect_thumbnailWouldDrift() {
        // A portrait full-res capture and the matching 512-capped thumbnail (preserving aspect).
        let fullRes = CGSize(width: 3024, height: 4032)
        let thumb = CGSize(width: 384, height: 512)            // 4032 -> 512 cap, width scales to 384
        let aperture = CGSize(width: 402, height: 700)
        // A face stored in FULL-RES pixels.
        let faceFullRes = CGRect(x: 1200, y: 1500, width: 300, height: 400)

        // Project against the FULL-RES extent (the correct basis), then un-project — the round trip is exact.
        let fitFull = aspectFitRect(imageSize: fullRes, in: aperture)
        let sxFull = fitFull.width / fullRes.width
        let syFull = fitFull.height / fullRes.height
        let displayedFull = CGRect(x: faceFullRes.minX * sxFull, y: faceFullRes.minY * syFull,
                                   width: faceFullRes.width * sxFull, height: faceFullRes.height * syFull)
        let backFull = CGRect(x: displayedFull.minX / sxFull, y: displayedFull.minY / syFull,
                              width: displayedFull.width / sxFull, height: displayedFull.height / syFull)
        XCTAssertEqual(backFull.minX, faceFullRes.minX, accuracy: 0.01)   // exact round-trip at full-res
        XCTAssertEqual(backFull.minY, faceFullRes.minY, accuracy: 0.01)
        XCTAssertEqual(backFull.width, faceFullRes.width, accuracy: 0.01)

        // Now project the SAME full-res face rect against the THUMBNAIL extent (the forbidden basis): the face
        // lands far outside the thumbnail's own pixel bounds — concrete proof that measuring against the thumbnail
        // mis-scales the marker, which is exactly why the loupe must use the full-res extent.
        let fitThumb = aspectFitRect(imageSize: thumb, in: aperture)
        let sxThumb = fitThumb.width / thumb.width
        let displayedAgainstThumb = faceFullRes.minX * sxThumb
        // The face's x (1200 full-res px) scaled by the thumbnail scale would place it far past where the same
        // physical point sits under the correct full-res scale — the markers would drift.
        XCTAssertNotEqual(displayedAgainstThumb, displayedFull.minX, accuracy: 1.0)
    }
}

// MARK: - K31 — the placement clearance routing (a near-miss must NEVER place a new mask)

/// The K31 placement clearance (`PhotoTapRouter.route(..., placementClearance:)`) — pinned so the "a near-miss
/// on an existing marker ACTS ON it, never drops a stray new mask" rule can never silently regress. (K16's tap
/// QUALIFICATION now lives in UIKit's `UITapGestureRecognizer` — `LoupeTapCatcher` — not a pure Swift law, so
/// there is no verdict enum to pin here; the recogniser's stationary-press-and-lift semantics are the guarantee.)
final class LoupePlacementClearanceTests: XCTestCase {

    private func region(_ id: UUID, _ rect: CGRect, manual: Bool = true) -> PhotoTapRouter.Region {
        PhotoTapRouter.Region(id: id, rect: rect, isManual: manual)
    }

    func test_nearMiss_insideClearance_selectsInsteadOfPlacing() {
        let id = UUID()
        let mask = region(id, CGRect(x: 100, y: 100, width: 50, height: 50))
        // 30px off the mask edge: outside the 10px select slop, inside the 60px clearance.
        let tap = CGPoint(x: 180, y: 125)
        let routed = PhotoTapRouter.route(imagePoint: tap, regions: [mask], hasSelection: false,
                                          hitSlop: 10, placementClearance: 60)
        XCTAssertEqual(routed, .selectManual(id))
    }

    func test_clearSpace_beyondClearance_stillPlaces() {
        let mask = region(UUID(), CGRect(x: 100, y: 100, width: 50, height: 50))
        let tap = CGPoint(x: 400, y: 400)   // far from everything
        let routed = PhotoTapRouter.route(imagePoint: tap, regions: [mask], hasSelection: false,
                                          hitSlop: 10, placementClearance: 60)
        XCTAssertEqual(routed, .addManual)
    }

    func test_nearMissOnDetectedFace_actsOnIt_neverPlaces() {
        let id = UUID()
        let face = region(id, CGRect(x: 100, y: 100, width: 50, height: 50), manual: false)
        let tap = CGPoint(x: 180, y: 125)
        let routed = PhotoTapRouter.route(imagePoint: tap, regions: [face], hasSelection: false,
                                          hitSlop: 10, placementClearance: 60)
        XCTAssertEqual(routed, .toggleDetected(id))
    }

    func test_directHit_unchangedByClearance() {
        let id = UUID()
        let mask = region(id, CGRect(x: 100, y: 100, width: 50, height: 50))
        let routed = PhotoTapRouter.route(imagePoint: CGPoint(x: 125, y: 125), regions: [mask],
                                          hasSelection: false, hitSlop: 10, placementClearance: 60)
        XCTAssertEqual(routed, .selectManual(id))
    }

    func test_offPicture_unchangedByClearance() {
        let mask = region(UUID(), CGRect(x: 100, y: 100, width: 50, height: 50))
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: nil, regions: [mask], hasSelection: false,
                                            hitSlop: 10, placementClearance: 60), .none)
        XCTAssertEqual(PhotoTapRouter.route(imagePoint: nil, regions: [mask], hasSelection: true,
                                            hitSlop: 10, placementClearance: 60), .deselect)
    }

    func test_rectDistance() {
        let r = CGRect(x: 0, y: 0, width: 10, height: 10)
        XCTAssertEqual(PhotoTapRouter.distance(from: CGPoint(x: 5, y: 5), to: r), 0)       // inside
        XCTAssertEqual(PhotoTapRouter.distance(from: CGPoint(x: 20, y: 5), to: r), 10)     // right of
        XCTAssertEqual(PhotoTapRouter.distance(from: CGPoint(x: 13, y: 14), to: r), 5)     // corner 3-4-5
    }
}
