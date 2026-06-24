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

    // MARK: Device -> interface orientation mapping (issue #167 — landscape saved as portrait).
    //
    // The app is portrait-LOCKED, so `UIWindowScene.interfaceOrientation` is frozen at .portrait and
    // can never tell capture that the phone is held in landscape. Capture must instead read the PHYSICAL
    // device orientation and map it here. The device<->interface landscape CROSS-OVER is the load-bearing
    // part: getting it backwards flips a landscape capture 180deg (upside-down). These pin the canonical
    // inversion (the exact inverse of Apple's pre-deprecation `UIInterfaceOrientation(deviceOrientation:)`).

    func test_deviceToInterface_portrait_isPortrait() {
        XCTAssertEqual(CameraSession.interfaceOrientation(forDevice: .portrait), .portrait)
    }

    func test_deviceToInterface_landscapeLeft_crossesTo_interfaceLandscapeRight() {
        // Device left-edge-down (UIDeviceOrientation.landscapeLeft) == UI landscapeRight. The cross-over
        // is deliberate; a same-named mapping would store every landscape capture upside-down.
        XCTAssertEqual(CameraSession.interfaceOrientation(forDevice: .landscapeLeft), .landscapeRight)
    }

    func test_deviceToInterface_landscapeRight_crossesTo_interfaceLandscapeLeft() {
        XCTAssertEqual(CameraSession.interfaceOrientation(forDevice: .landscapeRight), .landscapeLeft)
    }

    func test_deviceToInterface_flatAndUnknown_returnNilSoCallerFallsBack() {
        // faceUp/faceDown/unknown carry no meaningful capture upright; portraitUpsideDown is not an
        // allowed UI orientation under the lock. All return nil so the caller keeps the window-scene
        // fallback (portrait) rather than honouring an undefined turn.
        for d in [UIDeviceOrientation.faceUp, .faceDown, .unknown, .portraitUpsideDown] {
            XCTAssertNil(CameraSession.interfaceOrientation(forDevice: d),
                         "device orientation \(d.rawValue) must fall back, not map to an interface orientation")
        }
    }

    // MARK: End-to-end capture orientation for each held position (issue #167).
    //
    // Composing the device->interface map with the (device-tuned) capture table is what actually lands a
    // landscape photo upright. These assert the full chain a held phone runs, so a regression in EITHER
    // the mapping or the table is caught. Front == rear (capture is un-mirrored, issue #287) throughout.

    func test_capture_held_portrait_back_isRight() {
        let io = CameraSession.interfaceOrientation(forDevice: .portrait)!
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .back), .right)
    }

    func test_capture_held_landscapeLeft_back_isDown() {
        // Device landscapeLeft -> interface landscapeRight -> capture .down.
        let io = CameraSession.interfaceOrientation(forDevice: .landscapeLeft)!
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .back), .down)
    }

    func test_capture_held_landscapeRight_back_isUp() {
        // Device landscapeRight -> interface landscapeLeft -> capture .up.
        let io = CameraSession.interfaceOrientation(forDevice: .landscapeRight)!
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .back), .up)
    }

    func test_capture_held_front_equalsRear_inEveryHeldOrientation() {
        for device in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight] {
            let io = CameraSession.interfaceOrientation(forDevice: device)!
            XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .front),
                           CameraSession.captureOrientation(for: io, position: .back),
                           "held capture must be un-mirrored (front == rear) for device \(device.rawValue)")
        }
    }

    // MARK: End-to-end LIVE-PREVIEW orientation for each held position (issue #167 — live-preview arm).
    //
    // #167 carried the PHYSICAL device orientation through to the SAVED still, but the live viewfinder
    // kept rendering from the frozen-portrait interface orientation, so a frame held in landscape showed
    // rotated 90deg while the saved output was correct. The fix routes the preview through the SAME
    // device->interface map the save path uses (`liveInterfaceOrientation()` -> `orientation(for:)`).
    // These pin that the preview lane composes the same map, so the preview can never again disagree with
    // the device the save path already honours. The preview keeps the front-camera selfie mirror (#287);
    // the REAR preview is un-mirrored and therefore byte-identical to the rear capture orientation.

    func test_preview_held_portrait_back_isRight() {
        let io = CameraSession.interfaceOrientation(forDevice: .portrait)!
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back), .right)
    }

    func test_preview_held_landscapeLeft_back_isDown() {
        // Device landscapeLeft -> interface landscapeRight -> preview .down (matches the rear capture).
        let io = CameraSession.interfaceOrientation(forDevice: .landscapeLeft)!
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back), .down)
    }

    func test_preview_held_landscapeRight_back_isUp() {
        let io = CameraSession.interfaceOrientation(forDevice: .landscapeRight)!
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back), .up)
    }

    func test_preview_rear_matchesCapture_inEveryHeldOrientation() {
        // The invariant the live-preview fix exists to guarantee: for the REAR camera the viewfinder shows
        // exactly what gets saved. Both lanes resolve the same device orientation; the rear lane has no
        // mirror, so preview == capture in every held orientation.
        for device in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight] {
            let io = CameraSession.interfaceOrientation(forDevice: device)!
            XCTAssertEqual(CameraSession.orientation(for: io, position: .back),
                           CameraSession.captureOrientation(for: io, position: .back),
                           "rear preview must match rear capture for device \(device.rawValue)")
        }
    }

    func test_preview_front_isMirroredCounterpartOfCapture_inEveryHeldOrientation() {
        // The front lane keeps the selfie mirror in the PREVIEW only; stripping that mirror must land back
        // on the (un-mirrored) capture value, proving the preview/capture split is a pure horizontal flip
        // and never an extra rotation.
        for device in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight] {
            let io = CameraSession.interfaceOrientation(forDevice: device)!
            let preview = CameraSession.orientation(for: io, position: .front)
            XCTAssertEqual(CameraSession.unmirrored(preview),
                           CameraSession.captureOrientation(for: io, position: .front),
                           "front preview un-mirrored must equal front capture for device \(device.rawValue)")
        }
    }
}
