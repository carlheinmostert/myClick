import XCTest
@testable import MyClick

final class EnrolmentModelTests: XCTestCase {
    func test_isCompleteAtAllSlots() {
        XCTAssertFalse(EnrolmentModel.isComplete(filledCount: 5))
        XCTAssertTrue(EnrolmentModel.isComplete(filledCount: 6))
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

    /// The deepened three-quarter turn: a gentle turn that the OLD 0.22 threshold accepted must now be
    /// REJECTED, while a clearly stronger turn is accepted. Guards the deepen-left/right change.
    func test_deepenedTurnRejectsGentleTurnAcceptsThreeQuarter() {
        // For the front camera the `.left` slot needs yaw < -turn, so use negative raw yaw values.
        let gentle = -0.25   // magnitude above the old 0.22, below the new 0.32
        let strong = -0.40   // magnitude clearly past the new 0.32
        XCTAssertFalse(EnrolmentModel.matches(.left, yaw: gentle, pitch: 0.0, cameraIsFront: true),
                       "a gentle turn must no longer fill the left slot")
        XCTAssertTrue(EnrolmentModel.matches(.left, yaw: strong, pitch: 0.0, cameraIsFront: true),
                      "a three-quarter turn must fill the left slot")
    }

    func test_turnThresholdIsTheDeepenedValue() {
        XCTAssertEqual(EnrolmentModel.turnThreshold, 0.32, accuracy: 1e-9)
    }
}
