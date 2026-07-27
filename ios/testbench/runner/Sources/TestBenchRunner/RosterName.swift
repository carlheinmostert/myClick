import Foundation

// MARK: - Roster-name comparison
//
// A ground-truth record names the person it expects by the roster NAME the harness showed the day
// the verdict was recorded ("lauren"). That name is free text the operator types inline on the
// device and can re-type at any time — `EnrolledPerson.name` is a display FIRST name (the surname
// is a separate field, and the person's real identity is their `id`, which this fixture format
// never carried). So the recorded name and today's roster name drift apart on nothing more than a
// rename, and an exact `==` turns display-case drift into a CI regression against a pipeline that
// picked exactly the right person. Case-insensitive is not leniency here; it is the correct
// identity test for the only identifier the format has.
//
// The looseness is confined to SCORING. Recognition never runs through here — the matcher works on
// embeddings and reports the roster's own spelling verbatim — so this can never change a
// recognised-vs-stranger decision, only whether the bench calls that decision expected.
//
// Deliberately NOT diacritic-insensitive, and deliberately NON-LOCALIZED (`caseInsensitiveCompare`,
// not `localizedCaseInsensitiveCompare`): "Jose" and "José" are two people, and a gate whose
// verdict depends on the machine's locale (the Turkish dotless-i case) is not a gate. Leading and
// trailing whitespace is trimmed — that is transport noise, never part of a name.
func rosterNamesMatch(_ lhs: String?, _ rhs: String?) -> Bool {
    let l = lhs?.trimmingCharacters(in: .whitespacesAndNewlines)
    let r = rhs?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let l, let r else { return l == nil && r == nil }
    return l.caseInsensitiveCompare(r) == .orderedSame
}

// MARK: - The one way loosening the comparison could go wrong
//
// Everything above is safe on ONE precondition: that no two DIFFERENT people in the roster carry names
// that `rosterNamesMatch` calls equal. That precondition is exactly what this guard checks, and it is
// the only path by which case-insensitivity can make two people compare equal — the matcher reports the
// roster's own spelling verbatim, so if "Lauren" and "lauren" are two enrolled people, a ground-truth
// record naming either one would score the other's face as expected. A CI gate that green-lights the
// wrong person is worse than no gate.
//
// Two related shapes, deliberately treated differently:
//
//   * Names that differ ONLY by case (or by surrounding whitespace) — REJECTED here. This is the
//     ambiguity the loosened comparison introduces, so it is the loosening's job to refuse it.
//   * Two roster entries with BYTE-IDENTICAL names — left alone. Those were already indistinguishable
//     under the exact `==` this replaced, so refusing them would be a separate behaviour change
//     smuggled in on this one. It is a real (if unrelated) hole in the fixture format, which carries no
//     stable person identity at all; the fix for it is a person `id` in the ground-truth records, not a
//     stricter name compare.

/// Why a roster cannot be scored against.
enum RosterNameError: Error, CustomStringConvertible {
    /// Two or more DIFFERENT roster names collapse to the same person under `rosterNamesMatch`.
    case ambiguousNames([[String]])

    var description: String {
        switch self {
        case .ambiguousNames(let groups):
            let rendered = groups
                .map { $0.map { "\"\($0)\"" }.joined(separator: " / ") }
                .joined(separator: "; ")
            return """
            roster names are ambiguous: \(rendered).
            Ground-truth person names are compared case-insensitively (and whitespace-trimmed), so \
            these enrolled people cannot be told apart when scoring — a record naming one of them \
            would pass against the other's face. Rename them apart in the device roster and re-export \
            (Settings -> Developer -> Export roster) into ios/testbench/fixtures/.
            """
        }
    }
}

/// FAIL LOUD when the roster itself cannot support the comparison `rosterNamesMatch` performs.
/// Byte-identical duplicates are NOT reported — see the note above.
func assertRosterNamesAreUnambiguous(_ names: [String]) throws {
    var byFoldedName: [String: [String]] = [:]
    for name in names {
        let folded = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        byFoldedName[folded, default: []].append(name)
    }
    let ambiguous = byFoldedName.values
        .filter { Set($0).count > 1 }
        .map { $0.sorted() }
        .sorted { ($0.first ?? "") < ($1.first ?? "") }
    guard ambiguous.isEmpty else { throw RosterNameError.ambiguousNames(ambiguous) }
}
