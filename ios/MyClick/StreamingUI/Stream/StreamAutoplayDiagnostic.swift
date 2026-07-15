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
            try? data.write(to: url, options: .atomic)
        }
    }
    #endif
}
