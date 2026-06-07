import Foundation
import OSLog
import RecognitionKit

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "myClick", category: "RosterStore")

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
            // File doesn't exist yet — expected on first launch.
            return []
        }
        do {
            return try JSONDecoder().decode([EnrolledPerson].self, from: data)
        } catch {
            // File exists but could not be decoded — surface in Console/crash reports.
            // Return empty so the app stays functional; corrupt file is overwritten on next save.
            logger.error("[RosterStore] roster decode failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }
}
