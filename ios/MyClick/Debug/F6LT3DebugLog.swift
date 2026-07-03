#if DEBUG
import Foundation

// MARK: - F6LT3DebugLog — F6 (create/enrol Done-to-root + auto-focus) + LT-3 (new Clicks missing from Light Table Streaming picker) instrumentation
//
// A standalone debug log helper for the F6 + LT-3 device-feedback failures (build 1115). Mirrors the
// build 1116 `PublishDebugLog` pattern (school-Click publish-failure investigation, session 569bca,
// in ios/MyClick/StreamingUI/Api/PublishDebugLog.swift) EXACTLY — same fire-and-forget POST shape,
// same NDJSON line per event, same monotonic counter for out-of-order sort — but with a SEPARATE
// session id (`f6lt3`) and a SEPARATE ingest UUID so the logs land in a separate file
// (/Users/chm/dev/myclick/.cursor/debug-f6lt3.log) and never collide with the publish-failure logs.
//
// Each event is POSTed as one NDJSON line to the local ingest server
// (http://192.168.0.189:7334/ingest/62201589-79f9-4d50-bf3a-e07126ade877), which routes by UUID and
// appends to /Users/chm/dev/myclick/.cursor/debug-f6lt3.log. The device can't reach 127.0.0.1, so the
// LAN IP is used (the same pattern the F9b + publish-failure debug workers used). The ingest server
// is .cursor/f6lt3-ingest-server.py (a routing replacement for .cursor/f9b-ingest-server.py so both
// sessions can coexist).
//
// PRIVACY: no keys, no tokens, no ciphertext, no PII. Click ids + display names + focus booleans +
// frame counts are fine. Each event carries a `hypothesisId` (F6-H1..H5, LT3-H1..H5) so the log
// analysis can map a line back to the hypothesis it tests.
//
// The POST is fire-and-forget: a detached Task with a short timeout that swallows all errors (a
// debug log must never break the path it is observing). Events are stamped with device-local time +
// a monotonic counter so out-of-order arrivals are sortable.

enum F6LT3DebugLog {
    static let sessionID = "f6lt3"
    static let ingestURL = "http://192.168.0.189:7334/ingest/62201589-79f9-4d50-bf3a-e07126ade877"

    /// The Click id most recently minted by `CreateClickView.pick()`, held so the refreshRoster +
    /// validBands instrumentation can answer "is the new Click in the roster / cache / bands yet?"
    /// without a side channel. Cleared nowhere — it's a debug-only stamp, overwritten on the next
    /// create. Plain property on the enum's namespace; read/written on the main actor.
    static var lastCreatedClickID: UUID?

    /// Emit one event. `eventName` is the durable label the log analysis greps for. `hypothesisId`
    /// tags the hypothesis this line tests (F6-H1..H5 / LT3-H1..H5). `payload` is the structured body
    /// — keep values primitive (String/Int/Bool/UUID) so it serialises cleanly to JSON.
    static func event(_ eventName: String,
                      hypothesisId: String,
                      clickID: UUID? = nil,
                      payload: [String: Any] = [:]) {
        emit(eventName, hypothesisId: hypothesisId, clickID: clickID, payload: payload)
    }

    private static func emit(_ eventName: String,
                             hypothesisId: String,
                             clickID: UUID?,
                             payload: [String: Any]) {
        let seq = counter.increment()
        var body: [String: Any] = [
            "sessionId": sessionID,
            "seq": seq,
            "ts": ISO8601DateFormatter().string(from: Date()),
            "event": eventName,
            "hypothesisId": hypothesisId
        ]
        if let clickID { body["clickID"] = clickID.uuidString }
        for (k, v) in payload { body[k] = v }
        post(body)
    }

    private static func post(_ body: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: []) else { return }
        var req = URLRequest(url: URL(string: ingestURL)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        req.timeoutInterval = 4
        Task.detached(priority: .background) {
            _ = try? await URLSession.shared.data(for: req)
        }
    }
}

/// A thread-safe monotonic int counter — the per-session event sequence so out-of-order arrivals
/// at the ingest server are sortable. Zero-dependency (a lock + an int).
private final class Counter {
    private var value = 0
    private let lock = NSLock()
    func increment() -> Int {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }
}

private let counter = Counter()
#else
import Foundation

/// Release-build no-op stub — keeps unconditional call sites compiling without shipping debug ingest.
enum F6LT3DebugLog {
    static var lastCreatedClickID: UUID?
    static func event(_ eventName: String,
                      hypothesisId: String,
                      clickID: UUID? = nil,
                      payload: [String: Any] = [:]) {}
}
#endif
