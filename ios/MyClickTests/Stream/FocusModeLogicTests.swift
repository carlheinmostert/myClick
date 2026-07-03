import XCTest
import CoreGraphics
@testable import MyClick

/// Focus Mode — the SwiftUI-free heart: the zoom-level state machine (fit ⇄ zoomed), the browse-vs-pan gate
/// (snapped ⇒ browse, zoomed ⇒ pan), the next/prev index logic over the visible feed, and the Feed↔Focus
/// pinch handoff. No SwiftUI, no gesture, no model — pure math. The gesture FEEL is device-only.
final class FocusModeLogicTests: XCTestCase {

    // MARK: - The zoom-level state machine (fit ⇄ zoomed)

    func test_zoom_startsSnappedAtFit() {
        let s = FocusZoomState()
        XCTAssertEqual(s.zoom, FocusZoomState.fitZoom)
        XCTAssertTrue(s.isSnapped, "a fresh focus opens snapped to Level 1 (fit)")
        XCTAssertFalse(s.isZoomed)
    }

    func test_zoom_initClampsBelowFitUpToFit() {
        // Below fit is not a valid resting zoom inside Focus (below fit we EXIT, we don't shrink the photo).
        let s = FocusZoomState(zoom: 0.4)
        XCTAssertEqual(s.zoom, FocusZoomState.fitZoom)
        XCTAssertTrue(s.isSnapped)
    }

    func test_zoom_initClampsAboveMaxToMax() {
        let s = FocusZoomState(zoom: 999)
        XCTAssertEqual(s.zoom, FocusZoomState.maxZoom)
        XCTAssertTrue(s.isZoomed)
    }

    func test_zoom_applyPinchSpreadZoomsIn_andGatesToZoomed() {
        var s = FocusZoomState()
        XCTAssertTrue(s.isSnapped)
        s.applyPinch(factor: 1.5)   // spread
        XCTAssertGreaterThan(s.zoom, FocusZoomState.fitZoom)
        XCTAssertTrue(s.isZoomed, "spreading past fit flips the gate to zoomed (⇒ swipe pans)")
        XCTAssertFalse(s.isSnapped)
    }

    func test_zoom_applyPinchInFromZoomedReturnsTowardFit() {
        var s = FocusZoomState(zoom: 4)
        XCTAssertTrue(s.isZoomed)
        let reachedFit = s.applyPinch(factor: 0.5)   // pinch in
        XCTAssertEqual(s.zoom, 2, accuracy: 0.0001)
        XCTAssertTrue(s.isZoomed)
        XCTAssertFalse(reachedFit)
    }

    func test_zoom_applyPinchClampsToMax() {
        var s = FocusZoomState(zoom: 6)
        s.applyPinch(factor: 10)
        XCTAssertEqual(s.zoom, FocusZoomState.maxZoom, "pinch can't exceed the max zoom")
    }

    func test_zoom_applyPinchNeverDropsBelowFit() {
        var s = FocusZoomState(zoom: 1.2)
        let reachedFit = s.applyPinch(factor: 0.01)   // aggressive pinch-in
        XCTAssertEqual(s.zoom, FocusZoomState.fitZoom, "the photo floor is fit — below it we exit, not shrink")
        XCTAssertTrue(s.isSnapped)
        XCTAssertTrue(reachedFit, "a fast pinch that lands at fit still reports the boundary snap")
    }

    func test_zoom_applyPinchIgnoresNonPositiveFactor() {
        var s = FocusZoomState(zoom: 3)
        s.applyPinch(factor: 0)
        s.applyPinch(factor: -2)
        XCTAssertEqual(s.zoom, 3, "a non-positive factor is a no-op (defensive)")
    }

    func test_zoom_snapToFitReturnsToLevel1() {
        var s = FocusZoomState(zoom: 5)
        XCTAssertTrue(s.isZoomed)
        s.snapToFit()
        XCTAssertEqual(s.zoom, FocusZoomState.fitZoom)
        XCTAssertTrue(s.isSnapped)
    }

    func test_zoom_doubleTapToggles() {
        var s = FocusZoomState()                 // at fit
        s.toggleDoubleTap()
        XCTAssertEqual(s.zoom, FocusZoomState.doubleTapZoom, "double-tap at fit zooms to the double-tap target")
        XCTAssertTrue(s.isZoomed)
        s.toggleDoubleTap()
        XCTAssertEqual(s.zoom, FocusZoomState.fitZoom, "double-tap while zoomed returns to fit")
        XCTAssertTrue(s.isSnapped)
    }

    func test_zoom_isSnappedHasEpsilonTolerance() {
        // A hair above fit (float jitter) still reads as snapped so the gate doesn't flap.
        let s = FocusZoomState(zoom: FocusZoomState.fitZoom + FocusZoomState.snapEpsilon / 2)
        XCTAssertTrue(s.isSnapped)
    }

    // MARK: - wouldExitOnPinchIn (the continuous hand-back to the Feed)

    func test_exit_pinchInAtFitWouldExit() {
        let s = FocusZoomState()    // snapped to fit
        XCTAssertTrue(s.wouldExitOnPinchIn(factor: 0.9), "a pinch-IN at fit hands back to the Feed (exit)")
    }

    func test_exit_pinchInWhileZoomedDoesNotExit() {
        let s = FocusZoomState(zoom: 3)
        XCTAssertFalse(s.wouldExitOnPinchIn(factor: 0.9), "zoomed: a pinch-in zooms toward fit, it does not exit")
    }

    func test_exit_spreadAtFitDoesNotExit() {
        let s = FocusZoomState()
        XCTAssertFalse(s.wouldExitOnPinchIn(factor: 1.2), "a spread at fit zooms in, it does not exit")
    }

    // MARK: - The browse-vs-pan gate

    func test_gate_zoomedAlwaysPans() {
        XCTAssertEqual(FocusBrowse.action(isSnapped: false, verticalTranslation: -200), .pan)
        XCTAssertEqual(FocusBrowse.action(isSnapped: false, verticalTranslation: 200), .pan)
        XCTAssertEqual(FocusBrowse.action(isSnapped: false, verticalTranslation: 5), .pan,
                       "zoomed ⇒ every vertical swipe pans, no browse")
    }

    func test_gate_snappedBelowThresholdIsNoBrowse() {
        XCTAssertEqual(FocusBrowse.action(isSnapped: true, verticalTranslation: -10), .none,
                       "snapped but tiny dy ⇒ no browse (jitter guard)")
    }

    func test_gate_snappedFingerUpBrowsesOlder() {
        // Finger UP (dy < 0) ⇒ photos scroll up ⇒ reveal the OLDER photo below.
        XCTAssertEqual(FocusBrowse.action(isSnapped: true, verticalTranslation: -80), .browse(.older))
    }

    func test_gate_snappedFingerDownBrowsesNewer() {
        // Finger DOWN (dy > 0) ⇒ photos scroll down ⇒ reveal the NEWER photo above.
        XCTAssertEqual(FocusBrowse.action(isSnapped: true, verticalTranslation: 80), .browse(.newer))
    }

    func test_gate_respectsCustomThreshold() {
        XCTAssertEqual(FocusBrowse.action(isSnapped: true, verticalTranslation: -30, threshold: 20),
                       .browse(.older))
        XCTAssertEqual(FocusBrowse.action(isSnapped: true, verticalTranslation: -30, threshold: 50),
                       .none)
    }

    // MARK: - next/prev index over the visible (newest-first) feed

    func test_index_olderWalksUpTheIndex() {
        XCTAssertEqual(FocusBrowse.nextIndex(from: 0, direction: .older, count: 5), 1)
        XCTAssertEqual(FocusBrowse.nextIndex(from: 3, direction: .older, count: 5), 4)
    }

    func test_index_newerWalksDownTheIndex() {
        XCTAssertEqual(FocusBrowse.nextIndex(from: 4, direction: .newer, count: 5), 3)
        XCTAssertEqual(FocusBrowse.nextIndex(from: 1, direction: .newer, count: 5), 0)
    }

    func test_index_stopsAtNewestEnd() {
        XCTAssertNil(FocusBrowse.nextIndex(from: 0, direction: .newer, count: 5),
                     "no wrap: at the newest (index 0) there is no newer neighbour")
    }

    func test_index_stopsAtOldestEnd() {
        XCTAssertNil(FocusBrowse.nextIndex(from: 4, direction: .older, count: 5),
                     "no wrap: at the oldest (last index) there is no older neighbour")
    }

    func test_index_rejectsOutOfRangeCurrent() {
        XCTAssertNil(FocusBrowse.nextIndex(from: -1, direction: .older, count: 5))
        XCTAssertNil(FocusBrowse.nextIndex(from: 5, direction: .older, count: 5))
        XCTAssertNil(FocusBrowse.nextIndex(from: 0, direction: .older, count: 0))
    }

    func test_index_directionDeltaMatchesFeedOrder() {
        XCTAssertEqual(FocusBrowse.BrowseDirection.older.indexDelta, 1)
        XCTAssertEqual(FocusBrowse.BrowseDirection.newer.indexDelta, -1)
    }

    // MARK: - neighbour over an explicit id order (how the view holds `visible`)

    func test_neighbour_resolvesByIdOlder() {
        let ids = [10, 20, 30, 40]
        XCTAssertEqual(FocusBrowse.neighbour(of: 20, in: ids, direction: .older), 30)
    }

    func test_neighbour_resolvesByIdNewer() {
        let ids = [10, 20, 30, 40]
        XCTAssertEqual(FocusBrowse.neighbour(of: 30, in: ids, direction: .newer), 20)
    }

    func test_neighbour_nilAtEnds() {
        let ids = [10, 20, 30, 40]
        XCTAssertNil(FocusBrowse.neighbour(of: 10, in: ids, direction: .newer), "newest has no newer")
        XCTAssertNil(FocusBrowse.neighbour(of: 40, in: ids, direction: .older), "oldest has no older")
    }

    func test_neighbour_nilWhenIdAbsent() {
        XCTAssertNil(FocusBrowse.neighbour(of: 99, in: [10, 20, 30], direction: .older))
    }

    func test_neighbour_handlesUUIDOrder() {
        // The real feed is `[BlobID] == [UUID]`; prove the generic works over UUIDs end-to-end.
        let a = UUID(), b = UUID(), c = UUID()
        let order = [a, b, c]
        XCTAssertEqual(FocusBrowse.neighbour(of: a, in: order, direction: .older), b)
        XCTAssertEqual(FocusBrowse.neighbour(of: c, in: order, direction: .newer), b)
        XCTAssertNil(FocusBrowse.neighbour(of: a, in: order, direction: .newer))
    }

    // MARK: - Horizontal one-up triage

    func test_triage_leftHides_rightLoves_afterThreshold() {
        XCTAssertEqual(FocusTriage.action(horizontalTranslation: -120), .hide)
        XCTAssertEqual(FocusTriage.action(horizontalTranslation: 120), .love)
    }

    func test_triage_belowThresholdSpringsBack() {
        XCTAssertNil(FocusTriage.action(horizontalTranslation: -40))
        XCTAssertNil(FocusTriage.action(horizontalTranslation: 40))
    }

    func test_triage_progressClampsToUnitInterval() {
        XCTAssertEqual(FocusTriage.progress(horizontalTranslation: 0), 0, accuracy: 0.001)
        XCTAssertEqual(FocusTriage.progress(horizontalTranslation: 48, threshold: 96), 0.5, accuracy: 0.001)
        XCTAssertEqual(FocusTriage.progress(horizontalTranslation: 500, threshold: 96), 1, accuracy: 0.001)
    }

    func test_triage_cardOffsetAddsSuctionNearDropTarget() {
        XCTAssertEqual(FocusTriage.cardOffset(horizontalTranslation: 40), 40, accuracy: 0.001,
                       "early drag tracks the finger exactly")
        XCTAssertGreaterThan(FocusTriage.cardOffset(horizontalTranslation: 96), 96,
                             "near the verdict target the icon pulls the card in")
        XCTAssertLessThan(FocusTriage.cardOffset(horizontalTranslation: -96), -96,
                          "the hide side gets the same suction")
    }

    func test_triageCarousel_middlePhotoExposesFourNeighbours() {
        let ids = (0..<7).map { _ in UUID() }
        let cards = StreamTriageCarousel.cards(focusedID: ids[3], in: ids)

        XCTAssertEqual(cards.map(\.slot), [-2, -1, 1, 2],
                       "one-up surfaces must show active + four neighbours when the feed has them")
        XCTAssertEqual(cards.map(\.id), [ids[1], ids[2], ids[4], ids[5]])
    }

    func test_triageCarousel_nearEdgesReturnsAvailableNeighboursOnly() {
        let ids = (0..<5).map { _ in UUID() }

        XCTAssertEqual(StreamTriageCarousel.cards(focusedID: ids[0], in: ids).map(\.slot), [1, 2])
        XCTAssertEqual(StreamTriageCarousel.cards(focusedID: ids[4], in: ids).map(\.slot), [-2, -1])
    }

    func test_triageCarousel_missingFocusReturnsNoCards() {
        let ids = (0..<5).map { _ in UUID() }
        XCTAssertTrue(StreamTriageCarousel.cards(focusedID: UUID(), in: ids).isEmpty)
    }

    func test_triageCarousel_layoutStacksFarCardsBehindNearerCardsOnBothSides() {
        let apertureHeight: CGFloat = 844
        let cardHeight: CGFloat = 170

        for (nearSlot, farSlot) in [(-1, -2), (1, 2)] {
            let near = StreamTriageCarousel.layout(for: nearSlot, apertureHeight: apertureHeight)
            let far = StreamTriageCarousel.layout(for: farSlot, apertureHeight: apertureHeight)
            let centreGap = abs(far.yOffset - near.yOffset)

            XCTAssertGreaterThan(near.zIndex, far.zIndex,
                                 "the card closer to active must cover the deeper sidecar")
            XCTAssertLessThan(centreGap, cardHeight * near.scale,
                              "sidecars on the same side must overlap as a stack, not separate from each other")
        }
    }

    func test_triageCarousel_layoutKeepsFarEdgesInsideTheAperture() {
        let apertureHeight: CGFloat = 844
        let cardHeight: CGFloat = 190

        let topFar = StreamTriageCarousel.layout(for: -2, apertureHeight: apertureHeight)
        let bottomFar = StreamTriageCarousel.layout(for: 2, apertureHeight: apertureHeight)
        let topFarTopEdge = apertureHeight / 2 + topFar.yOffset - (cardHeight * topFar.scale / 2)
        let bottomFarBottomEdge = apertureHeight / 2 + bottomFar.yOffset + (cardHeight * bottomFar.scale / 2)

        XCTAssertGreaterThan(topFarTopEdge, 0,
                             "top-side deeper card should not enter from beyond the top screen edge")
        XCTAssertLessThan(bottomFarBottomEdge, apertureHeight,
                          "bottom-side deeper card should not enter from beyond the bottom screen edge")
    }

    func test_triageCarousel_sidecarTreatmentMutesDeeperCardsMoreThanNearCards() {
        let near = StreamTriageCarousel.sidecarTreatment(for: 1)
        let far = StreamTriageCarousel.sidecarTreatment(for: 2)

        XCTAssertEqual(StreamTriageCarousel.sidecarTreatment(for: -1), near)
        XCTAssertEqual(StreamTriageCarousel.sidecarTreatment(for: -2), far)
        XCTAssertEqual(near.saturation, 0.30, accuracy: 0.001)
        XCTAssertEqual(far.saturation, 0.08, accuracy: 0.001)
        XCTAssertEqual(near.tintOpacity, 0.25, accuracy: 0.001)
        XCTAssertEqual(far.tintOpacity, 0.36, accuracy: 0.001)
        XCTAssertLessThan(far.saturation, near.saturation,
                          "deeper sidecars should be close to grayscale while near sidecars still carry some colour")
        XCTAssertLessThan(far.brightness, near.brightness,
                          "deeper sidecars should sit visibly dimmer than the nearest sidecars")
        XCTAssertGreaterThan(far.tintOpacity, near.tintOpacity,
                             "deeper sidecars should carry the stronger dark tint")
    }

    // MARK: - The Feed↔Focus pinch handoff (THE GUARDED GATE)
    //
    // A single continuous pinch can NOT cross the Feed↔Focus boundary (founder choice (a): hard-stop + re-pinch).
    // A gesture is CONFINED to the zone it started in and clamps at the boundary; only a gesture that BEGAN on
    // the boundary may cross. The start zone is sampled once (`entryStartZone` / `exitStartZone`).

    // --- start-zone classification ---

    func test_zone_entryAtFeedFloorIsBoundary() {
        XCTAssertEqual(FocusHandoff.entryStartZone(isAtFeedFloor: true), .boundary,
                       "a pinch begun on the Feed floor sits ON the boundary — it may cross into Focus")
    }

    func test_zone_entryAboveFeedFloorIsBrowse() {
        XCTAssertEqual(FocusHandoff.entryStartZone(isAtFeedFloor: false), .browse,
                       "a pinch begun up-stream is a browse gesture — confined, cannot enter Focus")
    }

    func test_zone_exitAtFitIsBoundary() {
        XCTAssertEqual(FocusHandoff.exitStartZone(isSnapped: true), .boundary,
                       "a pinch begun at fit sits ON the boundary — it may cross back out to the Feed")
    }

    func test_zone_exitWhileZoomedIsFocus() {
        XCTAssertEqual(FocusHandoff.exitStartZone(isSnapped: false), .focus,
                       "a pinch begun zoomed is a focus gesture — confined, cannot drop to the Feed")
    }

    // --- ENTRY side: a gesture from the BROWSE zone clamps at the floor and NEVER enters Focus ---

    func test_gate_entry_browseGestureClampsAtFeedFloor_neverEnters() {
        // The gesture started up-stream (browse). When the spread reaches the floor it must HARD STOP, not cross.
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 1.3, isAtFeedFloor: true, startZone: .browse),
                       .clampAtFeedFloor,
                       "a continuous spread that began up-stream clamps at the Feed floor — it does NOT enter Focus")
    }

    func test_gate_entry_browseGestureStillAboveFloorJustStreams() {
        // Same browse gesture, but not yet at the floor: a plain stream pinch (still collapsing buckets).
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 1.3, isAtFeedFloor: false, startZone: .browse),
                       .stream)
    }

    // --- ENTRY side: a NEW gesture FROM the Feed floor crosses into Focus ---

    func test_gate_entry_newGestureFromFloorEntersFocus() {
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 1.3, isAtFeedFloor: true, startZone: .boundary),
                       .enterFocus,
                       "a NEW pinch begun ON the Feed floor crosses into Focus")
    }

    func test_gate_entry_pinchInAtFloorNeverEnters_eitherZone() {
        // A coarsening pinch walks away from the boundary — always a plain stream pinch, never a cross/clamp.
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 0.7, isAtFeedFloor: true, startZone: .boundary), .stream)
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 0.7, isAtFeedFloor: true, startZone: .browse), .stream)
    }

    func test_gate_entry_noChangeFactorStaysStream() {
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 1.0, isAtFeedFloor: true, startZone: .boundary), .stream)
    }

    // --- EXIT side (symmetric): a gesture from the FOCUS zone clamps at fit and NEVER exits ---

    func test_gate_exit_focusGestureClampsAtFit_neverExits() {
        // The gesture started zoomed (focus). When the pinch-in reaches fit it must HARD STOP, not cross out.
        XCTAssertEqual(FocusHandoff.focusPinch(factor: 0.7, isSnapped: true, startZone: .focus),
                       .clampAtFit,
                       "a continuous pinch-in that began zoomed clamps at fit — it does NOT drop back to the Feed")
    }

    func test_gate_exit_focusGestureStillZoomedJustZooms() {
        // Same focus gesture, but not yet at fit: keeps zooming the photo toward fit.
        XCTAssertEqual(FocusHandoff.focusPinch(factor: 0.7, isSnapped: false, startZone: .focus),
                       .zoomPhoto)
    }

    // --- EXIT side: a NEW gesture FROM fit crosses back out to the Feed ---

    func test_gate_exit_newGestureFromFitExitsToFeed() {
        XCTAssertEqual(FocusHandoff.focusPinch(factor: 0.7, isSnapped: true, startZone: .boundary),
                       .exitToFeed,
                       "a NEW pinch-in begun AT fit crosses back out to the Feed")
    }

    func test_gate_exit_spreadAtFitNeverExits_eitherZone() {
        // A spread walks away from the fit boundary — always zooms the photo, never a cross/clamp.
        XCTAssertEqual(FocusHandoff.focusPinch(factor: 1.3, isSnapped: true, startZone: .boundary), .zoomPhoto)
        XCTAssertEqual(FocusHandoff.focusPinch(factor: 1.3, isSnapped: true, startZone: .focus), .zoomPhoto)
    }

    // --- WITHIN a zone, the pinch still flows fully continuously (the gate only bites at the boundary) ---

    func test_gate_withinBrowseZone_pinchFlowsContinuously() {
        // A browse gesture above the floor drives the stream every tick, unchanged — no gate interference.
        for f in [CGFloat(1.05), 1.2, 0.9, 0.6] {
            XCTAssertEqual(FocusHandoff.streamPinch(factor: f, isAtFeedFloor: false, startZone: .browse), .stream,
                           "within the browse zone the pinch is unchanged (factor \(f))")
        }
    }

    func test_gate_withinFocusZone_pinchFlowsContinuously() {
        // A focus gesture while zoomed zooms the photo every tick, unchanged — no gate interference.
        for f in [CGFloat(1.05), 1.5, 0.9, 0.7] {
            XCTAssertEqual(FocusHandoff.focusPinch(factor: f, isSnapped: false, startZone: .focus), .zoomPhoto,
                           "within the focus zone the pinch is unchanged (factor \(f))")
        }
    }

    // --- The full re-pinch round-trip the founder asked for, modelled end to end ---

    func test_gate_entry_repinchRoundTrip_clampThenCross() {
        // Gesture 1 began up-stream → confined → clamps at the floor (the hard stop).
        let g1Zone = FocusHandoff.entryStartZone(isAtFeedFloor: false)
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 1.3, isAtFeedFloor: true, startZone: g1Zone),
                       .clampAtFeedFloor)
        // The user LIFTS and re-pinches: gesture 2 begins ON the floor → may cross.
        let g2Zone = FocusHandoff.entryStartZone(isAtFeedFloor: true)
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 1.3, isAtFeedFloor: true, startZone: g2Zone),
                       .enterFocus)
    }

    func test_gate_exit_repinchRoundTrip_clampThenCross() {
        // Gesture 1 began zoomed → confined → clamps at fit (the hard stop).
        let g1Zone = FocusHandoff.exitStartZone(isSnapped: false)
        XCTAssertEqual(FocusHandoff.focusPinch(factor: 0.7, isSnapped: true, startZone: g1Zone),
                       .clampAtFit)
        // The user LIFTS and re-pinches: gesture 2 begins AT fit → may cross back out.
        let g2Zone = FocusHandoff.exitStartZone(isSnapped: true)
        XCTAssertEqual(FocusHandoff.focusPinch(factor: 0.7, isSnapped: true, startZone: g2Zone),
                       .exitToFeed)
    }

    // MARK: - The boundary haptic fires at the clamp AND at the cross
    //
    // The heavy `Haptics.boundaryGate()` is a view side-effect (an opaque `UIImpactFeedbackGenerator`), so the
    // PURE testable surface is the gate OUTCOME that the view keys the haptic off. The view fires the heavy
    // boundary haptic on EXACTLY four outcomes (clamp + cross, both sides) and never on the plain in-zone
    // outcomes. Pinning that mapping here is what guards the "distinct boundary haptic" contract against drift —
    // if a future change makes the gate return `.stream`/`.zoomPhoto` where it used to clamp/cross, the haptic
    // would silently stop firing, and one of these flips red. (The haptic WEIGHT itself is device-only.)

    /// The view's rule: fire the heavy boundary haptic iff the entry gate clamps or crosses.
    private func entryFiresBoundaryHaptic(_ o: FocusHandoff.StreamPinchOutcome) -> Bool {
        switch o {
        case .clampAtFeedFloor, .enterFocus: return true
        case .stream:                        return false
        }
    }

    /// The view's rule: fire the heavy boundary haptic iff the exit gate clamps or crosses.
    private func exitFiresBoundaryHaptic(_ o: FocusHandoff.FocusPinchOutcome) -> Bool {
        switch o {
        case .clampAtFit, .exitToFeed: return true
        case .zoomPhoto:               return false
        }
    }

    func test_haptic_firesAtEntryClamp() {
        let o = FocusHandoff.streamPinch(factor: 1.3, isAtFeedFloor: true, startZone: .browse)
        XCTAssertEqual(o, .clampAtFeedFloor)
        XCTAssertTrue(entryFiresBoundaryHaptic(o), "the heavy gate haptic fires when a confined spread clamps")
    }

    func test_haptic_firesAtEntryCross() {
        let o = FocusHandoff.streamPinch(factor: 1.3, isAtFeedFloor: true, startZone: .boundary)
        XCTAssertEqual(o, .enterFocus)
        XCTAssertTrue(entryFiresBoundaryHaptic(o), "the heavy gate haptic fires when a new pinch crosses in")
    }

    func test_haptic_firesAtExitClamp() {
        let o = FocusHandoff.focusPinch(factor: 0.7, isSnapped: true, startZone: .focus)
        XCTAssertEqual(o, .clampAtFit)
        XCTAssertTrue(exitFiresBoundaryHaptic(o), "the heavy gate haptic fires when a confined pinch-in clamps")
    }

    func test_haptic_firesAtExitCross() {
        let o = FocusHandoff.focusPinch(factor: 0.7, isSnapped: true, startZone: .boundary)
        XCTAssertEqual(o, .exitToFeed)
        XCTAssertTrue(exitFiresBoundaryHaptic(o), "the heavy gate haptic fires when a new pinch-in crosses out")
    }

    func test_haptic_doesNotFireWithinZone() {
        // No heavy boundary buzz during ordinary in-zone pinching (that would clash with the light rung tick).
        XCTAssertFalse(entryFiresBoundaryHaptic(
            FocusHandoff.streamPinch(factor: 1.2, isAtFeedFloor: false, startZone: .browse)))
        XCTAssertFalse(exitFiresBoundaryHaptic(
            FocusHandoff.focusPinch(factor: 1.2, isSnapped: false, startZone: .focus)))
    }

    func test_outerStreamPinch_overlayOwnedGestureIsSuppressedUntilFingerUp() {
        var gate = StreamOuterPinchGate()

        XCTAssertFalse(gate.shouldHandleTick(overlayOwnsPinch: true),
                       "a tick that begins under Focus/Peek belongs to the overlay, not the Stream")
        XCTAssertFalse(gate.shouldHandleTick(overlayOwnsPinch: false),
                       "even after the overlay closes mid-gesture, the Stream must not continue zooming the grid")

        gate.endGesture()
        XCTAssertTrue(gate.shouldHandleTick(overlayOwnsPinch: false),
                      "a fresh pinch after lift-off can drive the Stream again")
    }

    // MARK: - aspectFitSize (the letterbox-aware fit the pan clamp reads)

    func test_aspectFit_wideImageLetterboxesVertically() {
        // 4:3 image into a square aperture: width fills, height letterboxes.
        let fit = FocusModeView.aspectFitSize(imageSize: CGSize(width: 400, height: 300),
                                              in: CGSize(width: 200, height: 200))
        XCTAssertEqual(fit.width, 200, accuracy: 0.001)
        XCTAssertEqual(fit.height, 150, accuracy: 0.001, "the short axis letterboxes")
    }

    func test_aspectFit_tallImageLetterboxesHorizontally() {
        let fit = FocusModeView.aspectFitSize(imageSize: CGSize(width: 300, height: 400),
                                              in: CGSize(width: 200, height: 200))
        XCTAssertEqual(fit.height, 200, accuracy: 0.001)
        XCTAssertEqual(fit.width, 150, accuracy: 0.001)
    }

    func test_aspectFit_degenerateInputsReturnBounds() {
        let bounds = CGSize(width: 200, height: 300)
        XCTAssertEqual(FocusModeView.aspectFitSize(imageSize: .zero, in: bounds), bounds)
        XCTAssertEqual(FocusModeView.aspectFitSize(imageSize: bounds, in: .zero), .zero)
    }
}
