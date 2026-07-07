import Foundation

/// On-device, append-only DECISION LEDGER for the destination-lens verdict nondeterminism (build-1513
/// root-cause instrumentation).
///
/// ## What it answers
///
/// Build 1513 made lens PRESENTATION keyed and synchronous (`DestinationLensEngine` — a stale render is
/// structurally unaddressable), yet the VERDICTS are still randomly wrong per photo when toggling between
/// an A-Click (member) and a B-Click (non-member) lens. Since presentation is keyed, the DECISION INPUTS
/// must be unstable: the distribute/membership map contents, the face→personID resolution, or a
/// fingerprint that fails to capture what actually changed (a wrong render computed from wrong inputs is
/// now faithfully cached and re-shown). This ledger records EVERY lens resolve request with its full
/// decision inputs and per-face verdicts (via `DestinationRender.verdicts` — the SAME pure function that
/// produces the pixels), so a device session can be read back and the unstable input identified, not
/// guessed.
///
/// ## Format
///
/// JSON LINES (one JSON object per line) at `Application Support/lens-decisions.jsonl`, bounded to
/// ~`capacity` (500) records by rotation (the oldest lines are dropped when the bound is exceeded).
/// Two event kinds share the file, joined by `seq`:
///   - `"ev":"resolve"`  — one per `DestinationLensEngine.request`: the full decision inputs + verdicts.
///   - `"ev":"complete"` — one per finished async resolve: duration, success, superseded flag.
///
/// ## Pulling it off the device
///
/// `xcrun devicectl device copy from --device <UDID> --domain-type appDataContainer \
///   --domain-identifier camera.myclick.ios.dev --source "Library/Application Support/lens-decisions.jsonl" \
///   --destination ./lens-decisions.jsonl`
///
/// ## Gating + privacy
///
/// Compiled in ONLY under DEBUG or MYCLICK_DEVELOPER (the same convention as `ShareDiagnostic`): a public
/// release build contains no call into this type and the body is `#if`-guarded dead weight nowhere.
/// Records carry opaque UUIDs, display names the user already typed on this device, booleans, and hashes —
/// NEVER image bytes, embeddings, or any biometric. Best-effort: any IO error is swallowed (a diagnostic
/// must never alter the flow it observes), and all IO runs on a serial background queue.
final class LensDecisionLedger {

    /// The relative on-device path of the ledger file, under Application Support. Public so the pull
    /// command / task harness can reference it.
    static let relativePath = "lens-decisions.jsonl"

    #if DEBUG || MYCLICK_DEVELOPER

    static let shared = LensDecisionLedger()

    /// One per-face decision record inside a resolve event — the ledger's projection of
    /// `DestinationRender.FaceVerdict` plus the display name (Carl's own device diagnostic; ids/names only).
    struct FaceEntry: Codable {
        let i: Int              // faceIndex
        let match: Bool         // isMatch
        let hidden: Bool        // isHidden
        let name: String?       // displayName if resolved (nil for strangers / legacy)
        let pid: String?        // personID (nil = unresolved — a prime suspect)
        let mem: String         // membership lookup: "true" | "false" | "absent"
        let decision: String    // "keep" | "obscure"
        let reason: String      // FaceVerdict.Reason rawValue
    }

    struct ResolveEvent: Codable {
        var ev = "resolve"
        let seq: Int
        let ts: String
        let photo: String       // photoID
        let dest: String        // destinationID
        let style: String       // styleToken
        let facesFp: Int        // Key.facesFingerprint
        let distFp: Int         // Key.distributeFingerprint
        let distCount: Int      // distribute map entry count
        let distSource: String  // "absent" | "cached(n)" [+ "+refreshing"] — the model's cache status
        let cache: String       // "hit" | "miss" | "in-flight" | "known-failed"
        let faces: [FaceEntry]
    }

    struct CompleteEvent: Codable {
        var ev = "complete"
        let seq: Int
        let ts: String
        let ms: Int             // resolve duration
        let ok: Bool            // false = obscurer failure (fail-closed bail)
        let superseded: Bool    // the selection had moved on by the time this landed (cache-warmth only)
    }

    /// Bound on retained records; exceeding it rotates the file down to the newest `capacity` lines.
    let capacity: Int

    private let queue = DispatchQueue(label: "myclick.lens-decision-ledger", qos: .utility)
    private let fileURL: URL?
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    /// Approximate line count, seeded lazily from the file on first append, then maintained in memory.
    private var lineCount: Int?
    private var nextSeq = Int.random(in: 1_000...9_999) // per-launch base so seqs don't collide across runs

    init(directory: URL? = nil, capacity: Int = 500) {
        self.capacity = max(10, capacity)
        let dir = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        self.fileURL = dir?.appendingPathComponent(Self.relativePath, isDirectory: false)
    }

    // MARK: Recording

    /// Record one lens resolve request (called by `DestinationLensEngine.request` on the main actor;
    /// encoding + IO hop to the serial queue). Returns the `seq` the completion event should quote.
    @discardableResult
    func recordResolve(key: DestinationLensEngine.Key, faces: [FaceRecord],
                       distribute: [PersonID: Bool], distributeSource: String,
                       cacheState: String) -> Int {
        let seq = nextSeq
        nextSeq += 1
        let verdicts = DestinationRender.verdicts(faces: faces, distributeByPerson: distribute)
        let entries = verdicts.map { v in
            FaceEntry(i: v.faceIndex, match: v.isMatch, hidden: v.isHidden,
                      name: faces[v.faceIndex].name,
                      pid: v.personID?.uuidString,
                      mem: v.membershipLookup.map { $0 ? "true" : "false" } ?? "absent",
                      decision: v.decision.rawValue, reason: v.reason.rawValue)
        }
        let event = ResolveEvent(seq: seq, ts: Self.timestamp(),
                                 photo: key.photoID.uuidString, dest: key.destinationID.uuidString,
                                 style: key.styleToken,
                                 facesFp: key.facesFingerprint, distFp: key.distributeFingerprint,
                                 distCount: distribute.count, distSource: distributeSource,
                                 cache: cacheState, faces: entries)
        append(event)
        return seq
    }

    /// Record the completion of the async resolve started under `seq`.
    func recordComplete(seq: Int, duration: TimeInterval, ok: Bool, superseded: Bool) {
        append(CompleteEvent(seq: seq, ts: Self.timestamp(),
                             ms: Int((duration * 1000).rounded()), ok: ok, superseded: superseded))
    }

    // MARK: Reading (for tests / an in-app viewer later)

    /// The raw ledger lines currently on disk, oldest first. Synchronous barrier over the IO queue.
    func snapshotLines() -> [String] {
        queue.sync {
            guard let url = fileURL, let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8) else { return [] }
            return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        }
    }

    // MARK: IO (serial queue, best-effort, bounded)

    private func append<E: Encodable>(_ event: E) {
        queue.async { [self] in
            guard let url = fileURL, let data = try? encoder.encode(event) else { return }
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var line = data
            line.append(0x0A)   // "\n"
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? line.write(to: url, options: .atomic)
            }
            // Rotation: keep the ledger bounded. The count is seeded once from disk, then tracked in memory.
            if lineCount == nil {
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                lineCount = text.split(separator: "\n", omittingEmptySubsequences: true).count
            } else {
                lineCount = (lineCount ?? 0) + 1
            }
            if let count = lineCount, count > capacity + capacity / 5 {
                rotate(url: url)
            }
        }
    }

    /// Rewrite the file keeping only the newest `capacity` lines. Runs on the serial queue.
    private func rotate(url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count > capacity else { lineCount = lines.count; return }
        let kept = lines.suffix(capacity).joined(separator: "\n") + "\n"
        try? kept.data(using: .utf8)?.write(to: url, options: .atomic)
        lineCount = capacity
    }

    private static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    #endif
}
