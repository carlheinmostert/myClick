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
        s.applyPinch(factor: 0.5)   // pinch in
        XCTAssertEqual(s.zoom, 2, accuracy: 0.0001)
        XCTAssertTrue(s.isZoomed)
    }

    func test_zoom_applyPinchClampsToMax() {
        var s = FocusZoomState(zoom: 6)
        s.applyPinch(factor: 10)
        XCTAssertEqual(s.zoom, FocusZoomState.maxZoom, "pinch can't exceed the max zoom")
    }

    func test_zoom_applyPinchNeverDropsBelowFit() {
        var s = FocusZoomState(zoom: 1.2)
        s.applyPinch(factor: 0.01)   // aggressive pinch-in
        XCTAssertEqual(s.zoom, FocusZoomState.fitZoom, "the photo floor is fit — below it we exit, not shrink")
        XCTAssertTrue(s.isSnapped)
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

    // MARK: - The Feed↔Focus pinch handoff

    func test_handoff_spreadAtFeedFloorEntersFocus() {
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 1.3, isAtFeedFloor: true), .enterFocus,
                       "at the Feed floor a further spread falls INTO the photo")
    }

    func test_handoff_spreadAboveFeedFloorStaysStream() {
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 1.3, isAtFeedFloor: false), .stream,
                       "buckets still visible ⇒ a spread keeps collapsing them toward Feed, not into a photo")
    }

    func test_handoff_pinchInAtFeedFloorStaysStream() {
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 0.7, isAtFeedFloor: true), .stream,
                       "a pinch-IN at the floor coarsens the buckets again, it does not enter Focus")
    }

    func test_handoff_noChangeFactorStaysStream() {
        XCTAssertEqual(FocusHandoff.streamPinch(factor: 1.0, isAtFeedFloor: true), .stream)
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
