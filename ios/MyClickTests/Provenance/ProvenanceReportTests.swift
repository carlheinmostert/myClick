import XCTest
@testable import MyClick

final class ProvenanceReportTests: XCTestCase {

    private func stamp(_ mode: ProvenanceStamp.Mode, clicks: [UUID], kept: Int, obscured: Int, t: TimeInterval) -> ProvenanceStamp {
        ProvenanceStamp(mode: mode, clickIDs: clicks, kept: kept, obscured: obscured,
                        timestamp: Date(timeIntervalSince1970: t), appVersion: "734 · staging")
    }

    func test_aggregate_isHonestAboutAbsence_andFoldsCounts() {
        let a = UUID(); let b = UUID()
        // Three photos read: two stamped, one with no stamp (nil).
        let read: [ProvenanceStamp?] = [
            stamp(.capture, clicks: [a], kept: 2, obscured: 1, t: 100),
            stamp(.import, clicks: [a, b], kept: 0, obscured: 4, t: 300),
            nil,
        ]
        let agg = ProvenanceReport.aggregate(read)
        XCTAssertEqual(agg.total, 3)
        XCTAssertEqual(agg.stamped, 2)           // honest: 2 of 3 carried a stamp
        XCTAssertEqual(agg.totalKept, 2)
        XCTAssertEqual(agg.totalObscured, 5)
        XCTAssertEqual(agg.distinctClicks, Set([a, b]))
        XCTAssertEqual(agg.captureCount, 1)
        XCTAssertEqual(agg.importCount, 1)
        XCTAssertEqual(agg.earliest?.timeIntervalSince1970, 100)
        XCTAssertEqual(agg.latest?.timeIntervalSince1970, 300)
    }

    func test_aggregate_allUnstamped() {
        let agg = ProvenanceReport.aggregate([nil, nil])
        XCTAssertEqual(agg.total, 2)
        XCTAssertEqual(agg.stamped, 0)
        XCTAssertTrue(agg.distinctClicks.isEmpty)
        XCTAssertNil(agg.earliest)
    }
}
