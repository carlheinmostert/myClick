import XCTest
import UIKit
@testable import MyClick

/// Slice 0 (Stream grid rebuild) regression tests for the `UICollectionView`-backed feed.
///
/// We exercise the two pure, load-bearing pieces of `StreamGridView.Coordinator` away from the device:
///   - the SNAPSHOT built from `model.visible` (single feed section, items == the visible blob ids, in order);
///   - the IndexPath ⇄ BlobID mapping the `willDisplay`/prefetch hooks depend on.
/// Plus the dev FLAG's persistence + the model mirror seeding (default OFF — the wave's behaviour).
///
/// These are render-path-only assertions: no protocol, no RPC, no Supabase. The model is built over the
/// in-test `CountingFakeRelay` (defined in `StreamViewModelCacheTests`).
@MainActor
final class StreamGridViewTests: XCTestCase {

    override func setUpWithError() throws {
        // Deterministic Stream filters regardless of any persisted UserDefaults from a prior sim run.
        AppSettings.storeStreamSide(.inbound)
        AppSettings.storeStreamHiddenClicks([])
        AppSettings.storeStreamHeartFilter(false)
        AppSettings.storeStreamUseCollectionViewGrid(false)
    }

    private func entry(_ id: BlobID, click: ClickID, at: Date) -> StreamEntry {
        StreamEntry(id: id, clickID: click, side: .inbound, uploadedAt: at,
                    expiresAt: at.addingTimeInterval(3600), faceCount: 1, renderSeed: 1)
    }

    /// A model whose `visible` is the three given entries, loaded through the real `load()` path.
    private func loadedModel(_ entries: [StreamEntry]) async -> StreamViewModel {
        let api = CountingFakeRelay(entries: entries)
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        return vm
    }

    private func makeCoordinator(_ model: StreamViewModel) -> (StreamGridView.Coordinator, UICollectionView) {
        let coordinator = StreamGridView.Coordinator(model: model, onPeek: { _ in }, onFocus: { _ in })
        let cv = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 800),
                                  collectionViewLayout: UICollectionViewFlowLayout())
        coordinator.makeDataSource(for: cv)
        return (coordinator, cv)
    }

    // MARK: Snapshot built from model.visible

    func test_snapshot_itemsMatchVisibleOrder() async throws {
        // Three inbound photos, NEWEST first is what `visible` sorts to (uploadedAt descending).
        let click = UUID()
        let now = Date()
        let oldest = entry(UUID(), click: click, at: now.addingTimeInterval(-200))
        let middle = entry(UUID(), click: click, at: now.addingTimeInterval(-100))
        let newest = entry(UUID(), click: click, at: now)
        let model = await loadedModel([oldest, middle, newest])

        // `visible` is newest-first; the snapshot must carry exactly those ids in that order.
        let expected = model.visible.map { $0.id }
        XCTAssertEqual(expected, [newest.id, middle.id, oldest.id], "visible is sorted newest-first")

        let (coordinator, _) = makeCoordinator(model)
        coordinator.apply(model.visible, animatingDifferences: false)

        XCTAssertEqual(coordinator.currentItems(), expected,
                       "the applied snapshot's feed items must equal model.visible's ids in order")
    }

    func test_snapshot_reapply_reflectsRemoval() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-50))
        let model = await loadedModel([a, b])
        let (coordinator, _) = makeCoordinator(model)

        coordinator.apply(model.visible, animatingDifferences: false)
        XCTAssertEqual(coordinator.currentItems().count, 2)

        // Re-apply a SHRUNK set (as a retract/expiry would yield a smaller model.visible). Diffable removes the
        // dropped id; the snapshot tracks the new ordering with no manual bookkeeping.
        let shrunk = Array(model.visible.prefix(1))
        coordinator.apply(shrunk, animatingDifferences: false)
        XCTAssertEqual(coordinator.currentItems(), shrunk.map { $0.id })
    }

    // MARK: IndexPath <-> BlobID mapping

    func test_indexPathMapping_roundTrips() async throws {
        let click = UUID()
        let now = Date()
        let entries = (0..<3).map { entry(UUID(), click: click, at: now.addingTimeInterval(Double(-$0 * 10))) }
        let model = await loadedModel(entries)
        let (coordinator, _) = makeCoordinator(model)
        coordinator.apply(model.visible, animatingDifferences: false)

        let items = coordinator.currentItems()
        XCTAssertEqual(items.count, 3)
        for (i, id) in items.enumerated() {
            XCTAssertEqual(coordinator.blobID(at: IndexPath(item: i, section: 0)), id,
                           "blobID(at:) must invert the snapshot ordering at index \(i)")
        }
    }

    func test_indexPathMapping_outOfRange_isNil() async throws {
        let click = UUID()
        let model = await loadedModel([entry(UUID(), click: click, at: Date())])
        let (coordinator, _) = makeCoordinator(model)
        coordinator.apply(model.visible, animatingDifferences: false)

        // Past the end of the single-item feed → nil, never a crash (a stale callback after a shrink).
        XCTAssertNil(coordinator.blobID(at: IndexPath(item: 5, section: 0)))
        XCTAssertNil(coordinator.blobID(at: IndexPath(item: 1, section: 0)))
        XCTAssertNotNil(coordinator.blobID(at: IndexPath(item: 0, section: 0)))
    }

    // MARK: Dev flag — default OFF, persists, model mirror seeds from it

    func test_devFlag_defaultsOff() {
        // A fresh key reads false — the eager grid is the default (the wave's stock behaviour).
        let suite = UserDefaults(suiteName: "grid-flag-\(UUID().uuidString)")!
        XCTAssertFalse(AppSettings.storedStreamUseCollectionViewGrid(defaults: suite))
    }

    func test_devFlag_persistsAndModelMirrorSeeds() {
        // Default OFF → the model mirror seeds OFF.
        AppSettings.storeStreamUseCollectionViewGrid(false)
        let offModel = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        XCTAssertFalse(offModel.useCollectionViewGrid)

        // Flip ON → a fresh model seeds its mirror ON from the persisted flag.
        AppSettings.storeStreamUseCollectionViewGrid(true)
        XCTAssertTrue(AppSettings.storedStreamUseCollectionViewGrid())
        let onModel = StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
        XCTAssertTrue(onModel.useCollectionViewGrid)

        // Restore the default so the global UserDefaults isn't left dirty for other tests.
        AppSettings.storeStreamUseCollectionViewGrid(false)
    }
}
