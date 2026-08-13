import XCTest
@testable import MyClick

/// STRUCTURAL GUARDS ON THE AUDIO-GRAPH WIRING IN `CameraSession` (AN4 A24).
///
/// WHY THESE READ THE SOURCE INSTEAD OF CALLING THE CODE. Every method these tests are about is unreachable
/// from the XCTest host, by design and not by accident: `start()` and `startVideoRecording` return at their
/// first line on `CameraSession.isHostedTest`, `applyCaptureFormat` short-circuits on the same gate before it
/// ever enqueues its `queue.async` block, and `syncAudioCaptureGraph` / `detachAudioInput` are private and
/// no-op on that gate too. There is no real `AVCaptureSession` in a test host to configure, and faking one
/// would assert against the fake's ordering rules rather than the OS's — and it is exactly the OS's rules that
/// this workline is about. `CameraSessionTests` records that reasoning at length and it has not changed.
///
/// What HAS changed is that a device probe measured the cost of leaving these facts unguarded. A23 added a
/// detach/preset/re-add bracket to `applyCaptureFormat` to protect a preset change; the probe then caught two
/// `AVFoundationErrorDomain -11800` faults and both landed on the bracket's own mic RE-ADD, on a running
/// session, with the preset change already committed cleanly. The fix is the SHAPE of two methods — one no
/// longer touches the audio graph, the other attaches before it starts the session — and a shape is a fact a
/// test can hold even when the behaviour is not reachable.
///
/// SO THESE ARE ARCHITECTURE TESTS, and they are honest about their limit: they prove the code still says what
/// the fix says. They do NOT prove the fault stopped. Only a phone does that.
///
/// The source is located relative to this file's own compile-time path, and a miss is a hard failure — a
/// structural guard that silently skips when it cannot find its subject guards nothing.
final class CameraSessionAudioGraphWiringTests: XCTestCase {

    /// A guard that cannot reach its subject fails loud. No silent fallback, no skip.
    private struct WiringGuardFailure: Error, CustomStringConvertible {
        let description: String
    }

    // MARK: - Source access

    /// `<repo>/ios/MyClick/Camera/CameraSession.swift`, resolved from `<repo>/ios/MyClickTests/<this file>`.
    private func cameraSessionSource() throws -> String {
        let thisFile = URL(fileURLWithPath: #filePath)
        let iosRoot = thisFile               // .../ios/MyClickTests/CameraSessionAudioGraphWiringTests.swift
            .deletingLastPathComponent()     // .../ios/MyClickTests
            .deletingLastPathComponent()     // .../ios
        let source = iosRoot
            .appendingPathComponent("MyClick")
            .appendingPathComponent("Camera")
            .appendingPathComponent("CameraSession.swift")
        let text = try XCTUnwrap(
            try? String(contentsOf: source, encoding: .utf8),
            "could not read \(source.path) — these guards assert on the source text, so a missing source is a "
            + "failure, not a skip")
        XCTAssertFalse(text.isEmpty, "CameraSession.swift read as empty")
        return text
    }

    /// The body of the declaration whose line contains `marker`, from its opening `{` to the matching `}`.
    /// Brace-balanced rather than line-counted, so the guards do not drift as the method grows.
    ///
    /// The opening brace is searched for from the marker's START, not its end, so a marker that already includes
    /// the brace (`func start() {`, needed to tell it from `func start(to url:`) finds its own rather than
    /// silently latching onto the next one down and extracting a body that is not the subject at all. Every
    /// caller also asserts something the real body must contain, so a mis-extraction fails loud either way.
    private func body(containing marker: String, in source: String) throws -> String {
        let start = try XCTUnwrap(source.range(of: marker),
                                  "\(marker) is gone from CameraSession.swift — the guard has lost its subject")
        let openBrace = try XCTUnwrap(source.range(of: "{", range: start.lowerBound..<source.endIndex),
                                      "no opening brace after \(marker)")
        var depth = 0
        var index = openBrace.lowerBound
        while index < source.endIndex {
            let character = source[index]
            if character == "{" { depth += 1 }
            if character == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[source.index(after: openBrace.lowerBound)..<index])
                }
            }
            index = source.index(after: index)
        }
        throw WiringGuardFailure(description: "unbalanced braces after \(marker)")
    }

    /// Drop `//` comments so the guards assert on CODE, not on prose. Both methods under test carry long notes
    /// that name the very symbols being asserted absent, and a guard that cannot tell an explanation from a call
    /// is a guard that fails for the wrong reason. No string literal in either body contains `//`.
    private func codeOnly(_ body: String) -> String {
        body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                guard let comment = line.range(of: "//") else { return String(line) }
                return String(line[line.startIndex..<comment.lowerBound])
            }
            .joined(separator: "\n")
    }

    // MARK: - applyCaptureFormat must not touch the audio graph

    /// THE A24 DELETION, PINNED. `applyCaptureFormat` runs on EVERY camera open and after EVERY recording ends,
    /// so a bracket here is not a rare mode-switch cost: it supplied 8 of the 13 live-session mic adds the device
    /// probe counted across two cold launches, and the probe caught the fault on one of them. The preset change
    /// itself never faulted in 8 measured transactions. Re-adding a detach or a re-sync here reintroduces exactly
    /// the operation that faulted.
    func test_applyCaptureFormat_doesNotMutateTheAudioGraph() throws {
        let source = try cameraSessionSource()
        let code = codeOnly(try body(containing: "func applyCaptureFormat(", in: source))

        XCTAssertTrue(code.contains("session.beginConfiguration()"),
                      "sanity: the extracted body is not applyCaptureFormat's preset transaction")
        XCTAssertFalse(code.contains("detachAudioInput()"),
                       "AN4 A24: applyCaptureFormat must not detach the mic — the bracket's re-add is the fault")
        XCTAssertFalse(code.contains("syncAudioCaptureGraph()"),
                       "AN4 A24: applyCaptureFormat must not re-add the mic — that add, on a running session, is "
                       + "the operation the device probe caught faulting with -11800, twice")
    }

    // MARK: - start() must attach the mic before it starts the session

    /// THE A24 REORDER, PINNED. `start()` enqueues both the mic graph sync and `startRunning()` onto the SERIAL
    /// camera queue, so the enqueue order IS the execution order. Sync first means the attach lands on a STOPPED
    /// session; the old order put it on a running one, four times across the probe's two cold launches, and that
    /// is the operation the -11800 faults landed on.
    func test_start_enqueuesTheMicGraphSync_beforeStartRunning() throws {
        let source = try cameraSessionSource()
        let code = codeOnly(try body(containing: "func start() {", in: source))

        let sync = try XCTUnwrap(code.range(of: "syncAudioCaptureGraph()"),
                                 "AN4 A19: start() must still restore the mic input that stop() tore down")
        let run = try XCTUnwrap(code.range(of: "startRunning()"),
                                "sanity: the extracted body is not start()")
        XCTAssertTrue(sync.lowerBound < run.lowerBound,
                      "AN4 A24: the mic graph sync must be enqueued BEFORE startRunning(), so the attach lands "
                      + "on a stopped session — the reverse is what the -11800 faults landed on")
    }

    /// THE A10 ORDERING IS UNCHANGED BY THE A24 REORDER, and this is the guard that says so. A10 is about the
    /// AUDIO SESSION versus the GRAPH: the session must be record-capable BEFORE the input joins, or the input
    /// connects and never delivers a buffer — a silent clip with the mic UI lit. A24 only moved the graph attach
    /// relative to `startRunning()`. Both must hold, so both are pinned: `applyAudioSession()` still comes first.
    func test_start_appliesTheAudioSession_beforeTouchingTheGraph() throws {
        let source = try cameraSessionSource()
        let code = codeOnly(try body(containing: "func start() {", in: source))

        let audioSession = try XCTUnwrap(code.range(of: "applyAudioSession()"),
                                         "AN4 A19: start() must still re-raise the microphone demand stop() dropped")
        let sync = try XCTUnwrap(code.range(of: "syncAudioCaptureGraph()"))
        XCTAssertTrue(audioSession.lowerBound < sync.lowerBound,
                      "AN4 A10 ON-direction: the audio session must be record-capable before the mic input joins "
                      + "the graph, or the input connects and delivers nothing")
    }

    // MARK: - start() must not swallow a refused audio posture

    /// THE REFUSAL MUST REACH THE PHOTOGRAPHER, and this guard exists because the branch that tells them CANNOT be
    /// reached at runtime from a test: `AppAudioSession.apply()` returns true unconditionally under the XCTest host
    /// (and for an unchanged plan), so `applyAudioSession()` never returns false here. The shape is therefore the
    /// only thing checkable — the same bargain the guards above strike, for the same reason.
    ///
    /// WHY IT MATTERS MORE THAN IT LOOKS. `start()` used to DISCARD the Bool, alone among the posture-applying call
    /// sites: `setMicrophoneEnabled` announces in both directions, and this one logged and moved on. The A24 release
    /// gate then made that hole load-bearing rather than merely untidy — when a re-open's raise is REFUSED, the gate
    /// SUPPRESSES the stale hand-back that was previously the only thing that said anything at all, so the
    /// photographer would be left with an unknown audio posture and complete silence about it. Suppressing a STALE
    /// release must never mean suppressing a LIVE failure. A bare `applyAudioSession()` on its own line here
    /// reintroduces exactly that, which is why the discarded form is asserted absent rather than the announce merely
    /// asserted present.
    func test_start_announcesARefusedAudioPosture_ratherThanDiscardingTheResult() throws {
        let source = try cameraSessionSource()
        let code = codeOnly(try body(containing: "func start() {", in: source))

        XCTAssertTrue(code.contains("startRunning()"), "sanity: the extracted body is not start()")
        // The discarded form: `applyAudioSession()` as a whole statement, its Bool thrown away.
        let discarded = code.split(separator: "\n", omittingEmptySubsequences: false)
            .contains { $0.trimmingCharacters(in: .whitespaces) == "applyAudioSession()" }
        XCTAssertFalse(discarded,
                       "AN4 A24: start() must not discard applyAudioSession()'s result — with the stale-release "
                       + "gate in place, a refused raise would otherwise tell the photographer nothing at all")
        XCTAssertTrue(code.contains("announceMicrophoneFailure("),
                      "AN4 A24: a refused audio posture on a camera open must be announced, consistent with the "
                      + "two call sites in setMicrophoneEnabled — no silent fallback")
    }

    // MARK: - stop()'s hand-back is gated; its graph detach is not

    /// THE GATE GUARDS THE RELEASE AND NOTHING ELSE. `stop()` must still hand the audio channel back — that is the
    /// politeness promise, device-verified by A-T16 and A-T21 — so the gate's only job is to stop a STALE release
    /// landing after a fresh acquire. It has to sit between the close and `AppAudioSession.shared.drop`.
    func test_stop_gatesTheAudioReleaseOnTheStartGeneration() throws {
        let source = try cameraSessionSource()
        let code = codeOnly(try body(containing: "func stop()", in: source))

        let gate = try XCTUnwrap(code.range(of: "shouldReleaseAudioSession("),
                                 "AN4 A24: stop()'s hand-back must be ordered against a fresh open, or a stale "
                                 + "release lands after it and undoes the reopened camera's posture")
        let drop = try XCTUnwrap(code.range(of: "AppAudioSession.shared.drop("),
                                 "AN4 Part 2: stop() must still DROP the microphone demand — removing the release "
                                 + "leaves the photographer's music dead after they close the camera")
        XCTAssertTrue(gate.lowerBound < drop.lowerBound,
                      "the staleness check must come BEFORE the drop, or it decides nothing")
    }

    /// THE DETACH MUST STAY UNGATED. It is enqueued on the SERIAL camera queue ahead of `start()`'s own
    /// `syncAudioCaptureGraph()` hop, so FIFO already orders the two correctly — detach, then the fresh open
    /// re-attaches. There is no stale-detach failure to prevent, and gating it would be a guard with nothing behind
    /// it; worse, on a flick it would leave the previous open's input attached across a close.
    func test_stop_leavesTheGraphDetachUngated() throws {
        let source = try cameraSessionSource()
        let code = codeOnly(try body(containing: "func stop()", in: source))

        let detach = try XCTUnwrap(code.range(of: "detachAudioInput()"),
                                   "AN4: stop() must still hand the microphone hardware back with the camera")
        let gate = try XCTUnwrap(code.range(of: "shouldReleaseAudioSession("))
        XCTAssertTrue(detach.lowerBound < gate.lowerBound,
                      "the graph detach must precede the staleness gate, so the gate cannot skip it — FIFO on the "
                      + "serial queue already orders the detach against a fresh open's re-attach")
    }

    /// NO PATH THROUGH A CAMERA OPEN MAY PROMPT FOR MICROPHONE PERMISSION. Constructing an `AVCaptureDeviceInput`
    /// on an audio device with `.notDetermined` permission pops the system mic prompt, so the only method that
    /// does it — `syncAudioCaptureGraph` — must stay out of `configure()`, which runs before any permission check
    /// and whose callers are entitled to open the camera without asking for the microphone. A24 was explicitly
    /// designed around this: `start()` gets the attach onto a stopped session by REORDERING, not by moving it up
    /// into `configure()` where the permission gate is not yet closed.
    func test_configure_neverBuildsAnAudioInput_soACameraOpenCannotPromptForTheMicrophone() throws {
        let source = try cameraSessionSource()
        let code = codeOnly(try body(containing: "func configure() {", in: source))

        XCTAssertTrue(code.contains("session.addOutput(audioOutput)"),
                      "sanity: the extracted body is not configure() — it still adds the audio OUTPUT, which "
                      + "claims no hardware and prompts for nothing")
        XCTAssertFalse(code.contains("syncAudioCaptureGraph()"),
                       "configure() runs before any permission check; attaching the mic input there prompts for "
                       + "microphone permission on a plain camera open")
        XCTAssertFalse(code.contains("AVCaptureDevice.default(for: .audio)"),
                       "configure() must not resolve the microphone device — building an AVCaptureDeviceInput "
                       + "from it is what pops the system permission prompt")
    }
}
