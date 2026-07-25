import Foundation
import os

/// On-device, append-only diagnostic for the Stream DISPLAY-DECRYPT failure class (R2 — older published
/// photos silently not rendering).
///
/// ## What it answers
///
/// A received blob that exists on the server, is deliverable, and whose group key the device holds can still
/// fail to render — the lazy per-cell display decrypt used to fail SOFT and SILENT (a bare `return`), leaving
/// the cell an "Encrypted — decryption pending" placeholder indistinguishable from "no photo". That is a "no
/// silent fallbacks" violation. This appends one privacy-safe record per display-decrypt outcome so a device
/// read (`devicectl copy`) can show the CONCRETE failure: which stage broke (ciphertext fetch vs decrypt vs
/// group-key recovery vs a stub/no-plaintext ref), whether the blob's Click id was known at fetch time, the
/// error text, and the blob's day — enough to reproduce and pin the root cause on Carl's device.
///
/// ## Gating + privacy
///
/// Best-effort, os_log-backed AND file-backed. The os_log line always emits (the `stream-relay` subsystem);
/// the FILE append (for off-device `devicectl copy`) mirrors the `ShareDiagnostic` pattern and is compiled in
/// ONLY under DEBUG or MYCLICK_DEVELOPER, so a release build carries no file writer. Records carry ONLY opaque
/// ids (blob / click first-8), a stage tag, a Bool for "click id known", the error's text, and the blob's day
/// — NEVER plaintext, ciphertext, key material, or a URL (a signed URL can bear a token).
/// The two display-only failure shapes the view-model raises INSIDE the bounded decrypt so the outer
/// classifier can name the stage. `noPlaintext` = the fetch returned a ref with no decrypted JPEG (the stub /
/// no-crypto / unknown-Click path); `downsampleFailed` = plaintext came back but building the on-screen
/// UIImage failed. Any OTHER thrown error (e.g. `StreamRelayError.cannotDecrypt`, a transport error) is a
/// `fetchOrDecryptThrew`.
enum StreamDisplayDecryptError: Error {
    case noPlaintext
    case downsampleFailed
    case unplayableVideo
}

enum StreamDecryptDiagnostic {

    static let log = Logger(subsystem: "camera.myclick", category: "stream-relay")

    /// The relative on-device path of the diagnostic file, under Application Support. Returned to callers
    /// (and the task harness) so a device read can `devicectl copy` it off.
    static let relativePath = "stream-decrypt-diag.txt"

    /// Which stage of the display-decrypt produced the outcome — so a reader can tell a missing-Click mapping
    /// apart from a real crypto failure apart from a transport failure.
    enum Stage: String {
        /// The ciphertext fetch / decrypt threw (`fetchStreamBlobCiphertext` — includes `.cannotDecrypt`
        /// from group-key recovery or the AES-GCM open, and transport errors).
        case fetchOrDecryptThrew = "fetch_or_decrypt_threw"
        /// The fetch returned a ref with NO plaintext (the stub / no-crypto / unknown-Click path) — the blob
        /// resolved to a signed URL but no decrypted JPEG came back.
        case noPlaintext = "no_plaintext"
        /// The plaintext came back but the on-screen downsample failed to build a UIImage.
        case downsampleFailed = "downsample_failed"
        case unplayableVideo = "unplayable_video"
        /// A benign intentional cancellation (a row scrolled away mid-wait, or the limiter cancelled the
        /// waiter). NOT a failure — logged at debug only so cancellations are visible without alarming.
        case cancelled = "cancelled"
    }

    /// Record one display-decrypt outcome. `cancelled` logs at debug and never writes the file (it is not a
    /// failure); every other stage logs at error and appends a file line. Always safe to call.
    static func record(blobID: BlobID, clickID: ClickID?, stage: Stage,
                       clickIDKnown: Bool, day: Date?, error: Error?) {
        let blobPrefix = String(blobID.uuidString.prefix(8))
        let clickPrefix = clickID.map { String($0.uuidString.prefix(8)) } ?? "nil"
        let dayField = day.map { Self.dayFormatter.string(from: $0) } ?? "nil"
        let errField = error.map { $0.localizedDescription } ?? "nil"

        if stage == .cancelled {
            log.debug("stream display-decrypt CANCELLED blob=\(blobPrefix, privacy: .public) click=\(clickPrefix, privacy: .public) clickKnown=\(clickIDKnown, privacy: .public)")
            return
        }

        // Fail LOUD: the whole point of R2 is that a display-decrypt failure is no longer swallowed.
        log.error("stream display-decrypt FAILED stage=\(stage.rawValue, privacy: .public) blob=\(blobPrefix, privacy: .public) click=\(clickPrefix, privacy: .public) clickKnown=\(clickIDKnown, privacy: .public) day=\(dayField, privacy: .public) error=\(errField, privacy: .public)")

        #if DEBUG || MYCLICK_DEVELOPER
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "\(ts)\tblob=\(blobPrefix)\tclick=\(clickPrefix)\tstage=\(stage.rawValue)\tclickKnown=\(clickIDKnown)\tday=\(dayField)\terror=\(errField)\n"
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
