// MyClickTests/OrientationHoldDuringRecordingTests.swift
import XCTest
import UIKit
@testable import MyClick

/// A37 — "rotation is held while recording", pinned at the two places it is actually decided.
///
/// WHAT THIS SUITE EXISTS TO CATCH. Build 2358 shipped a version of this feature that froze
/// `ViewfinderModel.physicalOrientation` — the shutter's physical-bottom ANCHOR — and left
/// `OrientationGate.mask` alone. The chrome therefore kept rotating (iOS was still being told every
/// orientation was allowed), while the shutter cluster stayed pinned to the portrait edge inside a
/// landscape layout: worse than doing nothing. The notice could not fire either, because it compared two
/// interface-derived readings, and under a pinned interface those are equal by construction.
///
/// So the two assertions that matter here are structural, not cosmetic:
///   1. While a clip is rolling on the camera surface, the composed MASK is strictly narrower than the
///      camera's own `.allButUpsideDown`. A fix that does not narrow the mask fails this suite.
///   2. The notice's trigger is a RAW DEVICE reading, and it fires when that device reading disagrees with
///      the orientation the clip started in.
final class OrientationHoldDuringRecordingTests: XCTestCase {

    // MARK: - The pure one-orientation map

    /// `ViewfinderPhysicalOrientation` is interface-true, so no device<->interface inversion belongs here.
    /// An inversion sneaking in would pin a landscape recording to the OPPOSITE landscape and make iOS snap
    /// the chrome 180deg at the shutter — the loudest possible version of this bug.
    func test_maskForOrientation_isTheStraightInterfaceTrueMap() {
        XCTAssertEqual(OrientationGate.mask(for: .portrait), .portrait)
        XCTAssertEqual(OrientationGate.mask(for: .landscapeLeft), .landscapeLeft)
        XCTAssertEqual(OrientationGate.mask(for: .landscapeRight), .landscapeRight)
    }

    func test_maskForOrientation_isAlwaysASingleOrientation() {
        // A "hold" that still permits two orientations is not a hold. Each mask must contain exactly one
        // bit, so there is nothing for iOS to rotate into.
        for orientation: ViewfinderPhysicalOrientation in [.portrait, .landscapeLeft, .landscapeRight] {
            let mask = OrientationGate.mask(for: orientation)
            XCTAssertEqual(mask.rawValue.nonzeroBitCount, 1,
                           "\(orientation) must pin exactly one interface orientation, got \(mask.rawValue)")
        }
    }

    // MARK: - The composition (camera surface x rolling recording)

    func test_camera_notRecording_keepsTheFullCameraSet() {
        XCTAssertEqual(OrientationGate.mask(isCameraSurface: true, heldRecordingOrientation: nil),
                       .allButUpsideDown)
    }

    func test_nonCameraSurface_isPortraitLocked_recordingOrNot() {
        XCTAssertEqual(OrientationGate.mask(isCameraSurface: false, heldRecordingOrientation: nil), .portrait)
        // Leaving the camera mid-recording hands orientation back to the surface: the Light Table and Stream
        // are portrait reading surfaces whether or not a clip is still rolling behind them.
        XCTAssertEqual(OrientationGate.mask(isCameraSurface: false, heldRecordingOrientation: .landscapeLeft),
                       .portrait)
    }

    /// THE REGRESSION GUARD FOR BUILD 2358. The mask — the only thing iOS reads — must actually change when
    /// a clip starts. This is the assertion that commit failed: it left the mask at `.allButUpsideDown` for
    /// the whole recording, so the scene rotated exactly as before.
    func test_recordingOnCamera_narrowsTheMaskBelowTheFullCameraSet() {
        for orientation: ViewfinderPhysicalOrientation in [.portrait, .landscapeLeft, .landscapeRight] {
            let mask = OrientationGate.mask(isCameraSurface: true, heldRecordingOrientation: orientation)
            XCTAssertNotEqual(mask, .allButUpsideDown,
                              "a clip started in \(orientation) must not leave every orientation permitted")
            XCTAssertEqual(mask, OrientationGate.mask(for: orientation),
                           "the hold must pin the orientation the clip STARTED in, not some other one")
        }
    }

    /// A clip started in landscape must not be snapped upright at the shutter — the hold pins the orientation
    /// the photographer is already in, whatever it is.
    func test_recordingStartedInLandscape_holdsLandscape_notPortrait() {
        XCTAssertEqual(OrientationGate.mask(isCameraSurface: true, heldRecordingOrientation: .landscapeRight),
                       .landscapeRight)
        XCTAssertNotEqual(OrientationGate.mask(isCameraSurface: true, heldRecordingOrientation: .landscapeRight),
                          .portrait)
    }

    /// The shell snaps the geometry whenever the composed mask is narrower than the camera's full set, and
    /// only issues `setNeedsUpdate…` when it widens. Pin that condition against the composition so the two
    /// cannot drift apart: every held state must be a snapping state.
    func test_everyHeldStateIsANarrowingAndThereforeSnaps() {
        for orientation: ViewfinderPhysicalOrientation in [.portrait, .landscapeLeft, .landscapeRight] {
            XCTAssertNotEqual(OrientationGate.mask(isCameraSurface: true, heldRecordingOrientation: orientation),
                              .allButUpsideDown)
        }
        // ...and releasing the hold on the camera is the widening case, which must NOT snap.
        XCTAssertEqual(OrientationGate.mask(isCameraSurface: true, heldRecordingOrientation: nil),
                       .allButUpsideDown)
    }

    /// The mask is DERIVED, never restored from a stash. Ending a clip is "recompute from the live surface",
    /// so the same release lands on different masks depending on where the user now is.
    func test_releasingTheHoldRecomputesFromTheSurface_ratherThanRestoringLandscape() {
        XCTAssertEqual(OrientationGate.mask(isCameraSurface: true, heldRecordingOrientation: nil),
                       .allButUpsideDown)
        XCTAssertEqual(OrientationGate.mask(isCameraSurface: false, heldRecordingOrientation: nil),
                       .portrait)
    }

    /// THE SHUTTER-CLUSTER EDGE, which is the half of build 2358 that ended up visibly wrong.
    ///
    /// `ViewfinderView.physicalBottomEdge` glues the shutter cluster to the edge implied by
    /// `model.physicalOrientation`. During a hold that value is frozen — `refreshPhysicalOrientation` returns
    /// early — at exactly the orientation `recordingOrientation` was seeded from, which is the same value the
    /// mask pins the interface to. So anchor and layout are frozen at the SAME orientation and cannot
    /// disagree. 2358 froze the anchor without pinning the interface, so a landscape turn left the cluster on
    /// the portrait edge of a landscape layout. This pins the invariant that made that impossible.
    func test_pinnedMaskMatchesTheOrientationTheShutterAnchorIsFrozenAt() {
        for frozenAnchor: ViewfinderPhysicalOrientation in [.portrait, .landscapeLeft, .landscapeRight] {
            XCTAssertEqual(OrientationGate.mask(isCameraSurface: true,
                                                heldRecordingOrientation: frozenAnchor),
                           OrientationGate.mask(for: frozenAnchor),
                           "the interface must be pinned to the same orientation the shutter anchor holds")
        }
    }

    // MARK: - The notice's trigger

    func test_notice_firesWhenTheDeviceTurnsAwayFromTheClipsOrientation() {
        // Device landscapeLeft maps to interface landscapeRight (the UIKit inversion), which disagrees with a
        // clip started in portrait — so the user turned the phone and we refused. Say so.
        XCTAssertTrue(ViewfinderModel.rotationHeldNoticeShouldFire(rawDevice: .landscapeLeft, held: .portrait))
        XCTAssertTrue(ViewfinderModel.rotationHeldNoticeShouldFire(rawDevice: .landscapeRight, held: .portrait))
        XCTAssertTrue(ViewfinderModel.rotationHeldNoticeShouldFire(rawDevice: .portrait, held: .landscapeLeft))
    }

    /// THE OTHER HALF OF THE 2358 LESSON. The trigger must be device-driven; a notice keyed off the interface
    /// is unreachable under a pinned interface. Concretely: the device reads landscape while the held (and
    /// therefore displayed) orientation is portrait — a state that exists ONLY because the interface is
    /// pinned, and exactly the state the notice must speak in.
    func test_notice_firesEvenThoughTheInterfaceCannotHaveMoved() {
        let held: ViewfinderPhysicalOrientation = .portrait
        let deviceNowLandscape = UIDeviceOrientation.landscapeLeft
        XCTAssertNotNil(ViewfinderModel.physicalOrientation(for: deviceNowLandscape),
                        "the raw device must still resolve while the interface is pinned")
        XCTAssertTrue(ViewfinderModel.rotationHeldNoticeShouldFire(rawDevice: deviceNowLandscape, held: held))
    }

    func test_notice_staysQuietWhenTheDeviceStillMatchesTheClip() {
        XCTAssertFalse(ViewfinderModel.rotationHeldNoticeShouldFire(rawDevice: .portrait, held: .portrait))
        // Device landscapeLeft == interface landscapeRight, so this is the MATCHING case, not a turn.
        XCTAssertFalse(ViewfinderModel.rotationHeldNoticeShouldFire(rawDevice: .landscapeLeft,
                                                                   held: .landscapeRight))
    }

    /// Laying the phone flat is not "the user turned it and we refused", so it earns no explanation. This also
    /// keeps the notice off the periodic refreshes that pass through the same branch.
    func test_notice_staysQuietOnFlatAndUnknownAndUpsideDown() {
        for raw: UIDeviceOrientation in [.faceUp, .faceDown, .unknown, .portraitUpsideDown] {
            XCTAssertFalse(ViewfinderModel.rotationHeldNoticeShouldFire(rawDevice: raw, held: .portrait),
                           "\(raw.rawValue) carries no meaningful turn and must not raise the notice")
        }
    }

    func test_notice_staysQuietWhenNothingIsHeld() {
        // Not recording (or recording a Live Photo, which is never held): there is no hold to explain.
        XCTAssertFalse(ViewfinderModel.rotationHeldNoticeShouldFire(rawDevice: .landscapeLeft, held: nil))
    }

    // MARK: - Live Photos are deliberately not held

    /// The pin is gated to Video because the recording HUD — the only place the held-rotation line can appear —
    /// is Video-only. Pinning the interface for a ~1.5 s Live capture with nothing on screen saying why is the
    /// silent fallback this project forbids, so the two flags must stay in step.
    func test_onlyVideoCarriesTheRecordingHUD_whichIsWhatGatesTheHold() {
        XCTAssertTrue(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "video"))
        XCTAssertFalse(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "live"))
        XCTAssertFalse(CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: "photo"))
    }

    @MainActor
    func test_freshModel_holdsNothing() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        let model = ViewfinderModel(store: RosterStore(fileURL: url))
        XCTAssertNil(model.recordingOrientation, "nothing is held before a clip starts")
        XCTAssertFalse(model.rotationHeldDuringRecording)
    }
}
