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

    func test_landscapeLeft_front_isUpMirrored() {
        // Front-landscape fix: the front returns were 180deg off. landscapeLeft front -> .upMirrored
        // (mirror of the device-confirmed front CAPTURE); the rear value is unchanged.
        XCTAssertEqual(CameraSession.orientation(for: .landscapeLeft, position: .front), .upMirrored)
    }

    func test_landscapeRight_back_isUp() {
        XCTAssertEqual(CameraSession.orientation(for: .landscapeRight, position: .back), .up)
    }

    func test_landscapeRight_front_isDownMirrored() {
        // Front-landscape fix: landscapeRight front -> .downMirrored (mirror of the front CAPTURE).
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

    // LANDSCAPE CAPTURE is DECOUPLED from the preview: capture is specified DIRECTLY with explicit
    // landscape-PRESERVING values (so a landscape photo saves WIDE, not 90deg-rotated into portrait).
    // REAR: .landscapeLeft -> `.down`, .landscapeRight -> `.up`. FRONT: the TrueDepth sensor sits a half-turn
    // (180deg) from the rear sensor, so the upright value for the front camera is `rotated180` of the rear
    // value — .landscapeLeft/front -> `.up`, .landscapeRight/front -> `.down` (the selfie-upside-down fix).
    // Capture stays UN-mirrored (no `.*Mirrored`) so the matcher crop is never trained on a flipped face (#287).
    // In LANDSCAPE front != rear (that half-turn IS the fix); they coincide only in portrait.
    func test_capture_landscapeLeft_back_isDown() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeLeft, position: .back), .down)
    }

    func test_capture_landscapeLeft_front_isUp_unmirrored() {
        // Front sits 180deg from rear: rotated180(.down) == .up. (Was .down before the selfie-landscape fix.)
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeLeft, position: .front), .up)
    }

    func test_capture_landscapeRight_back_isUp() {
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeRight, position: .back), .up)
    }

    func test_capture_landscapeRight_front_isDown_unmirrored() {
        // Front sits 180deg from rear: rotated180(.up) == .down. (Was .up before the selfie-landscape fix.)
        XCTAssertEqual(CameraSession.captureOrientation(for: .landscapeRight, position: .front), .down)
    }

    func test_capture_front_equals_rear_inPortraitOrientations() {
        // PORTRAIT contract (#287): the STORED orientation is identical for front and rear — no front-camera
        // mirror survives into anything captured/embedded/saved. This pins the portrait + upside-down rows
        // ONLY. In LANDSCAPE front is deliberately `rotated180` of rear (the TrueDepth sensor is mounted a
        // half-turn from the rear), so front != rear there — that is the selfie-landscape fix, asserted
        // separately in the landscape capture rows above. Both stay UN-mirrored in every orientation.
        for io in [UIInterfaceOrientation.portrait, .portraitUpsideDown] {
            XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .front),
                           CameraSession.captureOrientation(for: io, position: .back),
                           "capture orientation must be un-mirrored (front == rear) in portrait for \(io.rawValue)")
        }
    }

    func test_capture_front_isHalfTurnOfRear_inLandscape() {
        // The selfie-landscape fix in one line: front capture is exactly rotated180 of rear capture in BOTH
        // landscapes (TrueDepth mounted 180deg from the rear sensor). Robust either way — if the rear pair is
        // ever swapped on device, the front follows automatically. Both values stay un-mirrored.
        for io in [UIInterfaceOrientation.landscapeLeft, .landscapeRight] {
            let rear = CameraSession.captureOrientation(for: io, position: .back)
            let front = CameraSession.captureOrientation(for: io, position: .front)
            XCTAssertEqual(front, CameraSession.rotated180(rear),
                           "front capture must be a half-turn of rear capture in landscape for \(io.rawValue)")
            XCTAssertNotEqual(front, rear,
                              "front must NOT equal rear in landscape (that half-turn is the selfie fix) for \(io.rawValue)")
        }
    }

    // MARK: The PREMISE the Live Photo poster's handedness rests on

    /// THE CAPTURE LANE IS NEVER MIRRORED — for either lens, in every orientation.
    ///
    /// THIS IS THE TRIPWIRE FOR THE LIVE PHOTO POSTER. The Live Photo's key still is the
    /// `AVCapturePhotoOutput` frame, which `CameraSession.photoOutput(_:didFinishProcessingPhoto:)` stamps with
    /// `captureUprightOrientation()`; the paired movie is written with `recordingTransform(for:)` fed from the
    /// SAME call. Both therefore resolve through `captureOrientation(for:position:)`, and because that function
    /// never returns a `...Mirrored` value the poster and the playback share a handedness AT SOURCE — which is
    /// exactly why `ViewfinderModel` seals the still with no flip (`captureLivePhoto`).
    ///
    /// Make this function mirror for the front camera and that seal silently becomes wrong: the poster's blur,
    /// mapped from the movie's timeline with no mirror term, lands on the wrong half of every face while still
    /// looking plausible. That is the failure this test exists to catch, one edit earlier than the pixels.
    func test_captureOrientation_isNeverMirrored_eitherLens_everyOrientation() {
        for io in [UIInterfaceOrientation.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight] {
            for position in [AVCaptureDevice.Position.front, .back] {
                let captured = CameraSession.captureOrientation(for: io, position: position)
                XCTAssertEqual(CameraSession.unmirrored(captured), captured,
                               "the capture lane must never be mirrored (\(position.rawValue), \(io.rawValue)) — the Live Photo poster is sealed with no flip on exactly this guarantee")
            }
        }
    }

    /// CAPTURE IS EXACTLY THE PREVIEW WITH THE MIRROR STRIPPED — no rotation difference hiding underneath.
    ///
    /// THIS PASSES TODAY. It is not a red test and it does not describe a live bug; it pins a RELATIONSHIP the
    /// rest of the file leaves implicit. Both sides are already pinned SEPARATELY above (the preview rows and
    /// the capture rows), which means the pair could drift apart in a future edit — someone re-tunes a landscape
    /// preview row on device, both files' own tests still pass, and nothing notices that preview and capture no
    /// longer differ by a pure horizontal flip.
    ///
    /// It no longer underwrites the Live Photo poster (the still stopped being a preview frame — see the test
    /// above), but it still underwrites every other place the two lanes are reasoned about together, including
    /// the enrolment crop's un-mirror. Keep it: the day preview and capture differ by a rotation as well as a
    /// mirror is a day someone wants to know about.
    func test_capture_isPreviewWithTheMirrorStripped_front_everyOrientation() {
        for io in [UIInterfaceOrientation.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight] {
            XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .front),
                           CameraSession.unmirrored(CameraSession.orientation(for: io, position: .front)),
                           "front capture must be the front preview with only the mirror removed, for \(io.rawValue)")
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

    func test_capture_held_front_equalsRear_inPortrait() {
        // PORTRAIT only: front == rear (un-mirrored, #287). In landscape the held front capture is a half-turn
        // of rear (TrueDepth mounted 180deg from the rear sensor) — the selfie-landscape fix — asserted next.
        let io = CameraSession.interfaceOrientation(forDevice: .portrait)!
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .front),
                       CameraSession.captureOrientation(for: io, position: .back),
                       "held portrait capture must be un-mirrored (front == rear)")
    }

    func test_capture_held_front_isHalfTurnOfRear_inLandscape() {
        // Composed through the device->interface inversion: the held front capture is rotated180 of the held
        // rear capture in both landscapes, and un-mirrored throughout (#287). This is the held-phone chain of
        // the selfie-landscape fix.
        for device in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
            let io = CameraSession.interfaceOrientation(forDevice: device)!
            let rear = CameraSession.captureOrientation(for: io, position: .back)
            let front = CameraSession.captureOrientation(for: io, position: .front)
            XCTAssertEqual(front, CameraSession.rotated180(rear),
                           "held front capture must be a half-turn of rear in landscape for device \(device.rawValue)")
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

    func test_preview_front_isMirroredCounterpartOfFrontCapture_inLandscape() {
        // LANDSCAPE-ADAPTIVE (front lane), front-landscape fix: the front PREVIEW is a MIRRORED landscape value
        // (`.upMirrored`/`.downMirrored`, the selfie mirror kept for preview, #287). The front-landscape preview
        // returns were 180deg off (selfie preview upside-down in landscape); the fix makes the preview the pure
        // horizontal MIRROR of the device-confirmed FRONT capture — exactly the same relationship that already
        // holds in portrait. So stripping the mirror lands on the FRONT capture value, NOT the rear value.
        for device in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
            let io = CameraSession.interfaceOrientation(forDevice: device)!
            let preview = CameraSession.orientation(for: io, position: .front)
            XCTAssertTrue(preview == .upMirrored || preview == .downMirrored,
                          "front preview must be a mirrored landscape value in landscape for device \(device.rawValue)")
            XCTAssertEqual(CameraSession.unmirrored(preview),
                           CameraSession.captureOrientation(for: io, position: .front),
                           "front preview un-mirrored must equal FRONT capture in landscape for device \(device.rawValue)")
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
