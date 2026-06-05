// MyClickTests/SwipeActionTests.swift
import XCTest
import CoreGraphics
@testable import MyClick

final class SwipeActionTests: XCTestCase {
    let t: CGFloat = 80
    // Vertical-swipe triage: up = discard, down = save; horizontal (either direction) = browse (.none).
    func test_left_isBrowse()   { XCTAssertEqual(swipeAction(translation: CGSize(width: -90, height: 5), threshold: t), .none) }
    func test_right_isBrowse()  { XCTAssertEqual(swipeAction(translation: CGSize(width: 90, height: -5), threshold: t), .none) }
    func test_up_isDiscard()    { XCTAssertEqual(swipeAction(translation: CGSize(width: 5, height: -90), threshold: t), .discard) }
    func test_down_isSave()     { XCTAssertEqual(swipeAction(translation: CGSize(width: -5, height: 90), threshold: t), .save) }
    func test_belowThreshold_isNone() { XCTAssertEqual(swipeAction(translation: CGSize(width: 10, height: -40), threshold: t), .none) }
    func test_diagonalDominantAxisWins() {
        // horizontal magnitude wins the tie-break toward browse (.none), not a triage action
        XCTAssertEqual(swipeAction(translation: CGSize(width: -100, height: 90), threshold: t), .none)
    }

    // MARK: discard pixelation mapping (CHANGE 3)
    func test_pixelate_zeroDrag_isZero() {
        XCTAssertEqual(discardPixelateAmount(dragHeight: 0, threshold: t), 0, accuracy: 0.0001)
    }
    func test_pixelate_downwardDrag_isZero() {
        // downward drag (save direction) never pixelates the discard preview; pixelation keys off the UP drag
        XCTAssertEqual(discardPixelateAmount(dragHeight: 50, threshold: t), 0, accuracy: 0.0001)
    }
    func test_pixelate_atThreshold_isPartial() {
        // at exactly the (upward) threshold the card is partway pixelated (1 / 1.3)
        XCTAssertEqual(discardPixelateAmount(dragHeight: -t, threshold: t), 1 / 1.3, accuracy: 0.0001)
    }
    func test_pixelate_at1Point3xThreshold_isOne() {
        XCTAssertEqual(discardPixelateAmount(dragHeight: -t * 1.3, threshold: t), 1, accuracy: 0.0001)
    }
    func test_pixelate_aboveClamps_toOne() {
        XCTAssertEqual(discardPixelateAmount(dragHeight: -t * 5, threshold: t), 1, accuracy: 0.0001)
    }
    func test_pixelate_zeroThreshold_isZero() {
        XCTAssertEqual(discardPixelateAmount(dragHeight: 100, threshold: 0), 0, accuracy: 0.0001)
    }

    // MARK: discard drag-up live shrink mapping (FIX 2)
    // The discard live shrink is tied to discardPixelateAmount, which keys off the UP (negative) drag:
    // the live card shrinks as it is dragged UP, so the deep shrink reads the same on a TAP (drag 0 ->
    // scale 1, full shrink comes from the pour) and a DRAG (pre-shrunk here, then the pour continues).
    func test_dragShrink_tap_isFullSize() {
        // A TAP is drag.height == 0 -> the live card is at full size; the pour does the whole shrink.
        XCTAssertEqual(discardDragShrink(dragHeight: 0, threshold: t), 1, accuracy: 0.0001)
    }
    func test_dragShrink_downwardDrag_isFullSize() {
        // Downward drag (save direction) never shrinks the discard card; shrink keys off the UP drag.
        XCTAssertEqual(discardDragShrink(dragHeight: 50, threshold: t), 1, accuracy: 0.0001)
    }
    func test_dragShrink_atThreshold_isPartial() {
        // At the (upward) discard threshold the card is partly shrunk: scale = 1 - maxShrink * (1/1.3).
        let expected = 1 - 0.45 * (1 / 1.3)
        XCTAssertEqual(discardDragShrink(dragHeight: -t, threshold: t), expected, accuracy: 0.0001)
    }
    func test_dragShrink_atFullPixelation_reachesMinScale() {
        // At -1.3x threshold (full pixelation) the live card is shrunk by the whole maxShrink amount,
        // so the pour CONTINUES from here down to the deep in-bin scale.
        XCTAssertEqual(discardDragShrink(dragHeight: -t * 1.3, threshold: t), 1 - 0.45, accuracy: 0.0001)
    }
    func test_dragShrink_aboveClamps() {
        XCTAssertEqual(discardDragShrink(dragHeight: -t * 5, threshold: t), 1 - 0.45, accuracy: 0.0001)
    }
    func test_dragShrink_isMonotonicNonIncreasing() {
        // Dragging further UP never grows the card back.
        let a = discardDragShrink(dragHeight: -t * 0.3, threshold: t)
        let b = discardDragShrink(dragHeight: -t * 0.8, threshold: t)
        let c = discardDragShrink(dragHeight: -t * 1.3, threshold: t)
        XCTAssertGreaterThanOrEqual(a, b)
        XCTAssertGreaterThanOrEqual(b, c)
    }
    func test_dragShrink_customMaxShrink_isHonoured() {
        // The device-tunable depth scales the live shrink.
        XCTAssertEqual(discardDragShrink(dragHeight: -t * 1.3, threshold: t, maxShrink: 0.6), 0.4, accuracy: 0.0001)
    }

    // MARK: save drag-driven fold mapping (CHANGE 1)
    // The save drag is now VERTICAL-DOWN (build 61: the save-drag became vertical): a DOWNWARD
    // (positive dragHeight) drag folds; upward/zero never folds. Mirrors discardPixelateAmount.
    func test_saveFold_upDrag_isZero() {
        // upward drag (discard direction) never folds the save card
        XCTAssertEqual(saveDragFold(dragHeight: -90, threshold: t), 0, accuracy: 0.0001)
    }
    func test_saveFold_zeroDrag_isZero() {
        XCTAssertEqual(saveDragFold(dragHeight: 0, threshold: t), 0, accuracy: 0.0001)
    }
    func test_saveFold_atThreshold_isPartial() {
        // at exactly the (down) threshold the card is partway folded (1 / 1.3)
        XCTAssertEqual(saveDragFold(dragHeight: t, threshold: t), 1 / 1.3, accuracy: 0.0001)
    }
    func test_saveFold_at1Point3xThreshold_isOne() {
        XCTAssertEqual(saveDragFold(dragHeight: t * 1.3, threshold: t), 1, accuracy: 0.0001)
    }
    func test_saveFold_aboveClamps_toOne() {
        XCTAssertEqual(saveDragFold(dragHeight: t * 5, threshold: t), 1, accuracy: 0.0001)
    }
    func test_saveFold_zeroThreshold_isZero() {
        XCTAssertEqual(saveDragFold(dragHeight: 100, threshold: 0), 0, accuracy: 0.0001)
    }

    // MARK: discard drag-down block-size ramp (CHANGE 2)
    // stop == 2 mirrors the [w/48, w/34, w/24, w/13, w/7] set: the drag ramps across levels 0..2.
    func test_dragLevel_start_isFinest() {
        let r = discardDragLevel(progress: 0, stop: 2)
        XCTAssertEqual(r.lower, 0)
        XCTAssertEqual(r.blend, 0, accuracy: 0.0001)
    }
    func test_dragLevel_end_landsOnStandard() {
        // At progress 1 it sits exactly on the standard level (index stop): lower == stop-1, blend == 1.
        let r = discardDragLevel(progress: 1, stop: 2)
        XCTAssertEqual(r.lower, 1)
        XCTAssertEqual(r.blend, 1, accuracy: 0.0001)
    }
    func test_dragLevel_quarter_isFirstWindowPartial() {
        // 0.25 * 2 = 0.5 -> lower 0, half-blended toward level 1.
        let r = discardDragLevel(progress: 0.25, stop: 2)
        XCTAssertEqual(r.lower, 0)
        XCTAssertEqual(r.blend, 0.5, accuracy: 0.0001)
    }
    func test_dragLevel_midpoint_crossesIntoSecondWindow() {
        // 0.5 * 2 = 1.0 -> lower 1, blend 0 (exactly on level 1, the mid fine level).
        let r = discardDragLevel(progress: 0.5, stop: 2)
        XCTAssertEqual(r.lower, 1)
        XCTAssertEqual(r.blend, 0, accuracy: 0.0001)
    }
    func test_dragLevel_threeQuarters_isSecondWindowPartial() {
        // 0.75 * 2 = 1.5 -> lower 1, half-blended toward standard (level 2).
        let r = discardDragLevel(progress: 0.75, stop: 2)
        XCTAssertEqual(r.lower, 1)
        XCTAssertEqual(r.blend, 0.5, accuracy: 0.0001)
    }
    func test_dragLevel_clampsAboveOne() {
        let r = discardDragLevel(progress: 3, stop: 2)
        XCTAssertEqual(r.lower, 1)
        XCTAssertEqual(r.blend, 1, accuracy: 0.0001)
    }
    func test_dragLevel_clampsBelowZero() {
        let r = discardDragLevel(progress: -2, stop: 2)
        XCTAssertEqual(r.lower, 0)
        XCTAssertEqual(r.blend, 0, accuracy: 0.0001)
    }
    func test_dragLevel_zeroStop_isFinest() {
        // Degenerate: no ramp window -> always the finest level.
        let r = discardDragLevel(progress: 0.7, stop: 0)
        XCTAssertEqual(r.lower, 0)
        XCTAssertEqual(r.blend, 0, accuracy: 0.0001)
    }

    // MARK: fit-to-width scrubber layout (CHANGE 1)
    // A representative iPhone-ish width; the math is width-relative so the exact value is incidental.
    private let stripW: CGFloat = 390

    func test_thumbWidth_fewItems_capsAtMax() {
        // 3 items have loads of room -> the fit width would exceed maxThumb, so it clamps to max.
        let w = ScrubberLayout.thumbWidth(forCount: 3, availableWidth: stripW)
        XCTAssertEqual(w, ScrubberLayout.maxThumb, accuracy: 0.0001)
    }

    func test_thumbWidth_manyItems_floorsAtMin() {
        // 40 items can't all fit at any reasonable size -> clamps to the min so they never vanish.
        let w = ScrubberLayout.thumbWidth(forCount: 40, availableWidth: stripW)
        XCTAssertEqual(w, ScrubberLayout.minThumb, accuracy: 0.0001)
    }

    func test_thumbWidth_shrinksAsCountGrows() {
        // Monotonic: more items -> thumbs no larger (strictly smaller until the floor is hit).
        let a = ScrubberLayout.thumbWidth(forCount: 6, availableWidth: stripW)
        let b = ScrubberLayout.thumbWidth(forCount: 10, availableWidth: stripW)
        XCTAssertGreaterThan(a, b)
    }

    func test_thumbWidth_midCount_isWithinBounds() {
        // An in-between count lands strictly inside [min, max] (neither clamp engaged).
        let w = ScrubberLayout.thumbWidth(forCount: 9, availableWidth: stripW)
        XCTAssertGreaterThan(w, ScrubberLayout.minThumb)
        XCTAssertLessThan(w, ScrubberLayout.maxThumb)
    }

    func test_thumbWidth_zeroCount_isMax() {
        XCTAssertEqual(ScrubberLayout.thumbWidth(forCount: 0, availableWidth: stripW), ScrubberLayout.maxThumb, accuracy: 0.0001)
    }

    func test_layout_neverExceedsAvailableWidth_atHighCount() {
        // THE off-screen-controls fix: at 40 items the last thumb's CENTRE (and the span of centres)
        // stays inside the strip's content area, so the row can't shove the side controls off-screen.
        // The centre-pitch model bounds the span by construction; assert it directly.
        let n = 40
        let thumb = ScrubberLayout.thumbWidth(forCount: n, availableWidth: stripW)
        let lastCentre = ScrubberLayout.centreX(n - 1, count: n, availableWidth: stripW)
        // Last centre never passes the right inset point.
        XCTAssertLessThanOrEqual(lastCentre, stripW - ScrubberLayout.edgeInset - thumb / 2 + 0.001)
        // Centre span is non-negative and bounded by the available content width.
        let span = lastCentre - ScrubberLayout.centreX(0, count: n, availableWidth: stripW)
        XCTAssertGreaterThanOrEqual(span, 0)
        XCTAssertLessThanOrEqual(span, stripW)
        // Stride compresses but never goes negative.
        XCTAssertGreaterThanOrEqual(ScrubberLayout.stride(forCount: n, availableWidth: stripW), 0)
    }

    func test_stride_fewItems_leavesRestingGap() {
        // With room to spare the centre pitch exceeds the thumb (a real gap between thumbs).
        let n = 3
        let thumb = ScrubberLayout.thumbWidth(forCount: n, availableWidth: stripW)
        XCTAssertGreaterThan(ScrubberLayout.stride(forCount: n, availableWidth: stripW), thumb)
    }

    func test_stride_singleItem_isZero() {
        XCTAssertEqual(ScrubberLayout.stride(forCount: 1, availableWidth: stripW), 0, accuracy: 0.0001)
    }

    func test_index_firstThumb_mapsToZero() {
        // A touch at the first thumb's centre maps to index 0.
        let n = 8
        let x = ScrubberLayout.centreX(0, count: n, availableWidth: stripW)
        XCTAssertEqual(ScrubberLayout.index(forX: x, count: n, availableWidth: stripW), 0)
    }

    func test_index_lastThumb_mapsToLastIndex() {
        let n = 8
        let x = ScrubberLayout.centreX(n - 1, count: n, availableWidth: stripW)
        XCTAssertEqual(ScrubberLayout.index(forX: x, count: n, availableWidth: stripW), n - 1)
    }

    func test_index_clampsLeftOfStrip() {
        XCTAssertEqual(ScrubberLayout.index(forX: -200, count: 8, availableWidth: stripW), 0)
    }

    func test_index_clampsRightOfStrip() {
        XCTAssertEqual(ScrubberLayout.index(forX: 9999, count: 8, availableWidth: stripW), 7)
    }

    func test_index_minCount_atMaxThumb_mapsCorrectly() {
        // At a 2-item tray (max thumb), the two centres still map to 0 and 1.
        let n = 2
        let thumb = ScrubberLayout.thumbWidth(forCount: n, availableWidth: stripW)
        XCTAssertEqual(thumb, ScrubberLayout.maxThumb, accuracy: 0.0001)
        let c0 = ScrubberLayout.centreX(0, count: n, availableWidth: stripW)
        let c1 = ScrubberLayout.centreX(1, count: n, availableWidth: stripW)
        XCTAssertEqual(ScrubberLayout.index(forX: c0, count: n, availableWidth: stripW), 0)
        XCTAssertEqual(ScrubberLayout.index(forX: c1, count: n, availableWidth: stripW), 1)
    }

    func test_index_singleItem_alwaysZero() {
        XCTAssertEqual(ScrubberLayout.index(forX: 200, count: 1, availableWidth: stripW), 0)
    }

    func test_index_minThumbCount_distinctIndicesAcrossStrip() {
        // At the min-thumb (saturated) regime, sampling left/mid/right gives ascending distinct indices
        // spanning the WHOLE tray edge-to-edge, confirming the x->index mapping uses the compressed
        // centre pitch (so the right edge reaches the LAST item, not a mid index).
        let n = 30
        let left = ScrubberLayout.index(forX: 0, count: n, availableWidth: stripW)
        let mid = ScrubberLayout.index(forX: stripW / 2, count: n, availableWidth: stripW)
        let right = ScrubberLayout.index(forX: stripW, count: n, availableWidth: stripW)
        XCTAssertEqual(left, 0)
        XCTAssertEqual(right, n - 1)
        XCTAssertGreaterThan(mid, left)
        XCTAssertLessThan(mid, right)
    }
}
