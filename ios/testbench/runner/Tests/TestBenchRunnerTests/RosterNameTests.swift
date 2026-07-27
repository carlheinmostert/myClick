import XCTest
@testable import TestBenchRunner

/// Pins the roster-name comparison the bench scores ground truth with. The recorded expectation
/// carries a display name the operator can re-type on the device, so a rename that only changes
/// case must not read as a recognition regression — while two genuinely different people must still
/// not collide.
final class RosterNameTests: XCTestCase {

    func test_caseDrift_isTheSamePerson() {
        // The live fixture: ground-truth/5.json says "lauren"; today's roster says "Lauren".
        XCTAssertTrue(rosterNamesMatch("Lauren", "lauren"))
        XCTAssertTrue(rosterNamesMatch("MARY ANNE", "mary anne"))
    }

    func test_surroundingWhitespace_isTransportNoise() {
        XCTAssertTrue(rosterNamesMatch(" Lauren ", "Lauren"))
    }

    func test_differentPeople_stillDiffer() {
        XCTAssertFalse(rosterNamesMatch("Lauren", "Sophia"))
        // Not diacritic-insensitive: two people, not one spelling.
        XCTAssertFalse(rosterNamesMatch("Jose", "Jos\u{00e9}"))
        // ...but one name spelled two Unicode ways is still one name.
        XCTAssertTrue(rosterNamesMatch("Jos\u{00e9}", "Jose\u{0301}"))
        // Internal spacing is part of the name.
        XCTAssertFalse(rosterNamesMatch("maryanne", "mary anne"))
    }

    func test_missingName_neverSatisfiesANamedExpectation() {
        XCTAssertFalse(rosterNamesMatch(nil, "Lauren"))
        XCTAssertFalse(rosterNamesMatch("Lauren", nil))
        XCTAssertTrue(rosterNamesMatch(nil, nil))
    }

    // MARK: - The precondition the loosened comparison rests on

    /// The live fixture roster. Distinct under the loosened compare, which is what makes every
    /// assertion above safe against it.
    func test_theShippedRosterIsUnambiguous() throws {
        try assertRosterNamesAreUnambiguous(["Mekenzie", "mary anne", "Sophia", "Carl", "Lauren"])
    }

    /// THE ONE WAY CASE-INSENSITIVITY COULD MAKE TWO PEOPLE ONE. Two enrolled people whose names
    /// differ only by case are indistinguishable when scoring, so a ground-truth record naming either
    /// would pass against the other's face — a CI gate green-lighting the wrong person. Fail loud.
    func test_namesDifferingOnlyByCase_areRefused() {
        XCTAssertThrowsError(try assertRosterNamesAreUnambiguous(["Lauren", "Sophia", "lauren"])) { error in
            guard case RosterNameError.ambiguousNames(let groups) = error else {
                return XCTFail("expected ambiguousNames, got \(error)")
            }
            XCTAssertEqual(groups, [["Lauren", "lauren"]])
        }
    }

    /// Whitespace is trimmed by the comparison, so it must be trimmed by the guard too — otherwise the
    /// guard would pass a roster the comparison then collapses.
    func test_namesDifferingOnlyBySurroundingWhitespace_areRefused() {
        XCTAssertThrowsError(try assertRosterNamesAreUnambiguous(["Lauren", " Lauren"]))
    }

    /// BYTE-IDENTICAL duplicates are deliberately NOT this guard's business: they were already
    /// indistinguishable under the exact `==` the loosened compare replaced, so refusing them here
    /// would be an unrelated behaviour change riding along on this one.
    func test_byteIdenticalDuplicates_areLeftAlone() throws {
        try assertRosterNamesAreUnambiguous(["Carl", "Carl"])
    }

    /// Diacritics stay distinct in the guard for the same reason they stay distinct in the compare.
    func test_diacriticVariants_areTwoPeople() throws {
        try assertRosterNamesAreUnambiguous(["Jose", "Jos\u{00e9}"])
    }
}
