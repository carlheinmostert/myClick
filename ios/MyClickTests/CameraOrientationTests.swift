import XCTest
import AVFoundation
import ImageIO
import UIKit
@testable import MyClick

/// Regression guard for the build 48 portrait bug: the camera sourced its upright orientation from
/// `RotationCoordinator.videoRotationAngleForHorizonLevelCapture` under the assumption portrait ==
/// 90deg. On device that angle differed, so portrait mapped to identity (.up/.upMirrored) and the
/// image came out rotated 90deg. These tests PIN the portrait contract so it can never regress
/// silently again, and document the device-tunable landscape rows.
final class CameraOrientationTests: XCTestCase {

    // MARK: Portrait — the proven contract. Do NOT change without verifying on device.

    func test_portrait_back_isRight() {
        XCTAssertEqual(CameraSession.orientation(for: .portrait, position: .back), .right)
    }

    func test_portrait_front_isLeftMirrored() {
        XCTAssertEqual(CameraSession.orientation(for: .portrait, position: .front), .leftMirrored)
    }

    // MARK: Landscape — device-tunable. The test documents intent; changing the table is deliberate.

    func test_landscapeLeft_back_isUp() {
        XCTAssertEqual(CameraSession.orientation(for: .landscapeLeft, position: .back), .up)
    }

    func test_landscapeLeft_front_isUpMirrored() {
        XCTAssertEqual(CameraSession.orientation(for: .landscapeLeft, position: .front), .upMirrored)
    }

    func test_landscapeRight_back_isDown() {
        XCTAssertEqual(CameraSession.orientation(for: .landscapeRight, position: .back), .down)
    }

    func test_landscapeRight_front_isDownMirrored() {
        XCTAssertEqual(CameraSession.orientation(for: .landscapeRight, position: .front), .downMirrored)
    }
}
