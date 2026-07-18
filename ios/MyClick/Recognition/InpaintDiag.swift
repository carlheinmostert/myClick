import Foundation
import os

/// ON-DEVICE DIAGNOSTICS for the person-REMOVAL inpaint path (Obscure Styles design spec section 4.2 — the
/// LaMa erase). Mirrors `LoupeTapDiag`: an append-only, privacy-safe (numbers only, never image content) text
/// file in `Documents/`, pullable via `devicectl device copy directory` like the other device-truth dumps.
///
/// WHY THIS EXISTS. Person-removal has "bombed out" mid-attempt on device with no signal about WHERE: the
/// mask crop, the CoreImage renders, the 196 MB fp32 LaMa load, or the Core ML prediction. `os_log` alone is
/// invisible to `idevicesyslog` for our subsystem (memory `gotcha_device_oslog_diagnostic_channel`), so every
/// stage of an erase writes a line here — memory-friendly (it logs the free-memory figure, never a buffer) so
/// a jetsam bomb-out is directly readable as a shrinking `freeMB` right before the process died.
///
/// Lines:
///   - `inpaint.begin`   — an inpaint pass started: model kind, the input side, free memory.
///   - `inpaint.guard`   — a fail-closed refusal BEFORE the net (bad buffer size / model unavailable / load
///                          failed), with the reason. Never a crash.
///   - `inpaint.ok`      — the prediction produced an output buffer (free memory after).
///   - `inpaint.fail`    — the prediction threw or produced no output (fail-closed nil), with the reason.
///   - `erase.begin` / `erase.refuse` / `erase.ok` — the surrounding `PersonRemover.erase` orchestration.
enum InpaintDiag {
    #if DEBUG || MYCLICK_DEVELOPER
    static let enabled = true
    #else
    static let enabled = false
    #endif

    static let filename = "inpaint-diag.txt"

    private static let queue = DispatchQueue(label: "inpaint-diag", qos: .utility)
    private static let logger = Logger(subsystem: "com.myclick.app", category: "InpaintDiag")
    private static let maxFileBytes: UInt64 = 1_048_576

    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Append one event line. The message is an autoclosure so a disabled build pays nothing to build the string.
    static func log(_ line: @autoclosure @escaping () -> String) {
        guard enabled else { return }
        let now = Date()
        queue.async {
            let text = "\(stamp.string(from: now)) \(line())"
            logger.debug("\(text, privacy: .public)")
            append(text + "\n")
        }
    }

    // MARK: memory helpers (the jetsam breadcrumb)

    /// The OS's own estimate of how much memory this app can still allocate before it is jetsam-killed, in MB.
    /// This is the number that matters for the removal bomb-out: it collapses toward zero right before a kill,
    /// so a diagnostic line that carries it pins the OOM. 0 when unavailable.
    static func availableMB() -> Int {
        // `os_proc_available_memory()` (iOS 13+) — the remaining allocatable footprint before jetsam.
        let bytes = os_proc_available_memory()
        return bytes > 0 ? Int(bytes / (1024 * 1024)) : 0
    }

    /// Whether the app is dangerously low on allocatable memory — used as a fail-closed guard BEFORE a heavy
    /// inpaint so a removal REFUSES cleanly rather than tipping the process into a jetsam kill. A generous floor:
    /// LaMa's 512 buffers + the full-res composite need well under this, but the fp32 model resident set is large.
    static let lowMemoryFloorMB = 90
    static func isMemoryDangerouslyLow() -> Bool {
        let mb = availableMB()
        return mb > 0 && mb < lowMemoryFloorMB
    }

    // MARK: file plumbing (identical shape to LoupeTapDiag)

    private static func fileURL() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(filename)
    }

    private static func append(_ text: String) {
        guard let url = fileURL(), let data = text.data(using: .utf8) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            // Create WITH the at-rest posture in one atomic write (closes the create-then-protect window). P1/P3.
            try? FileProtection.writeProtected(data, to: url)
            return
        }
        if let size = (try? fm.attributesOfItem(atPath: url.path)[.size]) as? UInt64, size > maxFileBytes {
            try? FileProtection.writeProtected(data, to: url)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            logger.error("InpaintDiag: cannot open \(url.path, privacy: .public) for append")
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
        // ADR-0005 scratch posture: NSFileProtectionComplete + backup exclusion, so this on-device diagnostic
        // never rides out to iCloud. Best-effort.
        try? FileProtection.protectExisting(url)
    }
}
