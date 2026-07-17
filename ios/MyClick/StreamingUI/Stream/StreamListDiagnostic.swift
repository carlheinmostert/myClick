import Foundation
import os

/// On-device, append-only diagnostic for the Stream LIST-FAN-OUT failure class (K27 — suspected root cause of
/// older inbound photos silently never appearing).
///
/// ## What it answers
///
/// `SupabaseStreamRelayApiClient.listAllStreams(side:)` fans a single side's fetch out across every Click the
/// device is a member of (`clickWorld`), one `list_stream` RPC per Click. That per-Click fetch used to be
/// wrapped in a bare `try?` — if `list_stream` threw for ANY Click (a transport error, a malformed row, a
/// membership edge case), the WHOLE Click's entries silently vanished from the merged feed with no signal
/// anywhere. This appends one privacy-safe record per per-Click outcome (success + count, or the thrown error)
/// so a device read (`devicectl copy`) can show EXACTLY which Click dropped and why — plus one summary record
/// per `StreamViewModel.reload()` pass (total entries, inbound/outbound split, oldest entry day, and the
/// Click-world fan-out size) so the reload's aggregate shape is visible without re-deriving it from the
/// per-Click lines.
///
/// ## Gating + privacy
///
/// Best-effort, os_log-backed AND file-backed, following the `StreamDecryptDiagnostic` pattern exactly. The
/// os_log line always emits (the `stream-relay` subsystem); the FILE append (for off-device `devicectl copy`)
/// is compiled in ONLY under DEBUG or MYCLICK_DEVELOPER, so a release build carries no file writer. Records
/// carry ONLY opaque ids (Click first-8), a side tag, counts, and the thrown error's text — NEVER plaintext,
/// ciphertext, key material, or a URL.
enum StreamListDiagnostic {

    static let log = Logger(subsystem: "camera.myclick", category: "stream-relay")

    /// The relative on-device path of the diagnostic file, under Application Support. Returned to callers
    /// (and the task harness) so a device read can `devicectl copy` it off.
    static let relativePath = "stream-list-diag.txt"

    /// Record one per-Click `listStream` outcome inside the `listAllStreams` fan-out. `error == nil` means the
    /// fetch succeeded — `count` is `page.entries.count` and `entitled` mirrors the page's gate. `error != nil`
    /// means the fetch THREW and was swallowed (the K27 root cause) — logged LOUD instead of silently dropped;
    /// the fan-out still continues to the next Click (this is instrumentation, not a behaviour change).
    static func recordClickFetch(clickID: ClickID, side: StreamSide, count: Int?, entitled: Bool?, error: Error?) {
        let clickPrefix = String(clickID.uuidString.prefix(8))
        let sideField = String(describing: side)

        if let error {
            let errField = error.localizedDescription
            log.error("stream list-fan-out FAILED click=\(clickPrefix, privacy: .public) side=\(sideField, privacy: .public) error=\(errField, privacy: .public)")
            #if DEBUG || MYCLICK_DEVELOPER
            let ts = ISO8601DateFormatter().string(from: Date())
            let line = "\(ts)\tclick=\(clickPrefix)\tside=\(sideField)\toutcome=failed\terror=\(errField)\n"
            append(line)
            #endif
            return
        }

        let countField = count.map(String.init) ?? "nil"
        let entitledField = entitled.map(String.init) ?? "nil"
        log.info("stream list-fan-out ok click=\(clickPrefix, privacy: .public) side=\(sideField, privacy: .public) count=\(countField, privacy: .public) entitled=\(entitledField, privacy: .public)")
        #if DEBUG || MYCLICK_DEVELOPER
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "\(ts)\tclick=\(clickPrefix)\tside=\(sideField)\toutcome=ok\tcount=\(countField)\tentitled=\(entitledField)\n"
        append(line)
        #endif
    }

    /// Record one `StreamViewModel.reload()` summary: the merged entry count, the inbound/outbound split, the
    /// oldest entry's upload day, and the Click-world fan-out size — the aggregate shape a per-Click read alone
    /// can't show (e.g. "reload saw 40 entries total but the fan-out covered 6 Clicks" invites checking whether
    /// every Click actually contributed).
    static func recordReloadSummary(totalCount: Int, inboundCount: Int, outboundCount: Int,
                                    oldestUploadedAt: Date?, clickWorldCount: Int, clickWorldIDs: [ClickID]) {
        let oldestField = oldestUploadedAt.map { Self.dayFormatter.string(from: $0) } ?? "nil"
        let idsField = clickWorldIDs.map { String($0.uuidString.prefix(8)) }.joined(separator: ",")
        log.info("stream reload summary total=\(totalCount, privacy: .public) inbound=\(inboundCount, privacy: .public) outbound=\(outboundCount, privacy: .public) oldest=\(oldestField, privacy: .public) clickWorld=\(clickWorldCount, privacy: .public)")
        #if DEBUG || MYCLICK_DEVELOPER
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "\(ts)\treload_summary\ttotal=\(totalCount)\tinbound=\(inboundCount)\toutbound=\(outboundCount)\toldest=\(oldestField)\tclickWorldCount=\(clickWorldCount)\tclickWorldIDs=\(idsField)\n"
        append(line)
        #endif
    }

    /// K37 — record a COLD-START RETRY firing: the initial `load()` came back with an empty click-world (the
    /// session/Clicks weren't ready yet), so `StreamViewModel` re-ran the load instead of leaving the Stream
    /// stuck on a blank/stale first render. `attempt` is 1-based (the retry attempt number, not the original
    /// try); `clickWorldCountAfter` is what the retry's `subscribedClicks()` came back with, so a device read
    /// can confirm whether the retry actually found the world or is still pending (and will retry again, up to
    /// the bounded cap).
    static func recordColdStartRetry(attempt: Int, clickWorldCountBefore: Int, clickWorldCountAfter: Int) {
        log.info("stream cold-start retry attempt=\(attempt, privacy: .public) clickWorldBefore=\(clickWorldCountBefore, privacy: .public) clickWorldAfter=\(clickWorldCountAfter, privacy: .public)")
        #if DEBUG || MYCLICK_DEVELOPER
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "\(ts)\tcold_start_retry\tattempt=\(attempt)\tclickWorldBefore=\(clickWorldCountBefore)\tclickWorldAfter=\(clickWorldCountAfter)\n"
        append(line)
        #endif
    }

    /// K37b (device retest #2) — record a snapshot of the INITIAL-LOADING signal every time any of its inputs
    /// changes, from app launch through the first photos rendering. This tells us DEFINITIVELY whether the
    /// cold-start spinner's driving flag (`showsInitialLoading`) is even true during the black window Carl sees,
    /// and what the underlying inputs are (`isColdStartLoading`, entries/visible counts, `hasRenderedFirstPhoto`,
    /// and whether the encrypted-path branch is taken). `reason` is a short tag for what triggered the log
    /// (e.g. `load-start`, `reload`, `first-photo`, `view-appear`). Privacy-safe: pure booleans + counts.
    static func recordLoadingState(reason: String, showsInitialLoading: Bool, isColdStartLoading: Bool,
                                   bytesEncrypted: Bool, entriesCount: Int, visibleCount: Int,
                                   hasRenderedFirstPhoto: Bool) {
        log.info("stream loading-state reason=\(reason, privacy: .public) shows=\(showsInitialLoading, privacy: .public) cold=\(isColdStartLoading, privacy: .public) enc=\(bytesEncrypted, privacy: .public) entries=\(entriesCount, privacy: .public) visible=\(visibleCount, privacy: .public) rendered=\(hasRenderedFirstPhoto, privacy: .public)")
        #if DEBUG || MYCLICK_DEVELOPER
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "\(ts)\tloading_state\treason=\(reason)\tshows=\(showsInitialLoading)\tcold=\(isColdStartLoading)\tenc=\(bytesEncrypted)\tentries=\(entriesCount)\tvisible=\(visibleCount)\trendered=\(hasRenderedFirstPhoto)\n"
        append(line)
        #endif
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone.current
        return f
    }()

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
