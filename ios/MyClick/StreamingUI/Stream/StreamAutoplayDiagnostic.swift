import Foundation
import os

/// On-device, append-only diagnostic for the ≤2-slot grid AUTOPLAY resolve (FIX 6b — "autoplay does not engage on
/// device, even at feed level"). Written on EVERY `StreamGridView.Coordinator.refreshAutoplay()` so the next
/// device run pinpoints exactly where autoplay stalls.
///
/// ## What it answers
///
/// Each record captures one autoplay resolve: whether the current zoom rung is an autoplay ZONE (`zoneActive`),
/// the computed column count (feed autoplay is `<= 2` columns), the CANDIDATES the walk found (each on-screen
/// motion cell with its `idPrefix`, resolved `mode`, and whether it is DECRYPTED yet), the resulting
/// `currentTarget` count (the intended ≤2 slot set), and the count of ATTACHED players. Reading these back
/// answers, in order: is the feed even in an autoplay zone? did the candidate walk see any motion cells? did they
/// become targets? did the targets attach players? — the exact chain the device stall breaks somewhere along.
///
/// ## Gating + privacy
///
/// Modeled on `StreamListDiagnostic` / `StreamDecryptDiagnostic` EXACTLY. The os_log line always emits (the
/// `stream.autoplay` category); the FILE append (for off-device `devicectl` copy — `idevicesyslog` cannot see our
/// os_log) is compiled in ONLY under DEBUG or MYCLICK_DEVELOPER, so a release build carries no file writer.
/// Records carry ONLY opaque blob-id prefixes (first-8), a media-kind tag, booleans, and counts — NEVER
/// plaintext, ciphertext, key material, a URL, or a name.
enum StreamAutoplayDiagnostic {

    static let log = Logger(subsystem: "app.myclick", category: "stream.autoplay")

    /// The on-device path of the diagnostic file, RELATIVE to the app data container:
    /// `Library/Application Support/stream-autoplay-diag.txt`. Off-device copy (same as `stream-list-diag.txt`;
    /// the developer build that writes this file is bundle id `camera.myclick.ios.dev`, prod `camera.myclick.ios`):
    ///   `xcrun devicectl device copy from --device <id> --user mobile \`
    ///     `--domain-type appDataContainer --domain-identifier camera.myclick.ios.dev \`
    ///     `--source Library/Application\ Support/stream-autoplay-diag.txt --destination ./stream-autoplay-diag.txt`
    static let relativePath = "stream-autoplay-diag.txt"

    /// One candidate the autoplay walk considered — an on-screen MOTION cell (FIX 6a recognises these
    /// pre-decrypt), with its id prefix, resolved media kind, and whether its bytes are decrypted yet.
    struct Candidate {
        let idPrefix: String
        let mode: String       // "live" / "video" / "motion?" (learned but URL not yet resolved) / "photo"
        let decrypted: Bool
    }

    /// Record one autoplay resolve. `zoneActive` + `columns` are the zone gate; `candidates` is the walk's output;
    /// `targetCount` is `currentTarget.count` after `updateCandidates`; `playersCount` is the attached-player
    /// count. Called on every `refreshAutoplay` (settle / first layout / arrival / a motion clip becoming known).
    static func record(zoneActive: Bool, columns: Int, candidates: [Candidate],
                       targetCount: Int, playersCount: Int) {
        let candField = candidates
            .map { "\($0.idPrefix):\($0.mode):\($0.decrypted ? "dec" : "enc")" }
            .joined(separator: ",")
        log.info("stream autoplay resolve zone=\(zoneActive, privacy: .public) cols=\(columns, privacy: .public) candidates=\(candidates.count, privacy: .public) target=\(targetCount, privacy: .public) players=\(playersCount, privacy: .public) [\(candField, privacy: .public)]")
        #if DEBUG || MYCLICK_DEVELOPER
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "\(ts)\tautoplay_resolve\tzone=\(zoneActive)\tcols=\(columns)\tcandidates=\(candidates.count)\ttarget=\(targetCount)\tplayers=\(playersCount)\tcand=[\(candField)]\n"
        append(line)
        #endif
    }

    /// Append ONE lifecycle event through the SAME writer as `record`, UN-THROTTLED (these are rare — a player
    /// create / an AV status change / a publish / a cell reveal / a layer-state transition — never per-frame, so
    /// nothing coalesces or drops them). This is the "reveal+render chain" trace that sits BETWEEN the controller's
    /// `autoplay_resolve` (its own view of a reveal) and a frame actually being on screen — the exact gap the device
    /// autoplay stall lives in. Each file line is `<iso>\t<tag>\t<field>\t<field>…`, every `field` a compact
    /// `key=value`, so a device run greps by tag (`ap_create` / `ap_itemstatus` / `ap_timecontrol` / `ap_ready` /
    /// `ap_publish` / `ap_playerfor` / `ap_cell` / `ap_layer`) and correlates by the `id=` first-8 prefix (and the
    /// `kind=live|video` tag, logged on every event). SAME gating + privacy as `record`: the os_log line always
    /// emits; the FILE append is compiled in ONLY under DEBUG / MYCLICK_DEVELOPER. Fields carry ONLY id prefixes, a
    /// media-kind tag, booleans, counts, sizes, and AVFoundation status enums — NEVER plaintext, ciphertext, key
    /// material, a URL, or a name.
    static func event(_ tag: String, _ fields: [String]) {
        let readable = fields.joined(separator: " ")
        log.info("stream autoplay \(tag, privacy: .public) \(readable, privacy: .public)")
        #if DEBUG || MYCLICK_DEVELOPER
        let ts = ISO8601DateFormatter().string(from: Date())
        // Newlines would split one event across lines; strip them from the joined body (tabs stay — they are the
        // column separators). Free-text fields (an error's localizedDescription) are additionally tab-scrubbed at
        // their call site.
        let body = fields.joined(separator: "\t").replacingOccurrences(of: "\n", with: " ")
        append("\(ts)\t\(tag)\t\(body)\n")
        #endif
    }

    #if DEBUG || MYCLICK_DEVELOPER
    private static var fileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return dir.appendingPathComponent(relativePath, isDirectory: false)
    }

    private static func append(_ line: String) {
        guard let url = fileURL, let data = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            // First write: create the file WITH the at-rest posture in one atomic write (closes the
            // create-then-protect window). P3.
            try? FileProtection.writeProtected(data, to: url)
        }
        // ADR-0005 scratch posture: NSFileProtectionComplete + backup exclusion, so this on-device diagnostic
        // never rides out to iCloud. Best-effort.
        try? FileProtection.protectExisting(url)
    }
    #endif
}
