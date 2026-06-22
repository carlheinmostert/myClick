import XCTest
@testable import MyClick

/// Tests for `RosterUnion.merge` — the PURE merge step that unions N per-Click decrypted rosters into
/// one, de-duplicating by person at the slot level (recognition-union spec §4.2 / §10).
final class RosterUnionTests: XCTestCase {

    private func blob(_ byte: UInt8) -> Data { Data(repeating: byte, count: 8) }

    /// A person opted into TWO Clicks appears ONCE in the union; identical slots collapse; distinct slots
    /// union together.
    func test_personInTwoClicks_appearsOnce_slotsUnioned() {
        let clickA = UUID(), clickB = UUID()
        let person = UUID()
        let shared = blob(1), onlyA = blob(2), onlyB = blob(3)
        let merged = RosterUnion.merge([
            .init(clickID: clickA, name: "A", roster: [person: [shared, onlyA]]),
            .init(clickID: clickB, name: "B", roster: [person: [shared, onlyB]]),
        ])
        // One person, with the union of distinct slots (shared once + onlyA + onlyB = 3).
        XCTAssertEqual(merged.roster.count, 1)
        XCTAssertEqual(merged.roster[person]?.count, 3)
        XCTAssertEqual(Set(merged.roster[person] ?? []), [shared, onlyA, onlyB])
    }

    /// Identical slots reached through two Clicks collapse to a single copy.
    func test_identicalSlots_collapse() {
        let person = UUID()
        let same = blob(7)
        let merged = RosterUnion.merge([
            .init(clickID: UUID(), name: "A", roster: [person: [same]]),
            .init(clickID: UUID(), name: "B", roster: [person: [same]]),
        ])
        XCTAssertEqual(merged.roster[person], [same], "the same template through two Clicks is one slot")
    }

    /// THE "RECOGNISING HERE" REGRESSION (the Lauren bug): a person opted into TWO Clicks with the SAME
    /// template, and NOBODY else, must credit BOTH Clicks in the contributing set — while the matcher
    /// roster still holds exactly ONE person (de-dup unchanged). Before the fix the second Click's only
    /// person had only already-seen blobs, so it never flipped `thisClickContributed` and DISAPPEARED
    /// from the chip even though it genuinely contains that recognised person.
    func test_personInTwoClicks_identicalTemplate_bothContribute_oneRosterEntry() {
        let family = UUID(), peer = UUID()
        let lauren = UUID()
        let template = blob(9)
        let merged = RosterUnion.merge([
            .init(clickID: family, name: "My family", roster: [lauren: [template]]),
            .init(clickID: peer, name: "Lauren & Me", roster: [lauren: [template]]),
        ])
        // The matcher roster stays de-duped: exactly one person, one slot.
        XCTAssertEqual(merged.roster.count, 1, "the matcher roster is de-duped by personID")
        XCTAssertEqual(merged.roster[lauren], [template], "the identical shared slot collapses to one template")
        // BOTH Clicks are credited — every Click that genuinely contains the recognised person shows.
        XCTAssertEqual(merged.contributingClickIDs, [family, peer],
                       "both Clicks contain Lauren ⇒ both appear in 'Recognising here'")
    }

    /// The contributing-Click set lists exactly the Clicks that contributed at least one person, in order.
    func test_contributingSet_listsContributingClicksOnly() {
        let a = UUID(), b = UUID(), empty = UUID()
        let pa = UUID(), pb = UUID()
        let merged = RosterUnion.merge([
            .init(clickID: a, name: "A", roster: [pa: [blob(1)]]),
            .init(clickID: empty, name: "Empty", roster: [:]),          // contributes nobody
            .init(clickID: b, name: "B", roster: [pb: [blob(2)]]),
        ])
        XCTAssertEqual(merged.contributingClickIDs, [a, b], "the empty Click is not in the contributing set")
    }

    /// A person with an empty blob list does not make their Click a contributor (nothing to recognise).
    func test_personWithNoBlobs_doesNotContribute() {
        let click = UUID(), person = UUID()
        let merged = RosterUnion.merge([
            .init(clickID: click, name: "A", roster: [person: []]),
        ])
        XCTAssertTrue(merged.roster.isEmpty)
        XCTAssertTrue(merged.contributingClickIDs.isEmpty)
    }

    /// Two distinct people across two Clicks union into one roster of two.
    func test_distinctPeople_acrossClicks_union() {
        let a = UUID(), b = UUID()
        let pa = UUID(), pb = UUID()
        let merged = RosterUnion.merge([
            .init(clickID: a, name: "A", roster: [pa: [blob(1)]]),
            .init(clickID: b, name: "B", roster: [pb: [blob(2)]]),
        ])
        XCTAssertEqual(Set(merged.roster.keys), [pa, pb])
        XCTAssertEqual(merged.contributingClickIDs, [a, b])
    }

    /// An empty contributions list yields an empty merge.
    func test_empty_yieldsEmpty() {
        let merged = RosterUnion.merge([])
        XCTAssertTrue(merged.roster.isEmpty)
        XCTAssertTrue(merged.contributingClickIDs.isEmpty)
    }
}
