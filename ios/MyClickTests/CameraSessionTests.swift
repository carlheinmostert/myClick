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

    // MARK: AN4 A19 / A20 — the capture-side diagnostic line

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
            otherAudioPlaying: true,
            renderInFlight: false)
        let line = CameraSession.captureAudioDiagLine(
            start: start, delivery: .none, videoDrops: .none, track: .none,
            outcome: "refused-session-not-record-capable")

        XCTAssertEqual(line,
                       "micEnabled=1 route=lightTable inputBeforeSync=0 inputAfterSync=1 "
                       + "demandRaised=0 recordCapable=0 "
                       + "avCategory=AVAudioSessionCategoryAmbient avMode=AVAudioSessionModeDefault "
                       + "otherAudioPlaying=1 renderInFlight=0 "
                       + "audioDelivered=0 maxAudioGapMs=0 "
                       + "audioDropped=0 audioDropPreSession=0 audioDropDataNotReady=0 audioDropAppendFailed=0 "
                       + "audioSpan=0.00 audioPTSSpan=0.00 videoSpan=0.00 videoFrames=0 "
                       + "videoDropped=0 videoDropLate=0 videoDropOutOfBuffers=0 "
                       + "videoDropDiscontinuity=0 videoDropOther=0 "
                       + "OUTCOME=refused-session-not-record-capable\n")
    }

    /// The SEALED case, with the counters that separate "no mic buffers ever arrived" from "they arrived and the
    /// writer refused them" — the distinction the sealed-clip warning cannot make.
    ///
    /// The numbers are build 2234's second real run: 147 mic buffers arrived over a 5.43 s clip, every one of
    /// them appended (`audioSpan / (delivered - 2)` = 21.4 ms, one 1024-frame buffer at 48 kHz), and roughly two
    /// in five never reached the delegate at all. `videoFrames` is the field that settles why — 96 frames over
    /// 5.43 s is 17.7 fps against a target of 30, the SAME 58% the audio lost, which is one starved queue rather
    /// than two coincidences. Written out as a worked example so the next device run can be read against it.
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
            otherAudioPlaying: false,
            renderInFlight: true)
        let totals = CameraSession.CaptureAudioTrackTotals(
            dropped: 0, droppedPreSession: 2, droppedDataNotReady: 0, droppedAppendFailed: 0,
            audioSpan: 3.104, audioPTSSpan: 5.402, videoSpan: 5.431, videoFrames: 96)
        let delivery = CameraSession.CaptureAudioDelivery(delivered: 147, maxGapMs: 248.6)
        // Build 2234 had no drop callback at all, so its 174-odd lost frames left no record anywhere and the
        // only trace was 96 frames over 5.43 s. A21 implements `didDrop`, and this is what that run WOULD have
        // reported: the pool exhausted because the delegate held buffers while the 4 Hz pass ran.
        let videoDrops = CameraSession.CaptureVideoDropTotals(
            dropped: 67, late: 4, outOfBuffers: 63, discontinuity: 0, other: 0)
        let line = CameraSession.captureAudioDiagLine(
            start: start, delivery: delivery, videoDrops: videoDrops, track: totals, outcome: "sealed")

        XCTAssertTrue(line.hasSuffix("renderInFlight=1 "
                                     + "audioDelivered=147 maxAudioGapMs=249 "
                                     + "audioDropped=0 audioDropPreSession=2 audioDropDataNotReady=0 "
                                     + "audioDropAppendFailed=0 "
                                     + "audioSpan=3.10 audioPTSSpan=5.40 videoSpan=5.43 videoFrames=96 "
                                     + "videoDropped=67 videoDropLate=4 videoDropOutOfBuffers=63 "
                                     + "videoDropDiscontinuity=0 videoDropOther=0 "
                                     + "OUTCOME=sealed\n"), line)
        XCTAssertTrue(line.hasPrefix("micEnabled=1 route=toggle "), line)
    }

    /// THE A19/A20 PREFIX MUST NOT MOVE. The whole use of the file is diffing device runs, and build 2235's
    /// lines were written before the video-drop fields existed. So the new fields go AFTER every old one and
    /// BEFORE `OUTCOME`: a 2235 line and a post-A21 line still line up field-for-field up to `videoFrames`, and
    /// `OUTCOME` stays the terminator. This pins that placement rather than trusting it.
    func test_captureAudioDiagLine_appendsTheVideoDropFields_afterTheA20Fields_beforeOutcome() {
        let start = CameraSession.CaptureAudioDiagStart(
            micEnabled: true, route: .toggle, inputBeforeSync: true, inputAfterSync: true,
            demandRaised: true, recordCapable: true,
            avCategory: AVAudioSession.Category.playAndRecord.rawValue,
            avMode: AVAudioSession.Mode.videoRecording.rawValue,
            otherAudioPlaying: false, renderInFlight: false)
        let totals = CameraSession.CaptureAudioTrackTotals(
            dropped: 0, droppedPreSession: 2, droppedDataNotReady: 0, droppedAppendFailed: 0,
            audioSpan: 11.59, audioPTSSpan: 11.59, videoSpan: 11.60, videoFrames: 348)
        let videoDrops = CameraSession.CaptureVideoDropTotals(
            dropped: 3, late: 1, outOfBuffers: 0, discontinuity: 1, other: 1)
        let line = CameraSession.captureAudioDiagLine(
            start: start, delivery: CameraSession.CaptureAudioDelivery(delivered: 548, maxGapMs: 24.0),
            videoDrops: videoDrops, track: totals, outcome: "sealed")

        guard let framesAt = line.range(of: "videoFrames=348"),
              let dropsAt = line.range(of: "videoDropped=3"),
              let outcomeAt = line.range(of: "OUTCOME=") else {
            return XCTFail("the line lost a field it must always carry: \(line)")
        }
        XCTAssertLessThan(framesAt.lowerBound, dropsAt.lowerBound,
                          "the A21 fields must follow the A20 fields, or old device lines stop diffing")
        XCTAssertLessThan(dropsAt.lowerBound, outcomeAt.lowerBound,
                          "OUTCOME must stay the terminator")
        // And the breakdown must always sum to the total — a line whose parts do not add up is unreadable.
        XCTAssertTrue(line.contains("videoDropped=3 videoDropLate=1 videoDropOutOfBuffers=0 "
                                    + "videoDropDiscontinuity=1 videoDropOther=1 "), line)
    }

    /// A `CMTime` read past the end of a track comes back invalid or indefinite, and `CMTimeGetSeconds` turns
    /// those into NaN and infinity — which `%.2f` happily prints as `nan` and `inf`. A field that can silently
    /// become unparseable defeats the only purpose the file has, so a non-finite value must print a fixed token
    /// that says the measurement is missing.
    func test_captureAudioDiagLine_printsNotAvailable_ratherThanNaNOrInfinity() {
        let start = CameraSession.CaptureAudioDiagStart(
            micEnabled: true, route: .unattributed, inputBeforeSync: true, inputAfterSync: true,
            demandRaised: true, recordCapable: true,
            avCategory: AVAudioSession.Category.playAndRecord.rawValue,
            avMode: AVAudioSession.Mode.videoRecording.rawValue,
            otherAudioPlaying: false, renderInFlight: false)
        let totals = CameraSession.CaptureAudioTrackTotals(
            dropped: 0, droppedPreSession: 0, droppedDataNotReady: 0, droppedAppendFailed: 0,
            audioSpan: .nan, audioPTSSpan: .infinity, videoSpan: -.infinity, videoFrames: 0)
        let delivery = CameraSession.CaptureAudioDelivery(delivered: 4, maxGapMs: .nan)
        let line = CameraSession.captureAudioDiagLine(
            start: start, delivery: delivery, videoDrops: .none, track: totals, outcome: "sealed")

        XCTAssertFalse(line.contains("nan"), line)
        XCTAssertFalse(line.contains("inf"), line)
        XCTAssertTrue(line.contains("maxAudioGapMs=n/a"), line)
        XCTAssertTrue(line.contains("audioSpan=n/a audioPTSSpan=n/a videoSpan=n/a"), line)
    }

    // MARK: AN4 A23 — the session runtime-fault line
    //
    // WHAT IS AND IS NOT TESTABLE HERE. The A23 FIX is a bracket inside `applyCaptureFormat`'s `queue.async`
    // block: detach the mic input, change the session preset, restore via `syncAudioCaptureGraph()`. Under the
    // XCTest host `applyCaptureFormat` short-circuits at its first line (`CameraSession.isHostedTest`) and never
    // reaches the queue block at all, and `syncAudioCaptureGraph` / `detachAudioInput` are private and no-op on
    // the same gate — so the bracket is UNREACHABLE from a unit test, and there is no honest seam to give it one.
    // Faking `AVCaptureSession` to manufacture one would assert against the fake's ordering rules, not the OS's,
    // and it is precisely the OS's rules that are in question. It is verified on a phone or not at all.
    //
    // What IS testable is the fault line the next device reading depends on — same discipline, and same reason,
    // as `captureAudioDiagLine` above it.

    /// THE DEFECT AS IT WOULD NOW PRINT. Build 2240, iPhone 12 mini, quality Good: mic on, switch to Video mode,
    /// "The camera isn't available". The old observer emitted `localizedDescription` alone, which is why placing
    /// this cost a device round trip — the sentence is the same for a media-services reset, a seized camera and an
    /// `unknown`. `running=0` with a video preset and `audioInputAttached=1` is the signature, in one line.
    func test_sessionRuntimeErrorDiagLine_printsTheFaultsIdentity_notJustItsSentence() {
        let line = CameraSession.sessionRuntimeErrorDiagLine(
            domain: AVFoundationErrorDomain,
            code: AVError.Code.mediaServicesWereReset.rawValue,
            description: "Cannot Record",
            isRunning: false,
            preset: AVCaptureSession.Preset.hd1920x1080.rawValue,
            audioInputAttached: true)

        XCTAssertEqual(line,
                       "session-runtime-error: domain=AVFoundationErrorDomain code=-11819 "
                       + "name=mediaServicesWereReset running=0 preset=AVCaptureSessionPreset1920x1080 "
                       + "audioInputAttached=1 description=Cannot Record\n")
    }

    /// A FAULT WITH NO `NSError` MUST NOT READ AS ERROR CODE ZERO. `AVCaptureSessionErrorKey` is documented as
    /// optional, and a line saying `code=0 name=n/a` invites the next reader to look up a code that was never
    /// there. `n/a` says the notification carried nothing.
    func test_sessionRuntimeErrorDiagLine_saysNotAvailable_whenTheNotificationCarriedNoError() {
        let line = CameraSession.sessionRuntimeErrorDiagLine(
            domain: "none", code: nil, description: "unknown",
            isRunning: true, preset: AVCaptureSession.Preset.photo.rawValue, audioInputAttached: false)

        XCTAssertTrue(line.contains("domain=none code=n/a name=n/a"), line)
        XCTAssertTrue(line.contains("running=1"), line)
        XCTAssertTrue(line.contains("audioInputAttached=0"), line)
        XCTAssertFalse(line.contains("code=0"), line)
    }

    /// THE NAMES MUST BE THE REAL ONES. The three codes this investigation has to tell apart put us in completely
    /// different worlds, and their numbers are easy to misremember — `sessionConfigurationChanged` is -11806, NOT
    /// the -11803 it is often written as, which is `sessionNotRunning`. Pin the mapping to the numbers so a
    /// hand-typed constant can never quietly relabel a device fault as the wrong kind.
    func test_avErrorName_mapsTheCodesThisInvestigationHasToTellApart() {
        XCTAssertEqual(CameraSession.avErrorName(domain: AVFoundationErrorDomain, code: -11819),
                       "mediaServicesWereReset")
        XCTAssertEqual(CameraSession.avErrorName(domain: AVFoundationErrorDomain, code: -11806),
                       "sessionConfigurationChanged")
        XCTAssertEqual(CameraSession.avErrorName(domain: AVFoundationErrorDomain, code: -11803),
                       "sessionNotRunning")
        XCTAssertEqual(CameraSession.avErrorName(domain: AVFoundationErrorDomain, code: -11800), "unknown")
        XCTAssertEqual(CameraSession.avErrorName(domain: AVFoundationErrorDomain, code: -11815),
                       "deviceInUseByAnotherApplication")
    }

    /// AN UNMAPPED CODE OR A FOREIGN DOMAIN RETURNS NIL RATHER THAN A GUESS — the raw code prints beside the name
    /// regardless, so a fault iOS adds later is still fully identified, just not yet named.
    func test_avErrorName_declinesToGuess_forAForeignDomainOrAnUnknownCode() {
        XCTAssertNil(CameraSession.avErrorName(domain: AVFoundationErrorDomain, code: -999_999))
        XCTAssertNil(CameraSession.avErrorName(domain: NSOSStatusErrorDomain, code: -11819))
        XCTAssertNil(CameraSession.avErrorName(domain: "", code: -11819))
    }

    // MARK: AN4 A24 — the graph-transaction probe line
    //
    // The probe's EMITTER is as unreachable from a unit test as the A23 bracket above it, and for the same reason:
    // `configure()` early-returns under `CameraSession.isHostedTest` and the queue paths never build a real graph,
    // so no transaction is ever opened on a test host. What IS testable — and is the only thing worth testing here
    // — is the LINE, because the entire use of the diag file is diffing one device run against another, and a
    // diagnostic whose fields drift cannot be diffed.

    /// THE OPEN-PATH TRAIL AS IT WOULD PRINT, in the fixed field order the fault line already uses. `site` first
    /// so the reconfiguration names itself, `queue` last because it is the field this probe was added to produce.
    func test_graphTxnDiagLine_namesTheSiteThePhaseAndTheQueue_inAFixedFieldOrder() {
        let line = CameraSession.graphTxnDiagLine(
            site: "apply-format",
            phase: "begin",
            isRunning: true,
            preset: AVCaptureSession.Preset.photo.rawValue,
            audioInputAttached: false,
            queue: "camera.myclick.session")

        XCTAssertEqual(line,
                       "session-graph-txn: site=apply-format phase=begin running=1 "
                       + "preset=AVCaptureSessionPresetPhoto audioInputAttached=0 "
                       + "queue=camera.myclick.session\n")
    }

    /// `queue=main` IS THE READING THE PROBE EXISTS FOR. `configure()` opens its transactions inline on the main
    /// thread while every deferred mutation opens its own on the camera queue, so a trail that alternates between
    /// the two is a graph being reconfigured from two threads that nothing orders against each other.
    func test_graphTxnDiagLine_printsTheMainThreadCase_theProbesWholePoint() {
        let line = CameraSession.graphTxnDiagLine(
            site: "configure-graph", phase: "commit", isRunning: false,
            preset: AVCaptureSession.Preset.photo.rawValue, audioInputAttached: true, queue: "main")

        XCTAssertTrue(line.contains("site=configure-graph phase=commit"), line)
        XCTAssertTrue(line.contains("running=0"), line)
        XCTAssertTrue(line.contains("audioInputAttached=1"), line)
        XCTAssertTrue(line.hasSuffix("queue=main\n"), line)
    }

    /// EVERY FIELD MUST STAY WHITESPACE-FREE, which is what makes two device runs diffable field by field — the
    /// same discipline that put `description` last on the fault line. The queue label is the only field sourced
    /// from outside this file, so it is the one that could break the rule.
    func test_currentQueueLabel_isOneWhitespaceFreeToken() {
        let label = CameraSession.currentQueueLabel()
        XCTAssertFalse(label.isEmpty)
        XCTAssertFalse(label.contains(" "), label)
        XCTAssertFalse(label.contains("\t"), label)
        XCTAssertFalse(label.contains("\n"), label)
    }

    // MARK: AN4 A21 phase 3b — classifying a dropped video frame

    /// THE THREE REASONS ARE NOT INTERCHANGEABLE, which is the entire reason the drop callback records the
    /// attachment rather than a bare count. `OutOfBuffers` means downstream — us — was too slow and the pool ran
    /// dry, which is the starvation A21 removed. `Discontinuity` means the CAPTURE stalled and the stream broke,
    /// a different problem with a different owner. Reading one as the other sends the next investigation to the
    /// wrong place, which is exactly what the previous three builds did.
    func test_videoDropReason_separatesDownstreamSlownessFromACaptureStall() {
        XCTAssertEqual(CameraSession.videoDropReason(kCMSampleBufferDroppedFrameReason_OutOfBuffers as String),
                       .outOfBuffers)
        XCTAssertEqual(CameraSession.videoDropReason(kCMSampleBufferDroppedFrameReason_Discontinuity as String),
                       .discontinuity)
        XCTAssertEqual(CameraSession.videoDropReason(kCMSampleBufferDroppedFrameReason_FrameWasLate as String),
                       .late)
    }

    /// AN ABSENT OR UNKNOWN REASON IS BUCKETED, NEVER DISCARDED. The diag line's total must always equal the sum
    /// of its four buckets — a line whose parts do not add up cannot be diffed between two device runs, and a
    /// reason a later iOS adds must not silently make frames disappear from the breakdown.
    func test_videoDropReason_bucketsTheUnknownAndTheAbsent_ratherThanLosingThem() {
        XCTAssertEqual(CameraSession.videoDropReason(nil), .other)
        XCTAssertEqual(CameraSession.videoDropReason(""), .other)
        XCTAssertEqual(CameraSession.videoDropReason("SomeReasonAppleAddsIniOS27"), .other)
    }

    // MARK: AN4 A20 — the mic-on shortfall bands

    /// THE DEFECT THAT LIVED IN THE BLIND BAND. Build 2234 sealed two mic-on clips holding 61.9% and 57.1% of
    /// their sound, and the A19 threshold — half the video's span — let both through without a word to the
    /// photographer. These are the real numbers off the phone, and they must now be reported.
    func test_audioShortfallMessage_reportsTheBuild2234Clips_thatTheOldThresholdMissed() {
        XCTAssertEqual(CameraSession.audioShortfallMessage(audioSpan: 2.23, videoSpan: 3.60),
                       CameraSession.microphoneRecordedShortSoundMessage,
                       "61.9% of the picture's span is materially short and must be reported")
        XCTAssertEqual(CameraSession.audioShortfallMessage(audioSpan: 3.10, videoSpan: 5.43),
                       CameraSession.microphoneRecordedShortSoundMessage,
                       "57.1% of the picture's span is materially short and must be reported")
    }

    /// The bands, at their edges. Below half is still "most of the sound"; between half and the floor is the
    /// gentler sentence; at or above the floor there is nothing to say.
    func test_audioShortfallMessage_bandsAtTheirEdges() {
        // Nothing at all — reported however short the clip, so the zero case is checked before the length gate.
        XCTAssertEqual(CameraSession.audioShortfallMessage(audioSpan: 0, videoSpan: 0.2),
                       CameraSession.microphoneRecordedNoSoundMessage)
        // Under half.
        XCTAssertEqual(CameraSession.audioShortfallMessage(audioSpan: 4.99, videoSpan: 10),
                       CameraSession.microphoneRecordedLittleSoundMessage)
        // Half or more, but under the floor.
        XCTAssertEqual(CameraSession.audioShortfallMessage(audioSpan: 5.0, videoSpan: 10),
                       CameraSession.microphoneRecordedShortSoundMessage)
        XCTAssertEqual(CameraSession.audioShortfallMessage(audioSpan: 7.99, videoSpan: 10),
                       CameraSession.microphoneRecordedShortSoundMessage)
        // At the floor and above — silence.
        XCTAssertNil(CameraSession.audioShortfallMessage(audioSpan: 8.0, videoSpan: 10))
        XCTAssertNil(CameraSession.audioShortfallMessage(audioSpan: 10.0, videoSpan: 10))
    }

    /// THE FLOOR MUST NOT BE SO TIGHT IT CRIES WOLF. `appendAudio` drops a buffer or two by design before the
    /// writer session opens (~21 ms each), and a false alarm about sound that is actually fine teaches the
    /// photographer to disregard the warning that matters. Checked on the SHORTEST clip that clears the length
    /// gate, where that fixed head-drop is the largest fraction it can ever be.
    func test_audioShortfallMessage_staysQuietForTheDeliberateHeadDrop() {
        let shortestReportableClip = 0.6
        let twoBuffersOfHeadDrop = 2 * 0.02133
        XCTAssertNil(CameraSession.audioShortfallMessage(
            audioSpan: shortestReportableClip - twoBuffersOfHeadDrop,
            videoSpan: shortestReportableClip),
                     "the documented head-drop must never trip the warning")
        // And a clip too short for the ratio to mean anything says nothing at all.
        XCTAssertNil(CameraSession.audioShortfallMessage(audioSpan: 0.2, videoSpan: 0.5))
    }

    /// A broken measurement is not a verdict about the footage. A NaN span must not accuse a clip.
    func test_audioShortfallMessage_saysNothingOnANonFiniteSpan() {
        XCTAssertNil(CameraSession.audioShortfallMessage(audioSpan: .nan, videoSpan: 5))
        XCTAssertNil(CameraSession.audioShortfallMessage(audioSpan: 5, videoSpan: .nan))
        XCTAssertNil(CameraSession.audioShortfallMessage(audioSpan: 2, videoSpan: .infinity))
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
