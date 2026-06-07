import Foundation
import CryptoKit
import RecognitionKit

/// Local roster, encrypted at rest.
///
/// The persisted blob — every enrolled person's name plus their labelled face captures
/// (each carrying an embedding, the biometric) — is sealed with `AES.GCM` under a key held
/// in the Keychain (device-only, Secure-Enclave-wrapped where available). The plaintext only
/// ever exists in memory: `save()` encrypts, `load()` decrypts in-memory only. A one-time
/// migration re-encrypts a legacy plaintext `roster.json` in place so existing enrolments
/// survive — including the older unlabelled `templates` shape, which is upgraded to the
/// labelled-capture model at the same time.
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
        let plaintext = try JSONEncoder().encode(people)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else { throw CocoaError(.fileWriteUnknown) }
        try combined.write(to: fileURL, options: .atomic)
    }

    /// Decrypts the sealed roster in memory. Returns `[]` for a missing/corrupt file or for a
    /// legacy *plaintext* file (sealed or unsealed) — the plaintext cases are recovered separately
    /// by `migratePlaintextIfNeeded`, which also re-seals them in place. Only the current sealed
    /// labelled-capture shape is decoded here.
    private static func load(from url: URL, key: SymmetricKey) -> [EnrolledPerson] {
        guard let data = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plaintext = try? AES.GCM.open(box, using: key),
              let decoded = try? JSONDecoder().decode([EnrolledPerson].self, from: plaintext)
        else { return [] }
        return decoded
    }

    /// One-time upgrade for any on-disk roster that is still *plaintext* (the file pre-dates
    /// at-rest encryption). Tries two plaintext shapes, in priority order, and on a hit re-saves
    /// through the encrypting path so the file lands sealed. Idempotent — once the file is sealed
    /// the static `load` above succeeds, `people` is non-empty, and this reads nothing.
    ///
    /// 1. **Current model, plaintext.** A `roster.json` written before encryption but already in
    ///    the labelled-`captures` shape: decode and re-seal.
    /// 2. **Legacy templates bag, plaintext (double-legacy).** An even older `roster.json` that is
    ///    both plaintext *and* the pre-instrumentation unlabelled `templates: [Embedding]` shape,
    ///    which no longer decodes as `EnrolledPerson`. Wrap each embedding as a "legacy"
    ///    `QualityCapture` with the -1 unknown-score sentinel and zeroed angles — the labels/scores
    ///    genuinely aren't known, and recognition only needs the embeddings — then re-seal.
    private func migratePlaintextIfNeeded() {
        guard people.isEmpty else { return } // sealed load already succeeded
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()

        // 1. Plaintext current model.
        if let current = try? decoder.decode([EnrolledPerson].self, from: data), !current.isEmpty {
            people = current
            try? save() // overwrite plaintext with the sealed form
            return
        }

        // 2. Plaintext legacy templates bag (double-legacy).
        if let legacy = try? decoder.decode([LegacyPerson].self, from: data), !legacy.isEmpty {
            people = legacy.map { p in
                let captures = p.templates.map {
                    QualityCapture(pose: "legacy", embedding: $0, score: -1, yaw: 0, pitch: 0)
                }
                return EnrolledPerson(id: p.id, name: p.name, captures: captures)
            }
            try? save() // overwrite plaintext with the sealed form
        }
    }

    /// The pre-instrumentation on-disk shape: `EnrolledPerson` carried an unlabelled
    /// `templates: [Embedding]` bag. Decode-only, used solely by the tolerant migration above.
    private struct LegacyPerson: Codable {
        let id: UUID
        let name: String
        let templates: [Embedding]
    }
}
