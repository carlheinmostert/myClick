import Foundation

/// Errors from the encrypted pocket store. The store fails loud — no silent fallbacks.
enum StoreError: Error, Equatable {
    case codec
    case crypto
    case keychain(OSStatus)
    case journalCorrupt
    case itemNotFound(UUID)
    case blobMissing(String)
    /// A crypto-shred did not fully complete: one or more capture ids still have recoverable bytes on
    /// disk after the shred attempt (the journal save failed, a blob delete threw, or a blob remained
    /// present after deletion). Raised so a failed shred surfaces as a failed operation rather than
    /// being reported as success (ADR-0007 / issue #267 — shred fails loud, fail closed). Carries the
    /// ids that could not be confirmed shredded.
    case shredIncomplete([UUID])
}
