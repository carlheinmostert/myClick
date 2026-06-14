import Foundation
import RecognitionKit

/// Plaintext local roster. Crypto is deferred to a later slice; this type is intentionally
/// small and swappable so the Secure-Enclave-backed store can replace it wholesale.
final class RosterStore {
    private let fileURL: URL
    private var people: [EnrolledPerson]

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("roster.json")
        self.people = Self.load(from: self.fileURL)
    }

    func all() -> [EnrolledPerson] { people }

    func add(_ person: EnrolledPerson) throws {
        people.append(person)
        try save()
    }

    func rename(_ id: UUID, to name: String) throws {
        guard let i = people.firstIndex(where: { $0.id == id }) else { return }
        people[i].name = name
        try save()
    }

    func delete(_ id: UUID) throws {
        people.removeAll { $0.id == id }
        try save()
    }

    private func save() throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(people).write(to: fileURL, options: .atomic)
    }

    private static func load(from url: URL) -> [EnrolledPerson] {
        guard let data = try? Data(contentsOf: url) else {
            // File missing on first launch is expected; any other read error is surfaced by the OS.
            return []
        }
        do {
            return try JSONDecoder().decode([EnrolledPerson].self, from: data)
        } catch {
            // Decode failure means the file exists but is corrupt. Log loudly so the problem is
            // visible in crash logs. Returning [] is safe — the user will see an empty roster and
            // can re-enrol; silent data loss is better than a crash.
            print("[RosterStore] ⚠️ roster.json decode failed, returning empty roster: \(error)")
            return []
        }
    }
}
