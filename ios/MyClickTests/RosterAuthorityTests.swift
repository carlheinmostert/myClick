import XCTest
import RecognitionKit
@testable import MyClick

/// Tests for `RosterAuthority` (Phase 1 of the central roster owner). Three contracts:
///
///   1. **The publisher.** `people` is seeded synchronously from the owned store at init, and every
///      mutator forwards to the one writer and re-publishes.
///   2. **The #473 rehydrate, NOW PERSISTED.** A reinstall heal `upsert`s the people whose CAPTURES were
///      genuinely rebuilt from the server, but NEVER persists a cloud-only / synced row (no rebuildable
///      captures) — the privacy rule (never write a capture you couldn't decrypt, never a zero-capture
///      record). Idempotent (a second call no-ops) and fail-soft (a throwing server source keeps the
///      existing list).
///
/// The server seams are injected as deterministic doubles (no live server / crypto / auth), matching the
/// #473 test idiom in `BackendRosterProviderTests` (a fake name source + a fake capture rebuild).
final class RosterAuthorityTests: XCTestCase {
    /// Each test gets its own keychain account so the keychain-stored roster key is isolated and removed
    /// in tearDown — no cross-test bleed (mirrors `RosterStoreTests`).
    private var cryptoKeys: [RosterCryptoKey] = []

    override func tearDown() {
        cryptoKeys.forEach { $0.deleteStoredKey() }
        cryptoKeys.removeAll()
        super.tearDown()
    }

    private func isolatedCryptoKey() -> RosterCryptoKey {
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
        QualityCapture(pose: pose, embedding: try! Embedding(values: (0..<512).map { _ in value }),
                       score: -1, yaw: 0, pitch: 0)
    }

    private func person(_ name: String, id: UUID = UUID()) -> EnrolledPerson {
        EnrolledPerson(id: id, name: name, captures: [capture(0.1)])
    }

    /// A `MyPersonRow` for a server-owned person id (the rest of the row is union-irrelevant filler).
    private func personRow(_ id: UUID) -> MyPersonRow {
        MyPersonRow(personID: id, displayNameCiphertextBase64: nil, isSelf: false,
                    ageBandCiphertextBase64: nil, ageBandLegacy: nil,
                    nameNeedsBackfill: true, ageBandNeedsBackfill: true)
    }

    // MARK: - the publisher

    @MainActor
    func test_people_seededSynchronouslyFromStoreAtInit() throws {
        let store = tempStore()
        try store.add(person("Ada"))
        // The authority must show the warm on-disk roster on the very first read — no async load.
        let authority = RosterAuthority(store: store)
        XCTAssertEqual(authority.people.map(\.name), ["Ada"])
    }

    @MainActor
    func test_mutators_forwardToStore_andRepublishPeople() throws {
        let store = tempStore()
        let authority = RosterAuthority(store: store)
        XCTAssertTrue(authority.people.isEmpty)

        let ada = person("Ada")
        try authority.add(ada)
        XCTAssertEqual(authority.people.map(\.name), ["Ada"], "add re-publishes")
        XCTAssertEqual(store.all().map(\.name), ["Ada"], "and forwards to the one writer")

        try authority.rename(ada.id, to: "Annie")
        XCTAssertEqual(authority.people.first?.name, "Annie", "rename re-publishes")
        XCTAssertEqual(store.all().first?.name, "Annie")

        let fresh = (0..<4).map { capture(Float($0)) }
        try authority.replaceTemplates(ada.id, with: fresh)
        XCTAssertEqual(authority.people.first?.captures.count, 4, "replaceTemplates re-publishes")

        try authority.upsert(EnrolledPerson(id: ada.id, name: "Annie", captures: [capture(0.9)]))
        XCTAssertEqual(authority.people.first?.captures.count, 1, "upsert re-publishes")

        try authority.delete(ada.id)
        XCTAssertTrue(authority.people.isEmpty, "delete re-publishes")
        XCTAssertTrue(store.all().isEmpty)
    }

    // MARK: - #473 rehydrate: persists rebuilt-capture people, NOT cloud-only rows

    @MainActor
    func test_rehydrate_persistsRebuiltCapturePeople_butNotCloudOnlyRows() async throws {
        let store = tempStore()
        // A reinstall: the local roster starts EMPTY (the file is wiped on uninstall).
        let rebuilt = UUID()    // server owns this person AND we can rebuild their captures from the family Click
        let cloudOnly = UUID()  // server owns this person but we CANNOT rebuild their captures
        let names = [rebuilt: "Mila", cloudOnly: "Theo"]

        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [rebuilt, cloudOnly].map(self.personRow), names: names) },
            reconstructFamilyPersons: {
                // Only `rebuilt` has rebuildable captures; `cloudOnly` is absent from the map.
                [rebuilt: EnrolledPerson(id: rebuilt, name: "placeholder",
                                         captures: [self.capture(0.5), self.capture(0.6)])]
            })

        await authority.rehydrateFromServerIfNeeded(accountID: UUID())

        // PERSISTED: the rebuilt-capture person is written to roster.json with their real captures + the
        // durable server name.
        let onDisk = store.all()
        XCTAssertEqual(onDisk.map(\.id), [rebuilt], "only the rebuilt-capture person is persisted")
        XCTAssertEqual(onDisk.first?.name, "Mila", "the durable server name is kept, not the rebuild placeholder")
        XCTAssertEqual(onDisk.first?.captures.count, 2, "their real captures are persisted")

        // NOT PERSISTED: the cloud-only person is never written (privacy — no decryptable capture, never a
        // zero-capture record). But it IS published, and flagged.
        XCTAssertFalse(onDisk.contains { $0.id == cloudOnly }, "a cloud-only row is never written to disk")
        XCTAssertEqual(Set(authority.people.map(\.id)), [rebuilt, cloudOnly], "both are PUBLISHED")
        XCTAssertEqual(authority.serverSourcedIDs, [rebuilt, cloudOnly], "both are server-sourced (no local record)")
        XCTAssertEqual(authority.cloudOnlyIDs, [cloudOnly], "only the un-rebuildable one is cloud-only")
        XCTAssertFalse(authority.isRehydrating, "the in-flight flag is cleared when the heal finishes")
    }

    @MainActor
    func test_rehydrate_isIdempotent_secondCallForSameAccountNoOps() async throws {
        let store = tempStore()
        let rebuilt = UUID()
        let refreshes = RefreshCounter()
        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [self.personRow(rebuilt)], names: [rebuilt: "Mila"],
                                           onRefresh: { refreshes.bump() }) },
            reconstructFamilyPersons: {
                [rebuilt: EnrolledPerson(id: rebuilt, name: "p", captures: [self.capture(0.5)])]
            })

        let account = UUID()
        await authority.rehydrateFromServerIfNeeded(accountID: account)
        await authority.rehydrateFromServerIfNeeded(accountID: account)

        XCTAssertEqual(refreshes.value, 1, "a repeat call for the same account short-circuits (one server round-trip)")
        XCTAssertEqual(store.all().map(\.id), [rebuilt], "the person is persisted exactly once, no duplicate")
    }

    @MainActor
    func test_rehydrate_failSoft_throwingServerSourceKeepsExistingPeople() async throws {
        let store = tempStore()
        // A warm local roster already on disk — the heal must NOT blank it on a transport blip.
        let existing = person("Ada")
        try store.add(existing)
        let authority = RosterAuthority(store: store)
        // Re-seed people from the store (the explicit add above happened after init in this test).
        authority.reloadFromStore()
        XCTAssertEqual(authority.people.map(\.name), ["Ada"])

        // A server source whose refresh "fails" (returns no rows) keeps the local-only list.
        let failing = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [], names: [:]) },
            reconstructFamilyPersons: { [:] })
        await failing.rehydrateFromServerIfNeeded(accountID: UUID())
        XCTAssertEqual(failing.people.map(\.name), ["Ada"], "an empty/failed refresh keeps the warm list, never blanks it")
        XCTAssertEqual(store.all().map(\.name), ["Ada"], "and never clobbers the on-disk roster")
    }

    @MainActor
    func test_rehydrate_notSignedIn_isNoOp() async throws {
        let store = tempStore()
        try store.add(person("Ada"))
        var refreshed = false
        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [self.personRow(UUID())], names: [:],
                                           onRefresh: { refreshed = true }) },
            reconstructFamilyPersons: { [:] })
        authority.reloadFromStore()

        await authority.rehydrateFromServerIfNeeded(accountID: nil)
        XCTAssertFalse(refreshed, "no account → no server round-trip")
        XCTAssertEqual(authority.people.map(\.name), ["Ada"], "the warm list is untouched when signed out")
    }

    @MainActor
    func test_rehydrate_respectsUnreadableRoster_neverClobbersAPreservedRoster() async throws {
        // A present-but-undecryptable roster: write bytes that are neither the sealed shape nor a known
        // legacy shape under one key, then open the store under a DIFFERENT key so load() preserves it
        // aside and sets `hasUnreadableRoster`.
        let url = tempURL()
        try Data("not a roster".utf8).write(to: url)
        let store = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(store.hasUnreadableRoster, "precondition: the roster is present-but-unreadable")

        var refreshed = false
        let authority = RosterAuthority(
            store: store,
            serverNames: { FakeServerNames(rows: [self.personRow(UUID())], names: [:],
                                           onRefresh: { refreshed = true }) },
            reconstructFamilyPersons: {
                [UUID(): EnrolledPerson(id: UUID(), name: "x", captures: [self.capture(0.5)])]
            })

        await authority.rehydrateFromServerIfNeeded(accountID: UUID())
        XCTAssertFalse(refreshed, "a preserved (unreadable) roster is never healed-over — no server round-trip")
        XCTAssertTrue(store.all().isEmpty, "nothing is written into a preserved roster's empty in-memory list")
    }
}

// MARK: - test doubles

/// A deterministic `ServerNameSourcing`: returns primed `MyPersonRow`s + names, and counts refreshes so
/// the idempotency test can assert "exactly one server round-trip". `onRefresh` lets a test observe the call.
private final class FakeServerNames: ServerNameSourcing {
    private let rows: [MyPersonRow]
    private let names: [UUID: String]
    private let onRefresh: () -> Void
    init(rows: [MyPersonRow], names: [UUID: String], onRefresh: @escaping () -> Void = {}) {
        self.rows = rows
        self.names = names
        self.onRefresh = onRefresh
    }
    func refresh() async { onRefresh() }
    func ownedPersons() -> [MyPersonRow] { rows }
    func nameByID() -> [UUID: String] { names }
}

/// A tiny thread-safe counter so the idempotency test can count refreshes across `async` calls without a
/// data-race warning.
private final class RefreshCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
