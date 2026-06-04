import Foundation

// MARK: - Test-case registry
//
// Pins each input photo (by content hash) to a PERMANENT number. Numbers are
// assigned in sorted-filename order on first creation, and any new photo is
// appended as max(number)+1. Existing numbers are never changed or reused.

struct TestCase: Codable, Equatable {
    let number: Int
    let hash: String
    var photo: String   // current filename label; may be refreshed, number stays
}

struct TestCaseRegistry: Codable {
    var cases: [TestCase]

    static let empty = TestCaseRegistry(cases: [])

    /// The number for a hash, if already registered.
    func number(forHash hash: String) -> Int? {
        cases.first(where: { $0.hash == hash })?.number
    }

    /// Returns a registry that includes every (hash, photo) in `photos`, assigning
    /// new numbers as needed. Pure: no filesystem. `photos` should already be in
    /// sorted-filename order so first-time numbering is deterministic.
    func registering(_ photos: [(hash: String, photo: String)]) -> TestCaseRegistry {
        var result = self
        var nextNumber = (result.cases.map { $0.number }.max() ?? 0) + 1
        for p in photos {
            if let idx = result.cases.firstIndex(where: { $0.hash == p.hash }) {
                result.cases[idx].photo = p.photo   // refresh label, keep number
            } else {
                result.cases.append(TestCase(number: nextNumber, hash: p.hash, photo: p.photo))
                nextNumber += 1
            }
        }
        result.cases.sort { $0.number < $1.number }
        return result
    }
}

// MARK: - Persistence

extension TestCaseRegistry {
    static func load(testbenchRoot: URL) -> TestCaseRegistry {
        let url = testbenchRoot.appendingPathComponent("testcases.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(TestCaseRegistry.self, from: data)
        else { return .empty }
        return decoded
    }

    func save(testbenchRoot: URL) {
        let url = testbenchRoot.appendingPathComponent("testcases.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url)
        }
    }
}
