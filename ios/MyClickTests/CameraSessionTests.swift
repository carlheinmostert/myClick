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

    // MARK: AN4 A19 — the session-posture guard the shutter could not otherwise make

    /// THE DEFECT, as a decision. On device the mic tile read ON, the audio session sat at the polite
    /// `.ambient` default because no open after the first ever re-raised the demand, and both existing shutter
    /// guards passed anyway: the graph guard because the shutter's own `syncAudioCaptureGraph()` attaches the
    /// input one line above it, and the settings guard because `recommendedAudioSettingsForAssetWriter` needs
    /// only a live connection and is indifferent to the category. This is the state neither could see.
    func test_micOn_withASessionThatCannotRecord_refusesTheRecording() {
        XCTAssertTrue(CameraSession.audioInputWouldRecordSilently(microphoneEnabled: true,
                                                                  demandRaised: false,
                                                                  recordCapable: false),
                      "mic ON against an ambient session is exactly the A19 device state — refuse it")
    }

    /// A RAISED DEMAND IS NOT ENOUGH. `AppAudioSession.apply` deliberately leaves `applied` alone when the
    /// session REFUSES a category change, so the demand can be up while nothing record-capable ever landed.
    /// That clip would be just as silent, so both facts are required rather than either.
    func test_micOn_withARaisedDemandButNoRecordCapablePosture_refusesTheRecording() {
        XCTAssertTrue(CameraSession.audioInputWouldRecordSilently(microphoneEnabled: true,
                                                                  demandRaised: true,
                                                                  recordCapable: false))
        XCTAssertTrue(CameraSession.audioInputWouldRecordSilently(microphoneEnabled: true,
                                                                  demandRaised: false,
                                                                  recordCapable: true),
                      "a record-capable posture nobody is holding is about to be resolved away")
    }

    /// The happy path must not be refused — a guard that fires on a healthy mic-on capture would cost the
    /// photographer every clip they take, which is a worse failure than the one it prevents.
    func test_micOn_withARaisedRecordCapableSession_recordsNormally() {
        XCTAssertFalse(CameraSession.audioInputWouldRecordSilently(microphoneEnabled: true,
                                                                   demandRaised: true,
                                                                   recordCapable: true))
    }

    /// MUTED PROMISES NOTHING, so nothing can be wrong. A video-only clip is the polite default and must record
    /// whatever the audio session happens to be doing for some other surface.
    func test_micOff_neverRefusesARecording() {
        for demandRaised in [true, false] {
            for recordCapable in [true, false] {
                XCTAssertFalse(
                    CameraSession.audioInputWouldRecordSilently(microphoneEnabled: false,
                                                                demandRaised: demandRaised,
                                                                recordCapable: recordCapable),
                    "muted must always record (raised=\(demandRaised) capable=\(recordCapable))")
            }
        }
    }

    // MARK: AN4 A19 — the capture-side diagnostic line

    /// PIN THE FORMAT. The whole use of `capture-audio-diag.txt` is diffing two device runs field by field, and
    /// a line whose fields come and go cannot be diffed. This is the failing case as it would print: the mic
    /// on, an ambient session, and `inputBeforeSync=0 inputAfterSync=1` naming the shutter's own re-sync as the
    /// thing that attached the input.
    func test_captureAudioDiagLine_printsTheFailingCase_inAFixedFieldOrder() {
        let start = CameraSession.CaptureAudioDiagStart(
            micEnabled: true,
            route: .lightTable,
            inputBeforeSync: false,
            inputAfterSync: true,
            demandRaised: false,
            recordCapable: false,
            avCategory: AVAudioSession.Category.ambient.rawValue,
            avMode: AVAudioSession.Mode.default.rawValue,
            otherAudioPlaying: true)
        let line = CameraSession.captureAudioDiagLine(
            start: start, delivered: 0, track: .none,
            outcome: "refused-session-not-record-capable")

        XCTAssertEqual(line,
                       "micEnabled=1 route=lightTable inputBeforeSync=0 inputAfterSync=1 "
                       + "demandRaised=0 recordCapable=0 "
                       + "avCategory=AVAudioSessionCategoryAmbient avMode=AVAudioSessionModeDefault "
                       + "otherAudioPlaying=1 audioDelivered=0 audioDropped=0 "
                       + "audioSpan=0.00 videoSpan=0.00 OUTCOME=refused-session-not-record-capable\n")
    }

    /// The SEALED case, with the two counters that separate "no mic buffers ever arrived" from "they arrived
    /// and the writer refused them" — the one distinction the sealed-clip warning cannot make.
    func test_captureAudioDiagLine_printsASealedClipsTotals() {
        let start = CameraSession.CaptureAudioDiagStart(
            micEnabled: true,
            route: .toggle,
            inputBeforeSync: true,
            inputAfterSync: true,
            demandRaised: true,
            recordCapable: true,
            avCategory: AVAudioSession.Category.playAndRecord.rawValue,
            avMode: AVAudioSession.Mode.videoRecording.rawValue,
            otherAudioPlaying: false)
        let totals = CameraSession.CaptureAudioTrackTotals(dropped: 3, audioSpan: 4.913, videoSpan: 5.002)
        let line = CameraSession.captureAudioDiagLine(
            start: start, delivered: 236, track: totals, outcome: "sealed")

        XCTAssertTrue(line.hasSuffix("audioDelivered=236 audioDropped=3 "
                                     + "audioSpan=4.91 videoSpan=5.00 OUTCOME=sealed\n"), line)
        XCTAssertTrue(line.hasPrefix("micEnabled=1 route=toggle "), line)
    }

    /// The route is diagnostics-only, but it is what turns "a clip came out silent" into "a clip came out
    /// silent after a Light Table round trip". A caller that never said must read as `unattributed` rather
    /// than inherit some other surface's answer.
    func test_micApplyRoute_startsUnattributed_andRecordsWhatTheCallerSaid() {
        let session = CameraSession()
        XCTAssertEqual(session.lastMicApplyRoute, .unattributed)
        session.noteMicApplyRoute(.lightTable)
        XCTAssertEqual(session.lastMicApplyRoute, .lightTable)
        session.noteMicApplyRoute(.toggle)
        XCTAssertEqual(session.lastMicApplyRoute, .toggle)
    }
}
