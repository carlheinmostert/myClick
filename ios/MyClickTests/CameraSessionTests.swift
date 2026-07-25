import XCTest
import AVFoundation
import ImageIO
@testable import MyClick

/// Lifecycle / teardown coverage for `CameraSession` (issue #244). The real `AVCaptureSession` path is
/// invisible to the Simulator and the unit-test host (both camera-less): `configure()` early-returns under
/// `CameraSession.isHostedTest`, no input attaches, and there is no live video connection. So these tests
/// cover ONLY what is genuinely unit-testable WITHOUT hardware — the pure helpers and the camera-less-safe
/// teardown invariants — and deliberately do NOT fake the AVFoundation capture stack.
///
/// The load-bearing invariant here is the #281 leaked-closure contract: a capture completion ALWAYS resolves
/// (with `nil`, fail-closed) and is never left hung, even when the session was never configured and is torn
/// down underneath it. `capturePhoto` on a dormant session has no active video connection, so it takes the
/// guarded fail-closed `nil` path — the same nil a failed grab returns — rather than trapping on the
/// `NSInvalidArgumentException` an un-connected `AVCapturePhotoOutput` would throw. That path, plus `stop()`'s
/// `flushPendingCaptures`, is what these assert.
final class CameraSessionTests: XCTestCase {

    // MARK: Default state — a freshly-constructed session, before any configure().

    func test_defaultPosition_isBack() {
        // The designated initialiser defaults to the rear camera (photograph others, not selfie).
        let session = CameraSession()
        XCTAssertEqual(session.position, .back)
    }

    func test_explicitFrontPosition_isHonoured() {
        // Enrolment builds the session front-facing (selfie by default); the init argument must stick.
        let session = CameraSession(position: .front)
        XCTAssertEqual(session.position, .front)
    }

    func test_unconfiguredSession_reportsNoInput() {
        // Before configure() attaches a camera (and in the camera-less host it never does), the session
        // must honestly report it has no input — the owner's fail-loud `.noInput` path depends on this
        // being observable rather than sitting on an eternal spinner.
        let session = CameraSession()
        XCTAssertFalse(session.hasInput)
    }

    func test_unconfiguredSession_isNotRunning() {
        // No real AVCaptureSession is started in the test host, so the running flag is false.
        let session = CameraSession()
        XCTAssertFalse(session.isSessionRunning)
    }

    func test_unconfiguredSession_isNotSwitching() {
        // The switch/flip flag starts clear; nothing is reconfiguring the session at construction.
        let session = CameraSession()
        XCTAssertFalse(session.isSwitching)
    }

    func test_resolvedPosition_fallsBackToCachedPosition_whenNoInput() {
        // With no attached input device, `resolvedPosition` (the position actually producing pixels)
        // falls back to the cached `position`. The `-CameraFlipProbe` device harness reads this.
        let session = CameraSession(position: .front)
        XCTAssertEqual(session.resolvedPosition, .front)
    }

    func test_lastOrientation_defaultsToUp() {
        // The diagnostic readout of the last orientation applied starts at the neutral `.up` before any
        // frame has been processed.
        let session = CameraSession()
        XCTAssertEqual(session.lastOrientation, .up)
    }

    // MARK: capturePhoto fail-closed — the #281 / item-55-revert contract, camera-less.

    func test_capturePhoto_onDormantSession_resolvesWithNil_notHang() {
        // A press on a never-configured session (no active video connection, no SimRig seed) must resolve
        // the completion with `nil` — the established fail-closed "couldn't take the photo" signal — rather
        // than hanging the caller or trapping on the un-connected output's NSInvalidArgumentException.
        // This is the load-bearing leaked-closure invariant: a capture completion ALWAYS fires.
        let session = CameraSession()
        let resolved = expectation(description: "capture completion resolves")
        var received: CapturedFrame??  // double-optional: outer = "was it called", inner = the frame
        session.capturePhoto { frame in
            received = .some(frame)
            resolved.fulfill()
        }
        wait(for: [resolved], timeout: 2.0)
        XCTAssertNotNil(received, "completion must be called")
        XCTAssertNil(received ?? nil, "a dormant session must hand back nil, fail-closed")
    }

    func test_capturePhoto_completionRunsOffMainThread() {
        // The capture trigger runs on the dedicated capture queue, never the main thread — a press must
        // never block the UI thread waiting on the grab.
        let session = CameraSession()
        let resolved = expectation(description: "capture completion resolves")
        var wasMainThread = true
        session.capturePhoto { _ in
            wasMainThread = Thread.isMainThread
            resolved.fulfill()
        }
        wait(for: [resolved], timeout: 2.0)
        XCTAssertFalse(wasMainThread, "capture completion must be delivered off the main thread")
    }

    func test_multipleDormantCaptures_allResolve() {
        // Rapid-fire on a dormant session: every press must resolve its OWN completion (none dropped or
        // overwritten), all fail-closed with nil. This guards the per-capture completion bookkeeping on the
        // camera-less path the same way the burst path is guarded on device.
        let session = CameraSession()
        let count = 5
        let resolved = expectation(description: "all captures resolve")
        resolved.expectedFulfillmentCount = count
        var nilCount = 0
        let lock = NSLock()
        for _ in 0..<count {
            session.capturePhoto { frame in
                lock.lock()
                if frame == nil { nilCount += 1 }
                lock.unlock()
                resolved.fulfill()
            }
        }
        wait(for: [resolved], timeout: 3.0)
        XCTAssertEqual(nilCount, count, "every dormant capture must resolve fail-closed with nil")
    }

    // MARK: Developer-trap policy — shouldTrapOnInputFailure, pure and hardware-free.
    //
    // Revoking camera permission crashed the Debug (`-Onone`) app on launch: the input attach failed, and the
    // developer `assertionFailure` fired even though a denial is a NORMAL user state the app already handles
    // (the Open-Settings UI, #299). The trap could not tell a developer error from a user's choice. These pin
    // the corrected policy — the reason a real device is now allowed to skip the trap, and the reason it still
    // fires for a genuine no-camera bug. The delegate fail-loud signal is NOT gated by this and always fires;
    // that contract lives in the two announce sites, not here.

    func test_permissionDenied_onRealDevice_doesNotTrap() {
        // THE REGRESSION. Real device (no XCTest, no rig) + the user revoked camera access = must NOT trap.
        // This is the exact combination that killed the app on every launch until access was restored.
        XCTAssertFalse(CameraSession.shouldTrapOnInputFailure(reason: .permissionDenied,
                                                              isUnderXCTest: false,
                                                              simRigActive: false),
                       "a permission denial is a normal user state, not a developer error — never trap")
    }

    func test_noInput_onRealDevice_stillTraps() {
        // The fail-loud half: permission is fine yet no camera attached, on a real device with no rig. That
        // is a genuine developer-facing fault and MUST keep trapping — the fix must not blanket-disable it.
        XCTAssertTrue(CameraSession.shouldTrapOnInputFailure(reason: .noInput,
                                                             isUnderXCTest: false,
                                                             simRigActive: false),
                      "a no-camera failure with permission granted is still a developer error — keep the trap")
    }

    func test_cameraLessHosts_neverTrap_forEitherReason() {
        // XCTest and the Simulator rig are camera-less HOSTS: an attach failure there is expected, so neither
        // reason may trap — including `.noInput`, which is what a camera-less host actually reports. (Without
        // this the suite would take itself down during bootstrap.)
        for reason in [CameraInputFailure.permissionDenied, .noInput] {
            XCTAssertFalse(CameraSession.shouldTrapOnInputFailure(reason: reason,
                                                                  isUnderXCTest: true,
                                                                  simRigActive: false),
                           "XCTest host must never trap (reason: \(reason))")
            XCTAssertFalse(CameraSession.shouldTrapOnInputFailure(reason: reason,
                                                                  isUnderXCTest: false,
                                                                  simRigActive: true),
                           "SimRig host must never trap (reason: \(reason))")
        }
    }

    // MARK: Teardown — stop() / flushPendingCaptures, camera-less-safe.

    func test_stop_onUnconfiguredSession_doesNotCrash() {
        // stop() on a session that was never configured must be safe: it stopRunning()s a non-running
        // session, flushes an empty completions map, and removes observers that were never added. No crash.
        let session = CameraSession()
        session.stop()  // would crash or assert if it assumed a configured session
        XCTAssertFalse(session.isSessionRunning)
    }

    func test_stop_isIdempotent() {
        // Calling stop() repeatedly (e.g. onDisappear firing more than once) must stay safe.
        let session = CameraSession()
        session.stop()
        session.stop()
        XCTAssertFalse(session.isSessionRunning)
    }

    func test_capture_thenStop_completionStillResolves() {
        // The teardown contract: a capture in flight when the session is torn down must STILL resolve its
        // completion (fail-closed nil), never leaking the closure or hanging the caller. On the camera-less
        // path the capture already resolves nil immediately (no connection), and stop()'s flushPendingCaptures
        // drains anything still pending — either way the completion fires exactly once.
        let session = CameraSession()
        let resolved = expectation(description: "completion resolves across teardown")
        session.capturePhoto { frame in
            XCTAssertNil(frame, "fail-closed nil across teardown")
            resolved.fulfill()
        }
        session.stop()
        wait(for: [resolved], timeout: 2.0)
    }

    // MARK: select(position:) no-op guard — pure, no session churn.

    func test_select_currentPosition_isNoOp_doesNotSwitch() {
        // Re-selecting the camera already in use must be a no-op: it returns before touching the session,
        // so the switching flag never sets. (A genuine flip to the other camera CAN'T be verified here —
        // the camera-less host has no second camera to attach — so we only pin the no-op guard.)
        let session = CameraSession(position: .back)
        session.select(position: .back)
        XCTAssertFalse(session.isSwitching, "selecting the current position must not start a switch")
        XCTAssertEqual(session.position, .back)
    }

    // MARK: Depth request gate — front/TrueDepth capture crash (build 2080).

    func test_shouldRequestDepth_requiresOutputEnabled_notJustSupported() {
        // THE REGRESSION. After Variant G prefers front TrueDepth, `isDepthDataDeliverySupported`
        // becomes true on flip while the output's `isDepthDataDeliveryEnabled` often stays false
        // (armed only at cold-start on the back camera). Requesting depth in that state makes
        // `capturePhotoWithSettings:delegate:` throw NSInvalidArgumentException → SIGABRT.
        XCTAssertFalse(CameraSession.shouldRequestDepthDataDelivery(outputSupported: true,
                                                                    outputEnabled: false),
                       "supported-but-unarmed must not request depth (front crash)")
        XCTAssertFalse(CameraSession.shouldRequestDepthDataDelivery(outputSupported: false,
                                                                    outputEnabled: false))
        XCTAssertFalse(CameraSession.shouldRequestDepthDataDelivery(outputSupported: false,
                                                                    outputEnabled: true),
                       "enabled without support is incoherent — still refuse")
        XCTAssertTrue(CameraSession.shouldRequestDepthDataDelivery(outputSupported: true,
                                                                   outputEnabled: true),
                      "only a prepared pipeline may request depth")
    }
}
