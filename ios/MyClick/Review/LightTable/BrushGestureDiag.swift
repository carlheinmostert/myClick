import Foundation
import os

/// ON-DEVICE DIAGNOSTICS for the Light Table brush-vs-paging gesture fight (build 1568 F6).
/// Mirrors `InpaintDiag`: an append-only, privacy-safe (numbers / booleans only — never image content)
/// text file in `Documents/`, pullable via `devicectl device copy`. Exists so a fit-zoom brush stroke
/// can be PROVEN to have been claimed by the brush overlay rather than the loupe-slide pager — the
/// same bug has been mis-fixed twice by guessing.
///
/// Lines:
///   - `fit-drag.paging`  — the loupe's fit-zoom page drag saw a tick (brushArmed / slide delta).
///   - `fit-drag.brush`   — the `PersonBrushOverlay` claimed a drag sample (brushArmed expected true).
enum BrushGestureDiag {
    #if DEBUG || MYCLICK_DEVELOPER
    static let enabled = true
    #else
    static let enabled = false
    #endif

    static let filename = "brush-gesture-diag.txt"

    private static let queue = DispatchQueue(label: "brush-gesture-diag", qos: .utility)
    private static let logger = Logger(subsystem: "com.myclick.app", category: "BrushGestureDiag")
    private static let maxFileBytes: UInt64 = 512_000

    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func log(_ line: @autoclosure @escaping () -> String) {
        guard enabled else { return }
        let now = Date()
        queue.async {
            let text = "\(stamp.string(from: now)) \(line())"
            logger.debug("\(text, privacy: .public)")
            append(text + "\n")
        }
    }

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
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? UInt64, size > maxFileBytes {
            try? fm.removeItem(at: url)
            try? FileProtection.writeProtected(data, to: url)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
        // ADR-0005 scratch posture: NSFileProtectionComplete + backup exclusion, so this on-device diagnostic
        // never rides out to iCloud. Best-effort.
        try? FileProtection.protectExisting(url)
    }
}
