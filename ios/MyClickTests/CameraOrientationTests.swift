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
///
/// PREVIEW vs CAPTURE split (issue #287): the front camera's PREVIEW orientation stays MIRRORED (selfie
/// feel — `orientation(for:position:)`), but everything CAPTURED/STORED/EMBEDDED uses the TRUE, un-mirrored
/// `captureOrientation(for:position:)`. These tests pin BOTH contracts: the preview rows are unchanged from
/// the proven values, and the capture rows assert front == rear (the mirror stripped).
final class CameraOrientationTests: XCTestCase {

    // MARK: Preview orientation — UNCHANGED proven contract. Front stays MIRRORED. Do NOT change without device.

    func test_portrait_back_isRight() {
        XCTAssertEqual(CameraSession.orientation(for: .portrait, position: .back), .right)
    }

    func test_portrait_front_isLeftMirrored() {
        XCTAssertEqual(CameraSession.orientation(for: .portrait, position: .front), .leftMirrored)
    }

    // MARK: Landscape preview — device-tunable. The test documents intent; changing the table is deliberate.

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

    // MARK: Capture orientation — TRUE (un-mirrored), issue #287. Front == rear: the mirror is stripped.

    func test_capture_portrait_back_isRight() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .portrait, position: .back), .right)
    }

    func test_capture_portrait_front_isRight_unmirrored() {
        // The preview front-portrait value is .leftMirrored; the STORED frame strips the mirror to .right.
        XCTAssertEqual(CameraSession.captureOrientation(for: .portrait, position: .front), .right)
    }

    func test_capture_landscapeLeft_back_isUp() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeLeft, position: .back), .up)
    }

    func test_capture_landscapeLeft_front_isUp_unmirrored() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeLeft, position: .front), .up)
    }

    func test_capture_landscapeRight_back_isDown() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeRight, position: .back), .down)
    }

    func test_capture_landscapeRight_front_isDown_unmirrored() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeRight, position: .front), .down)
    }

    func test_capture_front_equals_rear_inEveryOrientation() {
        // The whole point of #287: the STORED orientation is identical for front and rear in every interface
        // orientation — no front-camera mirror survives into anything captured/embedded/saved.
        for io in [UIInterfaceOrientation.portrait, .landscapeLeft, .landscapeRight, .portraitUpsideDown] {
            XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .front),
                           CameraSession.captureOrientation(for: io, position: .back),
                           "capture orientation must be un-mirrored (front == rear) for \(io.rawValue)")
        }
    }

    // MARK: unmirrored() helper — the EXIF horizontal-mirror counterpart (NOT a naive enum-name strip).

    func test_unmirrored_horizontalMirrorPairs() {
        // A horizontal flip swaps the 90-degree rotation sense, so left/right cross over:
        XCTAssertEqual(CameraSession.unmirrored(.leftMirrored), .right)
        XCTAssertEqual(CameraSession.unmirrored(.rightMirrored), .left)
        // up/down are self-named under horizontal mirroring:
        XCTAssertEqual(CameraSession.unmirrored(.upMirrored), .up)
        XCTAssertEqual(CameraSession.unmirrored(.downMirrored), .down)
    }

    func test_unmirrored_leavesUnmirroredUntouched() {
        for o in [CGImagePropertyOrientation.up, .down, .left, .right] {
            XCTAssertEqual(CameraSession.unmirrored(o), o, "an already-un-mirrored value is unchanged")
        }
    }
}
