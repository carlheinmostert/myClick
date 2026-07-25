import XCTest
@testable import MyClick

/// Tests for `DeletionTombstone` — the small, persisted record of deliberately-deleted person ids.
///
/// The tombstone is what tells the #473 reinstall-heal apart from a deliberate delete: a person on the
/// server but absent locally is normally REBUILT (a reinstall gap), but a tombstoned id is one the owner
/// chose to remove, so the heal must SKIP it until the server purge is confirmed. It therefore has to
/// SURVIVE launches (a relaunch before the purge RPC succeeds must not resurrect the person), which is the
/// core property these tests pin: a fresh instance over the same file still sees the recorded ids.
///
/// It is also the INTENT RECORD that keeps an unfinished server purge owed, so two further groups matter:
///
///   - **Purge state.** A recorded id starts purge-unconfirmed (the reconciler owes it a retry); a
///     confirmation drops it from the retry set WITHOUT weakening the resurrection guard.
///   - **The legacy on-disk format.** Every install in the field holds the original bare `[UUID]` array.
///     Decoding must accept it and read every id as unconfirmed — a throw there would silently empty the
///     resurrection guard on every existing device.
final class DeletionTombstoneTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tombstone.json")
    }

    func test_record_thenContains() {
        let store = DeletionTombstone(fileURL: tempURL())
        let id = UUID()
        XCTAssertFalse(store.contains(id), "an unrecorded id is not tombstoned")
        store.record(id)
        XCTAssertTrue(store.contains(id), "a recorded id is tombstoned")
    }

    func test_record_isIdempotent() {
        let store = DeletionTombstone(fileURL: tempURL())
        let id = UUID()
        store.record(id)
        store.record(id)
        XCTAssertEqual(store.all(), [id], "recording the same id twice keeps a single entry")
    }

    /// THE load-bearing property: a tombstone written by one instance is readable by a SECOND instance over
    /// the same file — i.e. it survives a relaunch, so a deliberate delete is not resurrected before the
    /// server purge confirms.
    func test_record_survivesAcrossInstances() {
        let url = tempURL()
        let id = UUID()
        DeletionTombstone(fileURL: url).record(id)
        let reopened = DeletionTombstone(fileURL: url)
        XCTAssertTrue(reopened.contains(id), "the tombstone survives a relaunch (a fresh instance over the same file)")
    }

    func test_remove_prunesAConfirmedPurge() {
        let url = tempURL()
        let store = DeletionTombstone(fileURL: url)
        let id = UUID()
        store.record(id)
        store.remove(id)
        XCTAssertFalse(store.contains(id), "a confirmed-purged id is pruned")
        XCTAssertFalse(DeletionTombstone(fileURL: url).contains(id), "and the prune is persisted")
    }

    func test_remove_unknownID_isNoOp() {
        let store = DeletionTombstone(fileURL: tempURL())
        store.record(UUID())
        store.remove(UUID())   // a different id
        XCTAssertEqual(store.all().count, 1, "removing an unknown id leaves the recorded one intact")
    }

    /// A missing file is a legitimately-empty tombstone (first launch / never deleted anyone) — never a crash.
    func test_missingFile_isEmpty() {
        let store = DeletionTombstone(fileURL: tempURL())
        XCTAssertTrue(store.all().isEmpty, "no file yet → an empty tombstone, no crash")
    }

    /// A present-but-corrupt file is treated as empty rather than crashing — the tombstone is a
    /// forward-looking guard, not an authoritative store.
    func test_corruptFile_isEmpty() throws {
        let url = tempURL()
        try Data("not json at all".utf8).write(to: url)
        let store = DeletionTombstone(fileURL: url)
        XCTAssertTrue(store.all().isEmpty, "an unreadable file starts empty, no crash")
    }

    // MARK: - purge state (the intent record that makes the retry possible)

    /// A freshly-recorded id is purge-UNCONFIRMED, so the reconciler owes it a retry. This is the property
    /// that turns the tombstone from a completion receipt into an intent record.
    func test_record_startsPurgeUnconfirmed() {
        let store = DeletionTombstone(fileURL: tempURL())
        let id = UUID()
        store.record(id)
        XCTAssertEqual(store.state(of: id), .pendingPurge, "a new tombstone owes a server purge")
        XCTAssertEqual(store.pendingPurgeIDs(), [id], "and shows up as reconciler work")
    }

    /// Confirming a purge must NOT weaken the resurrection guard. `contains` stays true in both states —
    /// only `remove` (driven by the server's own roster) prunes. Getting this wrong would let a heal
    /// resurrect a person in the window between a successful purge and the server roster reflecting it.
    func test_markPurgeConfirmed_dropsFromPending_butKeepsTheGuard() {
        let store = DeletionTombstone(fileURL: tempURL())
        let id = UUID()
        store.record(id)
        store.markPurgeConfirmed(id)
        XCTAssertEqual(store.state(of: id), .purgeConfirmed)
        XCTAssertTrue(store.pendingPurgeIDs().isEmpty, "a confirmed purge is no longer retried")
        XCTAssertTrue(store.contains(id), "but the heal guard still holds until the server roster agrees")
        XCTAssertEqual(store.all(), [id], "and the entry is still on file")
    }

    /// State is persisted, not just held in memory: a relaunch must not re-run a purge it already
    /// confirmed, nor forget one it did not.
    func test_purgeState_survivesAcrossInstances() {
        let url = tempURL()
        let confirmed = UUID()
        let stillOwed = UUID()
        let first = DeletionTombstone(fileURL: url)
        first.record(confirmed)
        first.record(stillOwed)
        first.markPurgeConfirmed(confirmed)

        let reopened = DeletionTombstone(fileURL: url)
        XCTAssertEqual(reopened.state(of: confirmed), .purgeConfirmed, "a confirmed purge stays confirmed")
        XCTAssertEqual(reopened.pendingPurgeIDs(), [stillOwed],
                       "and an unconfirmed one is still owed a retry after a relaunch")
    }

    /// `markPurgeConfirmed` reports on an intent already on file; it never invents one. Otherwise a stray
    /// confirm could mint a tombstone that silently blocks a legitimate reinstall heal.
    func test_markPurgeConfirmed_unknownID_isNoOp() {
        let store = DeletionTombstone(fileURL: tempURL())
        store.markPurgeConfirmed(UUID())
        XCTAssertTrue(store.all().isEmpty, "confirming an id we never tombstoned records nothing")
    }

    /// Re-deleting an id whose purge was previously confirmed RE-ARMS the retry: the old confirmation no
    /// longer describes the server, because the person is evidently back.
    func test_record_afterConfirm_reArmsTheRetry() {
        let store = DeletionTombstone(fileURL: tempURL())
        let id = UUID()
        store.record(id)
        store.markPurgeConfirmed(id)
        store.record(id)
        XCTAssertEqual(store.state(of: id), .pendingPurge, "a second delete owes a fresh purge")
    }

    /// `remove` prunes regardless of state — it is driven by the server no longer listing the person,
    /// which is stronger evidence than our own RPC's return value.
    func test_remove_prunesAnUnconfirmedEntryToo() {
        let store = DeletionTombstone(fileURL: tempURL())
        let id = UUID()
        store.record(id)
        store.remove(id)
        XCTAssertFalse(store.contains(id))
        XCTAssertTrue(store.pendingPurgeIDs().isEmpty, "and it stops being reconciler work")
    }

    // MARK: - the legacy on-disk format (existing installs)

    /// THE MIGRATION TEST — the one that protects every device already in the field.
    ///
    /// Installs that predate purge state hold the ORIGINAL bare `[UUID]` JSON array. Decoding must accept
    /// that shape. A decode that threw on it would treat the file as unreadable and start EMPTY, silently
    /// wiping the resurrection guard on every existing install — worse than the missing-retry bug this
    /// change fixes. Every legacy id reads as purge-UNCONFIRMED, because a legacy entry carries no evidence
    /// its purge ever landed and re-running an idempotent RPC is the cheap direction to be wrong in.
    func test_legacyBareArrayFile_isReadable_andMigratesForwardAsUnconfirmed() throws {
        let url = tempURL()
        let ada = UUID()
        let bob = UUID()
        // Byte-for-byte the shape the shipped version wrote: `JSONEncoder().encode(Array(ids))`.
        try JSONEncoder().encode([ada, bob]).write(to: url)

        let store = DeletionTombstone(fileURL: url)
        XCTAssertEqual(store.all(), [ada, bob], "a legacy file is READ, not discarded")
        XCTAssertTrue(store.contains(ada), "the resurrection guard still holds over a legacy file")
        XCTAssertEqual(store.pendingPurgeIDs(), [ada, bob],
                       "every legacy id is treated as purge-unconfirmed — we cannot know its purge landed")
        XCTAssertEqual(store.state(of: ada), .pendingPurge)
    }

    /// A legacy file rewritten by any mutation must carry its migrated ids forward into the new format —
    /// the migration cannot be a read-time illusion that the first write throws away.
    func test_legacyFile_migratedIDsSurviveTheFirstRewrite() throws {
        let url = tempURL()
        let legacy = UUID()
        try JSONEncoder().encode([legacy]).write(to: url)

        let store = DeletionTombstone(fileURL: url)
        let fresh = UUID()
        store.record(fresh)                       // triggers a save in the CURRENT format

        let reopened = DeletionTombstone(fileURL: url)
        XCTAssertEqual(reopened.all(), [legacy, fresh],
                       "the migrated legacy id is written into the new-format file, not dropped")
        XCTAssertEqual(reopened.pendingPurgeIDs(), [legacy, fresh],
                       "and both are still owed a server purge")
    }

    /// An EMPTY legacy file is a legitimately-empty tombstone, not a corrupt one — it must not log or
    /// behave as a failure.
    func test_legacyEmptyArrayFile_isEmpty() throws {
        let url = tempURL()
        try JSONEncoder().encode([UUID]()).write(to: url)
        let store = DeletionTombstone(fileURL: url)
        XCTAssertTrue(store.all().isEmpty)
        XCTAssertTrue(store.pendingPurgeIDs().isEmpty)
    }
}
