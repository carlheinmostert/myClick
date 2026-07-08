import XCTest
import CoreVideo
@testable import MyClick

final class RemovalEntanglementTests: XCTestCase {

    func testDisjointMasksNotEntangled() throws {
        let removal = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 0, y: 0, width: 20, height: 20)))
        let kept = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 40, y: 40, width: 20, height: 20)))
        XCTAssertEqual(RemovalEntanglement.overlapFraction(removalMask: removal, keptMask: kept), 0, accuracy: 0.001)
        XCTAssertFalse(RemovalEntanglement.isEntangled(removalMask: removal, keptMask: kept))
    }

    func testHeavyOverlapIsEntangled() throws {
        let removal = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 0, y: 0, width: 40, height: 40)))
        let kept = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 10, y: 10, width: 40, height: 40)))
        // 30x30 of the 40x40 removal mask overlaps -> 900/1600 = 0.56, well over the 0.08 threshold.
        XCTAssertGreaterThan(RemovalEntanglement.overlapFraction(removalMask: removal, keptMask: kept), 0.5)
        XCTAssertTrue(RemovalEntanglement.isEntangled(removalMask: removal, keptMask: kept))
    }

    func testTinyGrazeBelowThresholdNotEntangled() throws {
        // A large removal mask (50x50 = 2500) grazed by a 5x50 sliver (250) -> 0.10; but a 2x50 sliver (100) ->
        // 0.04, under the 0.08 threshold. Use the 2-wide graze so it is ALLOWED.
        let removal = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 0, y: 0, width: 50, height: 50)))
        let kept = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 48, y: 0, width: 12, height: 50)))
        let frac = RemovalEntanglement.overlapFraction(removalMask: removal, keptMask: kept)
        XCTAssertLessThan(frac, RemovalEntanglement.defaultOverlapThreshold)
        XCTAssertFalse(RemovalEntanglement.isEntangled(removalMask: removal, keptMask: kept))
    }

    func testEmptyRemovalMaskIsZeroOverlap() throws {
        let removal = try XCTUnwrap(TestBuffers.gray(side: 32, holeRect: .zero))
        let kept = try XCTUnwrap(TestBuffers.gray(side: 32, holeRect: CGRect(x: 0, y: 0, width: 10, height: 10)))
        XCTAssertEqual(RemovalEntanglement.overlapFraction(removalMask: removal, keptMask: kept), 0, accuracy: 0.001)
    }

    /// The STRICTER v2 threshold refuses a graze the old default allowed (person-removal v2 "make the guard
    /// stricter"). A 50x50 removal (2500px) grazed by a 3-column sliver (150px) -> 0.06: above the strict 0.04,
    /// below the default 0.08. `PersonRemover` erases through the strict threshold, so this graze now refuses.
    func testStrictThresholdRefusesAGrazeTheDefaultAllowed() throws {
        XCTAssertLessThan(RemovalEntanglement.strictOverlapThreshold, RemovalEntanglement.defaultOverlapThreshold)
        let removal = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 0, y: 0, width: 50, height: 50)))
        let kept = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 47, y: 0, width: 10, height: 50)))
        let frac = RemovalEntanglement.overlapFraction(removalMask: removal, keptMask: kept)
        XCTAssertEqual(frac, 0.06, accuracy: 0.001)
        XCTAssertGreaterThan(frac, RemovalEntanglement.strictOverlapThreshold)
        XCTAssertLessThan(frac, RemovalEntanglement.defaultOverlapThreshold)
        XCTAssertTrue(RemovalEntanglement.isEntangled(removalMask: removal, keptMask: kept,
                                                      threshold: RemovalEntanglement.strictOverlapThreshold),
                      "the strict threshold refuses the graze")
        XCTAssertFalse(RemovalEntanglement.isEntangled(removalMask: removal, keptMask: kept),
                       "the default threshold still allows it")
    }

    /// A size mismatch reads as fully entangled (fail-closed — never a spurious "safe to remove").
    func testSizeMismatchFailsClosed() throws {
        let removal = try XCTUnwrap(TestBuffers.gray(side: 64, holeRect: CGRect(x: 0, y: 0, width: 10, height: 10)))
        let kept = try XCTUnwrap(TestBuffers.gray(side: 32, holeRect: .zero))
        XCTAssertEqual(RemovalEntanglement.overlapFraction(removalMask: removal, keptMask: kept), 1.0, accuracy: 0.001)
        XCTAssertTrue(RemovalEntanglement.isEntangled(removalMask: removal, keptMask: kept))
    }
}
