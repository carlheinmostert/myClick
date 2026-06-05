import Foundation
import CryptoKit
import RecognitionKit

/// Local roster, encrypted at rest.
///
/// The persisted blob — every enrolled person's name plus their face-embedding templates
/// (the biometric) — is sealed with `AES.GCM` under a key held in the Keychain
/// (device-only, Secure-Enclave-wrapped where available). The plaintext only ever exists
/// in memory: `save()` encrypts, `load()` decrypts in-memory only. A one-time migration
/// re-encrypts a legacy plaintext `roster.json` in place so existing enrolments survive.
///
/// See `docs/protocol/roster-encryption.md` for the cryptographic scheme. This type is
/// intentionally small and swappable so a richer Secure-Enclave-backed store can replace
/// it wholesale.
final class RosterStore {
    private let fileURL: URL
    private let key: SymmetricKey
    private var people: [EnrolledPerson]

    init(fileURL: URL? = nil, cryptoKey: RosterCryptoKey = RosterCryptoKey()) {
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("roster.json")
        // Fail loud if the key can't be established — a roster we can't decrypt is useless,
        // and silently starting empty would mask a real keychain failure (no silent fallbacks).
        do {
            self.key = try cryptoKey.loadOrCreate()
        } catch {
            fatalError("RosterStore: could not establish roster encryption key: \(error)")
        }
        self.people = Self.load(from: self.fileURL, key: self.key)
        migratePlaintextIfNeeded()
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
        let plaintext = try JSONEncoder().encode(people)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else { throw CocoaError(.fileWriteUnknown) }
        try combined.write(to: fileURL, options: .atomic)
    }

    /// Decrypts the sealed roster in memory. Returns `[]` for a missing/corrupt/plaintext
    /// file; a legacy plaintext file is recovered separately by `migratePlaintextIfNeeded`.
    private static func load(from url: URL, key: SymmetricKey) -> [EnrolledPerson] {
        guard let data = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plaintext = try? AES.GCM.open(box, using: key),
              let decoded = try? JSONDecoder().decode([EnrolledPerson].self, from: plaintext)
        else { return [] }
        return decoded
    }

    /// One-time upgrade: if the on-disk file is still legacy plaintext JSON, decode it and
    /// re-save through the encrypting path so it lands sealed. Idempotent — once the file is
    /// sealed, the `load` above succeeds and this reads nothing.
    private func migratePlaintextIfNeeded() {
        guard people.isEmpty else { return } // sealed load already succeeded
        guard let data = try? Data(contentsOf: fileURL),
              let legacy = try? JSONDecoder().decode([EnrolledPerson].self, from: data),
              !legacy.isEmpty
        else { return }
        people = legacy
        try? save() // overwrite plaintext with the sealed form
    }
}
