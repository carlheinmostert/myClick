import Foundation

/// The single on-device encrypted-at-rest write primitive (issue #449).
///
/// Every sensitive store — the roster, the pocket blobs + journal, the capture sidecars — must land
/// its bytes with the SAME privacy posture: `NSFileProtectionComplete` (the file's APFS key is tied
/// to the passcode-derived Secure-Enclave key, so it is unreadable while the device is locked, even
/// to a physical attacker) AND exclusion from iCloud/iTunes backup (nothing sensitive ever rides out
/// of the device). That posture was previously duplicated verbatim across `EncryptedBlobStore`,
/// `PocketJournal`, and `CaptureSidecarStore`; `RosterStore.save()` was found (issue #442) to have
/// silently missed `.completeFileProtection` entirely — exactly the omission a shared helper prevents.
///
/// Centralised here so the posture is written once and asserted once: a change to the protection class,
/// a post-write verification, or a backup-exclusion re-check lands in ONE place and every store inherits
/// it, and a single test pins the invariant for all callers. Fail-loud — any write or attribute-set
/// failure throws; nothing is swallowed.
enum FileProtection {
    /// Write `data` to `url` atomically with `NSFileProtectionComplete` and backup exclusion.
    ///
    /// `.atomic` writes to a temp file and renames over `url`, so a crash mid-write can never leave a
    /// half-written (corrupt) file — readers see either the old file or the complete new one.
    /// `.completeFileProtection` maps to `NSFileProtectionComplete`. Throws on any write failure or if
    /// the backup-exclusion attribute could not be set (no silent degrade of the at-rest posture).
    static func writeProtected(_ data: Data, to url: URL) throws {
        var url = url
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    /// Apply the same at-rest posture — `NSFileProtectionComplete` + iCloud/iTunes backup exclusion — to a
    /// file that ALREADY EXISTS on disk (`writeProtected` gives a FRESH file both properties in one atomic
    /// write; this retrofits an existing one).
    ///
    /// It exists for the append-mode writers that cannot route every write through `writeProtected`: the
    /// on-device diagnostic ledgers (`LensDecisionLedger`, `ShareDiagnostic`, `StreamScrollPerfProbe`,
    /// `StreamDecryptDiagnostic`) create their file with `FileHandle`/append and grow it in place, and the
    /// memory / capture probes rewrite a small JSON atomically (which drops the attributes a prior write set).
    /// Calling this after the write re-establishes the posture so those diagnostics never ride out to iCloud.
    ///
    /// Idempotent — safe to call on every append. Throws on any attribute-set failure (a diagnostic caller
    /// that must stay best-effort wraps it in `try?`; a load-bearing store lets it propagate). The file must
    /// exist; call after the bytes have landed.
    static func protectExisting(_ url: URL) throws {
        var url = url
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}
