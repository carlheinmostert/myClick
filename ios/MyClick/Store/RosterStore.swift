import Foundation
import RecognitionKit

/// Plaintext local roster. Crypto is deferred to a later slice; this type is intentionally
/// small and swappable so the Secure-Enclave-backed store can replace it wholesale.
///
/// Thread-safe: all public methods serialize through a private queue.
final class RosterStore {
    private let fileURL: URL
    private var people: [EnrolledPerson]
    private let queue = DispatchQueue(label: "camera.myclick.RosterStore")

    /// Non-nil when the roster file existed on disk but could not be decoded.
    /// A nil value means either a clean first launch or a successful load.
    /// Callers should surface a non-nil value to the user — it indicates the
    /// enrolled roster may be incomplete due to a corrupt or truncated file.
    private(set) var loadError: Error?

    init(fileURL: URL? = nil) {
        let url = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("roster.json")
        self.fileURL = url
        do {
            self.people = try Self.loadOrEmpty(from: url)
        } catch {
            self.people = []
            self.loadError = error
        }
    }

    func all() -> [EnrolledPerson] { queue.sync { people } }

    func add(_ person: EnrolledPerson) throws {
        try queue.sync {
            people.append(person)
            try save()
        }
    }

    func rename(_ id: UUID, to name: String) throws {
        try queue.sync {
            guard let i = people.firstIndex(where: { $0.id == id }) else { return }
            people[i].name = name
            try save()
        }
    }

    func delete(_ id: UUID) throws {
        try queue.sync {
            people.removeAll { $0.id == id }
            try save()
        }
    }

    private func save() throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(people).write(to: fileURL, options: .atomic)
    }

    /// Returns `[]` when the file does not yet exist (expected on first launch).
    /// Throws when the file exists but cannot be read or decoded — the caller can
    /// distinguish data-loss from a normal first-run empty roster.
    private static func loadOrEmpty(from url: URL) throws -> [EnrolledPerson] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([EnrolledPerson].self, from: data)
    }
}
