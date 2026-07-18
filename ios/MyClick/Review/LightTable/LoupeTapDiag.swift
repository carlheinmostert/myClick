import Foundation
import CoreGraphics
import os

/// ON-DEVICE TAP DIAGNOSTICS for the loupe's face-fix touch pipeline (K16 / K31 — the third fix).
///
/// WHY THIS EXISTS. K16 defeated two device-verified fixes because we were BLIND: the failure mode ("tap does
/// nothing") gave no signal about WHERE the pipeline broke — touch never delivered, tap disqualified, projection
/// missed, router mis-routed, or selection set but not rendered. This logger records EVERY stage of every loupe
/// touch to an append-only text file so a device pull answers that question in one read:
///   - `single-tap` / `double-tap` — a UIKit `UITapGestureRecognizer` (`LoupeTapCatcher`) recognised a tap:
///                  location (loupe space), zoom, zoom level (double-tap also logs its strip<->fit resolution).
///   - `route`    — a qualified tap is being routed: aperture point, un-projected image point, zoom/pan/anchor,
///                  hit-slop + placement clearance (image px), nearest-marker distance, routed + resolved action.
///   - `outcome`  — what actually happened: placed id / selected id / toggled id / menu id / deselected / none,
///                  and `selectedFaceId` AFTER the action (so "placed but toolbar never showed" is directly
///                  visible as placed=X selectedAfter=nil).
///   - `delete` / `handle` — a tap that resolved to a marker CONTROL (K31): the delete button or a move/resize
///                  handle, with the control rect it matched.
///
/// NUMBERS AND UUIDS ONLY — never image content (privacy law). Gated to DEBUG / MYCLICK_DEVELOPER builds and
/// ALWAYS ON there (no launch arg — the whole point is never being blind again); absent from release builds.
/// The file is `Documents/loupe-tap-diag.txt`, pullable via `devicectl device copy directory` like the other
/// device-truth dumps; it self-truncates at ~1MB so it can run for weeks of dev use.
enum LoupeTapDiag {
    #if DEBUG || MYCLICK_DEVELOPER
    static let enabled = true
    #else
    static let enabled = false
    #endif

    static let filename = "loupe-tap-diag.txt"

    private static let queue = DispatchQueue(label: "loupe-tap-diag", qos: .utility)
    private static let logger = Logger(subsystem: "com.myclick.app", category: "LoupeTapDiag")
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

    // MARK: formatting helpers (compact, grep-friendly)

    static func f(_ v: CGFloat) -> String { String(format: "%.1f", v) }
    static func f(_ v: Double) -> String { String(format: "%.3f", v) }
    static func p(_ p: CGPoint) -> String { "(\(f(p.x)),\(f(p.y)))" }
    static func p(_ p: CGPoint?) -> String { p.map { "(\(f($0.x)),\(f($0.y)))" } ?? "nil" }
    static func sz(_ s: CGSize) -> String { "(\(f(s.width)),\(f(s.height)))" }
    static func r(_ r: CGRect) -> String {
        r.isNull ? "null" : "[\(f(r.minX)),\(f(r.minY)) \(f(r.width))x\(f(r.height))]"
    }
    static func id(_ u: UUID?) -> String { u.map { String($0.uuidString.prefix(8)) } ?? "nil" }

    // MARK: file plumbing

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
        // Self-truncate: past the cap, start the file over (the interesting run is always the most recent one).
        if let size = (try? fm.attributesOfItem(atPath: url.path)[.size]) as? UInt64, size > maxFileBytes {
            try? FileProtection.writeProtected(data, to: url)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            // Fail loud, not silent (house rule) — a broken diagnostic must announce itself in the console.
            logger.error("LoupeTapDiag: cannot open \(url.path, privacy: .public) for append")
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
