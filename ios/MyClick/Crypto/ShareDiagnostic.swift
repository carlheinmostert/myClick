import Foundation
import CryptoKit

/// On-device, append-only diagnostic for the share / admit group-key failure class (issue #502 → #503).
///
/// ## What it answers
///
/// When a Click's roster decrypt fails, or a divergent key is caught at admit-validation, we cannot tell
/// from a log line ALONE whether the device's HELD group key actually matches the bytes the content was
/// sealed under. This appends one privacy-safe record per failure so two phones (A and B) can be compared:
/// does each device's held-key FINGERPRINT open the content (a byte match) or not (the #502 divergence)?
/// And do A and B hold the SAME fingerprint? The fingerprint is a NON-REVERSIBLE truncated SHA-256 of the
/// raw key — never the key bytes themselves.
///
/// ## Gating + privacy
///
/// Compiled in ONLY under DEBUG or MYCLICK_DEVELOPER — a release build for end users contains no call into
/// this type at all (the call sites are `#if` guarded), and even the type's body is `#if` guarded so it
/// is dead weight nowhere. Records carry: a run timestamp; `clickID` first-8; the EXACT failure reason;
/// the held group-key version (or `nil`); a TRUNCATED SHA-256 fingerprint of the device's UNWRAPPED held
/// key for that version; and the result of attempting `BlobCrypto.unwrap` of a roster content wrap under
/// the held key (open / throw). NEVER raw key bytes, plaintext, content, or wrap bytes — opaque ids and a
/// one-way fingerprint only.
enum ShareDiagnostic {

    /// The relative on-device path of the diagnostic file, under Application Support. Returned to callers
    /// (and the task harness) so a device read can `devicectl copy` it off.
    static let relativePath = "share-diag.txt"

    #if DEBUG || MYCLICK_DEVELOPER

    /// Append one diagnostic record for a share/admit group-key failure. Best-effort: any IO error is
    /// swallowed (a diagnostic must never alter the flow it observes). The file is created if absent and
    /// kept tiny (one short line per failure).
    ///
    /// - Parameters:
    ///   - clickID: the Click whose decrypt / admit failed.
    ///   - reason: the EXACT failure reason / call-site (e.g. "decryptRoster.groupKeyUnavailable",
    ///     "decryptRoster.undecryptablePerson", "fetchHeldGroupKeys.unwrapFailed", "admit.validateFailed").
    ///   - heldKey: the device's UNWRAPPED held group key for the relevant version, or `nil` when the
    ///     device holds none (the orphan signature). Hashed to a truncated fingerprint — never logged raw.
    ///   - heldVersion: the integer generation of the held key, or `nil`.
    ///   - witnessContentWrap: one roster content wrap for the held version, if any, to probe with the held
    ///     key (open vs throw — the byte-match proof). `nil` when there is no witness available.
    static func record(
        clickID: UUID,
        reason: String,
        heldKey: SymmetricKey?,
        heldVersion: Int?,
        witnessContentWrap: Data?
    ) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let clickPrefix = String(clickID.uuidString.prefix(8))
        let versionField = heldVersion.map(String.init) ?? "nil"
        let fingerprint = heldKey.map(fingerprint(of:)) ?? "nil"
        let probe: String
        if let heldKey, let witnessContentWrap {
            probe = (try? BlobCrypto.unwrap(witnessContentWrap, under: heldKey)) != nil ? "open" : "throw"
        } else if heldKey == nil {
            probe = "noheldkey"
        } else {
            probe = "nowitness"
        }
        let line = "\(ts)\tclick=\(clickPrefix)\treason=\(reason)\theldVersion=\(versionField)\theldKeyFp=\(fingerprint)\tcontentProbe=\(probe)\n"
        append(line)
    }

    /// A NON-REVERSIBLE fingerprint of a group key: the first 12 hex chars of SHA-256 over the raw key
    /// bytes. Lets two devices' held keys be compared for byte-equality (same fp ⇒ same key) and matched
    /// against the content probe, without the key ever being recoverable from the file.
    static func fingerprint(of key: SymmetricKey) -> String {
        let raw = key.withUnsafeBytes { Data($0) }
        let digest = SHA256.hash(data: raw)
        return digest.map { String(format: "%02x", $0) }.joined().prefix(12).description
    }

    private static var fileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return dir.appendingPathComponent(relativePath, isDirectory: false)
    }

    private static func append(_ line: String) {
        guard let url = fileURL, let data = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        // Ensure the directory exists (Application Support is not guaranteed present on a clean install).
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            // File absent — create it with this first line WITH the at-rest posture in one atomic write
            // (closes the create-then-protect window). P3.
            try? FileProtection.writeProtected(data, to: url)
        }
        // ADR-0005 scratch posture: NSFileProtectionComplete + backup exclusion, so this on-device diagnostic
        // never rides out to iCloud. Best-effort (a diagnostic must not alter the flow it observes).
        try? FileProtection.protectExisting(url)
    }

    #endif
}
