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
    /// A video pocket item was asked to develop its obscured render movie to Apple Photos, but no `VideoSaving`
    /// conformer was supplied. Fail loud rather than silently skip the develop (no silent fallbacks). Carries
    /// the item id. Added for the video/Live-Photo spine (Stage A).
    case videoSaverUnavailable(UUID)
    /// Stream v1 is stills-only (PROTOCOL §11.2.1); local video develop remains allowed.
    case streamVideoPublicationBlocked(UUID)
    /// A Live Photo pocket item was asked to develop, but no `LivePhotoSaving` conformer was supplied (#669).
    /// Fail loud — never silently fall back to plain video or still-only develop.
    case livePhotoSaverUnavailable(UUID)
}
