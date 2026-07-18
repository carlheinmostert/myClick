import Foundation
import os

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
/// Compiled in under DEBUG or MYCLICK_DEVELOPER (the same convention as `ShareDiagnostic`). MYCLICK_DEVELOPER
/// ships in Release (ADR-0047), so a public release build DOES contain this type and the calls into it; it is
/// hidden at runtime (armed only via the Developer toggle below), not compiled out. A build compiled without
/// either flag would drop the body entirely.
/// Records carry opaque UUIDs, display names the user already typed on this device, booleans, and hashes —
/// NEVER image bytes, embeddings, or any biometric. Best-effort: any IO error is swallowed (a diagnostic
/// must never alter the flow it observes), and all IO runs on a serial background queue.
///
/// ## Off by default (the names gate)
///
/// The Settings > Developer flag `MYCLICK_DEVELOPER` ships ON in Release (ADR-0047), so this whole type
/// ships. Because its records include DISPLAY NAMES the user typed, the `shared` ledger is additionally
/// gated behind the Settings > Developer "Lens decision ledger" toggle (`AppSettings.storedLensDecisionLedger`,
/// DEFAULT OFF) — it writes NOTHING until a developer explicitly arms it, mirroring the memory-watchdog
/// off-switch. When it does write, the file carries the ADR-0005 scratch posture (`NSFileProtectionComplete`
/// + backup exclusion via `FileProtection.protectExisting`), so it can never ride out to iCloud.
final class LensDecisionLedger {

    /// The relative on-device path of the ledger file, under Application Support. Public so the pull
    /// command / task harness can reference it.
    static let relativePath = "lens-decisions.jsonl"

    #if DEBUG || MYCLICK_DEVELOPER

    /// The process ledger the engine writes to. Armed only when the Settings > Developer "Lens decision
    /// ledger" toggle is ON (default OFF) — a diagnostic that records typed display names must not run unasked.
    static let shared = LensDecisionLedger(isEnabled: { AppSettings.storedLensDecisionLedger() })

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
    /// FAIL-CLOSED latch (P2). This ledger's records carry DISPLAY NAMES the user typed, so — unlike the
    /// numbers-only diagnostics — an unprotected file on disk is a child-names leak. If the ADR-0005 posture
    /// can NOT be set after a write, the unprotected file must not persist: it is deleted and the ledger goes
    /// silent for the rest of the session (a lost diagnostic is acceptable; a leaked names file is not).
    /// Touched only on the serial `queue`, so it needs no synchronisation.
    private var protectionFailed = false
    private static let log = Logger(subsystem: "app.myclick", category: "lens-decision-ledger")
    private var nextSeq = Int.random(in: 1_000...9_999) // per-launch base so seqs don't collide across runs

    /// The arming gate, evaluated per record. `shared` wires this to the Settings toggle; the default `{ true }`
    /// keeps directly-constructed test ledgers writing unconditionally (they inject their own temp directory).
    private let isEnabled: () -> Bool

    init(directory: URL? = nil, capacity: Int = 500, isEnabled: @escaping () -> Bool = { true }) {
        self.capacity = max(10, capacity)
        self.isEnabled = isEnabled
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
        // The names gate: with the "Lens decision ledger" toggle OFF (its default) nothing is recorded — no
        // display name ever reaches disk. Return the seq base unincremented; the matching `recordComplete`
        // short-circuits on the same gate, so the unused seq is harmless.
        guard isEnabled() else { return nextSeq }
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
        guard isEnabled() else { return }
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
            // Fail-closed latch: once protection could not be set on the names file, this ledger is silent for
            // the session (see `protectionFailed`).
            guard !protectionFailed else { return }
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
                // First write: create the file WITH the ADR-0005 posture in one atomic write (closes the
                // create-then-protect window on a file that will carry display names).
                try? FileProtection.writeProtected(line, to: url)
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
            // ADR-0005 scratch posture, FAIL-CLOSED (P2): whether this was an append, a first-write, or a
            // rotation rewrite, the file now exists — stamp it complete-protection + backup-excluded so the
            // display names never sync to iCloud. If that CANNOT be done, the unprotected names file must not
            // survive: delete it and go silent for the session. A lost diagnostic is acceptable; a leaked
            // names file is not.
            do {
                try FileProtection.protectExisting(url)
            } catch {
                protectionFailed = true
                try? fm.removeItem(at: url)
                Self.log.error("lens-decision ledger: could not protect names file — deleted it and disabled the ledger for this session: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Rewrite the file keeping only the newest `capacity` lines. Runs on the serial queue. Writes WITH the
    /// ADR-0005 posture in one atomic write — a rotation rewrites every retained display-name line, so the
    /// create-then-protect window here is the widest; `writeProtected` closes it. The caller's fail-closed
    /// `protectExisting` still runs after, catching any residual attribute failure.
    private func rotate(url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count > capacity else { lineCount = lines.count; return }
        let kept = lines.suffix(capacity).joined(separator: "\n") + "\n"
        if let data = kept.data(using: .utf8) {
            try? FileProtection.writeProtected(data, to: url)
        }
        lineCount = capacity
    }

    private static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    #endif
}
