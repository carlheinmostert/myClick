import XCTest
@testable import MyClick

final class MyClicksHubViewTests: XCTestCase {
    func test_lastUpdatedCopyRecomputesAgainstTimelineDate() {
        let lastSynced = Date(timeIntervalSinceReferenceDate: 1_000_000)

        let atSync = MyClicksHubView.lastUpdatedCopy(
            lastSynced: lastSynced,
            relativeTo: lastSynced)
        let twoMinutesLater = MyClicksHubView.lastUpdatedCopy(
            lastSynced: lastSynced,
            relativeTo: lastSynced.addingTimeInterval(120))

        XCTAssertNotEqual(atSync, twoMinutesLater)
    }

    func test_rowMatrixMotionIsFrozenAndDoesNotRequireAnAnimationClock() {
        let motion = MyClicksHubView.rowMatrixMotion

        XCTAssertFalse(motion.requiresAnimationClock)
        XCTAssertEqual(motion.resolvedTime(animationTime: 123), 0)
        XCTAssertEqual(motion.resolvedTime(animationTime: 456), 0)
    }

    func test_scrollDecorationPolicyKeepsStaticRainVisibleWhileScrolling() {
        // Build 1595 hide-while-dragging never fired on List; policy keeps the static cue visible.
        // Smoothness comes from frozen + raster cache, not from tearing rain down mid-drag.
        XCTAssertTrue(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: true,
                                                                isScrolling: false))
        XCTAssertTrue(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: true,
                                                                isScrolling: true))
        XCTAssertFalse(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: false,
                                                                 isScrolling: false))
        XCTAssertFalse(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: false,
                                                                 isScrolling: true))
    }
}
