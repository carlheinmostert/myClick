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
    /// plus the ids of the Clicks that contributed at least one person — the chip set + the
    /// `.ready(contributing:)` payload.
    struct Merged: Equatable {
        let roster: [UUID: [Data]]
        let contributingClickIDs: [UUID]
    }

    /// Merge the per-Click contributions into one roster, de-duplicating by person at the slot
    /// level. Two Clicks reaching the same person contribute their templates once; IDENTICAL slots
    /// (the same template bytes for a person) collapse to a single copy. A Click that contributed at
    /// least one person is recorded in `contributingClickIDs` (in the order the Clicks were
    /// supplied), so the chip reports exactly the Clicks whose people are live in the roster.
    static func merge(_ contributions: [ClickContribution]) -> Merged {
        // personID -> ordered, de-duplicated template blobs (slot-level collapse).
        var byPerson: [UUID: [Data]] = [:]
        // personID -> the set of blobs already seen, so an identical slot reached through a second
        // Click is not appended twice.
        var seenSlots: [UUID: Set<Data>] = [:]
        var contributing: [UUID] = []

        for contribution in contributions {
            var thisClickContributed = false
            for (personID, blobs) in contribution.roster {
                for blob in blobs {
                    // Collapse identical slots: the same template bytes for a person, reached through
                    // two Clicks, is one template.
                    if seenSlots[personID, default: []].contains(blob) { continue }
                    seenSlots[personID, default: []].insert(blob)
                    byPerson[personID, default: []].append(blob)
                    thisClickContributed = true
                }
                // A person with an EMPTY blob list still does not count as a contribution (nothing to
                // recognise), so `thisClickContributed` only flips when a real template was added.
            }
            if thisClickContributed { contributing.append(contribution.clickID) }
        }

        return Merged(roster: byPerson, contributingClickIDs: contributing)
    }
}
