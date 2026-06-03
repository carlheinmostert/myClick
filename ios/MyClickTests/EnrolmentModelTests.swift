import XCTest
@testable import MyClick

final class EnrolmentModelTests: XCTestCase {
    func test_isCompleteAtAllPoses() {
        XCTAssertFalse(EnrolmentModel.isComplete(capturedCount: 5))
        XCTAssertTrue(EnrolmentModel.isComplete(capturedCount: 6))
    }

    func test_straightMatchesFrontalNotTurned() {
        XCTAssertTrue(EnrolmentModel.matches(.straight, yaw: 0.02, pitch: 0.03, cameraIsFront: true))
        XCTAssertFalse(EnrolmentModel.matches(.straight, yaw: 0.5, pitch: 0.0, cameraIsFront: true))
    }

    func test_leftAndRightAreMutuallyExclusiveForATurn() {
        let l = EnrolmentModel.matches(.left, yaw: 0.4, pitch: 0.0, cameraIsFront: false)
        let r = EnrolmentModel.matches(.right, yaw: 0.4, pitch: 0.0, cameraIsFront: false)
        XCTAssertNotEqual(l, r)
    }

    func test_allSixPosesExist() {
        XCTAssertEqual(EnrolmentModel.allPoses.count, 6)
    }
}
