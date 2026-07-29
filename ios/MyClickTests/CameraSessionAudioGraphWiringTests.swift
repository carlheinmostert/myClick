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
    private func body(containing marker: String, in source: String) throws -> String {
        let start = try XCTUnwrap(source.range(of: marker),
                                  "\(marker) is gone from CameraSession.swift — the guard has lost its subject")
        let openBrace = try XCTUnwrap(source.range(of: "{", range: start.upperBound..<source.endIndex),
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
}
