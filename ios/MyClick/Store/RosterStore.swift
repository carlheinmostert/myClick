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

    /// Replace an existing person's labelled captures in place, keeping their `id` and `name`.
    /// This is the persistence half of "recapture": re-running guided enrolment for someone who
    /// already exists overwrites their captures (there is no stored image to re-process). A no-op
    /// if the id is unknown, so callers don't need exception-driven control flow.
    func replaceTemplates(_ id: UUID, with captures: [QualityCapture]) throws {
        guard let i = people.firstIndex(where: { $0.id == id }) else { return }
        people[i].captures = captures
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
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        // Preferred: the current labelled-capture shape.
        if let decoded = try? decoder.decode([EnrolledPerson].self, from: data) {
            return decoded
        }
        // Tolerant migration: an older roster.json holds the unlabelled `templates: [Embedding]`
        // bag, which no longer decodes. Re-read it under the legacy shape and wrap each embedding
        // as a "legacy" QualityCapture with the -1 unknown-score sentinel and zeroed angles — the
        // labels/scores genuinely aren't known, and recognition only needs the embeddings.
        if let legacy = try? decoder.decode([LegacyPerson].self, from: data) {
            return legacy.map { p in
                let captures = p.templates.map {
                    QualityCapture(pose: "legacy", embedding: $0, score: -1, yaw: 0, pitch: 0)
                }
                return EnrolledPerson(id: p.id, name: p.name, captures: captures)
            }
        }
        // Total failure (corrupt / unrelated content): current behaviour — start empty.
        return []
    }

    /// The pre-instrumentation on-disk shape: `EnrolledPerson` carried an unlabelled
    /// `templates: [Embedding]` bag. Decode-only, used solely by the tolerant migration above.
    private struct LegacyPerson: Codable {
        let id: UUID
        let name: String
        let templates: [Embedding]
    }
}
