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

    private func capture(_ value: Float, pose: String = "straight") -> QualityCapture {
        QualityCapture(pose: pose, embedding: Embedding(values: (0..<512).map { _ in value }),
                       score: -1, yaw: 0, pitch: 0)
    }

    private func person(_ name: String) -> EnrolledPerson {
        EnrolledPerson(name: name, captures: [capture(0.1)])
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
        let fresh = (0..<6).map { i in capture(Float(i)) }
        try s.replaceTemplates(p.id, with: fresh)
        let stored = s.all().first
        XCTAssertEqual(stored?.id, p.id, "recapture keeps the same person id")
        XCTAssertEqual(stored?.name, "A", "recapture leaves the name untouched")
        XCTAssertEqual(stored?.captures.count, 6, "the captures were replaced wholesale")
    }

    func test_replaceTemplates_unknownIdIsNoOp() throws {
        let s = tempStore()
        try s.add(person("A"))
        // No exception-driven control flow: replacing an unknown id silently does nothing.
        try s.replaceTemplates(UUID(), with: [capture(0.2)])
        XCTAssertEqual(s.all().count, 1)
        XCTAssertEqual(s.all().first?.captures.count, 1, "the existing person is untouched")
    }

    // MARK: - Upsert (idempotent enrolment auto-save)

    func test_upsert_newIdAppends() throws {
        let s = tempStore()
        let p = person("A")
        try s.upsert(p)
        XCTAssertEqual(s.all().map(\.name), ["A"], "upsert with a new id appends the person")
        XCTAssertEqual(s.all().count, 1)
    }

    func test_upsert_existingIdReplacesCapturesAndNameInPlace_noDuplicate() throws {
        let s = tempStore()
        let original = EnrolledPerson(name: "A", captures: [capture(0.1)])
        try s.upsert(original)

        // Same id, different name + a fuller capture set: replace in place, no second record.
        let fresh = (0..<6).map { i in capture(Float(i)) }
        let updated = EnrolledPerson(id: original.id, name: "Annie", captures: fresh)
        try s.upsert(updated)

        XCTAssertEqual(s.all().count, 1, "upsert by an existing id never creates a duplicate")
        let stored = s.all().first
        XCTAssertEqual(stored?.id, original.id, "the id is preserved")
        XCTAssertEqual(stored?.name, "Annie", "the name is replaced in place")
        XCTAssertEqual(stored?.captures.count, 6, "the captures are replaced wholesale")
    }

    func test_upsert_repeatedSameIdYieldsSingleRecord() throws {
        // Mirrors the auto-save triggers: completion, Next, leave all commit the same stable id.
        let s = tempStore()
        let p = EnrolledPerson(name: "A", captures: [capture(0.1)])
        try s.upsert(p)
        try s.upsert(EnrolledPerson(id: p.id, name: "A", captures: [capture(0.2), capture(0.3)]))
        try s.upsert(EnrolledPerson(id: p.id, name: "A", captures: [capture(0.4)]))
        XCTAssertEqual(s.all().count, 1, "committing the same person three times leaves one record")
        XCTAssertEqual(s.all().first?.captures.count, 1, "the latest commit wins")
    }

    func test_upsert_persistsAcrossInstances() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let s1 = RosterStore(fileURL: url, cryptoKey: crypto)
        let p = person("A")
        try s1.upsert(p)
        // A fresh instance over the same file + key reads the upserted person back.
        let s2 = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(s2.all().map(\.name), ["A"])
    }

    func test_upsert_refusesWhenLoadFailureIsSet_failLoud() throws {
        // The fail-loud guard is preserved: an unreadable-but-present roster must never be clobbered by an
        // upsert. Seal under one key, reopen under a stranger key (loadFailure set), then upsert must throw.
        let url = tempURL()
        let writer = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        try writer.add(person("Original"))
        let originalBytes = try Data(contentsOf: url)

        let store = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(store.hasUnreadableRoster, "the present-but-undecodable roster is flagged")
        XCTAssertThrowsError(try store.upsert(person("WouldClobber")),
                             "upsert over an unreadable roster must fail loud, not silently overwrite it")
        XCTAssertEqual(try Data(contentsOf: url), originalBytes,
                       "after the refused upsert the original bytes are still intact")

        // Clean up the preserved-aside copy this test created.
        let asideFiles = try FileManager.default
            .contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".unreadable-") }
        for f in asideFiles { try? FileManager.default.removeItem(at: f) }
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
        XCTAssertEqual(restored.first?.captures, original.captures,
                       "the labelled face captures (and their embeddings) survive the encrypt/decrypt round trip intact")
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

    // MARK: - Fail-loud load (data-loss footgun fix)

    func test_missingFile_loadsEmpty_andSaveWorks() throws {
        // A path with no file is legitimately empty (normal first launch) — no load failure, and a
        // subsequent add() must succeed and persist.
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        let s = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertTrue(s.all().isEmpty, "a missing file loads as empty")
        XCTAssertFalse(s.hasUnreadableRoster, "a missing file is not an unreadable-roster failure")
        try s.add(person("New"))
        XCTAssertEqual(s.all().map(\.name), ["New"])

        // And a fresh instance reads it back.
        let reopened = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(reopened.all().map(\.name), ["New"])
    }

    func test_presentButUndecodableFile_doesNotSilentlyEmptyAndOverwrite() throws {
        // Write a sealed roster under one key, then open it under a DIFFERENT key so it cannot be decrypted
        // and is not any known legacy plaintext shape. The store must NOT start empty-and-overwritable: it
        // flags the failure, preserves the original bytes aside, and a save() must refuse to clobber.
        let url = tempURL()
        let writer = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        try writer.add(person("Original"))
        let originalBytes = try Data(contentsOf: url)

        // Open with a stranger key: the bytes exist but decrypt fails, and they are not legacy plaintext.
        let store = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(store.all().isEmpty, "an unreadable roster yields no readable people")
        XCTAssertTrue(store.hasUnreadableRoster,
                      "a present-but-undecodable roster is flagged as a load failure, not legitimately empty")

        // The original file must still be intact on disk (NOT silently emptied), AND a save() must throw
        // rather than overwrite it — so an enrolment can never clobber an unreadable-but-present roster.
        XCTAssertEqual(try Data(contentsOf: url), originalBytes,
                       "the present roster file is left intact, not silently emptied")
        XCTAssertThrowsError(try store.add(person("WouldClobber")),
                             "saving over an unreadable roster must fail loud, not silently overwrite it")
        XCTAssertEqual(try Data(contentsOf: url), originalBytes,
                       "after the refused save the original bytes are still intact")

        // The original bytes were also preserved aside under roster.unreadable-<n>.bin.
        let asideFiles = try FileManager.default
            .contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".unreadable-") }
        XCTAssertFalse(asideFiles.isEmpty, "the unreadable roster is preserved aside for recovery")
        // Clean up the aside copies this test created.
        for f in asideFiles { try? FileManager.default.removeItem(at: f) }
    }

    func test_migratesDoubleLegacyPlaintextTemplatesBagToEncrypted() throws {
        let url = tempURL()
        // The double-legacy case: an install old enough that the on-disk roster is BOTH plaintext
        // AND the pre-instrumentation unlabelled `templates: [Embedding]` shape (no `captures`).
        // Encode that exact legacy shape by hand so the file genuinely predates both migrations.
        struct LegacyOnDiskPerson: Encodable {
            let id = UUID()
            let name: String
            let templates: [Embedding]
        }
        let emb = Embedding(values: (0..<512).map { _ in Float(0.3) })
        let legacy = [LegacyOnDiskPerson(name: "Fia", templates: [emb, emb]),
                      LegacyOnDiskPerson(name: "Gus", templates: [emb])]
        try JSONEncoder().encode(legacy).write(to: url, options: .atomic)
        // Sanity: it does NOT decode as the current model (it's the old templates bag)...
        XCTAssertNil(try? JSONDecoder().decode([EnrolledPerson].self, from: Data(contentsOf: url)),
                     "the fixture must be the legacy templates shape, not the current model")

        let crypto = isolatedCryptoKey()
        // First launch with the encrypting build: the legacy-templates plaintext path should
        // recover each embedding as a "legacy" QualityCapture and re-encrypt in place.
        let migrated = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(migrated.all().map(\.name), ["Fia", "Gus"],
                       "double-legacy enrolments survive the templates -> captures + encrypt migration")
        let fia = migrated.all().first
        XCTAssertEqual(fia?.captures.count, 2, "each legacy embedding becomes a capture")
        XCTAssertEqual(fia?.captures.first?.pose, "legacy")
        XCTAssertEqual(fia?.captures.first?.score, -1, "legacy captures carry the unknown-score sentinel")
        // The embedding survives the migration. Compare via cosine similarity rather than exact
        // Float equality: `Embedding.init` L2-normalises, so a JSON encode/decode round trip can
        // differ in the last bit — the vector is preserved, the bits aren't bit-identical.
        let recovered = try XCTUnwrap(fia?.captures.first?.embedding)
        XCTAssertEqual(recovered.cosineSimilarity(to: emb), 1.0, accuracy: 1e-6,
                       "the embedding itself is preserved through the templates -> captures migration")

        // The file is now sealed, not plaintext.
        let rawAfter = try Data(contentsOf: url)
        XCTAssertNil(try? JSONDecoder().decode([EnrolledPerson].self, from: rawAfter),
                     "after migration the file must be encrypted, not plaintext JSON")
        XCTAssertFalse(String(decoding: rawAfter, as: UTF8.self).contains("Fia"),
                       "the enrolled name must not appear in cleartext after migration")

        // And a fresh instance reads the now-encrypted, upgraded roster back.
        let reopened = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(reopened.all().map(\.name), ["Fia", "Gus"])
    }

    // MARK: - Thread safety (issue #143)

    /// Many writers adding distinct people from many threads at once must not drop, duplicate, or corrupt
    /// any entry, and concurrent reads must never crash. Before serialisation, the unsynchronised
    /// `people.append` + `save()` could tear the array or lose an entry to last-writer-wins; this exercises
    /// exactly that race. The on-disk file must also reload with the full set intact.
    func test_concurrentWritersDoNotDropEntries() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let s = RosterStore(fileURL: url, cryptoKey: crypto)

        let count = 200
        // Concurrently add `count` distinct people. concurrentPerform fans these across all cores, so the
        // append + save paths genuinely overlap.
        DispatchQueue.concurrentPerform(iterations: count) { i in
            try? s.add(person("P\(i)"))
            // Interleave reads to exercise read/write overlap; the result is unused, we only require no crash.
            _ = s.all()
        }

        XCTAssertEqual(s.all().count, count, "every concurrent add is present — none lost to a write race")
        XCTAssertEqual(Set(s.all().map(\.name)).count, count, "no entry was duplicated or corrupted")

        // The persisted file must also hold the complete set: a fresh instance reads all `count` back.
        let reopened = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(reopened.all().count, count,
                       "the on-disk roster survived overlapping atomic saves with every entry intact")
    }

    /// A worker repeatedly mutating the roster (the enrolment / recognition-refresh pattern) while another
    /// worker hammers `all()` must not crash. This is the `ViewfinderModel.refreshRoster()`-off-the-camera-
    /// queue-vs-main-thread-enrolment scenario that motivated the fix. Pure smoke test for data-race safety.
    func test_concurrentReadsDuringMutationDoNotCrash() throws {
        let s = tempStore()
        let writer = expectation(description: "writer done")
        let reader = expectation(description: "reader done")

        DispatchQueue.global().async {
            for i in 0..<300 {
                let p = self.person("W\(i)")
                try? s.add(p)
                try? s.delete(p.id)
            }
            writer.fulfill()
        }
        DispatchQueue.global().async {
            for _ in 0..<300 { _ = s.all() }
            reader.fulfill()
        }

        wait(for: [writer, reader], timeout: 30)
        // If we got here without an EXC_BAD_ACCESS the serialisation held; the roster ends consistent.
        XCTAssertTrue(s.all().isEmpty, "every added person was also deleted, leaving an empty roster")
    }
}
