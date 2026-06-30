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

    // MARK: Landscape preview — LANDSCAPE-ADAPTIVE (Carl's decision). The preview now returns a TRUE
    // landscape value (the `.up`/`.down` family, width > height) so the live feed FILLS the screen upright
    // in landscape instead of being pillarboxed (the old map resolved both landscapes to the PORTRAIT
    // value `.right`, which kept the frame portrait-shaped and `scaledToFit` pillarboxed it). The two
    // physical landscapes are 180deg apart, so they take opposite values; front is the horizontal mirror
    // of rear (`.up`<->`.upMirrored`, `.down`<->`.downMirrored`). The exact landscapeLeft<->landscapeRight
    // assignment is the one device-verified binary (swap the pair if exactly one landscape is upside-down
    // on glass; the VALUE CLASS — `.up`/`.down`, not `.left`/`.right` — is what makes it fill, not tilt).

    func test_landscapeLeft_back_isDown() {
        XCTAssertEqual(CameraSession.orientation(for: .landscapeLeft, position: .back), .down)
    }

    func test_landscapeLeft_front_isDownMirrored() {
        XCTAssertEqual(CameraSession.orientation(for: .landscapeLeft, position: .front), .downMirrored)
    }

    func test_landscapeRight_back_isUp() {
        XCTAssertEqual(CameraSession.orientation(for: .landscapeRight, position: .back), .up)
    }

    func test_landscapeRight_front_isUpMirrored() {
        XCTAssertEqual(CameraSession.orientation(for: .landscapeRight, position: .front), .upMirrored)
    }

    // MARK: Capture orientation — TRUE (un-mirrored), issue #287. Front == rear: the mirror is stripped.

    func test_capture_portrait_back_isRight() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .portrait, position: .back), .right)
    }

    func test_capture_portrait_front_isRight_unmirrored() {
        // The preview front-portrait value is .leftMirrored; the STORED frame strips the mirror to .right.
        XCTAssertEqual(CameraSession.captureOrientation(for: .portrait, position: .front), .right)
    }

    // LANDSCAPE CAPTURE is DECOUPLED from the preview: capture is specified DIRECTLY with explicit
    // landscape-PRESERVING values (so a landscape photo saves WIDE, not 90deg-rotated into portrait):
    // .landscapeLeft -> `.down`, .landscapeRight -> `.up`. These are independent of the preview map, which
    // now returns true landscape values too but on its OWN (preview-facing) assignment. Front == rear
    // (capture is never mirrored, #287). These capture rows are UNCHANGED by the preview landscape fix.
    func test_capture_landscapeLeft_back_isDown() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeLeft, position: .back), .down)
    }

    func test_capture_landscapeLeft_front_isDown_unmirrored() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeLeft, position: .front), .down)
    }

    func test_capture_landscapeRight_back_isUp() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeRight, position: .back), .up)
    }

    func test_capture_landscapeRight_front_isUp_unmirrored() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeRight, position: .front), .up)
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
    // The window scene's `UIWindowScene.interfaceOrientation` can LAG the physical turn, so capture and the
    // live preview read the PHYSICAL device orientation and map it here. The device<->interface landscape
    // CROSS-OVER is the load-bearing part: getting it backwards flips a landscape capture 180deg
    // (upside-down). These pin the canonical inversion (the exact inverse of Apple's pre-deprecation
    // `UIInterfaceOrientation(deviceOrientation:)`).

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
        // faceUp/faceDown/unknown carry no meaningful capture upright; portraitUpsideDown is not in
        // UISupportedInterfaceOrientations (Portrait + LandscapeLeft + LandscapeRight). All return nil so
        // the caller keeps the window-scene fallback rather than honouring an undefined turn.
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

    func test_capture_held_landscapeLeft_back_isUp() {
        // Device landscapeLeft -> interface landscapeRight -> capture .up (decoupled landscape-preserving value).
        let io = CameraSession.interfaceOrientation(forDevice: .landscapeLeft)!
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .back), .up)
    }

    func test_capture_held_landscapeRight_back_isDown() {
        // Device landscapeRight -> interface landscapeLeft -> capture .down (decoupled landscape-preserving value).
        let io = CameraSession.interfaceOrientation(forDevice: .landscapeRight)!
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .back), .down)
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
    // #167 carried the PHYSICAL device orientation through to the SAVED still, and the live viewfinder
    // routes the preview through the SAME device->interface map the save path uses
    // (`liveInterfaceOrientation()` -> `orientation(for:)`). With the LANDSCAPE-ADAPTIVE preview the rear
    // preview now lands on a true landscape value in landscape (so it fills the screen upright), composed
    // through the device<->interface inversion. These pin the full held chain. The preview keeps the
    // front-camera selfie mirror (#287); the REAR preview is un-mirrored.

    func test_preview_held_portrait_back_isRight() {
        let io = CameraSession.interfaceOrientation(forDevice: .portrait)!
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back), .right)
    }

    func test_preview_held_landscapeLeft_back_isUp() {
        // Device landscapeLeft -> interface landscapeRight -> preview .up (landscape-adaptive: a true
        // landscape value so the live feed fills the screen upright). The landscapeLeft<->Right preview
        // assignment is the one device-verified binary.
        let io = CameraSession.interfaceOrientation(forDevice: .landscapeLeft)!
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back), .up)
    }

    func test_preview_held_landscapeRight_back_isDown() {
        // Device landscapeRight -> interface landscapeLeft -> preview .down (landscape-adaptive).
        let io = CameraSession.interfaceOrientation(forDevice: .landscapeRight)!
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back), .down)
    }

    func test_preview_rear_matchesCapture_inPortrait() {
        // In PORTRAIT the video-data buffer and the captured JPEG share a baseline, so the rear viewfinder
        // shows exactly what gets saved (no mirror on the rear lane). This is the proven #287 portrait value.
        let io = CameraSession.interfaceOrientation(forDevice: .portrait)!
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back),
                       CameraSession.captureOrientation(for: io, position: .back),
                       "rear preview must match rear capture in portrait")
    }

    func test_preview_rear_isLandscapeValue_inLandscape() {
        // LANDSCAPE-ADAPTIVE: in LANDSCAPE the rear preview is now a true landscape-PRESERVING value
        // (`.up`/`.down`, width > height) so the live feed FILLS the screen upright — it is no longer the
        // portrait `.right` that pillarboxed it. The capture lane is still independently specified (also
        // landscape-preserving), and for the REAR lane the two now coincide (capture is never mirrored, and
        // the preview rear is un-mirrored), which is the natural consequence of both being upright-in-
        // landscape — NOT a re-coupling: each is still computed on its own. Pin both: preview is a landscape
        // value AND equals the rear capture value.
        for device in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
            let io = CameraSession.interfaceOrientation(forDevice: device)!
            let preview = CameraSession.orientation(for: io, position: .back)
            XCTAssertTrue(preview == .up || preview == .down,
                          "rear preview must be a landscape-preserving value in landscape for device \(device.rawValue)")
            XCTAssertEqual(preview, CameraSession.captureOrientation(for: io, position: .back),
                           "rear preview must match rear capture in landscape for device \(device.rawValue)")
        }
    }

    func test_preview_front_isMirroredCounterpartOfCapture_inPortrait() {
        // The front lane keeps the selfie mirror in the PREVIEW only; stripping that mirror lands back on the
        // (un-mirrored) capture value in portrait, proving the front split is a pure horizontal flip there.
        let io = CameraSession.interfaceOrientation(forDevice: .portrait)!
        let preview = CameraSession.orientation(for: io, position: .front)
        XCTAssertEqual(CameraSession.unmirrored(preview),
                       CameraSession.captureOrientation(for: io, position: .front),
                       "front preview un-mirrored must equal front capture in portrait")
    }

    func test_preview_front_isMirroredCounterpartOfCapture_inLandscape() {
        // LANDSCAPE-ADAPTIVE (front lane): in LANDSCAPE the front preview is a MIRRORED landscape value
        // (`.upMirrored`/`.downMirrored`, the selfie mirror kept for preview, #287). Stripping that mirror
        // lands back on the front capture value (the un-mirrored `.up`/`.down`), exactly as it does in
        // portrait — proving the front split is a pure horizontal flip of the upright landscape value, and
        // that front capture still equals rear capture (capture is never mirrored, #287).
        for device in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
            let io = CameraSession.interfaceOrientation(forDevice: device)!
            let preview = CameraSession.orientation(for: io, position: .front)
            XCTAssertTrue(preview == .upMirrored || preview == .downMirrored,
                          "front preview must be a mirrored landscape value in landscape for device \(device.rawValue)")
            XCTAssertEqual(CameraSession.unmirrored(preview),
                           CameraSession.captureOrientation(for: io, position: .front),
                           "front preview un-mirrored must equal front capture in landscape for device \(device.rawValue)")
            XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .front),
                           CameraSession.captureOrientation(for: io, position: .back),
                           "front capture must equal rear capture (un-mirrored) in landscape for device \(device.rawValue)")
        }
    }

    // MARK: rotated180() helper — the half-turn used by the landscape capture correction.

    func test_rotated180_halfTurnPairs() {
        XCTAssertEqual(CameraSession.rotated180(.up), .down)
        XCTAssertEqual(CameraSession.rotated180(.down), .up)
        XCTAssertEqual(CameraSession.rotated180(.left), .right)
        XCTAssertEqual(CameraSession.rotated180(.right), .left)
        XCTAssertEqual(CameraSession.rotated180(.upMirrored), .downMirrored)
        XCTAssertEqual(CameraSession.rotated180(.downMirrored), .upMirrored)
        XCTAssertEqual(CameraSession.rotated180(.leftMirrored), .rightMirrored)
        XCTAssertEqual(CameraSession.rotated180(.rightMirrored), .leftMirrored)
    }

    func test_rotated180_isItsOwnInverse() {
        for o in [CGImagePropertyOrientation.up, .down, .left, .right,
                  .upMirrored, .downMirrored, .leftMirrored, .rightMirrored] {
            XCTAssertEqual(CameraSession.rotated180(CameraSession.rotated180(o)), o,
                           "a half-turn applied twice is the identity for \(o.rawValue)")
        }
    }
}
