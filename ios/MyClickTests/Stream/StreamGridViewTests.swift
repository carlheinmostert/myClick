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

    /// A coordinator wired the way `StreamView` wires it in production — `onFocus` is the real `enterPeek` verb,
    /// i.e. `model.peek`, the call that force-sets `selectedID` and raises the 1-up. The double-tap ORDERING tests
    /// need that real verb: a capturing stub records the routing but never opens a peek, so it could not exercise
    /// the guard that keeps tap-2 off an open 1-up.
    private func makePeekingCoordinator(_ model: StreamViewModel) -> StreamGridView.Coordinator {
        let coordinator = StreamGridView.Coordinator(model: model,
                                                     onPeek: { model.peek($0) },
                                                     onFocus: { model.peek($0) })
        let cv = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 800),
                                  collectionViewLayout: UICollectionViewFlowLayout())
        coordinator.makeDataSource(for: cv)
        coordinator.apply(model.visible, animatingDifferences: false)
        return coordinator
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

    // MARK: Snapshot apply guard — pure churn skips, real change applies

    /// THE FIX under test: `updateUIView` re-runs on EVERY `@Published` mutation of the `@ObservedObject` model,
    /// but `rebuildSnapshot` must only COMMIT a diffable `apply` when the section + item identity actually moved.
    /// A pure background churn — a selection flip (standing in for the decrypt-landing / viewTime-tick / status
    /// family, all of which likewise never touch `visible` / `isFeedLevel`) — leaves the fingerprint unchanged, so
    /// NO re-apply. Under the SINGLE CONTINUOUS SECTION model a rung crossing ALSO leaves the fingerprint
    /// unchanged (the grid is always ONE `.feed` section over the SAME visible ids — only the LAYOUT zone flips),
    /// so a pure zoom crossing must SKIP the apply too. Only a real ITEM change — a retract / arrival that shifts
    /// the visible set — moves the fingerprint and DOES re-apply, at ANY zoom.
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

        // NOT A REAL CHANGE — a rung crossing. Under the single continuous section the item + section identity is
        // IDENTICAL across a Feed<->zoomed crossing (only the LAYOUT zone flips, synced onto the layout separately),
        // so the fingerprint does NOT move and the rebuild MUST SKIP the apply. (The visible-cell reshape on the
        // crossing is `refreshVisibleCellShapesIfZoneChanged`'s job — a separate follow-up, not a snapshot apply.)
        XCTAssertTrue(model.isFeedLevel, "still at the Feed floor before the step")
        model.stepZoom(inward: false)   // outward one rung — leaves the Feed floor into the grid zone
        XCTAssertFalse(model.isFeedLevel, "stepped off the Feed floor into the grid zone")
        coordinator.rebuildSnapshot(animatingDifferences: true)
        XCTAssertEqual(coordinator.appliedCount, 2,
                       "a pure rung crossing does NOT re-apply — the single continuous `.feed` section is unchanged")
        XCTAssertEqual(coordinator.currentSections().count, 1,
                       "the grid is ONE continuous `.feed` section at every zoom (Feed floor AND zoomed)")
        XCTAssertEqual(coordinator.currentItems(), model.visible.map { $0.id },
                       "the item set is identical across the crossing — only the layout zone flipped")

        // REAL CHANGE 2 — a real item change WHILE ZOOMED still moves the fingerprint and re-applies. The
        // single-section model tracks item changes at EVERY zone; only the zoom crossing itself is a no-op.
        try await api.retractStreamBlob(blobID: b.id, expectedVersion: 0)
        await model.reload()
        XCTAssertEqual(model.visible.count, 1, "a second retract left one photo")
        coordinator.rebuildSnapshot(animatingDifferences: true)
        XCTAssertEqual(coordinator.appliedCount, 3,
                       "a real item change re-applies even while zoomed (fingerprint tracks items at any zone)")
        XCTAssertEqual(coordinator.currentItems(), model.visible.map { $0.id })
    }

    /// THE STALE-SHAPE FIX (device repro: portrait selfies rendering tall among square thumbs at a bucket zoom).
    /// The grid is now ONE continuous `.feed` section at every zoom, so a Feed<->grid crossing is NOT a section
    /// re-grain — the SAME cells are CARRIED across the crossing and keep their `UIHostingConfiguration` (built for
    /// the OLD zone's `isFeed` shape) until something reshapes them. That reshape moved out of `rebuildSnapshot`'s
    /// (now single-section-inert) zone-flip follow-up and into `refreshVisibleCellShapesIfZoneChanged()`, which
    /// reconfigures the on-screen cells IN PLACE the instant the Feed<->zoom zone flips (driven from `updateUIView`
    /// on every zoom tick) and does NOTHING within the same zone. This guards that latch: exactly one reshape per
    /// zone crossing, none within a zone — keeping the portrait-among-squares guarantee under the new mechanism.
    func test_zoneFlip_reconfiguresCarriedCells_sameZoneDoesNot() async throws {
        let click = UUID()
        let now = Date()
        // Three photos carried across every crossing (no insert/delete), so any reshape is purely the zone-shape
        // correction, never an item change.
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-300))
        let c = entry(UUID(), click: click, at: now.addingTimeInterval(-600))
        let api = CountingFakeRelay(entries: [a, b, c])
        let model = StreamViewModel(api: api, readState: ReadStateStore())
        await model.load()
        model.setZoom(.feed)
        XCTAssertTrue(model.isFeedLevel, "starts at the Feed floor")

        // Real `StreamGridLayout` + a held cv so the reshape's `layoutIfNeeded` / visible-cell reconfigure runs
        // against a live layout (the coordinator holds `collectionView` weakly).
        let (coordinator, cv) = makeGridLayoutCoordinator(model)
        coordinator.rebuildSnapshot(animatingDifferences: false)

        // First observation establishes the baseline zone (nil -> feed) and reshapes once.
        coordinator.refreshVisibleCellShapesIfZoneChanged()
        XCTAssertEqual(coordinator.zoneShapeReconfigureCount, 1,
                       "the first observation establishes the zone (nil -> feed) and reshapes once")

        // SAME zone (feed): a further tick reshapes NOTHING — the reshape is only the zone-shape correction.
        coordinator.refreshVisibleCellShapesIfZoneChanged()
        XCTAssertEqual(coordinator.zoneShapeReconfigureCount, 1, "a same-feed-zone tick reshapes nothing")

        // FEED -> GRID crossing: the carried-over on-screen cells must be reshaped to the grid (square) body — the
        // bug was these cells keeping the feed 4:3 shape and overflowing among the square thumbs.
        model.stepZoom(inward: false)
        XCTAssertFalse(model.isFeedLevel, "stepped off the Feed floor into the grid zone")
        coordinator.refreshVisibleCellShapesIfZoneChanged()
        XCTAssertEqual(coordinator.zoneShapeReconfigureCount, 2,
                       "a feed -> grid crossing reshapes the visible cells (so a portrait cell re-renders square)")

        // SAME zone (grid): still nothing — the reshape does not re-fire without a crossing.
        coordinator.refreshVisibleCellShapesIfZoneChanged()
        XCTAssertEqual(coordinator.zoneShapeReconfigureCount, 2, "a same-grid-zone tick reshapes nothing")

        // GRID -> FEED crossing: reshape the visible cells back to the 4:3 feed body.
        model.setZoom(.feed)
        XCTAssertTrue(model.isFeedLevel, "stepped back to the Feed floor")
        coordinator.refreshVisibleCellShapesIfZoneChanged()
        XCTAssertEqual(coordinator.zoneShapeReconfigureCount, 3,
                       "a grid -> feed crossing reshapes the visible cells back to the feed shape")

        // SAME zone (feed) again: no further reshape.
        coordinator.refreshVisibleCellShapesIfZoneChanged()
        XCTAssertEqual(coordinator.zoneShapeReconfigureCount, 3, "a same-feed-zone tick reshapes nothing")
        withExtendedLifetime(cv) {}   // keep the weakly-held cv alive through the whole sweep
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

    /// An END-DISPLAY IS NOT PROOF THE PHOTO LEFT THE SCREEN, and an autoplay slot must survive one that isn't. The
    /// beans-epoch re-apply above deletes + re-inserts every item at the SAME index path, so it fires an
    /// end-display for cells that are still on screen and never moved; parking those dropped the id from the target
    /// and the grace window released its player ~1.5 s later, MID-PLAYBACK — so a grid clip never survived long
    /// enough to reach the end of itself and loop (build 1847: 75 of 96 grace-fires had no preceding reuse). The
    /// decision is pure geometry against the laid-out frame, so pin BOTH directions: an on-screen cell keeps its
    /// slot, a genuinely scrolled-off one still parks (the thermal contract — "pause anything scrolled off-screen").
    func test_didEndDisplaying_keepsSlotForOnScreenCell_butParksAScrolledOffOne() async throws {
        let click = UUID()
        let now = Date()
        let entries = (0..<8).map { entry(UUID(), click: click, at: now.addingTimeInterval(-Double($0) * 10)) }
        let model = await loadedModel(entries)
        model.setZoom(.feed)
        let (coordinator, cv) = makeGridLayoutCoordinator(model)
        coordinator.autoplay.model = model
        coordinator.rebuildSnapshot(animatingDifferences: false)
        try await Task.sleep(nanoseconds: 50_000_000)
        cv.layoutIfNeeded()

        // The fixture: the top item sits in the viewport, the last is far below it. Assert the GEOMETRY the
        // decision reads before leaning on it, so a layout change surfaces here rather than as a silent pass.
        let onScreenPath = IndexPath(item: 0, section: 0)
        let offScreenPath = IndexPath(item: entries.count - 1, section: 0)
        let viewport = CGRect(origin: cv.contentOffset, size: cv.bounds.size)
        guard let onScreenID = coordinator.blobID(at: onScreenPath),
              let offScreenID = coordinator.blobID(at: offScreenPath),
              let onScreenFrame = cv.layoutAttributesForItem(at: onScreenPath)?.frame,
              let offScreenFrame = cv.layoutAttributesForItem(at: offScreenPath)?.frame else {
            return XCTFail("precondition: both items must be laid out and mapped to blob ids")
        }
        XCTAssertTrue(onScreenFrame.intersects(viewport), "precondition: item 0 is in the viewport")
        XCTAssertFalse(offScreenFrame.intersects(viewport), "precondition: the last item is below the viewport")

        // Seed BOTH as live slots (maxConcurrent is 2, so both resolve into the target).
        coordinator.autoplay.updateCandidates([.init(id: onScreenID, visibility: 1, isVideo: true),
                                               .init(id: offScreenID, visibility: 1, isVideo: true)],
                                              zoneActive: true)
        XCTAssertEqual(coordinator.autoplay.currentTarget, [onScreenID, offScreenID],
                       "precondition: both clips hold an autoplay slot (Reduce Motion must be OFF on the sim)")

        // THE BUG: an end-display for a cell that never left the screen (the beans re-apply's delete + re-insert at
        // the same index path) must NOT park it.
        coordinator.collectionView(cv, didEndDisplaying: UICollectionViewCell(), forItemAt: onScreenPath)
        XCTAssertTrue(coordinator.autoplay.currentTarget.contains(onScreenID),
                      "an end-display for a still-on-screen cell must keep its slot — parking it grace-releases the "
                      + "player mid-playback, which is why grid clips never looped")

        // THE CONTRACT IT MUST NOT COST US: a genuinely scrolled-off cell still parks.
        coordinator.collectionView(cv, didEndDisplaying: UICollectionViewCell(), forItemAt: offScreenPath)
        XCTAssertFalse(coordinator.autoplay.currentTarget.contains(offScreenID),
                       "a cell scrolled off the viewport still drops its slot")
        XCTAssertTrue(coordinator.autoplay.currentTarget.contains(onScreenID),
                      "parking the off-screen cell left the on-screen slot alone")
        withExtendedLifetime(cv) {}
    }

    // MARK: Tap routing — single tap = select, double-tap = select AND open, both gated on select mode

    /// The CORE routing contract: with SELECT OFF a single tap on a cell TOGGLES that photo's single selection and
    /// NEVER opens it — the ONLY verb that opens a photo is the double tap, through `onFocus`. The lit border is
    /// "last TAPPED", not "last opened". (That the double tap also SELECTS what it opens is `peek`'s force-set, so
    /// it is pinned by the two ordering tests below, which run the real verb rather than a capturing stub.)
    func test_singleTapSelects_doubleTapRoutesToFocus_selectOff() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-30))
        let model = await loadedModel([a, b])
        model.setSelectMode(false)
        let (coordinator, peeked, focused) = makeRoutingCoordinator(model)

        // SINGLE TAP on `a` -> SELECT a. It must NOT open: no Focus, no peek, no 1-up.
        coordinator.routeSingleTap(a.id)
        XCTAssertEqual(model.selectedID, a.id, "a single tap (select off) selects the tapped photo")
        XCTAssertTrue(focused.ids.isEmpty, "a single tap does NOT Focus")
        XCTAssertTrue(peeked.ids.isEmpty, "a single tap does NOT peek")
        XCTAssertNil(model.peekedID, "a single tap NEVER raises the 1-up")

        // DOUBLE-TAP on `b` -> the Focus verb, and only that verb.
        coordinator.routeDoubleTap(b.id)
        XCTAssertEqual(focused.ids, [b.id], "a double-tap (select off) falls into Focus on the tapped photo")
        XCTAssertTrue(peeked.ids.isEmpty, "the double-tap routes through onFocus, not onPeek")
    }

    /// A single tap TOGGLES: tapping the already-lit cell clears the selection outright rather than re-opening it
    /// (Carl: "which is fine"). This is the half of the contract that makes the border "last TAPPED" — under the
    /// old "last OPENED" meaning a tap on the lit cell re-peeked it and the border never went out.
    func test_singleTap_onSelectedCell_deselects_selectOff() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-30))
        let model = await loadedModel([a, b])
        model.setSelectMode(false)
        let (coordinator, peeked, focused) = makeRoutingCoordinator(model)

        // Tap `a` (lights), then tap `a` again WELL outside the double-tap window -> the border goes out.
        coordinator.routeSingleTap(a.id, at: 100)
        XCTAssertEqual(model.selectedID, a.id)
        coordinator.routeSingleTap(a.id, at: 105)
        XCTAssertNil(model.selectedID, "a tap on the lit cell clears the selection — nothing selected is fine")

        // Tapping a DIFFERENT cell moves the border rather than clearing it.
        coordinator.routeSingleTap(a.id, at: 110)
        coordinator.routeSingleTap(b.id, at: 115)
        XCTAssertEqual(model.selectedID, b.id, "a tap on another cell moves the selection to it")

        XCTAssertTrue(focused.ids.isEmpty, "no single tap ever Focuses")
        XCTAssertTrue(peeked.ids.isEmpty, "no single tap ever peeks")
        XCTAssertNil(model.peekedID, "no single tap ever raises the 1-up")
    }

    /// THE DOUBLE-TAP ORDERING CONTRACT, order A — UIKit delivers tap-2's SINGLE-tap action BEFORE the double-tap
    /// action. Dropping the single tap's `require(toFail:)` (the ~250ms latency on every tap in the grid) means a
    /// double tap now delivers `tap1, tap2, double`, and UIKit does NOT contractually order tap-2's single-tap
    /// action against the double-tap one. In THIS order tap-2's toggle runs first and clears the selection; the
    /// double-tap's `peek()` must then force it back, so the photo the 1-up shows is the selected one. The
    /// intervening nil never paints — both land in the same runloop turn, which SwiftUI coalesces into one render.
    func test_doubleTap_singleTapActionFirst_endsSelectedAndOpen() async throws {
        let click = UUID()
        let a = entry(UUID(), click: click, at: Date())
        let model = await loadedModel([a])
        model.setSelectMode(false)
        let coordinator = makePeekingCoordinator(model)

        coordinator.routeSingleTap(a.id, at: 100)            // tap 1 — selects
        XCTAssertEqual(model.selectedID, a.id)
        coordinator.routeSingleTap(a.id, at: 100.15)         // tap 2 — toggles back off (inside the window)
        XCTAssertNil(model.selectedID, "precondition: tap-2's toggle clears before the double-tap action lands")
        coordinator.routeDoubleTap(a.id)                     // the double-tap action — re-selects AND opens

        XCTAssertEqual(model.selectedID, a.id, "the double tap ends SELECTED even when tap-2's toggle ran first")
        XCTAssertEqual(model.peekedID, a.id, "the double tap ends OPEN on the tapped photo")
    }

    /// THE DOUBLE-TAP ORDERING CONTRACT, order B — UIKit delivers the DOUBLE-tap action BEFORE tap-2's single-tap
    /// action. Here `peek()` has already selected + opened the photo when tap-2's toggle arrives; left unguarded it
    /// would clear the selection out from under the open 1-up. `model.select`'s peek guard ("the grid selection
    /// doesn't move while the 1-up is up" — the `selectMode` didSet's twin) is what makes tap-2 bail.
    func test_doubleTap_doubleTapActionFirst_tapTwoDoesNotClearSelection() async throws {
        let click = UUID()
        let a = entry(UUID(), click: click, at: Date())
        let model = await loadedModel([a])
        model.setSelectMode(false)
        let coordinator = makePeekingCoordinator(model)

        coordinator.routeSingleTap(a.id, at: 100)            // tap 1 — selects
        coordinator.routeDoubleTap(a.id)                     // the double-tap action lands FIRST — selects + opens
        XCTAssertEqual(model.peekedID, a.id, "precondition: the 1-up is open before tap-2's toggle arrives")
        coordinator.routeSingleTap(a.id, at: 100.15)         // tap 2 — must bail on the peek guard

        XCTAssertEqual(model.selectedID, a.id, "tap-2 must not clear the selection out from under the open 1-up")
        XCTAssertEqual(model.peekedID, a.id, "tap-2 must not disturb the open 1-up")
    }

    /// THE PEEK GUARD, standing on its own: while the 1-up is up, a single tap cannot move the grid selection at
    /// all — not even onto a DIFFERENT photo. `peek()` owns the anchor for as long as it is open (it force-sets the
    /// id itself, so it is never fighting its own guard).
    func test_selectIsInertWhileTheOneUpIsOpen() async throws {
        let click = UUID()
        let now = Date()
        let a = entry(UUID(), click: click, at: now)
        let b = entry(UUID(), click: click, at: now.addingTimeInterval(-30))
        let model = await loadedModel([a, b])
        model.setSelectMode(false)
        let (coordinator, _, _) = makeRoutingCoordinator(model)

        model.peek(a.id)
        XCTAssertEqual(model.selectedID, a.id, "precondition: peek force-sets the anchor")
        coordinator.routeSingleTap(b.id, at: 100)
        XCTAssertEqual(model.selectedID, a.id, "a tap on another cell must not move the selection mid-peek")

        // Close the 1-up and the toggle is live again.
        model.endPeek()
        coordinator.routeSingleTap(b.id, at: 105)
        XCTAssertEqual(model.selectedID, b.id, "the toggle resumes once the 1-up is down")
    }

    /// THE HAPTIC WINDOW that keeps a double tap to exactly TWO buzzes. Tap-1's select buzz has already fired by
    /// the time a second tap exists, and `peek()` adds the open buzz, so tap-2's toggle must be silent. The peek
    /// guard covers the delivery order where the double-tap action lands first; this window covers the other one,
    /// where tap-2's toggle runs BEFORE the peek exists and nothing else can distinguish it from a deliberate
    /// deselect tap. Pin both sides of the rule — silence is only ever the same cell, only ever inside the window.
    func test_doubleTapHapticWindow_silencesOnlyTapTwoOfADoubleTap() {
        typealias Coordinator = StreamGridView.Coordinator
        let a = UUID()
        let b = UUID()

        XCTAssertFalse(Coordinator.isSecondTap(of: nil, id: a, at: 100),
                       "the very first tap has no predecessor — it buzzes")
        XCTAssertTrue(Coordinator.isSecondTap(of: (id: a, at: 100), id: a, at: 100.15),
                      "a quick second tap on the SAME cell is tap-2 of a double tap — it must not buzz")
        // The window is measured tap-UP to tap-UP while UIKit's ~0.3s double-tap interval is tap-UP to tap-DOWN, so
        // tap-2's own hold time lands on top of it. An unhurried double tap must still resolve as silent.
        XCTAssertTrue(Coordinator.isSecondTap(of: (id: a, at: 100), id: a, at: 100.35),
                      "an unhurried double tap still resolves as tap-2 — the window allows for tap-2's hold time")
        XCTAssertFalse(Coordinator.isSecondTap(of: (id: a, at: 100), id: b, at: 100.15),
                       "a quick tap on ANOTHER cell is a tap in its own right — it buzzes")
        XCTAssertFalse(Coordinator.isSecondTap(of: (id: a, at: 100), id: a, at: 101),
                       "a re-tap long after is a deliberate deselect, not tap-2 — it buzzes")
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
    /// Poll until `condition` holds, or the timeout lapses; returns whether it held. The `await` between checks is
    /// load-bearing: it hands the MAIN RUNLOOP back, and the X59 release settle-snap is driven by a `CADisplayLink`,
    /// which only advances while that runloop turns. Widening the window cannot change an outcome — it only gives
    /// the same condition more time to become true.
    private func waitUntil(_ condition: @MainActor @escaping () -> Bool,
                           timeout: TimeInterval = 5.0) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)   // 5ms
        }
        return condition()
    }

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

    // MARK: X59 — pinch smoothness (decouple from @Published, gate the reactive fan-out)

    /// X59 (the crux fix). A live grid pinch drives the layout off the Coordinator's OWN plain live scale and must
    /// NOT mutate the model's `@Published zoomScale` mid-gesture — each such publish fanned a full SwiftUI re-eval +
    /// an O(feed) `rebuildSnapshot` out every frame (the jank). It commits the scale into the model EXACTLY ONCE,
    /// on lift-off, and brackets the gesture with `beginGridPinch` / `endGridPinch`. Driven through the testable
    /// `beginPinch` / `applyZoom` / `endPinch` seams (a live `UIPinchGestureRecognizer`'s `.state` can't be synthesised).
    func test_pinch_livesOnCoordinatorScale_committingModelOnceOnEnded_andGatesReactivity() async throws {
        let click = UUID()
        let model = await loadedModel((0..<24).map { _ in entry(UUID(), click: click, at: Date()) })
        let (coordinator, cv) = makeGridLayoutCoordinator(model)
        let layout = try XCTUnwrap(cv.collectionViewLayout as? StreamGridLayout)
        model.setRung(0)                               // start at the Feed floor, a known scale
        let scaleAtStart = model.zoomScale
        XCTAssertFalse(model.gridPinchActive, "no pinch yet")

        coordinator.beginPinch()
        XCTAssertTrue(model.gridPinchActive, "beginGridPinch closed the reactive gate")
        XCTAssertEqual(coordinator.livePinchScale, scaleAtStart, accuracy: 1e-9,
                       "the live scale seeds from the committed model scale")

        // Several coarsening ticks (factor < 1 = pinch together = zoom OUT into the grid; the gate returns `.stream`).
        for _ in 0..<10 { coordinator.applyZoom(factor: 0.85) }

        XCTAssertGreaterThan(coordinator.livePinchScale, scaleAtStart,
                             "the live scale advanced off the floor under the pinch")
        XCTAssertEqual(model.zoomScale, scaleAtStart, accuracy: 1e-9,
                       "model.zoomScale is NOT mutated mid-gesture — the layout rode the Coordinator-local live scale")
        XCTAssertEqual(layout.rungPosition,
                       StreamZoomScale.rungPosition(forScale: coordinator.livePinchScale), accuracy: 1e-6,
                       "the layout's rungPosition follows the LIVE scale mid-pinch, not the frozen model")

        coordinator.endPinch()
        // X59 SNAP-TO-GRID ON RELEASE (Carl 2026-07-13) made the settle ASYNC, so neither half of it can be read
        // inline any more. Unless the fingers happen to leave the grid ON a whole column, `endPinch` eases
        // `livePinchScale` to the nearest whole-column grid over ~`snapDuration` on a CADisplayLink and defers BOTH
        // the model commit (`settleZoom`) and the gate reopen (`endGridPinch`) to that animation's FINAL frame.
        // Which of the two paths runs depends on where the ticks happen to land, which rides
        // `StreamZoomScale.cumulativeGain` — a live Developer-tunable static this test does NOT pin — so wait the
        // settle out rather than assuming either path. (Waiting is also what makes this deterministic: the reads
        // below used to race the display link, and the commit assertion only passed because the failing gate
        // assertion above it spent long enough recording to let the snap finish.)
        let settled = await waitUntil { !model.gridPinchActive }
        XCTAssertTrue(settled, "endGridPinch reopened the reactive gate once the release settle landed")
        XCTAssertEqual(model.zoomScale, coordinator.livePinchScale, accuracy: 1e-9,
                       "the live scale is committed into the model exactly once, on the settle")
        withExtendedLifetime(cv) {}
    }

    /// X59 — the mid-pinch Feed<->grid crossing must STILL flip the layout FRAME zone imperatively (via
    /// `appliedIsFeedZone`) even though the heavy per-crossing reconciliation (`rebuildSnapshot` + the cell-body
    /// reshape) is now gated off during the gesture. Start zoomed into the grid, then spread back toward the floor
    /// and assert the zone flips to the Feed zone as the live scale crosses the boundary — with the model's
    /// `zoomScale` still frozen (uncommitted) until `.ended`.
    func test_pinch_midGestureCrossing_flipsLayoutZoneImperatively() async throws {
        let click = UUID()
        let model = await loadedModel((0..<40).map { _ in entry(UUID(), click: click, at: Date()) })
        let (coordinator, cv) = makeGridLayoutCoordinator(model)
        let layout = try XCTUnwrap(cv.collectionViewLayout as? StreamGridLayout)

        // Park in the grid zone (a coarse rung) so the layout starts NOT in the feed zone.
        model.setRung(3)
        coordinator.rebuildSnapshot(animatingDifferences: false)   // sync appliedIsFeedZone from the model once
        XCTAssertFalse(model.isFeedLevel, "parked in the grid zone")
        XCTAssertFalse(layout.appliedIsFeedZone, "layout starts in the grid zone")

        coordinator.beginPinch()
        let modelScaleBefore = model.zoomScale
        // Spread hard toward the Feed floor (factor > 1 = zoom IN). The gesture began up-stream (`.browse`), so it
        // clamps at the floor rather than crossing to Focus — but on the way down it crosses the feed-zone boundary.
        for _ in 0..<40 { coordinator.applyZoom(factor: 1.3) }

        XCTAssertLessThanOrEqual(coordinator.livePinchScale, StreamZoomScale.minScale + 0.001,
                                 "the spread drove the live scale to the Feed floor")
        XCTAssertTrue(layout.appliedIsFeedZone,
                      "the layout FRAME zone flipped to Feed imperatively, mid-gesture")
        XCTAssertEqual(model.zoomScale, modelScaleBefore, accuracy: 1e-9,
                       "model.zoomScale stayed frozen through the crossing (committed only on `.ended`)")

        coordinator.endPinch()
        XCTAssertTrue(model.isFeedLevel, "on lift-off the committed model rests in the Feed zone")
        withExtendedLifetime(cv) {}
    }

    // MARK: AF48 — the Feed floor folds ONE BLOCK PER PHOTO (the ballooning newest spine mark)

    /// AF48 (device repro: the TOP photo's spine mark was a massive block, every other mark a small tick).
    /// `feedFloorBlocks` folded per SECTION, which was a per-photo fold back when each feed photo WAS a section —
    /// but the grid is now ONE continuous `.feed` section, so it folded the WHOLE feed into a single block whose
    /// members were every id and whose height was the union of every cell frame. `setVisibleBlocks` keys a block's
    /// height off `members.first`, so the entire feed's height landed on the NEWEST id while every other mark fell
    /// back to the flat `feedRowHeight` estimate — the balloon. The Feed floor must fold ONE BLOCK PER PHOTO.
    func test_feedFloorBlocks_oneBlockPerPhoto_noMarkCarriesTheWholeFeedHeight() async throws {
        let click = UUID()
        let now = Date()
        let oldest = entry(UUID(), click: click, at: now.addingTimeInterval(-200))
        let middle = entry(UUID(), click: click, at: now.addingTimeInterval(-100))
        let newest = entry(UUID(), click: click, at: now)
        let model = await loadedModel([oldest, middle, newest])
        model.setZoom(.feed)
        XCTAssertTrue(model.isFeedLevel, "the repro is the 1-column Feed floor")

        // Real `StreamGridLayout` + a real width so the cell frames the fold measures are the shipped geometry.
        let (coordinator, cv) = makeGridLayoutCoordinator(model)
        coordinator.rebuildSnapshot(animatingDifferences: false)
        cv.layoutIfNeeded()   // force `prepare()` so every item has laid-out attributes to union

        let blocks = coordinator.currentOnScreenBlocks()
        XCTAssertEqual(blocks.count, model.visible.count,
                       "the Feed floor folds ONE block per photo, not one block over the whole run")
        XCTAssertTrue(blocks.allSatisfy { $0.members.count == 1 },
                      "a Feed-level block is one-member by contract (the model keys heights off `members.first`)")
        XCTAssertEqual(blocks.map { $0.members[0] }, model.visible.map { $0.id },
                       "each block carries its OWN photo's id, in feed order")

        // The bug, stated as an invariant: no single block may carry the height of the whole feed. Before the fix
        // the newest block's height WAS the union of all three rows.
        let total = blocks.reduce(0) { $0 + $1.height }
        for block in blocks {
            XCTAssertLessThan(block.height, total * 0.9,
                              "no block's height is the whole-feed union — that is the balloon")
        }

        // Through the model: EVERY visible photo gets its own measured height (before, only the newest did), so no
        // mark is weighted by the estimate while another is weighted by the entire feed.
        model.setVisibleBlocks(blocks)
        for photo in model.visible {
            let measured = try XCTUnwrap(model.blockHeights[photo.id],
                                         "every feed photo files its own measured height")
            XCTAssertGreaterThan(measured, 0)
        }

        // The payoff: the marks the spine lays out are all the same order of magnitude. The device symptom was the
        // first weight dwarfing the rest, which `markLayout` turns into a mark swallowing the track.
        let weights = model.spineMarkWeights(feedWidth: 390)
        XCTAssertEqual(weights.count, model.visible.count)
        let biggest = try XCTUnwrap(weights.max())
        let smallest = try XCTUnwrap(weights.min())
        XCTAssertLessThan(biggest, smallest * 2,
                          "no mark dwarfs the others — each is weighted by its own photo's rendered row")
        withExtendedLifetime(cv) {}
    }

    // MARK: AF59 — the ZOOMED blocks fold ONE BLOCK PER ROW (marks and measured heights are ONE partition)

    /// `spineMarkWeights` prefers `blockHeights[mark.id]` over the estimate, so the BLOCK partition must be the
    /// same partition as the MARK partition. When the marks moved onto the rendered rows, the blocks had to move
    /// with them in the same breath: had they kept folding per GAP-CLUSTER, a row head that happened to coincide
    /// with a cluster head would have inherited that cluster's whole multi-row height while every other row fell
    /// back to the one-row estimate — one mark swallowing the track, the AF48 balloon all over again.
    func test_zoomedBlocks_oneBlockPerRow_soNoMarkInheritsAnotherShapesHeight() async throws {
        let click = UUID()
        let now = Date()
        // ONE tight burst = a SINGLE gap-cluster. That is the shape that exposes the trap: a per-cluster fold files
        // exactly one block, spanning every row, under the newest id.
        let entries = (0..<12).map { entry(UUID(), click: click, at: now.addingTimeInterval(-Double($0) * 2)) }
        let model = await loadedModel(entries)
        let (coordinator, cv) = makeGridLayoutCoordinator(model)
        let feedWidth = cv.bounds.width - StreamView.contentHPadding * 2
        let rung = try XCTUnwrap((1..<BucketLadder.count).first {
            StreamLayoutEstimate.itemsPerRow(feedWidth: feedWidth, rungPosition: CGFloat($0)) == 3
        }, "some rung must flow 3 across at \(feedWidth)pt")
        model.setRung(rung)
        XCTAssertFalse(model.isFeedLevel, "the repro is a zoomed grid, not the Feed floor")
        XCTAssertEqual(model.clusters().count, 1, "precondition: the burst is ONE cluster — the old fold's blind spot")
        coordinator.rebuildSnapshot(animatingDifferences: false)
        cv.layoutIfNeeded()   // force `prepare()` so every item has laid-out attributes to union

        let blocks = coordinator.currentOnScreenBlocks()
        XCTAssertEqual(blocks.count, 4, "12 photos at 3 across ⇒ 4 ROW blocks (a per-cluster fold would file 1)")
        XCTAssertTrue(blocks.allSatisfy { $0.members.count == 3 }, "each block carries exactly its own row's photos")
        XCTAssertEqual(blocks.map { $0.members[0] }, stride(from: 0, to: 12, by: 3).map { model.visible[$0].id },
                       "each block is keyed on its row's HEAD — the same id that row's mark carries")

        // Each block's MEASURED height is ONE row — never the union of the whole run.
        let rowH = StreamLayoutEstimate.rowHeight(feedWidth: feedWidth, rungPosition: model.visibleRungPosition)
        for block in blocks {
            XCTAssertEqual(block.height, rowH, accuracy: 0.5, "a row block measures exactly one row tall")
        }

        // The payoff, through the model: every mark is weighted by its own row, so none dwarfs the others.
        model.setVisibleBlocks(blocks)
        let marks = model.spineMarks(feedWidth: feedWidth)
        XCTAssertEqual(marks.count, blocks.count, "every mark has exactly one block — same partition")
        for mark in marks {
            XCTAssertEqual(model.blockHeights[mark.id] ?? -1, rowH, accuracy: 0.5,
                           "each mark's id resolves to its OWN row's measured height")
        }
        let weights = model.spineMarkWeights(feedWidth: feedWidth)
        let biggest = try XCTUnwrap(weights.max())
        let smallest = try XCTUnwrap(weights.min())
        XCTAssertEqual(biggest, smallest, accuracy: 0.5,
                       "every row is the same height ⇒ no mark swallows the track")
        withExtendedLifetime(cv) {}
    }

    // (The dev-flag tests are gone with the flag itself — the UICollectionView grid is the Stream's one
    // photo render path since 2026-07-03; the legacy eager grid renders only the gate/empty states.)
}
