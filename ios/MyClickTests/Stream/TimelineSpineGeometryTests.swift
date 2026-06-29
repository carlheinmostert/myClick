import XCTest
import SwiftUI
@testable import MyClick

/// Slice A — the pure scrollbar-thumb math (ADR-0022 §2.5): the viewport-proportional thumb height, the
/// fraction↔index scroll mapping, the auto-track fraction, and the drag-vs-auto-track guard.
final class TimelineSpineGeometryTests: XCTestCase {

    // MARK: Viewport-proportional thumb height (§2.5 — `visible window / total span`)

    func test_everythingFits_fullThumb() {
        // Content <= viewport: the whole timeline is visible, so the thumb fills the track.
        XCTAssertEqual(TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 800), 1.0, accuracy: 1e-9)
        XCTAssertEqual(TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 500), 1.0, accuracy: 1e-9,
                       "content shorter than the viewport still pins to a full thumb")
    }

    func test_thumbIsProportional_shortWhenZoomedIn() {
        // A long feed (content 4x the viewport) → a short thumb (~1/4 of the track), like a native scrollbar.
        let f = TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 3200)
        XCTAssertEqual(f, 0.25, accuracy: 1e-9, "viewport/content == 800/3200 == 0.25")
    }

    func test_thumbIsTallerWhenZoomedOut() {
        // Zooming out shrinks the content (fewer, denser rows) → a TALLER thumb. Monotonic.
        let zoomedIn = TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 4000)   // 0.20
        let zoomedOut = TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 1600)  // 0.50
        XCTAssertLessThan(zoomedIn, zoomedOut, "a smaller content span (zoomed out) gives a taller thumb")
    }

    func test_thumbHasAGrabbableFloor() {
        // An extremely long feed never produces an ungrabbable sliver — it floors at minThumbFraction.
        let f = TimelineSpineGeometry.thumbHeightFraction(viewport: 100, content: 100_000)
        XCTAssertEqual(f, TimelineSpineGeometry.minThumbFraction, accuracy: 1e-9)
    }

    func test_unmeasuredContent_fullThumb() {
        XCTAssertEqual(TimelineSpineGeometry.thumbHeightFraction(viewport: 800, content: 0), 1.0,
                       "before the first layout (content 0) the thumb is full")
    }

    // MARK: Fraction → index scroll mapping (§2.1 / §2.5 — top=Now, bottom=oldest)

    func test_fractionMapsToIndex_topIsNewest_bottomIsOldest() {
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: 0, count: 10), 0, "0 => newest (top)")
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: 1, count: 10), 9, "1 => oldest (bottom)")
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: 0.5, count: 11), 5, "0.5 => the middle")
    }

    func test_fractionClampsOutOfRange() {
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: -0.5, count: 10), 0)
        XCTAssertEqual(TimelineSpineGeometry.index(forFraction: 1.5, count: 10), 9)
    }

    func test_emptyFeed_noIndex() {
        XCTAssertNil(TimelineSpineGeometry.index(forFraction: 0.5, count: 0))
    }

    // MARK: Auto-track fraction (§2.5 — feed offset → thumb position over the true span)

    func test_autoTrack_topOffsetIsZeroFraction() {
        XCTAssertEqual(TimelineSpineGeometry.autoTrackFraction(offsetMinY: 0, viewport: 800, content: 3200),
                       0, accuracy: 1e-9, "at the top the thumb is at 0")
    }

    func test_autoTrack_bottomOffsetIsFullFraction() {
        // Scrolled to the bottom: offsetMinY == -(content - viewport) == -2400 → fraction 1.0.
        XCTAssertEqual(TimelineSpineGeometry.autoTrackFraction(offsetMinY: -2400, viewport: 800, content: 3200),
                       1.0, accuracy: 1e-9, "at the bottom the thumb is at 1")
    }

    func test_autoTrack_midpoint() {
        XCTAssertEqual(TimelineSpineGeometry.autoTrackFraction(offsetMinY: -1200, viewport: 800, content: 3200),
                       0.5, accuracy: 1e-9)
    }

    func test_autoTrack_everythingFitsPinsToZero() {
        XCTAssertEqual(TimelineSpineGeometry.autoTrackFraction(offsetMinY: 0, viewport: 800, content: 600),
                       0, accuracy: 1e-9, "no scrollable span => pinned to top")
    }

    // MARK: The drag-vs-auto-track guard (§2.5 — the two directions are mutually exclusive)

    func test_guard_autoTrackSuppressedDuringDrag() {
        XCTAssertFalse(TimelineSpineGeometry.autoTrackAllowed(isDragging: true),
                       "while dragging, the feed-driven thumb update stands down")
        XCTAssertTrue(TimelineSpineGeometry.autoTrackAllowed(isDragging: false),
                      "when not dragging, the feed drives the thumb")
    }

    func test_guard_dragScrollOnlyWhileDragging() {
        XCTAssertTrue(TimelineSpineGeometry.dragScrollAllowed(isDragging: true),
                      "the drag scrolls the feed only while the finger is down")
        XCTAssertFalse(TimelineSpineGeometry.dragScrollAllowed(isDragging: false),
                       "a feed-driven offset echo must NOT re-trigger a programmatic scroll")
    }

    func test_guard_directionsAreMutuallyExclusive() {
        // The whole point of the guard: the two directions are never both active for a given drag state.
        for dragging in [true, false] {
            XCTAssertNotEqual(TimelineSpineGeometry.autoTrackAllowed(isDragging: dragging),
                              TimelineSpineGeometry.dragScrollAllowed(isDragging: dragging),
                              "auto-track and drag-scroll never run at the same time")
        }
    }

    // MARK: Item 8 — weighted mark layout (a mark's height ∝ its block's photo count)

    func test_markLayout_feedLevel_allEqualHeight() {
        // Feed level: every block is one photo (count 1) → equal segments filling the usable track.
        let layout = TimelineSpineGeometry.markLayout(memberCounts: [1, 1, 1, 1], trackHeight: 408, topInset: 8)
        XCTAssertEqual(layout.count, 4)
        let usable = 408.0 - 16.0   // 392, split four ways = 98 each
        for r in layout { XCTAssertEqual(r.height, usable / 4, accuracy: 1e-6) }
        // Contiguous + inset: first starts at the inset, each follows the previous.
        XCTAssertEqual(layout[0].y, 8, accuracy: 1e-6)
        XCTAssertEqual(layout[1].y, 8 + usable / 4, accuracy: 1e-6)
    }

    func test_markLayout_zoomedOut_tallerBlockGetsTallerMark() {
        // A 14-photo bucket next to a 1-photo bucket: the big bucket's mark is 14× the small one's height, so
        // the spine lines up with the taller wrapped block on screen (Item 8).
        let layout = TimelineSpineGeometry.markLayout(memberCounts: [14, 1], trackHeight: 308, topInset: 8)
        XCTAssertEqual(layout.count, 2)
        XCTAssertEqual(layout[0].height / layout[1].height, 14, accuracy: 1e-6,
                       "the 14-photo block's mark is 14× the single-photo block's mark")
        // The two marks exactly fill the usable track and are contiguous.
        let usable = 308.0 - 16.0
        XCTAssertEqual(layout[0].height + layout[1].height, usable, accuracy: 1e-6)
        XCTAssertEqual(layout[1].y, layout[0].y + layout[0].height, accuracy: 1e-6)
    }

    func test_markLayout_empty_isEmpty() {
        XCTAssertTrue(TimelineSpineGeometry.markLayout(memberCounts: [], trackHeight: 400, topInset: 8).isEmpty)
    }

    func test_markLayout_zeroTrack_zeroHeightMarksAtInset() {
        let layout = TimelineSpineGeometry.markLayout(memberCounts: [3, 2], trackHeight: 10, topInset: 8)
        // usable == max(0, 10 - 16) == 0 → zero-height marks pinned at the inset (no crash, no negatives).
        for r in layout { XCTAssertEqual(r.height, 0, accuracy: 1e-9); XCTAssertEqual(r.y, 8, accuracy: 1e-9) }
    }

    func test_markLayout_treatsNonPositiveCountAsOne() {
        // Defensive: a 0/negative member count is weighted as 1 (never zero-weights a block out of existence).
        let layout = TimelineSpineGeometry.markLayout(memberCounts: [0, 2], trackHeight: 316, topInset: 8)
        let usable = 316.0 - 16.0   // 300; weights 1 + 2 = 3
        XCTAssertEqual(layout[0].height, usable * (1.0 / 3.0), accuracy: 1e-6)
        XCTAssertEqual(layout[1].height, usable * (2.0 / 3.0), accuracy: 1e-6)
    }
}
