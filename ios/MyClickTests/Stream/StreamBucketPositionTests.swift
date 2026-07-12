import XCTest
@testable import MyClick

/// The pure "# / total" resolver (`StreamBucketPosition.resolve`) the grid cell's bottom info bar shows: a flat
/// feed item index → its 1-based position within its day-period bucket + the bucket's size. Mirrors the
/// contiguous-run partition `StreamBucketBoundaries` walks, so the info bar can never disagree with the spine
/// ticks / scrub label about where a bucket starts. No SwiftUI host — pure arithmetic.
final class StreamBucketPositionTests: XCTestCase {

    // MARK: First / interior / last within a bucket

    func test_firstItemOfFirstBucket_isOneOfTotal() {
        let pos = StreamBucketPosition.resolve(itemIndex: 0, clusterCounts: [3, 5, 2])
        XCTAssertEqual(pos?.index, 1)
        XCTAssertEqual(pos?.total, 3, "item 0 is 1 / 3 of the first bucket")
    }

    func test_lastItemOfFirstBucket() {
        let pos = StreamBucketPosition.resolve(itemIndex: 2, clusterCounts: [3, 5, 2])
        XCTAssertEqual(pos?.index, 3)
        XCTAssertEqual(pos?.total, 3, "item 2 is 3 / 3 — the boundary read the info bar makes legible")
    }

    func test_firstItemOfSecondBucket_resetsToOne() {
        let pos = StreamBucketPosition.resolve(itemIndex: 3, clusterCounts: [3, 5, 2])
        XCTAssertEqual(pos?.index, 1)
        XCTAssertEqual(pos?.total, 5, "item 3 crosses into the second bucket — 1 / 5, not 4 / …")
    }

    func test_interiorItemOfSecondBucket() {
        let pos = StreamBucketPosition.resolve(itemIndex: 6, clusterCounts: [3, 5, 2])
        XCTAssertEqual(pos?.index, 4)
        XCTAssertEqual(pos?.total, 5, "item 6 is the 4th of the 5-item second bucket")
    }

    func test_lastItemOfLastBucket() {
        let pos = StreamBucketPosition.resolve(itemIndex: 9, clusterCounts: [3, 5, 2])
        XCTAssertEqual(pos?.index, 2)
        XCTAssertEqual(pos?.total, 2, "item 9 is 2 / 2 of the final bucket")
    }

    // MARK: Zero-count buckets are skipped (never claim an item)

    func test_zeroCountBucketsAreSkipped() {
        // A phantom empty bucket between real ones owns no item range — item 3 still lands in the 4-item bucket.
        let pos = StreamBucketPosition.resolve(itemIndex: 3, clusterCounts: [3, 0, 4])
        XCTAssertEqual(pos?.index, 1)
        XCTAssertEqual(pos?.total, 4, "the zero-count bucket is skipped; item 3 is 1 / 4 of the next real bucket")
    }

    func test_negativeCountsClampToZero() {
        let pos = StreamBucketPosition.resolve(itemIndex: 0, clusterCounts: [-2, 3])
        XCTAssertEqual(pos?.index, 1)
        XCTAssertEqual(pos?.total, 3, "a negative count is treated as empty, not a phantom bucket")
    }

    // MARK: Out-of-range / degenerate ⇒ nil (fail-closed, no crash)

    func test_negativeIndex_isNil() {
        XCTAssertNil(StreamBucketPosition.resolve(itemIndex: -1, clusterCounts: [3, 5]))
    }

    func test_indexPastTheEnd_isNil() {
        XCTAssertNil(StreamBucketPosition.resolve(itemIndex: 8, clusterCounts: [3, 5]),
                     "an index at/after the total resolves to nil — the cell then renders no position")
    }

    func test_emptyCounts_isNil() {
        XCTAssertNil(StreamBucketPosition.resolve(itemIndex: 0, clusterCounts: []))
    }

    func test_singleBucket_everyItemSharesTheTotal() {
        for i in 0..<4 {
            let pos = StreamBucketPosition.resolve(itemIndex: i, clusterCounts: [4])
            XCTAssertEqual(pos?.index, i + 1)
            XCTAssertEqual(pos?.total, 4)
        }
    }
}
