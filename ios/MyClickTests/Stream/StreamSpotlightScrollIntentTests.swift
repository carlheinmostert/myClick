import XCTest
@testable import MyClick

/// Pure AN-T8 sticky-flick + freeze-while-moving rules. No UIKit — snap target selection and
/// freeze/settle gating only.
final class StreamSpotlightScrollIntentTests: XCTestCase {

    // MARK: - Classify (velocity-on-release, points/millisecond)

    func test_classify_belowThreshold_isContinuous() {
        XCTAssertEqual(
            StreamSpotlightScrollIntent.classify(velocityY: 0),
            .continuous)
        XCTAssertEqual(
            StreamSpotlightScrollIntent.classify(velocityY: 0.39),
            .continuous)
        XCTAssertEqual(
            StreamSpotlightScrollIntent.classify(velocityY: -0.39),
            .continuous)
    }

    func test_classify_atOrAboveThreshold_isFlickInDirection() {
        XCTAssertEqual(
            StreamSpotlightScrollIntent.classify(velocityY: 0.4),
            .flick(.towardOlder),
            "positive velocity.y = finger up = toward older in newest-first feed")
        XCTAssertEqual(
            StreamSpotlightScrollIntent.classify(velocityY: -0.4),
            .flick(.towardNewer))
        XCTAssertEqual(
            StreamSpotlightScrollIntent.classify(velocityY: 1.2),
            .flick(.towardOlder),
            "typical deliberate flick magnitudes are ~0.5…3.5 pt/ms")
    }

    func test_classify_pointsPerSecondMagnitude_neverFlicks() {
        // Regression for #933 / build 2113: threshold 400 treated velocity as pt/s, but
        // willEndDragging reports pt/ms (~0.5…3.5). A 400-pt/ms bar is unreachable → free coast.
        XCTAssertEqual(
            StreamSpotlightScrollIntent.classify(velocityY: 3.5,
                                                 threshold: 400),
            .continuous,
            "old unreachable threshold must not classify real flicks as flick")
        XCTAssertEqual(
            StreamSpotlightScrollIntent.classify(velocityY: 3.5),
            .flick(.towardOlder),
            "default pt/ms threshold must catch a hard flick")
    }

    // MARK: - Freeze while moving / settle

    func test_shouldRefreshSpotlight_freezesWhileScrolling() {
        XCTAssertFalse(
            StreamSpotlightScrollIntent.shouldRefreshSpotlight(feedIsScrolling: true, isSettleFlush: false),
            "mid-scroll publishes must not hunt the lit bucket")
    }

    func test_shouldRefreshSpotlight_allowsSettleFlushEvenIfStillFlaggedScrolling() {
        // Defensive: settle path always re-evaluates (caller clears feedIsScrolling before flush today).
        XCTAssertTrue(
            StreamSpotlightScrollIntent.shouldRefreshSpotlight(feedIsScrolling: true, isSettleFlush: true))
    }

    func test_shouldRefreshSpotlight_allowsIdleAndSettle() {
        XCTAssertTrue(
            StreamSpotlightScrollIntent.shouldRefreshSpotlight(feedIsScrolling: false, isSettleFlush: false))
        XCTAssertTrue(
            StreamSpotlightScrollIntent.shouldRefreshSpotlight(feedIsScrolling: false, isSettleFlush: true))
    }

    // MARK: - Snap target (next bucket edge under viewport-top guide)

    func test_snapTarget_towardOlder_stepsToNextBucketStart() {
        // Buckets: 0=[0..4], 1=[5..6], 2=[7..16] — guide in bucket 0 → snap to item 5.
        let counts = [5, 2, 10]
        XCTAssertEqual(
            StreamSpotlightScrollIntent.snapTargetItemIndex(guideItemIndex: 2,
                                                            direction: .towardOlder,
                                                            clusterCounts: counts),
            5)
        XCTAssertEqual(
            StreamSpotlightScrollIntent.snapTargetItemIndex(guideItemIndex: 5,
                                                            direction: .towardOlder,
                                                            clusterCounts: counts),
            7,
            "guide already in middle bucket → next is bucket 2 start")
    }

    func test_snapTarget_towardNewer_stepsToPreviousBucketStart() {
        let counts = [5, 2, 10]
        XCTAssertEqual(
            StreamSpotlightScrollIntent.snapTargetItemIndex(guideItemIndex: 8,
                                                            direction: .towardNewer,
                                                            clusterCounts: counts),
            5,
            "guide in bucket 2 → previous edge is bucket 1 start (small middle)")
        XCTAssertEqual(
            StreamSpotlightScrollIntent.snapTargetItemIndex(guideItemIndex: 5,
                                                            direction: .towardNewer,
                                                            clusterCounts: counts),
            0)
    }

    func test_snapTarget_atEnd_returnsNil() {
        let counts = [5, 2, 10]
        XCTAssertNil(
            StreamSpotlightScrollIntent.snapTargetItemIndex(guideItemIndex: 10,
                                                            direction: .towardOlder,
                                                            clusterCounts: counts),
            "last bucket has no next edge — fail loud at call site, no invented snap")
        XCTAssertNil(
            StreamSpotlightScrollIntent.snapTargetItemIndex(guideItemIndex: 0,
                                                            direction: .towardNewer,
                                                            clusterCounts: counts),
            "first bucket has no previous edge")
    }

    func test_snapTarget_emptyClusters_returnsNil() {
        XCTAssertNil(
            StreamSpotlightScrollIntent.snapTargetItemIndex(guideItemIndex: 0,
                                                            direction: .towardOlder,
                                                            clusterCounts: []))
    }

    func test_startItemIndex_matchesBoundaryPrefix() {
        let counts = [3, 1, 4]
        XCTAssertEqual(StreamBucketBoundaries.startItemIndex(ofBucket: 0, clusterCounts: counts), 0)
        XCTAssertEqual(StreamBucketBoundaries.startItemIndex(ofBucket: 1, clusterCounts: counts), 3)
        XCTAssertEqual(StreamBucketBoundaries.startItemIndex(ofBucket: 2, clusterCounts: counts), 4)
        XCTAssertNil(StreamBucketBoundaries.startItemIndex(ofBucket: 1, clusterCounts: [3, 0, 4]),
                     "empty middle bucket never emits a snap edge")
        XCTAssertNil(StreamBucketBoundaries.startItemIndex(ofBucket: 3, clusterCounts: counts))
    }
}
