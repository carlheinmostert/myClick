import XCTest
@testable import MyClick

/// X31 — Stream scroll decoration policy (Matrix rain freeze + deferred spine/block work during feed scroll).
final class StreamScrollDecorationPolicyTests: XCTestCase {

    func test_matrixBackdropAnimates_onlyWhenSceneActiveAndNotScrolling() {
        XCTAssertTrue(StreamScrollDecorationPolicy.matrixBackdropAnimates(sceneActive: true,
                                                                          feedIsScrolling: false))
        XCTAssertFalse(StreamScrollDecorationPolicy.matrixBackdropAnimates(sceneActive: true,
                                                                           feedIsScrolling: true))
        XCTAssertFalse(StreamScrollDecorationPolicy.matrixBackdropAnimates(sceneActive: false,
                                                                           feedIsScrolling: false))
        XCTAssertFalse(StreamScrollDecorationPolicy.matrixBackdropAnimates(sceneActive: false,
                                                                           feedIsScrolling: true))
    }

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
        bridge.publish(offsetMinY: -40, viewport: 800, content: 4000,
                       isDraggingThumb: false, feedIsScrolling: true)
        let first = bridge.fraction
        XCTAssertGreaterThan(first, 0)

        // Immediate second publish inside the coalesce window must not move the thumb again.
        bridge.publish(offsetMinY: -80, viewport: 800, content: 4000,
                       isDraggingThumb: false, feedIsScrolling: true)
        XCTAssertEqual(bridge.fraction, first, accuracy: 0.0001,
                       "coalesce window suppresses back-to-back scroll publishes")

        bridge.flush(offsetMinY: -80, viewport: 800, content: 4000, isDraggingThumb: false)
        XCTAssertGreaterThan(bridge.fraction, first,
                             "flush at drag/deceleration end catches the thumb up")
    }
}
