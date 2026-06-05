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

    /// Replace an existing person's face templates in place, keeping their `id` and `name`.
    /// This is the persistence half of "recapture": re-running guided enrolment for someone who
    /// already exists overwrites their embeddings (there is no stored image to re-process). A no-op
    /// if the id is unknown, so callers don't need exception-driven control flow.
    func replaceTemplates(_ id: UUID, with templates: [Embedding]) throws {
        guard let i = people.firstIndex(where: { $0.id == id }) else { return }
        people[i].templates = templates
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
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([EnrolledPerson].self, from: data)
        else { return [] }
        return decoded
    }
}
