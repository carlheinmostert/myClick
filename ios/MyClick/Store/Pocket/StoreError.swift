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
    /// Stream publication refused for this pocket VIDEO item (an unfinished render, or over §11.2.1 caps).
    /// Live Photos have their own distinct fail-closed cases below — never route a Live through this. Local
    /// Light Table develop remains separately gated.
    case streamVideoPublicationBlocked(UUID)

    /// A9x — THE LEAK BOUNDARY, held against a clip whose render is being replaced.
    ///
    /// A rule tightening marks a finished clip as owing a fresh develop, and the app starts that develop
    /// itself. Until it lands, the bytes still on disk are the OLD, looser-rule render — the very picture the
    /// tightening exists to correct. Sending those out is irreversible in both directions that matter: into
    /// Apple Photos it may sync to iCloud, and into a Click it has reached other people's devices. So both
    /// outbound paths refuse while the catch-up is owed, and say so.
    case renderCatchUpInFlight(UUID)
    /// A Live Photo pocket item was asked to develop, but no `LivePhotoSaving` conformer was supplied (#669).
    /// Fail loud — never silently fall back to plain video or still-only develop.
    case livePhotoSaverUnavailable(UUID)
    /// A Live Photo Stream publication (§11.2.3) was refused because its PAIR is incomplete — one half is
    /// missing (an unfinished render movie, or the obscured key still could not be produced). Both-or-nothing:
    /// there is NO still-only / movie-only fallback, so an incomplete pair fails closed here. Distinct from the
    /// video block so the publish surface can say the honest, Live-specific thing (the full Live Photo is safe
    /// on the Light Table). Carries the item id.
    case streamLiveAggregateIncomplete(UUID)
    /// A Live Photo Stream publication (§11.2.3) was refused because the still + movie together exceed the ONE
    /// pinned Stream envelope budget. Fail closed — a Live pair is NEVER downgraded to a still or a plain video
    /// to fit. Distinct from the video block for honest, Live-specific copy. Carries the item id.
    case streamLiveAggregateOverBudget(UUID)
}
