import XCTest
@testable import MyClick

/// Pure helpers behind the horizontal Matrix rain (`MatrixFlowView.swift`).
final class MatrixFlowTests: XCTestCase {

    func test_seedFromClickIDIsDeterministic() {
        let id = UUID(uuidString: "A1B2C3D4-E5F6-7890-ABCD-EF1234567890")!
        XCTAssertEqual(MatrixFlowView.clickSeed(for: id), MatrixFlowView.clickSeed(for: id))
    }

    func test_differentClickIDsYieldDifferentSeeds() {
        let a = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let b = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        XCTAssertNotEqual(MatrixFlowView.clickSeed(for: a), MatrixFlowView.clickSeed(for: b))
    }
}
