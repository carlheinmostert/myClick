import XCTest
import UIKit
@testable import MyClick

/// Slice 0 (Stream grid rebuild) regression tests for the `UICollectionView`-backed feed.
///
/// We exercise the two pure, load-bearing pieces of `StreamGridView.Coordinator` away from the device:
///   - the SNAPSHOT built from `model.visible` (single feed section, items == the visible blob ids, in order);
///   - the IndexPath ⇄ BlobID mapping the `willDisplay`/prefetch hooks depend on.
/// Plus the dev FLAG's persistence + the model mirror seeding (default ON — the wave's behaviour).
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
        // Deterministic zoom too — a prior sim run can leave a coarse persisted level, which the model seeds
        // its scale from at init. Reset to the Feed floor so the guard test starts on a known rung.
        AppSettings.storeStreamZoom(.feed)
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

    /// A coordinator with CAPTURING peek/Focus closures so the routing tests can assert which verb a tap routed
    /// to. The closures append the routed id onto the two boxes the test reads.
    private func makeRoutingCoordinator(_ model: StreamViewModel)
        -> (StreamGridView.Coordinator, peeked: Box, focused: Box) {
        let peeked = Box()
        let focused = Box()
        let coordinator = StreamGridView.Coordinator(
            model: model,
            onPeek: { peeked.ids.append($0) },
            onFocus: { focused.ids.append($0) })
        let cv = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 800),
                                  collectionViewLayout: UICollectionViewFlowLayout())
        coordinator.makeDataSource(for: cv)
        coordinator.apply(model.visible, animatingDifferences: false)
        return (coordinator, peeked, focused)
    }

    /// A tiny reference box so a value-typed closure capture can record routed ids the test reads back.
    private final class Box { var ids: [BlobID] = [] }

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

    // MARK: Snapshot apply guard — pure churn skips, real change applies

    /// THE FIX under test: `updateUIView` re-runs on EVERY `@Published` mutation of the `@ObservedObject` model,
    /// but `rebuildSnapshot` must only COMMIT a diffable `apply` when the section + item identity actually moved.
    /// A pure background churn — a selection flip (standing in for the decrypt-landing / viewTime-tick / status
    /// family, all of which likewise never touch `visible` / `clusters()` / `isFeedLevel`) — leaves the
    /// fingerprint unchanged, so NO re-apply. A real change — a retract (item set shrinks) or a rung crossing
    /// (feed section ⇄ bucket sections) — shifts the fingerprint and DOES re-apply.
    func test_rebuildSnapshot_pureChurnDoesNotReapply_realChangeDoes() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-60))
        let c = entry(UUID(), click: click, at: now.addingTimeInterval(-120))
        let api = CountingFakeRelay(entries: [a, b, c])
        let model = StreamViewModel(api: api, readState: ReadStateStore())
        await model.load()
        // Force the Feed floor explicitly so the test never depends on the persisted-zoom seed.
        model.setZoom(.feed)
        XCTAssertTrue(model.isFeedLevel, "test starts at the Feed floor")

        let (coordinator, _) = makeCoordinator(model)

        // First production-path build seeds the fingerprint + commits one apply.
        coordinator.rebuildSnapshot(animatingDifferences: false)
        XCTAssertEqual(coordinator.appliedCount, 1, "the first rebuild applies (fingerprint was nil)")
        let feedItems = coordinator.currentItems()
        XCTAssertEqual(feedItems.count, 3, "feed-level snapshot carries all three visible ids")

        // PURE CHURN — a single-selection flip then a multi-selection set change. Neither touches the
        // item/section set, so each `rebuildSnapshot` (as `updateUIView` would re-fire on the `@Published`
        // change) must SKIP the apply. The cell bodies re-render the lit border reactively; the snapshot stands.
        model.selectedID = b.id
        coordinator.rebuildSnapshot(animatingDifferences: true)
        model.selectMode = true
        model.selection = [a.id, c.id]
        coordinator.rebuildSnapshot(animatingDifferences: true)
        model.selectedID = nil
        coordinator.rebuildSnapshot(animatingDifferences: true)
        XCTAssertEqual(coordinator.appliedCount, 1,
                       "pure selection churn must NOT re-apply the snapshot (identity unchanged)")
        XCTAssertEqual(coordinator.currentItems(), feedItems, "the applied item set is untouched by churn")

        // REAL CHANGE 1 — a retract. `reload()` yields a smaller `visible`, so the item set (the fingerprint)
        // moves and the rebuild MUST apply.
        try await api.retractStreamBlob(blobID: c.id, expectedVersion: 0)
        await model.reload()
        XCTAssertEqual(model.visible.count, 2, "the retracted photo left the feed")
        coordinator.rebuildSnapshot(animatingDifferences: true)
        XCTAssertEqual(coordinator.appliedCount, 2, "a retract (item set shrank) re-applies the snapshot")
        XCTAssertEqual(coordinator.currentItems(), model.visible.map { $0.id })

        // REAL CHANGE 2 — a rung crossing. Stepping off the Feed floor re-grains the single `.feed` section into
        // `.bucket` sections (a different Section set), so the fingerprint moves and the rebuild MUST apply.
        XCTAssertTrue(model.isFeedLevel, "still at the Feed floor before the step")
        model.stepZoom(inward: false)   // outward one rung — leaves the Feed floor
        XCTAssertFalse(model.isFeedLevel, "stepped off the Feed floor into bucket sections")
        coordinator.rebuildSnapshot(animatingDifferences: true)
        XCTAssertEqual(coordinator.appliedCount, 3, "a rung crossing (feed -> buckets) re-applies the snapshot")
        XCTAssertGreaterThanOrEqual(coordinator.currentSections().count, 1,
                                    "the zoomed snapshot is built from bucket sections")
    }

    /// THE STALE-SHAPE FIX (device repro: portrait selfies rendering tall among square thumbs at a bucket zoom).
    /// A feed<->grid crossing moves the SAME blob ids between the `.feed` section and `.bucket` sections, which
    /// diffable treats as a MOVE — the cell is REUSED, so its `UIHostingConfiguration` (built for the OLD zone's
    /// `isFeed` shape) is NOT rebuilt by the cell registration unless we explicitly reconfigure it. On a real
    /// zone crossing `rebuildSnapshot` schedules a reconfigure of every snapshot id (`lastReconfiguredCount`
    /// records the count synchronously), so each reused cell rebuilds its body at the new zone; a same-zone
    /// re-apply reconfigures nothing.
    func test_zoneFlip_reconfiguresCarriedCells_sameZoneDoesNot() async throws {
        let click = UUID()
        let now = Date()
        // Three photos far enough apart in time to land in DISTINCT minute buckets when zoomed (so feed -> grid is
        // a genuine re-grain), all carried across the crossing (a move, not an insert/delete).
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-300))
        let c = entry(UUID(), click: click, at: now.addingTimeInterval(-600))
        let api = CountingFakeRelay(entries: [a, b, c])
        let model = StreamViewModel(api: api, readState: ReadStateStore())
        await model.load()
        model.setZoom(.feed)
        XCTAssertTrue(model.isFeedLevel, "starts at the Feed floor")

        let (coordinator, _) = makeCoordinator(model)

        // First build (feed). The first apply has no PRIOR zone, so nothing is reconfigured.
        coordinator.rebuildSnapshot(animatingDifferences: false)
        XCTAssertEqual(coordinator.lastReconfiguredCount, 0, "the first build has no prior zone to flip from")

        // FEED -> GRID crossing: the same three ids move from the `.feed` section into `.bucket` sections (a move).
        // Every carried-over id must be reconfigured so its reused cell rebuilds the body at the grid (square)
        // shape — the bug was these cells keeping the feed 4:3 body and overflowing.
        model.stepZoom(inward: false)
        XCTAssertFalse(model.isFeedLevel, "stepped off the Feed floor into the grid zone")
        coordinator.rebuildSnapshot(animatingDifferences: false)
        XCTAssertEqual(coordinator.lastReconfiguredCount, 3,
                       "a feed -> grid crossing reconfigures every carried-over cell (so it re-renders square)")

        // GRID -> FEED crossing: the same ids move back into the single `.feed` section — reconfigure them all
        // again so the reused thumbs rebuild as the 4:3 feed body.
        model.setZoom(.feed)
        XCTAssertTrue(model.isFeedLevel, "stepped back to the Feed floor")
        coordinator.rebuildSnapshot(animatingDifferences: false)
        XCTAssertEqual(coordinator.lastReconfiguredCount, 3,
                       "a grid -> feed crossing reconfigures every carried-over cell back to the feed shape")

        // A NON-zone-flip re-apply (a retract at the SAME zone) must reconfigure NOTHING — reconfiguration is only
        // the zone-shape correction, not a per-apply cost.
        try await api.retractStreamBlob(blobID: c.id, expectedVersion: 0)
        await model.reload()
        coordinator.rebuildSnapshot(animatingDifferences: false)
        XCTAssertEqual(coordinator.lastReconfiguredCount, 0,
                       "a same-zone re-apply (a retract) reconfigures nothing — zone unchanged")
    }

    /// THE STALE-BEANS FIX (device repro: HUD hidden=1 but metadata capsules still painted on grid photos).
    /// `streamBeansHidden` flipping must re-apply the snapshot with NEW diffable item ids (`Item.beansHidden`)
    /// and pass `beansHidden` as an EXPLICIT stored value at config time — the same pattern as `isFeed`.
    /// `reconfigureItems` / `reloadItems` alone (builds 1173 / 1179 / #589) re-ran registration but
    /// `UIHostingConfiguration` kept stale capsule subtrees on device (build 1181).
    func test_beansHiddenFlip_reconfiguresAllCells_sameHiddenDoesNot() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-50))
        let c = entry(UUID(), click: click, at: now.addingTimeInterval(-100))
        let model = await loadedModel([a, b, c])
        model.setZoom(.feed)
        let (coordinator, cv) = makeCoordinator(model)
        coordinator.attach(collectionView: cv)

        coordinator.rebuildSnapshot(animatingDifferences: false)
        XCTAssertEqual(coordinator.currentItems().count, 3)
        XCTAssertEqual(coordinator.lastBeansHiddenReconfiguredCount, 0,
                       "the first build has no prior beans-hidden state to flip from")

        // Spine expand -> streamBeansHidden true. The post-snapshot refresh path re-applies every item id.
        model.publishTimelineSpineRingNavState(shows: true, expanded: true)
        XCTAssertTrue(model.streamBeansHidden)
        coordinator.refreshVisibleCellsIfBeansHiddenChanged()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(coordinator.lastBeansHiddenReconfiguredCount, 3,
                       "a hide flip re-applies every snapshot item (so capsules unmount in place)")

        // Collapse -> show again. A second flip re-applies all items back.
        model.publishTimelineSpineRingNavState(shows: true, expanded: false)
        XCTAssertFalse(model.streamBeansHidden)
        coordinator.refreshVisibleCellsIfBeansHiddenChanged()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(coordinator.lastBeansHiddenReconfiguredCount, 3,
                       "a show flip re-applies every snapshot item back")

        // Idempotent: calling refresh again at the SAME hidden state re-applies NOTHING.
        coordinator.refreshVisibleCellsIfBeansHiddenChanged()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(coordinator.lastBeansHiddenReconfiguredCount, 3,
                       "a same-hidden `update` tick is a no-op — hidden unchanged")
    }

    /// Snapshot item ids must carry the beans-hidden epoch so diffable deletes + inserts fresh cells (device repro
    /// proxy — UIHostingConfiguration accessibility is not materialised in unit tests without a live render pass).
    func test_beansHiddenFlip_reappliesSnapshotWithNewItemIdentifiers() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-50))
        let model = await loadedModel([a, b])
        model.setZoom(.feed)
        let (coordinator, cv) = makeGridLayoutCoordinator(model)
        coordinator.rebuildSnapshot(animatingDifferences: false)
        try await Task.sleep(nanoseconds: 50_000_000)

        let visibleIDs = Set(model.visible.map(\.id))
        let before = coordinator.currentDiffableItems()
        XCTAssertEqual(before.count, 2)
        XCTAssertTrue(before.allSatisfy { !$0.beansHidden && visibleIDs.contains($0.blobID) },
                       "precondition: snapshot items start at beansHidden=false")

        model.publishTimelineSpineRingNavState(shows: true, expanded: true)
        coordinator.refreshVisibleCellsIfBeansHiddenChanged()
        try await Task.sleep(nanoseconds: 100_000_000)

        let afterHide = coordinator.currentDiffableItems()
        XCTAssertEqual(afterHide.count, 2)
        XCTAssertTrue(afterHide.allSatisfy { $0.beansHidden && visibleIDs.contains($0.blobID) },
                      "spine expand must re-apply snapshot items at beansHidden=true")
        XCTAssertNotEqual(Set(before), Set(afterHide),
                          "beans flip must change diffable item identifiers (delete + insert), not reuse cells")

        model.publishTimelineSpineRingNavState(shows: true, expanded: false)
        coordinator.refreshVisibleCellsIfBeansHiddenChanged()
        try await Task.sleep(nanoseconds: 100_000_000)

        let afterShow = coordinator.currentDiffableItems()
        XCTAssertTrue(afterShow.allSatisfy { !$0.beansHidden },
                      "spine collapse must re-apply snapshot items at beansHidden=false")
        withExtendedLifetime(cv) {}
    }

    // MARK: Tap routing — single tap = peek, double-tap = Focus, both gated on select mode

    /// The CORE routing contract (peek/Focus re-host): with SELECT OFF a single tap on a cell PEEKS that photo
    /// (raises the existing overlay via `onPeek`) and does NOT Focus, while a double-tap falls into Focus on that
    /// photo via `onFocus`. The two are independent verbs over the same id.
    func test_singleTapPeeks_doubleTapFocuses_selectOff() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-30))
        let model = await loadedModel([a, b])
        model.setSelectMode(false)
        let (coordinator, peeked, focused) = makeRoutingCoordinator(model)

        // SINGLE TAP on `a` -> PEEK a, no Focus.
        coordinator.routeSingleTap(a.id)
        XCTAssertEqual(peeked.ids, [a.id], "a single tap (select off) peeks the tapped photo")
        XCTAssertTrue(focused.ids.isEmpty, "a single tap does NOT Focus")

        // DOUBLE-TAP on `b` -> FOCUS b, no extra peek.
        coordinator.routeDoubleTap(b.id)
        XCTAssertEqual(focused.ids, [b.id], "a double-tap (select off) falls into Focus on the tapped photo")
        XCTAssertEqual(peeked.ids, [a.id], "the double-tap added no peek")
    }

    /// THE SELECT-MODE GATE on peek/Focus: with SELECT ON a single tap now TOGGLES selection (NOT peek), and a
    /// double-tap must NOT open Focus (locked UX — a tap there only ever drives the multi-selection). Neither verb
    /// leaks into peek/Focus.
    func test_selectModeOn_singleTapSelects_doubleTapDoesNotFocus() async throws {
        let click = UUID()
        let a = entry(UUID(), click: click, at: Date())
        let model = await loadedModel([a])
        model.setSelectMode(true)
        let (coordinator, peeked, focused) = makeRoutingCoordinator(model)

        coordinator.routeSingleTap(a.id)
        XCTAssertTrue(model.isSelected(a.id), "select mode ON: a single tap toggles selection")
        XCTAssertTrue(peeked.ids.isEmpty, "select mode ON: a single tap must NOT peek")
        coordinator.routeDoubleTap(a.id)
        XCTAssertTrue(focused.ids.isEmpty, "select mode ON: a double-tap must NOT open Focus (locked UX)")
    }

    /// SELECT MODE re-host: with SELECT ON a single tap on a cell TOGGLES that photo's membership in the
    /// multi-selection (`model.toggleSelection`) and does NOT peek — the lit border + checkmark (driven off
    /// `model.isSelected`) flip reactively. A second tap on the same cell toggles it back off. No peek/Focus fires.
    func test_selectModeOn_singleTap_togglesSelection_noPeek() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-30))
        let model = await loadedModel([a, b])
        model.setSelectMode(true)
        let (coordinator, peeked, focused) = makeRoutingCoordinator(model)

        // First tap on `a` SELECTS it (toggles into the set), no peek.
        coordinator.routeSingleTap(a.id)
        XCTAssertTrue(model.isSelected(a.id), "select ON: a single tap selects the tapped photo")
        XCTAssertTrue(peeked.ids.isEmpty, "select ON: a single tap does NOT peek")
        XCTAssertTrue(focused.ids.isEmpty, "select ON: a single tap does NOT Focus")

        // Tap a SECOND cell -> it joins the selection too.
        coordinator.routeSingleTap(b.id)
        XCTAssertEqual(model.selection, [a.id, b.id], "each select-ON tap toggles that cell into the set")

        // Tap `a` AGAIN -> it toggles back OFF (still no peek).
        coordinator.routeSingleTap(a.id)
        XCTAssertFalse(model.isSelected(a.id), "a second tap on a selected cell toggles it back off")
        XCTAssertEqual(model.selection, [b.id])
        XCTAssertTrue(peeked.ids.isEmpty, "no select-ON tap ever peeks")
    }

    // MARK: Drag-to-paint — the start cell sets the sweep polarity

    /// THE PAINT START-CELL POLARITY (drag-to-select re-host): the cell the drag BEGINS on sets the whole sweep's
    /// mode via `model.paintMode(startedOn:)` — begin on an UNSELECTED cell ⇒ `.selecting`, on an already-SELECTED
    /// cell ⇒ `.deselecting`. The coordinator's `paintStartMode` is the thin pass the live pan calls, so the SIM
    /// verifies WHICH polarity a sweep takes from its start cell.
    func test_paintStartCell_polarity_selectingVsDeselecting() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-30))
        let model = await loadedModel([a, b])
        model.setSelectMode(true)
        let (coordinator, _, _) = makeRoutingCoordinator(model)

        // Begin on UNSELECTED `a` -> the sweep SELECTS.
        XCTAssertEqual(coordinator.paintStartMode(a.id), .selecting,
                       "a sweep that begins on an unselected cell SELECTS")

        // Now select `b`; a sweep begun on it DESELECTS.
        model.toggleSelection(b.id)
        XCTAssertEqual(coordinator.paintStartMode(b.id), .deselecting,
                       "a sweep that begins on an already-selected cell DESELECTS")

        // Apply the selecting sweep's polarity across both cells -> both land selected (idempotent per cell).
        let mode = coordinator.paintStartMode(a.id)
        model.applyPaint(to: a.id, mode: mode)
        model.applyPaint(to: b.id, mode: mode)
        XCTAssertEqual(model.selection, [a.id, b.id], "the selecting sweep adds every crossed cell")
    }

    // MARK: Batch download — the leak-boundary arm-confirm gates the develop

    /// THE LEAK BOUNDARY (develop is irreversible): the toolbar's batch Download must ARM-CONFIRM before
    /// `model.batchDownloadSelected()` develops. The pill routes the tile through `ActionGate.tap` keyed by
    /// `streamBatchDownloadID`, sharing the one-arm state: the FIRST tap ARMS (no develop), the SECOND tap on the
    /// armed tile FIRES. No single tap may mass-develop. This pins that two-tap contract on the shared gate the
    /// batch tile drives `model.batchDownloadSelected()` through.
    func test_batchDownload_requiresArmConfirm_beforeDevelop() {
        // First tap on the idle (enabled) batch tile -> ARM only, never fire (no develop yet).
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: true), .arm,
                       "the first tap on the batch Download tile ARMS — it does NOT develop")
        // Second tap on the now-armed tile -> FIRE (the develop runs here, behind the confirm).
        XCTAssertEqual(ActionGate.tap(isArmed: true, isEnabled: true), .fire,
                       "a second tap on the armed tile fires the batch develop (the confirmed leak boundary)")
        // A disabled tile (no photos picked) is inert — no arm, no develop.
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: false), .ignore,
                       "an empty selection leaves the batch tile inert — no develop path without a pick + confirm")
    }

    // MARK: Pinch gate — spread past the Feed floor crosses into Focus

    /// THE GATE routing (pinch-to-Focus re-host). A spread (`factor > 1`) that has REACHED the Feed floor crosses
    /// into Focus ONLY when the gesture BEGAN on the floor (`.boundary`); a spread that began up-stream (`.browse`)
    /// CLAMPS at the floor instead. Select mode forces the `.stream` ramp (never a crossing). This drives the pure
    /// `routePinch` the live recognizer calls, so the SIM verifies WHICH branch a spread-past-floor takes.
    func test_pinchGate_spreadPastFloor_crossesToFocus_onlyFromBoundary() async throws {
        let click = UUID()
        let model = await loadedModel([entry(UUID(), click: click, at: Date())])
        model.setSelectMode(false)
        let (coordinator, _, _) = makeRoutingCoordinator(model)

        // A spread at the floor that BEGAN on the floor -> ENTER Focus (crosses the gate).
        XCTAssertEqual(
            coordinator.routePinch(factor: 1.2, isAtFeedFloor: true, startZone: .boundary),
            .enterFocus, "a spread that began ON the Feed floor crosses into Focus")

        // A spread at the floor that began UP-STREAM -> CLAMP at the floor (the hard stop, confined to browse).
        XCTAssertEqual(
            coordinator.routePinch(factor: 1.2, isAtFeedFloor: true, startZone: .browse),
            .clampAtFeedFloor, "a spread confined to browse clamps at the floor, never enters Focus")

        // A spread that has NOT yet reached the floor is a plain stream zoom (still collapsing buckets).
        XCTAssertEqual(
            coordinator.routePinch(factor: 1.2, isAtFeedFloor: false, startZone: .boundary),
            .stream, "a spread above the floor keeps driving the bucket zoom")

        // SELECT MODE forces `.stream` even on a boundary spread past the floor — the locked column ramp never
        // crosses into Focus.
        model.setSelectMode(true)
        XCTAssertEqual(
            coordinator.routePinch(factor: 1.2, isAtFeedFloor: true, startZone: .boundary),
            .stream, "select mode keeps the ramp and never crosses into Focus")
    }

    // MARK: Truly-continuous zoom — the grid column count is a continuous function of the size axis

    /// A coordinator backed by the REAL `StreamGridLayout` at a known width — the geometry the column-count +
    /// animated-reflow logic reads. The Slice 0/1 routing tests use a flow layout (the layout is irrelevant
    /// there); the column-transition logic needs the real layout + a real width.
    private func makeGridLayoutCoordinator(_ model: StreamViewModel, width: CGFloat = 390)
        -> (StreamGridView.Coordinator, UICollectionView) {
        let coordinator = StreamGridView.Coordinator(model: model, onPeek: { _ in }, onFocus: { _ in })
        let cv = UICollectionView(frame: CGRect(x: 0, y: 0, width: width, height: 800),
                                  collectionViewLayout: StreamGridLayout())
        coordinator.attach(collectionView: cv)
        coordinator.makeDataSource(for: cv)
        return (coordinator, cv)
    }

    /// The grid column count is a CONTINUOUS function of the size axis (`visibleRungPosition`), not a discrete
    /// per-rung constant — and it CROSSES integer boundaries as the position sweeps (3-across → 4-across …). Those
    /// crossings are exactly what the animated reflow glides over; this proves they exist and are read off the
    /// continuous position, so the truly-continuous zoom still re-flows columns (just smoothly now). At the Feed
    /// floor it is 1 (one big photo per row).
    func test_currentColumnCount_isContinuous_andCrossesBoundaries_overTheSizeAxis() async {
        let click = UUID()
        let model = await loadedModel((0..<24).map { _ in entry(UUID(), click: click, at: Date()) })
        // Hold the collection view STRONGLY for the whole test — the coordinator's `collectionView` is weak, so a
        // discarded cv would deallocate and `currentColumnCount` would read a nil view (always 1 column).
        let (coordinator, cv) = makeGridLayoutCoordinator(model)

        // Feed floor ⇒ one big photo per row.
        model.setRung(0)
        XCTAssertTrue(model.isFeedLevel)
        XCTAssertEqual(coordinator.currentColumnCount(), 1, "the feed floor is 1-up")

        // Sweep the CONTINUOUS size axis from the finest grid position to the coarsest and collect the distinct
        // column counts seen. A truly-continuous zoom must pass through SEVERAL distinct counts (the cells shrink,
        // more fit per row) and end strictly wider than it began — proving the boundaries the reflow animates over.
        var counts: [Int] = []
        var pos: CGFloat = 1.0
        let coarsest = CGFloat(BucketLadder.count - 1)
        while pos <= coarsest {
            model.setScaleForSimRungPosition(pos)
            counts.append(coordinator.currentColumnCount())
            pos += 0.25
        }
        let distinct = Set(counts)
        XCTAssertGreaterThan(distinct.count, 2, "the column count crosses several boundaries across the size axis")
        XCTAssertGreaterThan(counts.last ?? 0, counts.first ?? 0,
                             "coarsening the size shrinks the cells so MORE columns fit (a wider grid)")
        // Monotone non-decreasing — the count never jumps backward as the cells shrink (a smooth ramp of crossings).
        for i in 1..<counts.count {
            XCTAssertGreaterThanOrEqual(counts[i], counts[i - 1],
                                        "column count is monotone non-decreasing as the size coarsens")
        }
        withExtendedLifetime(cv) {}   // keep the cv alive through the whole sweep above
    }

    // MARK: Dev flag — default ON, persists, model mirror seeds from it

    func test_devFlag_defaultsOn() {
        // A fresh key (absent) reads true — the new UICollectionView grid is the default (the wave's stock
        // behaviour after the flip); the legacy eager grid is kept only as a one-flip fallback.
        let suite = UserDefaults(suiteName: "grid-flag-\(UUID().uuidString)")!
        XCTAssertTrue(AppSettings.storedStreamUseCollectionViewGrid(defaults: suite))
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

        // Leave the flag explicitly OFF so the global UserDefaults isn't left dirty for other tests (setUp
        // also re-establishes this before each test; this just avoids leaking the ON state out of this one).
        AppSettings.storeStreamUseCollectionViewGrid(false)
    }
}
