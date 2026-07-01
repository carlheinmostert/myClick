import Foundation

// Debug ingestion logger for the F9b on-device regression investigation (session 569bca).
//
// Fire-and-forget NDJSON POST to the host's ingest server. Each line is one event:
//   {"sessionId":"569bca","ts":<iso8601>,"hypothesisId":"H1","event":"...","payload":{...}}
// The host server appends the raw line to /Users/chm/dev/myclick/.cursor/debug-569bca.log.
//
// What we log (and why) — see the F9b debug brief. NOTHING sensitive rides here: Click UUIDs are
// opaque ids (not biometric), Click NAMES are user-facing Click names (not biometric, not keys).
// No group keys, no tokens, no person PII. The endpoint is the LAN host only.
//
// This file is DEBUG INSTRUMENTATION — remove after the F9b fix is verified on device.

enum F9bDebug {
    static let sessionId = "569bca"
    /// The host ingest endpoint. 127.0.0.1 is unreachable from the device; use the Mac's LAN IP.
    /// Hard-coded for this session (Carl's Mac on the same Wi-Fi as the iPhone).
    static let endpoint = URL(string: "http://192.168.0.189:7334/ingest/18e74430-9d6f-4516-9f07-a8b8699ece5b")!

    /// Per-id dedupe for hot paths (displayName is called per render per chip). Avoids flooding the
    /// log with identical (id, result) pairs. Cleared on cache load. Key = "\(event):\(id):\(result)".
    private static var seen = Set<String>()
    private static let seenLock = NSLock()

    /// Log an event. `dedupeKey` optional — when provided, repeats of the same key are dropped.
    static func log(_ event: String,
                    hypothesisId: String,
                    payload: [String: Any] = [:],
                    dedupeKey: String? = nil) {
        if let dedupeKey {
            seenLock.lock()
            let isNew = seen.insert(dedupeKey).inserted
            seenLock.unlock()
            if !isNew { return }
        }
        var line: [String: Any] = [
            "sessionId": sessionId,
            "ts": ISO8601DateFormatter().string(from: Date()),
            "hypothesisId": hypothesisId,
            "event": event,
        ]
        if !payload.isEmpty { line["payload"] = payload }
        // JSONSerialization throws NSInvalidArgumentException (an ObjC exception) for non-serializable
        // Swift values (e.g. tuples -> __SwiftValue). Swift's `try?` does NOT catch NSException, so a
        // bad payload terminates the app. isValidJSONObject pre-checks and lets us drop the line instead.
        guard JSONSerialization.isValidJSONObject(line),
              let data = try? JSONSerialization.data(withJSONObject: line) else { return }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        req.timeoutInterval = 2
        URLSession.shared.dataTask(with: req) { _, _, _ in }.resume()
    }

    /// Clear the dedupe set (called when the cache reloads, so a fresh resolution pass logs again).
    static func resetDedupe() {
        seenLock.lock(); seen.removeAll(); seenLock.unlock()
    }

    /// Short, log-safe id prefix (first 8 of the UUID, uppercase — matches the chip fallback).
    static func short(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}
