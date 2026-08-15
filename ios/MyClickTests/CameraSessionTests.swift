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
            start: start, delivery: .none, videoDrops: .none, frameTimings: .none, track: .none,
            outcome: "refused-session-not-record-capable")

        // Assembled in named halves rather than one 20-term expression: the A22 fields pushed the single literal
        // past what the Swift type-checker will resolve in reasonable time, and it failed the build outright.
        let a19a20a21 = "micEnabled=1 route=lightTable inputBeforeSync=0 inputAfterSync=1 "
            + "demandRaised=0 recordCapable=0 "
            + "avCategory=AVAudioSessionCategoryAmbient avMode=AVAudioSessionModeDefault "
            + "otherAudioPlaying=1 renderInFlight=0 "
            + "audioDelivered=0 maxAudioGapMs=0 "
            + "audioDropped=0 audioDropPreSession=0 audioDropDataNotReady=0 audioDropAppendFailed=0 "
            + "audioSpan=0.00 audioPTSSpan=0.00 videoSpan=0.00 videoFrames=0 "
            + "videoDropped=0 videoDropLate=0 videoDropOutOfBuffers=0 "
            + "videoDropDiscontinuity=0 videoDropOther=0 "
        // A22's zeroes, and the two fields that are NOT zeroes: an unmeasured source prints the `n/a` token, and so
        // does `queueBusyPct`, whose denominator (the arrival span) is zero on a shutter that never ran.
        let a22 = "videoArrivals=0 arrivalSpanMs=0.0 arrivalMaxGapMs=0.0 "
            + "appendFrames=0 appendTotalMs=0.0 appendMaxMs=0.0 appendSetupMs=0.0 "
            + "previewFrames=0 previewRenderMs=0.0 previewRenderMaxMs=0.0 "
            + "previewDeliverMs=0.0 previewDeliverMaxMs=0.0 previewFirstMs=0.0 "
            + "queueBusyPct=n/a srcFmt=n/a srcSize=n/a "

        XCTAssertEqual(line, a19a20a21 + a22 + "OUTCOME=refused-session-not-record-capable\n")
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
        // A22's lanes for the same clip. 96 frames appended out of 163 arrivals over 5.43 s (30.0 fps delivered),
        // with the preview taking every other one, and `queueBusyPct` near 100 — a saturated queue, which is what
        // that run's 63 `OutOfBuffers` were the downstream symptom of.
        let frameTimings = CameraSession.CaptureFrameTimings(
            videoArrivals: 163, arrivalSpanMs: 5431.0, arrivalMaxGapMs: 248.6,
            appendFrames: 163, appendTotalMs: 4210.4, appendMaxMs: 61.2, appendSetupMs: 18.4,
            previewFrames: 81, previewRenderMs: 980.5, previewRenderMaxMs: 42.1,
            previewDeliverMs: 120.7, previewDeliverMaxMs: 9.8, previewFirstMs: 88.3,
            srcPixelFormat: 0x34323076 /* '420v' */, srcWidth: 1920, srcHeight: 1080)
        let line = CameraSession.captureAudioDiagLine(
            start: start, delivery: delivery, videoDrops: videoDrops, frameTimings: frameTimings,
            track: totals, outcome: "sealed")

        // Named halves, for the type-checker reason recorded in the case above.
        let throughA21 = "renderInFlight=1 "
            + "audioDelivered=147 maxAudioGapMs=249 "
            + "audioDropped=0 audioDropPreSession=2 audioDropDataNotReady=0 "
            + "audioDropAppendFailed=0 "
            + "audioSpan=3.10 audioPTSSpan=5.40 videoSpan=5.43 videoFrames=96 "
            + "videoDropped=67 videoDropLate=4 videoDropOutOfBuffers=63 "
            + "videoDropDiscontinuity=0 videoDropOther=0 "
        let a22 = "videoArrivals=163 arrivalSpanMs=5431.0 arrivalMaxGapMs=248.6 "
            + "appendFrames=163 appendTotalMs=4210.4 appendMaxMs=61.2 appendSetupMs=18.4 "
            + "previewFrames=81 previewRenderMs=980.5 previewRenderMaxMs=42.1 "
            + "previewDeliverMs=120.7 previewDeliverMaxMs=9.8 previewFirstMs=88.3 "
            + "queueBusyPct=97.8 srcFmt=420v srcSize=1920x1080 "

        XCTAssertTrue(line.hasSuffix(throughA21 + a22 + "OUTCOME=sealed\n"), line)
        XCTAssertTrue(line.hasPrefix("micEnabled=1 route=toggle "), line)
    }

    /// EVERY ESTABLISHED PREFIX MUST NOT MOVE, AND THE RULE IS NOW CUMULATIVE. The whole use of the file is
    /// diffing device runs, and each round has added fields to a ledger that older lines were written against:
    /// build 2235's lines predate the A21 video-drop fields, and build 2250's predate the A22 frame-budget fields.
    /// So every new group goes AFTER every existing one and BEFORE `OUTCOME`. A 2235 line, a 2250 line and a
    /// current one therefore still line up field-for-field as far as the oldest of them goes, and `OUTCOME` stays
    /// the terminator throughout. This pins both boundaries rather than trusting them — A20 before A21, A21 before
    /// A22, A22 before `OUTCOME`.
    func test_captureAudioDiagLine_appendsEachRoundsFields_afterTheLast_beforeOutcome() {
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
        let frameTimings = CameraSession.CaptureFrameTimings(
            videoArrivals: 351, arrivalSpanMs: 11600.0, arrivalMaxGapMs: 34.1,
            appendFrames: 351, appendTotalMs: 210.6, appendMaxMs: 1.9, appendSetupMs: 14.2,
            previewFrames: 175, previewRenderMs: 1400.0, previewRenderMaxMs: 11.4,
            previewDeliverMs: 320.5, previewDeliverMaxMs: 4.2, previewFirstMs: 70.1,
            srcPixelFormat: 0x34323076 /* '420v' */, srcWidth: 1920, srcHeight: 1080)
        let line = CameraSession.captureAudioDiagLine(
            start: start, delivery: CameraSession.CaptureAudioDelivery(delivered: 548, maxGapMs: 24.0),
            videoDrops: videoDrops, frameTimings: frameTimings, track: totals, outcome: "sealed")

        guard let framesAt = line.range(of: "videoFrames=348"),
              let dropsAt = line.range(of: "videoDropped=3"),
              let arrivalsAt = line.range(of: "videoArrivals=351"),
              let outcomeAt = line.range(of: "OUTCOME=") else {
            return XCTFail("the line lost a field it must always carry: \(line)")
        }
        XCTAssertLessThan(framesAt.lowerBound, dropsAt.lowerBound,
                          "the A21 fields must follow the A20 fields, or old device lines stop diffing")
        XCTAssertLessThan(dropsAt.lowerBound, arrivalsAt.lowerBound,
                          "the A22 fields must follow the A21 fields, or build-2250 lines stop diffing")
        XCTAssertLessThan(arrivalsAt.lowerBound, outcomeAt.lowerBound,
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
        // The A22 lanes get the same treatment: a `CACurrentMediaTime()` difference cannot itself go non-finite, but
        // the formatter is shared and a field that CAN print `nan` will eventually. Every one of them is exercised.
        let frameTimings = CameraSession.CaptureFrameTimings(
            videoArrivals: 4, arrivalSpanMs: .nan, arrivalMaxGapMs: .infinity,
            appendFrames: 4, appendTotalMs: .nan, appendMaxMs: -.infinity, appendSetupMs: .nan,
            previewFrames: 2, previewRenderMs: .nan, previewRenderMaxMs: .nan,
            previewDeliverMs: .infinity, previewDeliverMaxMs: .nan, previewFirstMs: .nan,
            srcPixelFormat: nil, srcWidth: nil, srcHeight: nil)
        let line = CameraSession.captureAudioDiagLine(
            start: start, delivery: delivery, videoDrops: .none, frameTimings: frameTimings,
            track: totals, outcome: "sealed")

        XCTAssertFalse(line.contains("nan"), line)
        XCTAssertFalse(line.contains("inf"), line)
        XCTAssertTrue(line.contains("maxAudioGapMs=n/a"), line)
        XCTAssertTrue(line.contains("audioSpan=n/a audioPTSSpan=n/a videoSpan=n/a"), line)
        XCTAssertTrue(line.contains("arrivalSpanMs=n/a arrivalMaxGapMs=n/a"), line)
        XCTAssertTrue(line.contains("appendTotalMs=n/a appendMaxMs=n/a appendSetupMs=n/a"), line)
        // And a non-finite span must not produce a `queueBusyPct` number either — the ratio inherits the NaN, and
        // an unmeasured denominator reported as a percentage is the quiet-wrong this whole convention exists for.
        XCTAssertTrue(line.contains("queueBusyPct=n/a"), line)
        // A nil source is the OTHER way a field can go missing, and it must not print an empty value: an empty
        // field puts a DOUBLE SPACE into a space-delimited ledger and the line stops being parseable.
        XCTAssertTrue(line.contains("srcFmt=n/a srcSize=n/a"), line)
        XCTAssertFalse(line.contains("  "), "a double space means a field emitted nothing: \(line)")
    }

    // MARK: AN4 A22 — the frame-budget instrument
    //
    // WHAT IS AND IS NOT TESTABLE. The three accumulator sites (`didOutput`'s video branch, `append`, and the
    // clip-boundary resets) all need a live `AVCaptureSession` delivering real sample buffers, so no unit test can
    // reach any of them — the same limitation, for the same reason, as the A23/A24 note below. What IS testable is
    // the part a device reading actually depends on: the arithmetic of `queueBusyPct` and the formatting of every
    // field. A number that is quietly wrong is worse than a missing one, because the whole round is a decision made
    // from these values.

    /// `queueBusyPct` IS A DUTY CYCLE, and the three lanes' milliseconds over the arrival span is the only sound way
    /// to combine them. The `af19ae13` instrument published a per-frame mean instead and it was wrong by
    /// construction: append runs every frame and preview every OTHER frame, so one denominator understated the
    /// preview lane by half. This pins the replacement.
    func test_queueBusyPct_isBusyMillisecondsOverTheArrivalSpan() {
        let timings = CameraSession.CaptureFrameTimings(
            videoArrivals: 300, arrivalSpanMs: 10_000, arrivalMaxGapMs: 34,
            appendFrames: 300, appendTotalMs: 1_000, appendMaxMs: 5, appendSetupMs: 12,
            previewFrames: 150, previewRenderMs: 2_000, previewRenderMaxMs: 20,
            previewDeliverMs: 500, previewDeliverMaxMs: 6, previewFirstMs: 40,
            srcPixelFormat: nil, srcWidth: nil, srcHeight: nil)
        // 1000 + 2000 + 500 = 3500 busy ms in a 10 000 ms window.
        XCTAssertEqual(timings.queueBusyPct, 35.0, accuracy: 0.0001)
        // The setup one-offs are NOT part of the ratio's inputs beyond the totals they are already inside — the
        // busy figure must account for real elapsed work, or it stops being a duty cycle.
        XCTAssertTrue(timings.queueBusyPct.isFinite)
    }

    /// A ZERO OR NEGATIVE SPAN MUST NOT DIVIDE. A clip with fewer than two arrivals has no span, and a duty cycle
    /// computed against it would be an infinity that `%.1f` prints as `inf` — unparseable garbage in the one file
    /// whose entire use is being read field by field. It must resolve to the `n/a` token instead.
    func test_queueBusyPct_withNoArrivalSpan_reportsNotAvailable() {
        for span in [0.0, -1.0] {
            let timings = CameraSession.CaptureFrameTimings(
                videoArrivals: 1, arrivalSpanMs: span, arrivalMaxGapMs: 0,
                appendFrames: 1, appendTotalMs: 8, appendMaxMs: 0, appendSetupMs: 8,
                previewFrames: 1, previewRenderMs: 3, previewRenderMaxMs: 0,
                previewDeliverMs: 1, previewDeliverMaxMs: 0, previewFirstMs: 4,
                srcPixelFormat: nil, srcWidth: nil, srcHeight: nil)
            XCTAssertTrue(timings.queueBusyPct.isNaN, "span \(span) must not yield a number")

            let line = CameraSession.captureAudioDiagLine(
                start: Self.healthyDiagStart, delivery: .none, videoDrops: .none,
                frameTimings: timings, track: .none, outcome: "sealed")
            XCTAssertTrue(line.contains("queueBusyPct=n/a"), line)
            XCTAssertFalse(line.contains("inf"), line)
        }
    }

    /// THE REFUSED SHUTTER'S LINE MUST STILL PARSE. `.none` is what the three mic guards emit, and the source
    /// fields have never been measured on that path. Zero-defaulting them would print `srcFmt=0 srcSize=0x0`, which
    /// reads as a real 0x0 frame; leaving them empty would emit a double space and break the field split. Both are
    /// quiet degradations, so the token is the only honest answer.
    func test_frameTimingsNone_printsTheNotAvailableToken_forEveryUnmeasuredField() {
        let line = CameraSession.captureAudioDiagLine(
            start: Self.healthyDiagStart, delivery: .none, videoDrops: .none,
            frameTimings: .none, track: .none, outcome: "refused-no-audio-input")
        XCTAssertTrue(line.contains("srcFmt=n/a srcSize=n/a "), line)
        XCTAssertTrue(line.contains("queueBusyPct=n/a "), line)
        XCTAssertFalse(line.contains("srcSize=0x0"), "a refused shutter must not report a 0x0 frame: \(line)")
        XCTAssertFalse(line.contains("  "), "a double space means a field emitted nothing: \(line)")
        // Every field is present even when nothing was measured — a line that DROPS fields cannot be diffed
        // against one that carries them, which is the only thing the file is for.
        for field in ["videoArrivals=", "arrivalSpanMs=", "arrivalMaxGapMs=", "appendFrames=", "appendTotalMs=",
                      "appendMaxMs=", "appendSetupMs=", "previewFrames=", "previewRenderMs=",
                      "previewRenderMaxMs=", "previewDeliverMs=", "previewDeliverMaxMs=", "previewFirstMs=",
                      "queueBusyPct=", "srcFmt=", "srcSize="] {
            XCTAssertTrue(line.contains(field), "missing \(field) in: \(line)")
        }
    }

    /// THE LANE FIGURES NEED ONE DECIMAL, and `%.0f` is not enough. A per-frame maximum that matters lives in the
    /// single-digit milliseconds against a 33.3 ms slot, so rounding to whole milliseconds would print a 0.4 ms
    /// preview render and a 1.4 ms one as `0` and `1` — collapsing exactly the resolution the round turns on.
    func test_captureAudioDiagLine_printsTheLaneFigures_toOneDecimal() {
        let timings = CameraSession.CaptureFrameTimings(
            videoArrivals: 2, arrivalSpanMs: 33.35, arrivalMaxGapMs: 33.35,
            appendFrames: 2, appendTotalMs: 0.84, appendMaxMs: 0.44, appendSetupMs: 14.25,
            previewFrames: 1, previewRenderMs: 1.44, previewRenderMaxMs: 1.44,
            previewDeliverMs: 0.36, previewDeliverMaxMs: 0.36, previewFirstMs: 9.05,
            srcPixelFormat: 0x42475241 /* 'BGRA' */, srcWidth: 640, srcHeight: 480)
        let line = CameraSession.captureAudioDiagLine(
            start: Self.healthyDiagStart, delivery: .none, videoDrops: .none,
            frameTimings: timings, track: .none, outcome: "sealed")
        XCTAssertTrue(line.contains("appendMaxMs=0.4 "), line)
        XCTAssertTrue(line.contains("previewRenderMaxMs=1.4 "), line)
        XCTAssertTrue(line.contains("previewDeliverMaxMs=0.4 "), line)
        XCTAssertTrue(line.contains("appendSetupMs=14.2 "), line)
        XCTAssertTrue(line.contains("srcFmt=BGRA srcSize=640x480 "), line)
    }

    /// A printable FourCC prints as its four characters; anything else falls back to the raw decimal rather than
    /// emitting control bytes into a text ledger.
    func test_fourCCString_printsPrintableCodes_andFallsBackOtherwise() {
        XCTAssertEqual(CameraSession.fourCCString(0x34323076), "420v")
        XCTAssertEqual(CameraSession.fourCCString(0x42475241), "BGRA")
        // Zero is the case that matters: it is what a zero-defaulted source field would have carried, and its four
        // bytes are unprintable, so it must not silently produce an EMPTY string in a space-delimited line.
        XCTAssertEqual(CameraSession.fourCCString(0), "0")
        XCTAssertFalse(CameraSession.fourCCString(0).isEmpty)
    }

    /// A fully-populated, healthy `CaptureAudioDiagStart` for the A22 cases, which are about the frame budget and
    /// have nothing to say about the audio-session posture.
    private static let healthyDiagStart = CameraSession.CaptureAudioDiagStart(
        micEnabled: true, route: .toggle, inputBeforeSync: true, inputAfterSync: true,
        demandRaised: true, recordCapable: true,
        avCategory: AVAudioSession.Category.playAndRecord.rawValue,
        avMode: AVAudioSession.Mode.videoRecording.rawValue,
        otherAudioPlaying: false, renderInFlight: false)

    // MARK: AN4 A23/A24 — the session runtime-fault line
    //
    // WHAT IS AND IS NOT TESTABLE HERE. A23 put a bracket inside `applyCaptureFormat`'s `queue.async` block —
    // detach the mic input, change the session preset, re-add via `syncAudioCaptureGraph()` — and this comment
    // recorded that no unit test could reach it: under the XCTest host `applyCaptureFormat` short-circuits at its
    // first line (`CameraSession.isHostedTest`) and never reaches the queue block, and `syncAudioCaptureGraph` /
    // `detachAudioInput` are private and no-op on the same gate. That is still true, and the device probe that
    // followed proved the cost of it: the bracket's own re-add was the fault it was added to prevent.
    //
    // A24 DELETED THE BRACKET, and what a unit test can honestly hold is the SHAPE of the code that replaced it —
    // that `applyCaptureFormat` no longer touches the audio graph at all, and that `start()` enqueues its mic sync
    // BEFORE `startRunning()` so the attach lands on a stopped session. Those are structural facts about
    // unreachable code, so `CameraSessionAudioGraphWiringTests` pins them by reading the source. Whether the
    // -11800 fault actually stops is verified on a phone or not at all; no fake `AVCaptureSession` can answer it,
    // because it is precisely the OS's ordering rules that are in question.
    //
    // What IS testable at runtime is the fault line the next device reading depends on — same discipline, and
    // same reason, as `captureAudioDiagLine` above it.

    /// THE FAULT AS IT NOW PRINTS. The old observer emitted `localizedDescription` alone, which is why placing the
    /// A23 fault cost a device round trip — the sentence is the same for a media-services reset, a seized camera
    /// and an `unknown`. This case pins the FORMAT with a fully-populated line; the measured A24 signature
    /// (`code=-11800 running=1 audioInputAttached=0`) is pinned by the case below it.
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

    /// THE MEASURED A24 SIGNATURE, pinned so the next device trail can be diffed against it by eye. Two faults
    /// were captured on device and both printed this: `-11800` / `unknown`, on a session that was RUNNING, with
    /// NO audio input attached yet — the state a mic add sees at its `beginConfiguration`, one step before the
    /// input joins. A23 had predicted the opposite in all three fields (`running=0`, `audioInputAttached=1`, a
    /// preset change), which is what sent the fix at the wrong half of the bracket.
    func test_sessionRuntimeErrorDiagLine_printsTheMeasuredA24Signature() {
        let line = CameraSession.sessionRuntimeErrorDiagLine(
            domain: AVFoundationErrorDomain,
            code: -11800,
            description: "The operation could not be completed",
            isRunning: true,
            preset: AVCaptureSession.Preset.hd1920x1080.rawValue,
            audioInputAttached: false)

        XCTAssertTrue(line.contains("code=-11800 name=unknown"), line)
        XCTAssertTrue(line.contains("running=1"), line)
        XCTAssertTrue(line.contains("audioInputAttached=0"), line)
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

    // MARK: AN4 A24 — a stale audio hand-back must not land after a fresh acquire
    //
    // THE DEFECT. `stop()` hands the audio channel back on a MAIN-THREAD HOP taken from inside a camera-queue
    // block. `start()` raises the demand SYNCHRONOUSLY on main and only then enqueues its own camera-queue work. So
    // on a close-and-reopen flick — a Light Table round trip, a foreground return — `start()`'s raise lands first
    // and `stop()`'s drop arrives afterwards and takes it back down, leaving an OPEN camera on a session that was
    // just resolved to `.ambient` by a close that already finished.
    //
    // WHAT THESE TESTS DO AND DO NOT COVER. The release itself sits inside two nested async hops on a live
    // `AVCaptureSession`, and no unit test can reach it — the same limitation as the A22 accumulators and the
    // A23/A24 graph bracket. So the ordering DECISION was factored out as a pure function and the counter it reads
    // was made readable, and those two are what is pinned here. The async hop ordering itself is architecture, not
    // an assertion: it rests on `queue` being serial and on the release being enqueued from it.
    //
    // THE POLITENESS PROMISE IS NOT WHAT CHANGED. myClick still hands the channel back on close and still tells the
    // photographer when a hand-back fails. Only staleness is new.

    /// THE WHOLE RULE, and it is deliberately this small: a release belongs to the close that scheduled it, and is
    /// only still valid if no OPEN has happened since.
    func test_shouldReleaseAudioSession_onlyWhenNoOpenHappenedSince() {
        // The ordinary close: nothing opened between scheduling the release and it landing.
        XCTAssertTrue(CameraSession.shouldReleaseAudioSession(generationAtClose: 0, generationNow: 0))
        XCTAssertTrue(CameraSession.shouldReleaseAudioSession(generationAtClose: 7, generationNow: 7))
        // The flick: an open landed in between, so this release is stale and would undo it.
        XCTAssertFalse(CameraSession.shouldReleaseAudioSession(generationAtClose: 0, generationNow: 1))
        XCTAssertFalse(CameraSession.shouldReleaseAudioSession(generationAtClose: 7, generationNow: 9))
    }

    /// WHY A COUNTER AND NOT A FLAG. `stop(); start(); stop()` is an ordinary flick, and the two closes must resolve
    /// OPPOSITELY: the first release is stale and must be suppressed, the second is current and must land. A boolean
    /// "was reopened" cannot express that — it would suppress both, and closing the camera would stop handing the
    /// channel back at all, which is the promise this workline exists to keep.
    func test_shouldReleaseAudioSession_distinguishesTwoClosesAroundOneOpen() {
        let firstClose: UInt64 = 4          // stop() — captured before the open
        let afterOpen: UInt64 = 5           // start() bumped it
        let secondClose: UInt64 = 5         // stop() again — captured after the open
        XCTAssertFalse(CameraSession.shouldReleaseAudioSession(generationAtClose: firstClose,
                                                              generationNow: afterOpen),
                       "the release scheduled BEFORE the open is stale")
        XCTAssertTrue(CameraSession.shouldReleaseAudioSession(generationAtClose: secondClose,
                                                             generationNow: afterOpen),
                      "the release scheduled AFTER the open must still hand the channel back")
    }

    /// THE COUNTER MUST ADVANCE ON A CAMERA-LESS HOST, and this is the assertion that does the real work.
    ///
    /// `start()` returns early under both `SimRig.active` and `CameraSession.isHostedTest`, while `stop()` is gated
    /// on NEITHER. So the bump has to sit ABOVE both returns: below either one, an open would not be counted, a
    /// stale release would still look current, and the gate would quietly stop working — with nothing able to see
    /// it, because the release lives where no test can go. Bumping above the returns is safe precisely because it is
    /// bookkeeping: it touches no session, no capture graph and no audio posture.
    func test_start_countsEveryOpen_evenOnACameraLessHost() {
        let session = CameraSession()
        let before = session.cameraStartGeneration
        session.start()
        XCTAssertEqual(session.cameraStartGeneration, before + 1,
                       "an open that is not counted leaves a stale hand-back looking current")
        session.start()
        XCTAssertEqual(session.cameraStartGeneration, before + 2, "every open counts, not just the first")
    }

    /// THE TWO HALVES COMPOSED — the real counter driving the real decision, which is as close to the live gate as
    /// anything without a camera gets. A close, then an open: the close's release is stale.
    func test_closeThenReopen_makesTheClosesReleaseStale() {
        let session = CameraSession()
        // What `stop()` captures, on the caller's thread, at the instant the close is requested.
        let generationAtClose = session.cameraStartGeneration
        session.start()
        XCTAssertFalse(CameraSession.shouldReleaseAudioSession(generationAtClose: generationAtClose,
                                                              generationNow: session.cameraStartGeneration),
                       "the camera is open again — dropping the demand now would undo the fresh open's posture")
    }

    /// AND THE CASE THAT MUST NOT REGRESS: a plain close with no reopen still releases. This is the behaviour
    /// device tests A-T16 and A-T21 cover (music hands back on close; the mic is reclaimed on a foreground return),
    /// and a gate that suppressed this would leave the photographer's music dead — the exact defect AN4 Part 2 fixed.
    func test_closeWithNoReopen_stillReleases() {
        let session = CameraSession()
        let generationAtClose = session.cameraStartGeneration
        XCTAssertTrue(CameraSession.shouldReleaseAudioSession(generationAtClose: generationAtClose,
                                                             generationNow: session.cameraStartGeneration),
                      "nothing reopened the camera, so the hand-back is this close's to make")
    }

    // MARK: - A28: the visible restart net

    /// The net's SENTENCE is the half that cannot be proven on a simulator, so it is pinned here instead. It must
    /// say what happened rather than reassure — a user who was recording needs to know the clip ended early, and
    /// a soothing "everything is fine" would be the silent-fallback failure wearing a friendly face.
    func test_restartNet_messageSaysWhatHappened_andWarnsAboutAClipInFlight() {
        let m = CameraSession.cameraRestartedAfterFaultMessage
        XCTAssertTrue(m.contains("restarted"), "the user is told the app acted, not that nothing happened")
        XCTAssertTrue(m.lowercased().contains("recording"),
                      "a clip in flight ended where the camera stopped — that is the part that costs them something")
        XCTAssertFalse(m.lowercased().contains("sorry"), "state the fact; do not apologise at the user")
    }

    /// The net is ONCE per session life and only for a session that is NOT RUNNING. Both halves are the guard
    /// against the item-55 self-heal that wedged mediaserverd by retrying against a live session. The predicate is
    /// asserted through the message + title pair rather than by faking AVFoundation, which a unit test cannot do:
    /// what IS checkable here is that the title is not the generic capture-failure one, because "Capture failed"
    /// would be a lie — nothing failed to save.
    func test_restartNet_titleIsNotAGenericCaptureFailure() {
        XCTAssertEqual(ViewfinderModel.cameraRestartedTitle, "Camera restarted")
        XCTAssertNotEqual(ViewfinderModel.cameraRestartedTitle, ViewfinderModel.microphoneTitle)
    }

    // MARK: - A-T81: the record gate + frameless watchdog

    /// The gate's decision, pinned at its edges. Device truth behind the numbers (capture-audio-diag,
    /// 2026-08-15): a real record started on a running session with `videoArrivals=0 previewFrames=0` — the
    /// graph said capable while the pipeline delivered nothing, and the writer sealed a zero-frame error only
    /// when the user gave up. Healthy delivery is ~33 ms spacing, so half a second of silence is a stopped
    /// pipeline, not jitter.
    func test_recordGate_firesOnSilence_andStaysOutOfHealthyTaps() {
        // Never stamped since the session came up: silent, restart first.
        XCTAssertTrue(CameraSession.recordNeedsDeliveryRestart(lastArrival: 0, ageSeconds: 999))
        // Fresh delivery: a frame 33 ms ago is a healthy pipeline — the gate must not touch the tap.
        XCTAssertFalse(CameraSession.recordNeedsDeliveryRestart(lastArrival: 100.0, ageSeconds: 0.033))
        // At the threshold exactly: still healthy (strictly-greater fires, so boundary jitter cannot flap).
        XCTAssertFalse(CameraSession.recordNeedsDeliveryRestart(
            lastArrival: 100.0, ageSeconds: CameraSession.recordDeliveryStaleThreshold))
        // Past it: silent.
        XCTAssertTrue(CameraSession.recordNeedsDeliveryRestart(
            lastArrival: 100.0, ageSeconds: CameraSession.recordDeliveryStaleThreshold + 0.001))
    }

    /// The gate's diag line, fixed-format like its siblings so two device runs diff field by field.
    /// `staleMs=-1` is the "never stamped" arm, distinct from any measured staleness.
    func test_recordGate_diagLineFormat() {
        XCTAssertEqual(CameraSession.recordGateDiagLine(staleMs: 812.4, restarted: true),
                       "record-gate: staleMs=812 restarted=1\n")
        XCTAssertEqual(CameraSession.recordGateDiagLine(staleMs: -1, restarted: false),
                       "record-gate: staleMs=-1 restarted=0\n")
    }

    /// The gate's sentence: same channel as A28's net, different fact — the session was running and silent,
    /// and the user's recording goes AHEAD after the bounce (nothing of theirs ended early this time).
    func test_recordGate_messageSaysTheRecordingContinues() {
        let m = CameraSession.cameraRestartedSilentDeliveryMessage
        XCTAssertTrue(m.contains("restarted"), "the user is told the app acted")
        XCTAssertTrue(m.lowercased().contains("recording"), "and what it means for the clip they asked for")
        XCTAssertNotEqual(m, CameraSession.cameraRestartedAfterFaultMessage,
                          "a different fact must not wear the A28 sentence — that one says a clip ENDED")
    }

    /// The watchdog's deadline outlives the gate's restart by a wide margin — a bounce lands well under a
    /// second, so a watchdog that fired inside it would stop the very recording the gate just rescued.
    func test_framelessWatchdog_deadlineOutlivesTheGateRestart() {
        XCTAssertGreaterThan(CameraSession.recordFramelessDeadline, 2.0)
        XCTAssertLessThan(CameraSession.recordFramelessDeadline, 5.0,
                          "past a few seconds the user is discovering the failure themselves again")
    }

}
