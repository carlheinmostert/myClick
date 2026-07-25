import Foundation
import RecognitionKit

/// The arm-then-confirm law for REMOVING A PERSON — pure logic, no views and no store, so the app's two
/// destructive roster paths (the My Family swipe and the person screen's "Remove from roster") speak with
/// ONE voice and share ONE purge routine, and both are unit-testable without SwiftUI. Sibling of
/// `PersonCardModel`, which does the same for the card's display copy.
///
/// ## Why this exists
///
/// Removing a person is the most irreversible thing the app does. `RosterAuthority.delete` records a
/// durable tombstone, drops the local record and crypto-shreds its sidecars, then purges the SERVER
/// (migration 0056) — the wraps, the embeddings, the opt-ins, the guardianships and the stream-blob
/// subjects, all of it, for every Click the person was in. It is forward-only by construction: it cannot
/// reach a photo already taken and already in someone's Photos library.
///
/// Every other danger-zone action in the app arms first and confirms in place (X45 — no modal popups).
/// These two did not: a swipe purged on the spot, and the detail-screen button fired on a single tap.
/// This type is the gate. It ARMS — `requestRemoval` snapshots what a swipe asked for and performs
/// nothing — and only a separate, deliberate confirm reaches `purge`.
enum RosterRemoval {

    /// A removal that is ARMED but NOT yet confirmed — what a swipe produces and what the inline confirm
    /// banner renders. Carries the name alongside the id, snapshotted at arm time, so the banner can name
    /// who is going and the purge still targets the right person even if the list reloads underneath it.
    struct Pending: Equatable {
        let id: UUID
        let name: String
    }

    /// The honest consequence copy shown WHILE ARMED on BOTH paths (founder-approved, verbatim). Plain
    /// English, warm, and honest about the limit: revocation is forward-only, and we say so rather than
    /// implying a reach we do not have.
    static let confirmMessage =
        "Their face data is deleted and they stop being recognised everywhere. It's forward-only — it doesn't reach photos already taken."

    /// The banner's cancel title — the calm way out, matching the "Keep it" the last-place banner uses.
    static let cancelTitle = "Keep them"

    /// The user-facing line for a removal that did NOT land — the SAME wording on both paths, so a failed
    /// swipe and a failed button read identically. Deliberately says nothing landed and invites a retry;
    /// the full technical error is logged privately inside `RosterAuthority.delete`.
    static let failureMessage = "We couldn't remove them. Please try again."

    /// ARM, NEVER ACT. Turn a swipe on the My Family list into a PENDING removal: snapshot who was
    /// swiped and hand it back for the confirm banner. This function deletes nothing and touches no
    /// store — it cannot, it has no delete seam — which is the whole point of the gate.
    ///
    /// The id and name are snapshotted here, at arm time, so the confirm still targets the right person
    /// even if the list reloads underneath the banner.
    ///
    /// A SERVER-SOURCED row (#473) arms NOTHING: it has no LOCAL record to swipe-delete (removing a
    /// synced / rebuilt person is a re-enrol or manage action, not a swipe of a device row that isn't
    /// there). This covers BOTH the synced/empty rows AND the rows whose captures were rebuilt from the
    /// server — they render as normal rows but still have nothing local behind them.
    static func requestRemoval(_ person: EnrolledPerson,
                               serverSourcedIDs: Set<UUID>) -> Pending? {
        guard !serverSourcedIDs.contains(person.id) else { return nil }
        return Pending(id: person.id, name: person.name)
    }

    /// The confirm button's title — it NAMES who is going, so the deliberate second tap can never be a
    /// blind one.
    static func confirmTitle(for pending: Pending) -> String {
        "Remove \(pending.name)"
    }

    /// THE CONFIRMED PURGE — reached only from a deliberate confirm, never from the arming gesture.
    /// Returns nil when the removal landed, or the user-facing `failureMessage` when it did not.
    ///
    /// FAIL LOUD, never `try?`: a removal that cannot be persisted (a local disk-write or sidecar-shred
    /// error, OR a failed server purge) must not be swallowed. Swallowing it on the detail screen
    /// dismissed the screen as though the purge had worked, which is the exact silent fallback the house
    /// rules forbid on a destructive path. Returning the message — rather than throwing — makes the
    /// caller state what it does about it, and keeps both call sites saying the same words.
    ///
    /// Note that `RosterAuthority.delete` tombstones BEFORE its server call, so even a failed purge
    /// leaves the person out of the #473 reinstall heal — nothing resurrects while the retry is pending.
    /// The retry is real and is not this caller's to remember: the tombstone entry stays purge-unconfirmed
    /// and `RosterAuthority.reconcilePendingPurges` re-runs the (idempotent) RPC at launch, on foreground
    /// and on reconnect. Telling the user "please try again" is therefore an invitation, not the only
    /// thing standing between a failed purge and a person left live on the server — which is exactly what
    /// it WAS before that reconciler existed.
    /// The callers re-read the store's truth afterwards either way, so the list never shows an
    /// optimistic row for a removal that did not persist.
    @MainActor
    static func purge(_ id: UUID, using delete: (UUID) async throws -> Void) async -> String? {
        do {
            try await delete(id)
            return nil
        } catch {
            return failureMessage
        }
    }
}
