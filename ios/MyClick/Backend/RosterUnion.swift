import Foundation

/// The PURE merge step of the premises-scoped recognition union (recognition-union spec §4.2) —
/// plaintext-template bookkeeping, NOT crypto. The per-Click decrypt boundary stays inside
/// `GroupKeyService`/`CryptoCore`; this is the thin, deterministic step that unions the already
/// fail-closed per-Click results into ONE roster, de-duplicating by person.
///
/// ## Why de-dup by person matters
///
/// A person can be opted into several of the photographer's applicable Clicks (a child in both
/// "My family" and "Greenfield 3B"). The union must yield ONE template set per `personID`, not one
/// per Click — otherwise the Matcher scores the same face twice and the roster matrix bloats
/// (spec §3.1). Because the phone owns the person id end-to-end (migration 0013), the same child
/// has the SAME `personID` in every Click, so de-dup is a plain id match — nothing to reconcile.
/// De-dup happens at the SLOT level: the same `(personID, templateIndex)` reached through two
/// Clicks is one template, kept once.
///
/// Fully unit-testable: it takes plain `[personID: [Data]]` maps and produces a merged map plus the
/// set of Clicks that actually contributed at least one person (the chip's `.ready(contributing:)`).
enum RosterUnion {

    /// One applicable Click's decrypted contribution: its id + name (for the chip) and its
    /// `personID -> [templateBlob]` roster (already fail-closed by the per-Click decrypt).
    struct ClickContribution: Equatable {
        let clickID: UUID
        let name: String
        let roster: [UUID: [Data]]
    }

    /// The merged union: one `personID -> [templateBlob]` map (de-duped by person, slots collapsed)
    /// plus the ids of every Click whose OWN decrypt yielded at least one opted-in person — the chip
    /// set + the `.ready(contributing:)` payload. A person opted into several Clicks is de-duped to a
    /// single entry in `roster` (the matcher never double-counts a face) but credits EACH of those
    /// Clicks in `contributingClickIDs` (every Click that genuinely contains her shows in the chip).
    struct Merged: Equatable {
        let roster: [UUID: [Data]]
        let contributingClickIDs: [UUID]
    }

    /// Merge the per-Click contributions into one roster, de-duplicating by person at the slot
    /// level. Two Clicks reaching the same person contribute their templates once; IDENTICAL slots
    /// (the same template bytes for a person) collapse to a single copy.
    ///
    /// ## Contributing-Click attribution is computed BEFORE the cross-Click de-dup
    ///
    /// A Click is recorded in `contributingClickIDs` (in the order the Clicks were supplied) iff its
    /// OWN decrypt yielded at least one opted-in person with at least one real template — judged on
    /// the Click's own roster, NOT on whether those templates were already added to the merged set by
    /// an earlier Click. This is the "Recognising here" fix: a person opted into TWO of the
    /// photographer's Clicks (e.g. a child in both "My family" and a peer Click) genuinely belongs to
    /// BOTH, so both Clicks must show in the chip — even though the cross-Click de-dup keeps that
    /// person's templates only once in the roster the matcher consumes. Attribution (the chip) and
    /// de-dup (the matcher roster) are decoupled: the FIRST is per-Click yield, the SECOND collapses
    /// duplicates. A Click whose decrypt yielded nobody (or only empty blob lists — nothing to
    /// recognise) is NOT a contributor, unchanged.
    static func merge(_ contributions: [ClickContribution]) -> Merged {
        // personID -> ordered, de-duplicated template blobs (slot-level collapse).
        var byPerson: [UUID: [Data]] = [:]
        // personID -> the set of blobs already seen, so an identical slot reached through a second
        // Click is not appended twice. This de-dups the MATCHER roster only — it does NOT gate the
        // contributing-Click attribution below (which is per-Click yield).
        var seenSlots: [UUID: Set<Data>] = [:]
        var contributing: [UUID] = []

        for contribution in contributions {
            // (a) Does THIS Click contribute to the chip? Judged on its OWN decrypt yield — at least
            //     one person carrying at least one real template — BEFORE the cross-Click de-dup. A
            //     person also present in an earlier Click does NOT disqualify this Click: she is a
            //     recognised person of THIS Click too, so this Click belongs in "Recognising here."
            let thisClickContributed = contribution.roster.values.contains { !$0.isEmpty }
            if thisClickContributed { contributing.append(contribution.clickID) }

            // (b) Merge this Click's templates into the de-duped matcher roster (slot-level collapse):
            //     the same template bytes for a person, reached through two Clicks, is one template.
            for (personID, blobs) in contribution.roster {
                for blob in blobs {
                    if seenSlots[personID, default: []].contains(blob) { continue }
                    seenSlots[personID, default: []].insert(blob)
                    byPerson[personID, default: []].append(blob)
                }
            }
        }

        return Merged(roster: byPerson, contributingClickIDs: contributing)
    }
}
