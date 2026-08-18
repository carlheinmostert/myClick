#if DEBUG
import Foundation

// MARK: - PublishDebugLog — school-Click publish-failure instrumentation (session 569bca)
//
// A standalone debug log helper for the school-Click publish-failure investigation. Deliberately
// SEPARATE from the F9b `F9bDebugLog` (which the F9b drop-the-band fix is removing) and from the
// error-popup feature worker's files — this one is owned by the debug/school-click-publish-failure
// branch and is removed once post-fix verification logs prove success.
//
// Each event is POSTed as one NDJSON line to the local ingest server
// (http://192.168.0.189:7334/ingest/18e74430-9d6f-4516-9f07-a8b8699ece5b), which appends it to
// /Users/chm/dev/myclick/.cursor/debug-569bca.log. The device can't reach 127.0.0.1, so the LAN IP
// is used (the same pattern the F9b debug worker used).
//
// PRIVACY: no keys, no tokens, no ciphertext, no PII. Click ids + display names + error reasons +
// counts are fine. Each event carries a `hypothesisId` so the log analysis can map a line back to
// the hypothesis it tests (H1 group key / H2 RPC gate / H3 roster / H4 bootstrap / H5 reason capture).
//
// The POST is fire-and-forget: a detached Task with a short timeout that swallows all errors (a
// debug log must never break the publish path it is observing). Events are also stamped with the
// device-local time + a monotonic counter so out-of-order arrivals are sortable.

enum PublishDebugLog {
    static let sessionID = "569bca"
    static let ingestURL = "http://192.168.0.189:7334/ingest/18e74430-9d6f-4516-9f07-a8b8699ece5b"

    /// Emit one event. `eventName` is the durable label the log analysis greps for. `hypothesisId`
    /// tags the hypothesis this line tests (H1/H2/H3/H4/H5). `payload` is the structured body —
    /// keep values primitive (String/Int/Bool/UUID) so it serialises cleanly to JSON.
    static func event(_ eventName: String,
                      hypothesisId: String,
                      clickID: UUID? = nil,
                      clickName: String? = nil,
                      captureID: UUID? = nil,
                      payload: [String: Any] = [:]) {
        emit(eventName, hypothesisId: hypothesisId, clickID: clickID,
             clickName: clickName, captureID: captureID, payload: payload)
    }

    /// A convenience for the fail-loud catch blocks: capture the EXACT error type + reason so H5
    /// (reason discarded) is refuted or confirmed with cited evidence. The `errorDescription` is
    /// merged into the payload under the `errorDescription` key.
    static func failure(_ eventName: String,
                        hypothesisId: String,
                        clickID: UUID? = nil,
                        clickName: String? = nil,
                        captureID: UUID? = nil,
                        errorDescription: String,
                        payload: [String: Any] = [:]) {
        var p = payload
        p["errorDescription"] = errorDescription
        emit(eventName, hypothesisId: hypothesisId, clickID: clickID,
             clickName: clickName, captureID: captureID, payload: p)
    }

    /// The actual emit — shared by `event` and `failure`. Builds the NDJSON body and fire-and-forgets
    /// the POST. Never throws, never blocks the caller's actor (the detached Task hops off).
    private static func emit(_ eventName: String,
                             hypothesisId: String,
                             clickID: UUID?,
                             clickName: String?,
                             captureID: UUID?,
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
        if let clickName { body["clickName"] = clickName }
        if let captureID { body["captureID"] = captureID.uuidString }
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
#endif
