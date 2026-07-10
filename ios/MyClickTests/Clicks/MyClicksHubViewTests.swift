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
}
