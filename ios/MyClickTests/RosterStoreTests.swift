import XCTest
import RecognitionKit
@testable import MyClick

final class RosterStoreTests: XCTestCase {
    /// Each test gets its own keychain account so the keychain-stored roster key is isolated
    /// and removed in tearDown — no cross-test bleed, no leftover keychain items.
    private var cryptoKeys: [RosterCryptoKey] = []

    override func tearDown() {
        cryptoKeys.forEach { $0.deleteStoredKey() }
        cryptoKeys.removeAll()
        super.tearDown()
    }

    private func isolatedCryptoKey() -> RosterCryptoKey {
        // Force the bare-key path: the simulator has no Secure Enclave, and these tests
        // deliberately exercise the keychain-key path (the SE-wrapping path is device-only).
        let k = RosterCryptoKey(account: "test." + UUID().uuidString, forceBareKey: true)
        cryptoKeys.append(k)
        return k
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    }

    private func tempStore(at url: URL? = nil) -> RosterStore {
        RosterStore(fileURL: url ?? tempURL(), cryptoKey: isolatedCryptoKey())
    }

    private func person(_ name: String) -> EnrolledPerson {
        EnrolledPerson(name: name, templates: [Embedding(values: (0..<512).map { _ in 0.1 })])
    }

    func test_persistsAndReloads() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let s1 = RosterStore(fileURL: url, cryptoKey: crypto)
        try s1.add(person("A"))
        // A second instance over the same file + same keychain key must decrypt it back.
        let s2 = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(s2.all().map(\.name), ["A"])
    }

    func test_renameAndDelete() throws {
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        try s.rename(p.id, to: "Annie")
        XCTAssertEqual(s.all().first?.name, "Annie")
        try s.delete(p.id)
        XCTAssertTrue(s.all().isEmpty)
    }

    func test_replaceTemplates_overwritesInPlaceKeepingIdAndName() throws {
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        let fresh = (0..<6).map { i in Embedding(values: (0..<512).map { _ in Float(i) }) }
        try s.replaceTemplates(p.id, with: fresh)
        let stored = s.all().first
        XCTAssertEqual(stored?.id, p.id, "recapture keeps the same person id")
        XCTAssertEqual(stored?.name, "A", "recapture leaves the name untouched")
        XCTAssertEqual(stored?.templates.count, 6, "the templates were replaced wholesale")
    }

    func test_replaceTemplates_unknownIdIsNoOp() throws {
        let s = tempStore()
        try s.add(person("A"))
        // No exception-driven control flow: replacing an unknown id silently does nothing.
        try s.replaceTemplates(UUID(), with: [Embedding(values: (0..<512).map { _ in 0.2 })])
        XCTAssertEqual(s.all().count, 1)
        XCTAssertEqual(s.all().first?.templates.count, 1, "the existing person is untouched")
    }

    // MARK: - Encryption at rest (issue #48)

    func test_onDiskBlobIsEncryptedNotPlaintextJSON() throws {
        let url = tempURL()
        let s = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        try s.add(person("Annie"))

        let raw = try Data(contentsOf: url)
        // The sealed blob must not decode as the plaintext model...
        XCTAssertNil(try? JSONDecoder().decode([EnrolledPerson].self, from: raw),
                     "the on-disk roster must not be plaintext JSON")
        // ...and the cleartext name must not be findable in the bytes.
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("Annie"),
                       "the enrolled name must not appear in cleartext on disk")
    }

    func test_roundTripEncryptThenDecryptYieldsSameRoster() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let original = person("Bea")

        let writer = RosterStore(fileURL: url, cryptoKey: crypto)
        try writer.add(original)

        // Fresh instance forces a full read -> decrypt -> decode round trip.
        let reader = RosterStore(fileURL: url, cryptoKey: crypto)
        let restored = reader.all()
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.id, original.id)
        XCTAssertEqual(restored.first?.name, original.name)
        XCTAssertEqual(restored.first?.templates, original.templates,
                       "the face embedding templates survive the encrypt/decrypt round trip intact")
    }

    func test_wrongKeyCannotDecrypt() throws {
        let url = tempURL()
        let writer = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        try writer.add(person("Cara"))

        // A different keychain key (different account) must NOT be able to read the blob.
        let stranger = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(stranger.all().isEmpty,
                      "a roster sealed under one key is unreadable under a different key")
    }

    func test_migratesLegacyPlaintextRosterToEncrypted() throws {
        let url = tempURL()
        // Simulate an existing install: write a legacy plaintext roster.json directly.
        let legacy = [person("Dee"), person("Eli")]
        try JSONEncoder().encode(legacy).write(to: url, options: .atomic)
        // Sanity: it really is plaintext on disk to begin with.
        XCTAssertNotNil(try? JSONDecoder().decode([EnrolledPerson].self, from: Data(contentsOf: url)))

        let crypto = isolatedCryptoKey()
        // First launch with the encrypting build: migration should recover + re-encrypt.
        let migrated = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(migrated.all().map(\.name), ["Dee", "Eli"],
                       "existing enrolments survive the plaintext -> encrypted migration")

        // The file is now sealed, not plaintext.
        let rawAfter = try Data(contentsOf: url)
        XCTAssertNil(try? JSONDecoder().decode([EnrolledPerson].self, from: rawAfter),
                     "after migration the file must be encrypted, not plaintext JSON")

        // And a fresh instance reads the now-encrypted file back.
        let reopened = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(reopened.all().map(\.name), ["Dee", "Eli"])
    }
}
