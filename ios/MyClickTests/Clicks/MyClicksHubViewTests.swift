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

    func test_rowMatrixMotionIsAnimatedSoIdleRainCanResume() {
        // Build 1598 permanently froze at t=0 — rain never resumed after scroll. Hub must keep
        // `.animated` and pause via `matrixAnimates(isScrolling:)` instead.
        let motion = MyClicksHubView.rowMatrixMotion

        XCTAssertTrue(motion.requiresAnimationClock)
        XCTAssertEqual(motion.resolvedTime(animationTime: 123), 123)
        XCTAssertEqual(motion.resolvedTime(animationTime: 456), 456)
    }

    func test_scrollDecorationPolicyKeepsRainVisibleAndPausesOnlyWhileScrolling() {
        // Rain stays mounted (no tear-down mid-drag); clocks pause only while scrolling.
        XCTAssertTrue(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: true,
                                                                isScrolling: false))
        XCTAssertTrue(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: true,
                                                                isScrolling: true))
        XCTAssertFalse(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: false,
                                                                 isScrolling: false))
        XCTAssertFalse(HubScrollDecorationPolicy.showsMatrixRain(streamingEnabled: false,
                                                                 isScrolling: true))

        XCTAssertTrue(HubScrollDecorationPolicy.matrixAnimates(isScrolling: false),
                      "idle Hub must animate rain (Reduce Motion off)")
        XCTAssertFalse(HubScrollDecorationPolicy.matrixAnimates(isScrolling: true),
                       "active scroll must pause rain clocks")
        XCTAssertEqual(HubScrollDecorationPolicy.rainResumeDelay, 0.2,
                       "rain should resume ~0.2s after scroll idle")
    }
}
