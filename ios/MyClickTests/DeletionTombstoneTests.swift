import XCTest
@testable import MyClick

/// Tests for `DeletionTombstone` — the small, persisted record of deliberately-deleted person ids.
///
/// The tombstone is what tells the #473 reinstall-heal apart from a deliberate delete: a person on the
/// server but absent locally is normally REBUILT (a reinstall gap), but a tombstoned id is one the owner
/// chose to remove, so the heal must SKIP it until the server purge is confirmed. It therefore has to
/// SURVIVE launches (a relaunch before the purge RPC succeeds must not resurrect the person), which is the
/// core property these tests pin: a fresh instance over the same file still sees the recorded ids.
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
}
