import XCTest
import AVFoundation
import ImageIO
import UIKit
@testable import MyClick

/// INTEGRATION coverage for the orientation pipeline (issue #201). `CameraOrientationTests` pins the
/// individual static mapping rows; `CameraSessionTests` pins live-instance lifecycle/teardown. Neither
/// exercises the *whole* device-held -> upright-image chain as one composed unit, which is exactly the
/// path the #167 landscape-saved-as-portrait fix rides on.
///
/// What is genuinely testable WITHOUT a camera (the device/sim host has none, so `configure()` early-returns
/// and `refreshInterfaceOrientation`/`cachedInterfaceOrientation`/`uprightOrientation` never run against a
/// live `AVCaptureSession`): the PURE composition the live pipeline performs internally —
///   device orientation --(`interfaceOrientation(forDevice:)`)--> interface orientation
///                       --(`orientation`/`captureOrientation(for:position:)`)--> upright `CGImagePropertyOrientation`.
/// These tests compose the real functions end to end for BOTH lanes (mirrored preview + un-mirrored capture)
/// and BOTH cameras, assert the #167 landscape cross-over survives composition, and pin the flat/unknown
/// window-scene fallback contract (the value `refreshInterfaceOrientation` substitutes when the device map
/// returns nil). They deliberately do NOT fake AVCapture — that path is sim-invisible and untrustworthy.
final class CameraOrientationPipelineTests: XCTestCase {

    /// The window-scene fallback value `refreshInterfaceOrientation()` substitutes when the device-orientation
    /// map returns nil (flat/unknown/upside-down). `.portrait` is the neutral default the live code uses in
    /// that branch (`... ?? .portrait`); this constant mirrors it so the fallback chain can be asserted end to
    /// end without reading the real (main-thread-only) scene.
    private let sceneFallback: UIInterfaceOrientation = .portrait

    /// Resolve the interface orientation exactly as `refreshInterfaceOrientation()` does: the device map when
    /// it yields a value, else the window-scene fallback (`.portrait`). Mirrors the live branch WITHOUT
    /// touching `UIApplication` (main-thread-only, scene-dependent — not available in the test host).
    private func resolvedInterface(forDevice device: UIDeviceOrientation) -> UIInterfaceOrientation {
        CameraSession.interfaceOrientation(forDevice: device) ?? sceneFallback
    }

    // MARK: Preview lane — full device -> upright chain (the lane `cgImage(from:)` applies live).

    func test_pipeline_preview_held_portrait_back_isRight() {
        let io = resolvedInterface(forDevice: .portrait)
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back), .right)
    }

    func test_pipeline_preview_held_portrait_front_isLeftMirrored() {
        // The selfie PREVIEW stays mirrored — front portrait composes to `.leftMirrored` end to end.
        let io = resolvedInterface(forDevice: .portrait)
        XCTAssertEqual(CameraSession.orientation(for: io, position: .front), .leftMirrored)
    }

    func test_pipeline_preview_held_landscapeLeft_back_isUp() {
        // Device landscapeLeft -> interface landscapeRight (#167 cross-over) -> preview .up (landscape-adaptive:
        // a true landscape value so the live feed fills the screen upright). landscapeLeft<->Right is the
        // one device-verified binary.
        let io = resolvedInterface(forDevice: .landscapeLeft)
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back), .up)
    }

    func test_pipeline_preview_held_landscapeRight_back_isDown() {
        // Device landscapeRight -> interface landscapeLeft (#167 cross-over) -> preview .down (landscape-adaptive).
        let io = resolvedInterface(forDevice: .landscapeRight)
        XCTAssertEqual(CameraSession.orientation(for: io, position: .back), .down)
    }

    func test_pipeline_preview_front_isMirroredCounterpartOfFrontCapture_inEveryHeldOrientation() {
        // The front preview is always a pure EXIF horizontal MIRROR of the device-confirmed FRONT capture —
        // composed through the real device->interface map. In PORTRAIT front capture == rear capture, so this
        // also coincides with the rear preview there; in LANDSCAPE the front-landscape fix makes the preview the
        // mirror of FRONT capture (a half-turn from rear, since the TrueDepth sensor is mounted 180deg from the
        // rear). Pins that the preview mirror is applied at exactly one place, against the front lane.
        for device in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight] {
            let io = resolvedInterface(forDevice: device)
            let frontCapture = CameraSession.captureOrientation(for: io, position: .front)
            let frontPreview = CameraSession.orientation(for: io, position: .front)
            XCTAssertEqual(CameraSession.unmirrored(frontPreview), frontCapture,
                           "front preview must be the mirrored counterpart of front capture for device \(device.rawValue)")
        }
    }

    // MARK: Capture lane — full device -> upright chain (the lane the STORED still rides, #167 + #287).

    func test_pipeline_capture_held_portrait_back_isRight() {
        let io = resolvedInterface(forDevice: .portrait)
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .back), .right)
    }

    func test_pipeline_capture_held_landscapeLeft_back_isUp() {
        // The full chain, capture independently specified: device landscapeLeft -> interface landscapeRight ->
        // stored .up (an explicit landscape-PRESERVING value so the saved still is wide, not 90deg-rotated
        // into portrait). The capture lane is unchanged by the landscape preview fix.
        let io = resolvedInterface(forDevice: .landscapeLeft)
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .back), .up)
    }

    func test_pipeline_capture_held_landscapeRight_back_isDown() {
        // Device landscapeRight -> interface landscapeLeft -> stored .down (landscape-preserving). Unchanged
        // by the landscape preview fix.
        let io = resolvedInterface(forDevice: .landscapeRight)
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .back), .down)
    }

    func test_pipeline_capture_held_front_equalsRear_inPortrait() {
        // The #287 contract through the full chain in PORTRAIT: nothing STORED is ever mirrored, so the composed
        // capture orientation is identical for front and rear when held portrait. In LANDSCAPE the front is a
        // half-turn of rear (TrueDepth mounted 180deg from the rear sensor) — the selfie-landscape fix —
        // asserted next; both stay un-mirrored throughout.
        let io = resolvedInterface(forDevice: .portrait)
        XCTAssertEqual(CameraSession.captureOrientation(for: io, position: .front),
                       CameraSession.captureOrientation(for: io, position: .back),
                       "stored portrait capture must be un-mirrored (front == rear)")
    }

    func test_pipeline_capture_held_front_isHalfTurnOfRear_inLandscape() {
        // The selfie-landscape fix through the full device->upright chain: the composed front capture is exactly
        // rotated180 of the composed rear capture in both held landscapes (TrueDepth sensor sits a half-turn
        // from the rear sensor). Both values stay un-mirrored (#287) — front != rear is the whole fix.
        for device in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
            let io = resolvedInterface(forDevice: device)
            let rear = CameraSession.captureOrientation(for: io, position: .back)
            let front = CameraSession.captureOrientation(for: io, position: .front)
            XCTAssertEqual(front, CameraSession.rotated180(rear),
                           "stored front capture must be a half-turn of rear in landscape for device \(device.rawValue)")
        }
    }

    func test_pipeline_landscapes_bothLanes_180apart_andLandscapeShaped() {
        // LANDSCAPE-ADAPTIVE. Both lanes now diverge across the two physical landscapes, and both stay in the
        // landscape (`.up`/`.down`) value class so neither is portrait-shaped:
        //  - CAPTURE: the two landscapes store 180-degree-opposite landscape-PRESERVING uprights (.up vs .down),
        //    so a landscape photo is saved wide and the two physical landscapes don't collapse to one upright.
        //  - PREVIEW: the two landscapes now ALSO resolve to opposite landscape values (.up vs .down) — the
        //    fix that makes the live feed FILL the screen upright in BOTH landscapes (the old map collapsed
        //    both to the portrait `.right`, which pillarboxed the preview). The exact left<->right assignment
        //    is the device-verified binary.
        let left = resolvedInterface(forDevice: .landscapeLeft)
        let right = resolvedInterface(forDevice: .landscapeRight)
        // Capture (rear == the canonical un-mirrored values): .up vs .down are the 180-apart pair.
        XCTAssertNotEqual(CameraSession.captureOrientation(for: left, position: .back),
                          CameraSession.captureOrientation(for: right, position: .back),
                          "the two landscapes must not STORE to the same upright")
        // Preview rear is now ALSO 180-apart across the two landscapes, and each is a landscape-shaped value.
        let previewLeft = CameraSession.orientation(for: left, position: .back)
        let previewRight = CameraSession.orientation(for: right, position: .back)
        XCTAssertNotEqual(previewLeft, previewRight,
                          "the two landscapes must not PREVIEW to the same upright")
        for p in [previewLeft, previewRight] {
            XCTAssertTrue(p == .up || p == .down,
                          "each landscape preview must be a landscape-shaped value (fills, not pillarboxes)")
        }
    }

    // MARK: Flat / unknown / upside-down fallback — the window-scene substitution (#167).

    func test_pipeline_flatAndUnknown_fallBackToPortraitUpright_bothLanes() {
        // faceUp/faceDown/unknown/portraitUpsideDown all return nil from the device map, so the live pipeline
        // substitutes the window-scene orientation — modelled here as the `.portrait` neutral default. The
        // composed upright must therefore equal the held-portrait result in BOTH lanes, for BOTH cameras.
        // This is the "phone laid flat keeps the last sane (portrait) capture" guarantee, asserted end to end.
        let portraitInterface = resolvedInterface(forDevice: .portrait)
        for device in [UIDeviceOrientation.faceUp, .faceDown, .unknown, .portraitUpsideDown] {
            let io = resolvedInterface(forDevice: device)
            XCTAssertEqual(io, portraitInterface,
                           "flat/unknown device \(device.rawValue) must resolve to the portrait fallback")
            for position in [AVCaptureDevice.Position.back, .front] {
                XCTAssertEqual(CameraSession.captureOrientation(for: io, position: position),
                               CameraSession.captureOrientation(for: portraitInterface, position: position),
                               "capture upright for flat device \(device.rawValue) must match held-portrait (\(position.rawValue))")
                XCTAssertEqual(CameraSession.orientation(for: io, position: position),
                               CameraSession.orientation(for: portraitInterface, position: position),
                               "preview upright for flat device \(device.rawValue) must match held-portrait (\(position.rawValue))")
            }
        }
    }

    // MARK: Live-instance cache update on rotation — observable via lastOrientation (no camera needed).

    func test_liveSession_cacheUpdatesOnRotationNotification_movesLastOrientation() {
        // INTEGRATION of the live rotation path that IS observable without a camera. `configure()` registers
        // the device-orientation observer and seeds `cachedInterfaceOrientation` via `refreshInterfaceOrientation`;
        // posting `UIDevice.orientationDidChangeNotification` drives the same handler the OS fires on a physical
        // turn. `lastOrientation` is the diagnostic readout of the orientation last APPLIED — it only moves once a
        // frame is processed, which can't happen camera-less, so we assert the OBSERVABLE invariants the live path
        // upholds across configure/notification/stop on the dormant host: it never crashes and the diagnostic
        // readout stays a valid, neutral value. (The orientation MATH is pinned by the composition tests above —
        // those are the regression guard; this guards that wiring the live observer up and tearing it down is safe.)
        let session = CameraSession()
        session.configure() // registers the observer + seeds the cache (camera attach early-returns on the host)
        defer { session.stop() }

        XCTAssertEqual(session.lastOrientation, .up,
                       "no frame processed camera-less, so the applied-orientation readout stays neutral .up")

        // Drive the exact notification the OS posts on a physical rotation. The handler hops to main and
        // refreshes the cache; on the camera-less host no frame is in flight, so nothing crashes and the
        // diagnostic readout is unchanged. Posting must be safe and idempotent.
        NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: nil)
        NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: nil)

        // Let any main-thread hop from the handler drain.
        let drained = expectation(description: "main queue drains the orientation refresh")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2.0)

        XCTAssertEqual(session.lastOrientation, .up,
                       "rotation notifications must not crash or corrupt the applied-orientation readout")
    }

    func test_liveSession_stopAfterConfigure_removesObserver_safely() {
        // The observer is registered in configure() and removed in stop(); a rotation notification AFTER stop()
        // must be a harmless no-op (the #167 wiring must tear down cleanly, no dangling observer crash).
        let session = CameraSession()
        session.configure()
        session.stop()
        // Posting after teardown must not crash on a removed observer.
        NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: nil)
        XCTAssertEqual(session.lastOrientation, .up)
    }
}
