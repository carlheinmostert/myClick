import XCTest
@testable import MyClick

/// X31 — Stream scroll decoration policy (deferred spine/block work during feed scroll).
final class StreamScrollDecorationPolicyTests: XCTestCase {

    func test_visibleBlockPublishDeferredWhileScrolling() {
        XCTAssertFalse(StreamScrollDecorationPolicy.publishesVisibleBlocksWhileScrolling(),
                       "layoutAttributes union must not run every scroll tick")
    }

    func test_gridSpineRevealUsesOffsetNotFraction() {
        XCTAssertTrue(StreamScrollDecorationPolicy.gridSpineRevealUsesScrollOffset(),
                      "spine reveal must follow scrollRevealDecision, not gridScrollFraction onChange")
    }

    func test_chromeDoesNotAnimateDuringFeedScroll() {
        XCTAssertFalse(StreamScrollDecorationPolicy.chromeAnimatesDuringFeedScroll(),
                       "spine width / bean-hide ease must not fight UICollectionView mid-drag")
    }

    func test_scrollPublishCoalesceTightensWhileScrolling() {
        XCTAssertGreaterThan(StreamScrollDecorationPolicy.scrollPublishMinInterval(feedIsScrolling: true), 0)
        XCTAssertEqual(StreamScrollDecorationPolicy.scrollPublishMinInterval(feedIsScrolling: false), 0)
        XCTAssertGreaterThan(StreamScrollDecorationPolicy.scrollOffsetPublishDeadband(feedIsScrolling: true),
                             StreamScrollDecorationPolicy.scrollOffsetPublishDeadband(feedIsScrolling: false))
        XCTAssertGreaterThan(StreamScrollDecorationPolicy.scrollFractionPublishDeadband(feedIsScrolling: true),
                             StreamScrollDecorationPolicy.scrollFractionPublishDeadband(feedIsScrolling: false))
    }

    func test_spineScrollBridge_coalescesWhileScrollingThenFlushes() {
        let bridge = StreamSpineScrollBridge()
        // FIX 3 — the bridge now publishes the INDEX-axis top fraction (firstVisibleIndex/total), not the
        // scroll-offset fraction; offsetMinY still drives the reveal detector + coalesce timing.
        bridge.publish(offsetMinY: -40, firstVisibleIndex: 40, visibleCount: 20, total: 400,
                       isDraggingThumb: false, feedIsScrolling: true)
        let first = bridge.fraction
        XCTAssertEqual(first, 0.1, accuracy: 0.0001, "40 / 400 == 0.1 (index-axis top fraction)")
        XCTAssertGreaterThan(first, 0)

        // Immediate second publish inside the coalesce window must not move the thumb again.
        bridge.publish(offsetMinY: -80, firstVisibleIndex: 80, visibleCount: 20, total: 400,
                       isDraggingThumb: false, feedIsScrolling: true)
        XCTAssertEqual(bridge.fraction, first, accuracy: 0.0001,
                       "coalesce window suppresses back-to-back scroll publishes")

        bridge.flush(offsetMinY: -80, firstVisibleIndex: 80, visibleCount: 20, total: 400,
                     isDraggingThumb: false)
        XCTAssertGreaterThan(bridge.fraction, first,
                             "flush at drag/deceleration end catches the thumb up (80 / 400 == 0.2 > 0.1)")
    }
}
