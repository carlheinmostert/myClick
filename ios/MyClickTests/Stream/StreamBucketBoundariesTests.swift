import XCTest
import CoreGraphics
@testable import MyClick

/// Pure value logic mapping gap-cluster (time-bucket) sizes to boundary positions. This is the single
/// source the continuous Stream grid, spine ticks, and scrub label all read to know where one time-bucket
/// ends and the next begins. No UIKit, no view, no store, no clock — just prefix-sum arithmetic over the
/// per-bucket item counts.
final class StreamBucketBoundariesTests: XCTestCase {

    // clusterCounts [3,2,8] → total 13. Buckets: 0 = items 0..2, 1 = items 3..4, 2 = items 5..12.
    private let counts = [3, 2, 8]

    // MARK: boundaryItemIndices — global item indices where a NEW bucket starts (bucket 0's 0 omitted)

    func test_boundaryItemIndices_interiorStarts() {
        // Starts of bucket 1 (item 3) and bucket 2 (item 5); bucket 0's start at 0 is omitted.
        XCTAssertEqual(StreamBucketBoundaries.boundaryItemIndices(clusterCounts: counts), [3, 5])
    }

    func test_boundaryItemIndices_emptyAndSingle_haveNoInteriorBoundary() {
        XCTAssertEqual(StreamBucketBoundaries.boundaryItemIndices(clusterCounts: []), [])
        XCTAssertEqual(StreamBucketBoundaries.boundaryItemIndices(clusterCounts: [5]), [])
    }

    // MARK: bucketIndex — which bucket a global item index falls in

    func test_bucketIndex_mapsEachItemToItsBucket() {
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 0, clusterCounts: counts), 0)
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 2, clusterCounts: counts), 0)
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 3, clusterCounts: counts), 1)
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 4, clusterCounts: counts), 1)
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 5, clusterCounts: counts), 2)
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 12, clusterCounts: counts), 2)
    }

    func test_bucketIndex_workedExample_item6_isBucket2() {
        // The plan's worked example.
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 6, clusterCounts: counts), 2)
    }

    func test_bucketIndex_clampsOutOfRangeDeterministically() {
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: -1, clusterCounts: counts), 0)
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 99, clusterCounts: counts), 2)
    }

    func test_bucketIndex_ignoresZeroCountBucketsSanely() {
        // A 0-count bucket must not create a phantom item range: with [3,0,2] the boundary for the
        // real second populated bucket lands at item 3, and item 3 maps to the bucket that owns it.
        XCTAssertEqual(StreamBucketBoundaries.boundaryItemIndices(clusterCounts: [3, 0, 2]), [3])
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 3, clusterCounts: [3, 0, 2]), 2)
        // Empty leading bucket doesn't steal item 0.
        XCTAssertEqual(StreamBucketBoundaries.boundaryItemIndices(clusterCounts: [0, 3, 2]), [3])
        XCTAssertEqual(StreamBucketBoundaries.bucketIndex(forItem: 0, clusterCounts: [0, 3, 2]), 1)
    }

    // MARK: bucketFractions — boundary positions as fractions (0…1) of total item count

    func test_bucketFractions_interiorBoundaries() {
        let fractions = StreamBucketBoundaries.bucketFractions(clusterCounts: counts)
        let expected: [CGFloat] = [3.0 / 13.0, 5.0 / 13.0]
        XCTAssertEqual(fractions.count, expected.count)
        for (got, want) in zip(fractions, expected) {
            XCTAssertEqual(got, want, accuracy: 1e-9)
        }
    }

    func test_bucketFractions_emptyAndSingle_haveNoInteriorBoundary() {
        XCTAssertEqual(StreamBucketBoundaries.bucketFractions(clusterCounts: [5]), [])
        XCTAssertEqual(StreamBucketBoundaries.bucketFractions(clusterCounts: []), [])
    }
}
