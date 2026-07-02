import SwiftUI
import UIKit

// MARK: - StreamGridView — the UICollectionView-backed Stream grid (Stream grid rebuild, Slices 0 + 1)
//
// A `UIViewRepresentable` hosting a `UICollectionView` that REPLACES the Stream's render, behind a DEV flag
// (`StreamViewModel.useCollectionViewGrid`, default OFF). With the flag OFF the Stream behaves EXACTLY as the
// wave ships today (peek / select / drag / spine / heart all unchanged — `StreamView` mounts the eager
// `LazyVStack`). With it ON, `StreamView` mounts THIS for the WHOLE zoom range (Slice 1).
//
// SLICE 0 proved: cell RECYCLING + our E2EE image supply feeding recycled cells + a FLICKER-FREE swap, at the
// Feed level only. SLICE 1 (this) adds the rest of the zoom range — the slice that KILLS THE THERMAL BUG:
//   1. A custom `StreamGridLayout` driven by ONE scalar (`model.visibleRungPosition`) that reads the SAME
//      `StreamLayoutEstimate` functions the Timeline Spine reads, so layout + spine stay 1:1.
//   2. SECTIONS / RE-GRAIN: zoomed in (rung > Feed) the feed re-grains into bucket sections keyed by the
//      `BucketScrollID` composite (the build-1023 stale-identity fix, reused as the Hashable Section id); at the
//      Feed floor it is one section over `model.visible`. A rung crossing rebuilds the snapshot and
//      `apply(animatingDifferences:)` — a clean diff, not a teardown.
//   3. INTERACTIVE PINCH-ZOOM: a `UIPinchGestureRecognizer` on the collection view (simultaneous with the scroll
//      pan) drives `model.applyPinch` every tick, sets the layout's `rungPosition`, and `invalidateLayout()`s —
//      cells smoothly grow / shrink and reflow columns under the fingers. Because the image is one cached
//      <=1024px bitmap, this is pure frame math + GPU rescale, NO re-decode. On lift-off it settles to the
//      nearest rung with the wave's easing.
//
// PEEK / FOCUS / GATE (this slice): the grid's gestures now drive the SAME model verbs the eager grid uses — a
// SINGLE TAP (select OFF) peeks via `onPeek` (the existing `StreamPeekOverlay`); a DOUBLE-TAP falls straight into
// Focus via `onFocus` (a second `UITapGestureRecognizer` with `require(toFail:)` the single tap — clean UIKit
// arbitration, no `.simultaneousGesture` starvation); and a SPREAD PAST THE FEED FLOOR crosses the guarded gate
// (`FocusHandoff.streamPinch`) into Focus with the boundary haptic. The per-cell HEART keeps its own tap (the
// single-tap recognizer yields over a `UIControl`); select mode suppresses peek/Focus (tap=select is the Select
// slice's job). STILL OUT (later slices): select-paint wiring / the spine.
//
// PRIVACY — a pure on-device render surface. It reads the SAME in-memory decrypt supply the eager grid reads
// (`StreamViewModel`); it never touches the protocol, an RPC, Supabase, or any persistence schema. Raw frames of
// unconsented faces still never persist — this view only ever shows what the model already decrypted for display.
struct StreamGridView: UIViewRepresentable {
    /// The Stream's single, hoisted model (the SAME one the eager grid observes). `@ObservedObject` so a change
    /// to `model.visible` (or the zoom) re-runs `updateUIView`, which re-applies the snapshot + the layout scalar.
    @ObservedObject var model: StreamViewModel

    /// SINGLE-TAP with select mode OFF — PEEK this photo (raises the existing `StreamPeekOverlay`). Also the
    /// gate's Focus-crossing target id source. `StreamView` passes its real `enterPeek(on:)`.
    var onPeek: (BlobID) -> Void = { _ in }
    /// DOUBLE-TAP (or a spread past the Feed floor) — fall into Focus Mode on this photo (raises the existing
    /// `FocusModeView`). `StreamView` passes its real `enterFocus(on:)`.
    var onFocus: (BlobID) -> Void = { _ in }

    // MARK: Diffable section / item

    /// A diffable SECTION. `.feed` is the single Feed-floor section (1-up big photos); `.bucket` is one
    /// gap-cluster, keyed by the `BucketScrollID` COMPOSITE (key + head + count) — the SAME id the eager grid uses
    /// for a cluster block's SwiftUI identity (the build-1023 stale-identity fix). Reusing it means a cluster
    /// whose membership changes is a DIFFERENT section, so an arrival / retract diffs cleanly (no stale block
    /// carried forward). Clusters are GAP-BASED + decoupled from zoom, so a pure pinch leaves the section set
    /// unchanged (only the cell SIZE moves) — the snapshot is rebuilt only when the data, not the zoom, changes.
    /// Newest cluster first, matching `model.clusters()`.
    enum Section: Hashable {
        case feed
        case bucket(BucketScrollID)
    }

    /// Diffable ITEM — blob id PLUS the current beans-hidden epoch. Including `beansHidden` in the identifier
    /// forces diffable to delete + insert fresh cells on a hide/show flip instead of reusing a
    /// `UIHostingConfiguration` instance that can keep stale metadata capsule subtrees painted on device (build
    /// 1181; `reconfigureItems` / `reloadItems` alone were insufficient). Structural mapping IndexPath ⇄ BlobID
    /// still uses `appliedSections` (blob ids only); this wrapper is snapshot identity only.
    struct Item: Hashable {
        let blobID: BlobID
        let beansHidden: Bool
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model, onPeek: onPeek, onFocus: onFocus) }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = StreamGridLayout()
        layout.rungPosition = model.visibleRungPosition
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .always
        // The on-appear decrypt + the look-ahead prefetch both run through the coordinator (the cell's
        // `willDisplay` decrypts; the prefetch source warms the look-ahead) — exactly the eager grid's two hooks
        // (`ensureDecryptedForDisplay` on appear + `prefetchAround` on the row).
        collectionView.delegate = context.coordinator
        collectionView.prefetchDataSource = context.coordinator
        collectionView.isPrefetchingEnabled = true
        context.coordinator.attach(collectionView: collectionView)
        context.coordinator.makeDataSource(for: collectionView)
        // Install the per-photo aspect provider (true-aspect crop-relax) so the <=2-column zones read each
        // photo's persisted display-cache aspect. ON-DEVICE ONLY — sourced from the encrypted sidecar.
        context.coordinator.installAspectProvider()

        // INTERACTIVE PINCH-ZOOM (Slice 1) — a `UIPinchGestureRecognizer` on the collection view. The
        // coordinator is its delegate so it can run SIMULTANEOUSLY with the scroll pan (zoom + scroll coexist,
        // as the eager path's `.simultaneousGesture` does). The whole continuous zoom rides this recognizer.
        let pinch = UIPinchGestureRecognizer(target: context.coordinator,
                                             action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = context.coordinator
        collectionView.addGestureRecognizer(pinch)

        // TAP ROUTING (peek / Focus re-host). Two `UITapGestureRecognizer`s, clean UIKit arbitration:
        //   - DOUBLE-TAP (count: 2) -> Focus directly on the tapped cell (Carl's locked rule).
        //   - SINGLE-TAP (count: 1) -> PEEK the tapped cell (select OFF), or SELECT it (select ON). It is told to
        //     `require(toFail:)` the double-tap so a quick second tap resolves to Focus, never a stray peek-then-
        //     Focus. This replaces SwiftUI's `.simultaneousGesture`, which the scroll/pinch kept STARVING — a
        //     UIKit recognizer with a `require(toFail:)` ordering arbitrates deterministically here.
        // The per-cell HEART Button hosts its own SwiftUI tap inside the cell's `UIHostingConfiguration`; the
        // single-tap recognizer's delegate (`gestureRecognizer(_:shouldReceive:)`) bails over the heart so the
        // heart keeps consuming its own tap (it must not peek/Focus when you tap the favourite).
        let doubleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator
        collectionView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = context.coordinator
        collectionView.addGestureRecognizer(singleTap)
        context.coordinator.heartTap = singleTap

        // DRAG-TO-PAINT (select-mode multi-select sweep). A `UIPanGestureRecognizer` gated to BEGIN only when
        // `model.selectMode` (the delegate's `gestureRecognizerShouldBegin`), so OUTSIDE select mode it never
        // engages and the collection view's own scroll pan owns vertical drags exactly as today. INSIDE select
        // mode, a drag that begins on a cell paints rather than scrolls. Two delegate mechanisms make this paint
        // pan and the scroll pan MUTUALLY EXCLUSIVE: `shouldRecognizeSimultaneouslyWith` returns false for the
        // pair, and `gestureRecognizerShouldBegin` gates the paint pan to select-mode + on-a-cell. But neither
        // mechanism contractually decides WHICH pan wins the same vertical drag — `shouldBegin` returning true
        // only AUTHORISES the paint pan to begin, it does NOT suppress the scroll view's built-in pan, and
        // mutual non-simultaneity alone leaves the winner up to UIKit's (non-deterministic) arbitration, which the
        // scroll pan frequently wins. So we add the deterministic edge below: the scroll pan must REQUIRE the paint
        // pan TO FAIL. Now a select-mode drag that begins on a cell holds the scroll until the paint pan resolves;
        // the paint pan begins (its `shouldBegin` passes) and the scroll never starts — a sweep paints, not
        // scrolls. Outside select mode (or off a cell) the paint pan fails its `shouldBegin`, the failure-
        // requirement is satisfied immediately, and the scroll pan owns vertical drags exactly as today. The pinch
        // stays simultaneous with both (you can still zoom mid-sweep). Edge AUTO-SCROLL inside the sweep is driven
        // explicitly via `setContentOffset` (the model's own scroll), reusing `StreamPaintGeometry`'s velocity ramp.
        let paintPan = UIPanGestureRecognizer(target: context.coordinator,
                                              action: #selector(Coordinator.handlePaintPan(_:)))
        paintPan.delegate = context.coordinator
        paintPan.maximumNumberOfTouches = 1
        collectionView.addGestureRecognizer(paintPan)
        // DETERMINISTIC EXCLUSIVITY: the scroll pan only fires once the paint pan has FAILED. In select mode on a
        // cell the paint pan begins and the scroll is held off; everywhere else the paint pan fails its
        // `gestureRecognizerShouldBegin` instantly and the scroll proceeds. This is the edge that makes "a sweep
        // paints, not scrolls" robust rather than reliant on UIKit's non-contractual same-axis pan arbitration.
        collectionView.panGestureRecognizer.require(toFail: paintPan)
        context.coordinator.paintPan = paintPan

        // First snapshot from the current zoom + visible set, non-animated (nothing to diff on the first mount).
        context.coordinator.rebuildSnapshot(animatingDifferences: false)
        // SPINE RE-HOST: register as the spine's scroll target (DRAG → FEED) and publish the initial auto-track +
        // visible-block share/height once the first layout settles, so the re-hosted spine is correct BEFORE the
        // first scroll (the eager path got this from its layout-driven preferences for free).
        model.attachGridScroller(context.coordinator)
        DispatchQueue.main.async { context.coordinator.publishSpineState() }
        return collectionView
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        // SwiftUI re-runs this on EVERY `@Published` mutation of the `@ObservedObject` model — including pure
        // background churn that does NOT change the item/section set (a decrypt landing, the ~1 Hz `viewTimes`
        // tick, a selection / peek / selectMode flip, a `status` flash, a per-tick `zoomScale`). So we keep the
        // coordinator's closures + model reference current, re-sync the layout scalar, and ask `rebuildSnapshot`
        // to re-apply ONLY when the section + item identity actually moved — its fingerprint guard turns the
        // churn calls into cheap no-ops. The reactive cell updates (placeholder->image, heart / checkmark, the
        // live ViewTime label) need no re-apply; the cell bodies observing the model already re-render them.
        // A real change — a new arrival / retract, or a rung crossing driven elsewhere (the pill +/-) — shifts the
        // fingerprint and animates in WITHOUT a teardown.
        context.coordinator.update(model: model, onPeek: onPeek, onFocus: onFocus)
        context.coordinator.syncLayoutRungPosition()
        // TRUE-ASPECT crop-relax: a NEW per-photo aspect landing (a never-yet-cached photo's first decrypt
        // recorded its real shape) must reshape just that <=2-column cell in place — invalidate the layout when
        // the `@Published displayAspects` map moved. A cached-aspect feed (the common case after first view /
        // warmEntireFeed / relaunch) painted true-aspect on the first frame, so this is a no-op there.
        context.coordinator.invalidateLayoutIfAspectsChanged()
        context.coordinator.rebuildSnapshot(animatingDifferences: true)
        // After any structural re-grain, re-assert the cell SHAPE for the current zone. `updateUIView` fires on
        // every `@Published zoomScale` tick of the zoom animation, so this idempotently catches the Feed<->grid
        // crossing the instant it happens (and re-asserts on the following ticks), independent of when the
        // snapshot apply's async completion lands — closing the last stale-shape straggler that survived the
        // single post-apply reconfigure (a cell still mid-move-animation when that completion ran).
        context.coordinator.refreshVisibleCellShapesIfZoneChanged()
        // Bean hide/show AFTER the snapshot apply so the beans-epoch re-apply targets the committed section
        // model (E2, build 1181). Running this before `rebuildSnapshot` could no-op on an empty snapshot.
        context.coordinator.refreshVisibleCellsIfBeansHiddenChanged()
        // SPINE RE-HOST: re-publish the auto-track fraction + the visible-block share/height after this update
        // tick. `updateUIView` fires on every `@Published` mutation — including a zoom tick (the cells just
        // resized, so the content height + each section's masonry extent moved) and an arrival / rung crossing
        // (the section set + heights changed). Re-publishing here keeps the spine's thumb proportion + the heatmap
        // mark heights in lock-step with the live layout WITHOUT waiting for the next scroll. Deferred to the next
        // runloop so it reads the SETTLED layout (the snapshot apply + the layout invalidate above commit first).
        DispatchQueue.main.async { context.coordinator.publishSpineState() }
    }

    /// Tear down any live paint auto-scroll timer when SwiftUI removes the representable (the Stream surface left,
    /// or the flag flipped off mid-sweep), so a repeating timer can't outlive the view. The coordinator's
    /// `endPaintSweep` is idempotent (a no-op if no sweep was running).
    static func dismantleUIView(_ uiView: UICollectionView, coordinator: Coordinator) {
        coordinator.endPaintSweep()
        // SPINE RE-HOST: drop the scroll target so the model never forwards a spine drag into a torn-down grid.
        coordinator.model.attachGridScroller(nil)
    }

    // MARK: - Coordinator — owns the diffable data source + the delegate / prefetch / pinch hooks

    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching,
                             UIGestureRecognizerDelegate, StreamGridScrolling {
        private(set) var model: StreamViewModel
        private var onPeek: (BlobID) -> Void
        private var onFocus: (BlobID) -> Void
        private var dataSource: UICollectionViewDiffableDataSource<Section, Item>?
        private weak var collectionView: UICollectionView?

        /// The applied SECTIONS in order — each a (`Section`, ordered blob ids) pair, the Coordinator's own copy
        /// of the snapshot. `apply(_:animatingDifferences:)` commits asynchronously (the diff is computed off a
        /// layout pass), so reading the data source's snapshot right after an apply can still return the PREVIOUS
        /// one; the `willDisplay` / prefetch hooks map an IndexPath against the order we LAST applied, so we keep
        /// it here. Mirrors the snapshot 1:1.
        private var appliedSections: [(section: Section, items: [BlobID])] = []

        /// The (section ids + item ids) FINGERPRINT of the last snapshot we actually applied — the structure a
        /// diffable apply diffs against. ANY `@Published` model mutation re-runs `updateUIView` (the model is an
        /// `@ObservedObject`), so pure background churn that does NOT touch the item/section set — a decrypt landing
        /// (`decryptedImages` / `displayDecrypting`), a ~1 Hz `viewTimes` tick, a `selection` / `selectedID` /
        /// `peekedID` / `selectMode` flip, a `status` flash, or a per-tick `zoomScale` — leaves this unchanged, so
        /// `rebuildSnapshot` skips the contending animated `apply` and (for zoom) just reflows the layout. Those
        /// reactive cell updates (placeholder->image, heart / checkmark, the live ViewTime label) are already
        /// re-rendered by the cell bodies observing the model, so they need NO snapshot re-apply. The fingerprint
        /// only differs (and we re-apply) on a real change: an arrival / retract, or a Feed<->zoomed crossing that
        /// re-grains the sections. Seeded `nil` so the first build always applies.
        private var appliedFingerprint: [Section: [BlobID]]?

        /// The Feed-vs-grid ZONE of the LAST applied snapshot. A diffable `apply` that moves a blob id from the
        /// `.feed` section into a `.bucket` section (or back) is a MOVE, not an insert — so the cell is REUSED and
        /// its `UIHostingConfiguration` (built for the OLD zone's 4:3-feed / square-thumb shape) is NOT rebuilt by
        /// the cell registration, and the hosted body does not re-evaluate `model.isFeedLevel` for that instance
        /// because SwiftUI saw no change to ITS data. That left some on-screen cells at the stale 4:3/3:4 shape
        /// among the squares until a scroll recycled them (Carl's "scroll away and back fixes it" tell). We track
        /// the applied zone and, when it flips, reconfigure every snapshot id AND (post-settle) every visible
        /// cell, so each on-screen cell rebuilds its body at the new zone IN PLACE — no scroll required. `nil`
        /// until the first apply.
        private var appliedZoneWasFeed: Bool?

        /// TEST HOOK — counts how many times `rebuildSnapshot` actually committed a diffable `apply` (i.e. the
        /// fingerprint guard DID NOT skip). Unit tests read it to assert pure churn skips the apply while a real
        /// item / rung-crossing change drives one. Production never reads it.
        private(set) var appliedCount: Int = 0

        /// TEST HOOK — the COUNT of items the LAST committed apply marked for reconfiguration (the zone-flip
        /// reconfigure). Unit tests read it to assert a feed<->grid crossing reconfigures the carried-over cells
        /// (so a reused cell rebuilds its body at the new zone's shape) while a same-zone re-grain reconfigures
        /// nothing. Production never reads it.
        private(set) var lastReconfiguredCount: Int = 0

        /// TEST HOOK — the COUNT of items the LAST `streamBeansHidden` flip reloaded. Unit tests read it to
        /// assert a hide/show flip re-hosts every realised cell's body (not just the visible subset). Production
        /// never reads it.
        private(set) var lastBeansHiddenReconfiguredCount: Int = 0

        init(model: StreamViewModel, onPeek: @escaping (BlobID) -> Void, onFocus: @escaping (BlobID) -> Void) {
            self.model = model
            self.onPeek = onPeek
            self.onFocus = onFocus
        }

        func attach(collectionView: UICollectionView) { self.collectionView = collectionView }

        /// Refresh the model reference + the closures from the latest `updateUIView` so a SwiftUI re-init that
        /// handed new values doesn't strand the cells on stale ones. Cheap; called every update tick.
        func update(model: StreamViewModel, onPeek: @escaping (BlobID) -> Void, onFocus: @escaping (BlobID) -> Void) {
            self.model = model
            self.onPeek = onPeek
            self.onFocus = onFocus
        }

        /// Our custom layout (the only kind this view installs). nil-guarded so a future swap to the measured
        /// flow-pair fallback (the design's note) just changes what `collectionViewLayout` is.
        private var gridLayout: StreamGridLayout? { collectionView?.collectionViewLayout as? StreamGridLayout }

        /// Push the model's current continuous zoom onto the layout's single scalar. The layout's own `didSet`
        /// invalidates only when it actually changed, so this is cheap to call every update tick.
        func syncLayoutRungPosition() {
            gridLayout?.rungPosition = model.visibleRungPosition
        }

        /// Install the per-photo ASPECT PROVIDER onto the layout (true-aspect crop-relax). It resolves an
        /// `IndexPath` -> `BlobID` (via the applied section model) -> the model's persisted display-cache aspect.
        /// The layout reads it ONLY in the <=2-column zones; at >=3 columns the grid is uniform 1:1 and this is
        /// never consulted. PRIVACY: the aspect lives ONLY in the local encrypted display-cache sidecar — the
        /// provider reads `model.displayAspect`, which is sourced from that sidecar; nothing crosses a server
        /// boundary. Installed once (the closure captures `self` weakly + reads the live model each `prepare`).
        func installAspectProvider() {
            gridLayout?.aspectProvider = { [weak self] indexPath in
                guard let self, let id = self.blobID(at: indexPath) else { return nil }
                return self.model.displayAspect(id)
            }
        }

        /// The last `displayAspects` identity we relayed-out for — so a NEW aspect landing (a never-yet-cached
        /// photo's first decrypt records its true shape) drives ONE invalidate of the <=2-column layout, while
        /// pure churn that didn't touch the aspect map is a cheap no-op. We compare by the SET of ids that carry
        /// an aspect plus a coarse value fingerprint, both cheap for the page-ish feed. `nil` until the first sync.
        private var lastAspectFingerprint: [BlobID: Double]?

        /// Re-assert the layout when the per-photo aspect map MOVED (a first-decrypt aspect record), so a masonry
        /// / 1-up cell that fell back to 1:1 reshapes to its true aspect IN PLACE. A no-op when the map is
        /// unchanged (pure churn) or the zone is >=3 columns (square grid never reads aspect). Driven from
        /// `updateUIView`, which re-runs on the `@Published displayAspects` mutation.
        func invalidateLayoutIfAspectsChanged() {
            guard model.useCollectionViewGrid else { return }
            let now = model.displayAspects
            guard now != lastAspectFingerprint else { return }
            lastAspectFingerprint = now
            // Only the <=2-column zones read aspect; a >=3-column square grid is unaffected, but invalidating is
            // cheap (a no-op reflow at the same square frames) so we don't branch on the zone here.
            gridLayout?.invalidateLayout()
        }

        /// The Feed-vs-grid zone the VISIBLE cells were last reconfigured for. Separate from `appliedZoneWasFeed`
        /// (which tracks the snapshot apply): this drives the in-place cell-shape refresh from `updateUIView`,
        /// which fires on every zoom tick, so the crossing is caught regardless of the apply's async timing.
        private var lastRefreshedZoneFeed: Bool?

        /// The last `streamBeansHidden` value we reconfigured cells for. `UIHostingConfiguration` treats a body that
        /// merely READS `model.streamBeansHidden` reactively as byte-identical across a hide/show flip (same
        /// `entry`, same `model` reference) — the same stale-shape class of bug as `isFeed` (build 1179).
        private var lastStreamBeansHidden: Bool?

        /// Re-assert every VISIBLE cell's SHAPE for the current zone, the instant a Feed<->grid crossing is seen.
        /// The cell body's `isFeed` is captured at config time, so a cell REUSED across a re-grain (its id moved
        /// from `.feed` to `.bucket` or back — a move, not a re-dequeue) keeps the OLD shape until something
        /// reconfigures it. The post-apply completion reconfigures most, but a cell still mid-move-animation when
        /// that completion fires can be missed (the lone first-row straggler). Driven from `updateUIView` — which
        /// re-runs on every `@Published zoomScale` tick of the zoom animation — this reconfigures the visible
        /// cells on the crossing tick AND the following ticks, so no straggler survives. Idempotent + cheap (it
        /// only fires work when the zone actually flipped, and only reconfigures realised cells).
        func refreshVisibleCellShapesIfZoneChanged() {
            let nowFeed = model.isFeedLevel
            guard lastRefreshedZoneFeed != nowFeed else { return }
            lastRefreshedZoneFeed = nowFeed
            reconfigureVisibleCells()
        }

        /// Reconfigure exactly the currently-visible items so each realised cell re-runs the registration and
        /// rebuilds its `UIHostingConfiguration` body at the current zone's shape — IN PLACE, no scroll. A
        /// non-animated follow-up apply; a no-op if nothing is on screen yet.
        private func reconfigureVisibleCells() {
            guard let dataSource, let cv = collectionView else { return }
            cv.layoutIfNeeded()
            let visibleIDs = cv.indexPathsForVisibleItems.compactMap { dataSource.itemIdentifier(for: $0) }
            guard !visibleIDs.isEmpty else { return }
            var refresh = dataSource.snapshot()
            refresh.reconfigureItems(visibleIDs)
            dataSource.apply(refresh, animatingDifferences: false)
        }

        /// Re-host bean hide/show onto every realised grid cell when `streamBeansHidden` flips (peek / Focus /
        /// spine). Re-applies the snapshot with NEW diffable item identifiers (`Item.beansHidden` epoch) so
        /// every cell is deleted + inserted fresh — stronger than `reconfigureItems` / `reloadItems`, which on
        /// device could leave stale `UIHostingConfiguration` capsule subtrees painted even when the HUD reads
        /// hidden=1 (build 1181 / #589). Deferred one runloop so a structural `rebuildSnapshot` apply settles
        /// first. Called from `updateUIView` AFTER `rebuildSnapshot`.
        func refreshVisibleCellsIfBeansHiddenChanged() {
            let now = model.streamBeansHidden
            guard lastStreamBeansHidden != now else { return }
            lastStreamBeansHidden = now
            reapplySnapshotForBeansHiddenFlip()
        }

        /// Map blob ids to diffable items at the current beans-hidden epoch.
        private func diffableItems(_ blobIDs: [BlobID]) -> [Item] {
            blobIDs.map { Item(blobID: $0, beansHidden: model.streamBeansHidden) }
        }

        /// Build a snapshot from `appliedSections` with item identifiers at the current `streamBeansHidden`.
        private func beansEpochSnapshot() -> NSDiffableDataSourceSnapshot<Section, Item> {
            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            for entry in appliedSections {
                snapshot.appendSections([entry.section])
                snapshot.appendItems(diffableItems(entry.items), toSection: entry.section)
            }
            return snapshot
        }

        /// Re-apply the snapshot with a new beans-hidden epoch on every item id — IN PLACE, no scroll.
        /// Follows with a blunt `reloadData()` on device because delete+insert alone can still leave stale
        /// `UIHostingConfiguration` capsule layers painted (build 1184 / #590 insufficient).
        private func reapplySnapshotForBeansHiddenFlip() {
            guard let dataSource else { return }
            guard !appliedSections.isEmpty else {
                lastBeansHiddenReconfiguredCount = 0
                return
            }
            let itemCount = appliedSections.reduce(0) { $0 + $1.items.count }
            collectionView?.layoutIfNeeded()
            DispatchQueue.main.async { [weak self] in
                guard let self, let dataSource = self.dataSource, let cv = self.collectionView else { return }
                cv.layoutIfNeeded()
                let snapshot = self.beansEpochSnapshot()
                guard !snapshot.itemIdentifiers.isEmpty else {
                    self.lastBeansHiddenReconfiguredCount = 0
                    return
                }
                self.lastBeansHiddenReconfiguredCount = itemCount
                dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
                    guard let self, let cv = self.collectionView else { return }
                    cv.reloadData()
                }
            }
        }

        /// TEST HOOK — flat blob ids in the current diffable snapshot (for unit tests). Production never reads it.
        func currentDiffableItems() -> [Item] {
            dataSource?.snapshot().itemIdentifiers ?? []
        }

        // MARK: Data source + cell / header registration

        func makeDataSource(for collectionView: UICollectionView) {
            // ONE cell registration hosting the ported SwiftUI body via `UIHostingConfiguration`. `isFeed` is
            // captured EXPLICITLY here from the live `model.isFeedLevel` and passed into the body as a stored
            // value — NOT read reactively inside the body. This is load-bearing for the stale-shape fix: a
            // `UIHostingConfiguration` diffs its content and only re-lays-out the hosted body when that content
            // changes; a body that merely READS `model.isFeedLevel` internally is byte-identical across a zone
            // flip (same `entry`, same `model`), so the host considers it unchanged and keeps the OLD frame —
            // which is why some reused cells stayed 4:3 among the squares until a scroll recycled them. Capturing
            // `isFeed` as an explicit value means a zone flip changes the config (true→false), so the follow-up
            // `reconfigureItems` (in `rebuildSnapshot`) rebuilds every realised cell's body at the new shape IN
            // PLACE — no scroll. The body still observes `model` for the placeholder→image swap + chrome.
            let cellReg = UICollectionView.CellRegistration<UICollectionViewCell, Item> {
                [weak self] cell, _, item in
                guard let self, let entry = self.entry(for: item.blobID) else {
                    cell.contentConfiguration = nil
                    return
                }
                let isFeed = self.model.isFeedLevel
                let beansHidden = item.beansHidden
                cell.backgroundColor = .clear
                // Clip the hosted content to the cell bounds so nothing a transient size mismatch produces (e.g.
                // a stale-zone body briefly larger than its frame during a grid<->feed re-grain) can spill over a
                // neighbouring cell. The layout owns the frame; this guarantees the PIXELS stay inside it.
                cell.contentView.clipsToBounds = true
                cell.contentView.layer.masksToBounds = true
                // Drop the prior hosting controller before assigning a new config — `reconfigureItems` on device
                // can leave the old SwiftUI subtree (metadata capsules) painted even when `beansHidden` flips.
                cell.contentConfiguration = nil
                cell.contentView.subviews.forEach { $0.removeFromSuperview() }
                cell.contentConfiguration = UIHostingConfiguration {
                    StreamGridCellBody(entry: entry, model: self.model, isFeed: isFeed, beansHidden: beansHidden)
                        // Force a new SwiftUI identity on hide/show so the capsule branch unmounts reliably.
                        .id("\(entry.id.uuidString)-beans-\(beansHidden)")
                }
                .margins(.all, 0)
            }

            // The bucket-section HEADER — a one-line label hosting the SAME `model.bucketLabel(...)`/dayLabel text
            // the eager grid's `ClusterBlock` shows. SEAM NOTE: the logical-window label fix is a SEPARATE
            // stacked item; here we just render WHATEVER the model returns for the bucket's entries — no label
            // logic of our own — so when that fix lands the model changes and this header follows for free.
            let headerReg = UICollectionView.SupplementaryRegistration<UICollectionViewCell>(
                elementKind: StreamGridLayout.headerKind) { [weak self] header, _, indexPath in
                guard let self else { header.contentConfiguration = nil; return }
                let entries = self.sectionEntries(at: indexPath.section)
                header.backgroundColor = .clear
                header.contentConfiguration = UIHostingConfiguration {
                    StreamGridBucketHeader(text: self.model.bucketLabel(entries))
                }
                .margins(.all, 0)
            }

            let source = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
                collectionView, indexPath, id in
                collectionView.dequeueConfiguredReusableCell(using: cellReg, for: indexPath, item: id)
            }
            source.supplementaryViewProvider = { collectionView, kind, indexPath in
                guard kind == StreamGridLayout.headerKind else { return nil }
                return collectionView.dequeueConfiguredReusableSupplementary(using: headerReg, for: indexPath)
            }
            dataSource = source
        }

        // MARK: Snapshot build — feed (one section) vs zoomed (bucket sections)

        /// Build the snapshot for the CURRENT zoom and apply it. At the Feed floor (`isFeedLevel`) it is a single
        /// `.feed` section over `model.visible`; zoomed it is one `.bucket(BucketScrollID)` section per
        /// `model.clusters()` group (newest-first), with the composite key as the Section id. Also refreshes the
        /// layout's `sectionItemCounts` (the per-section member counts it wraps the grids from) and the
        /// `rungPosition`, so the layout and the snapshot are always rebuilt together off the same model state.
        func rebuildSnapshot(animatingDifferences: Bool) {
            guard let dataSource else { return }
            let sections = currentSectionModel()
            appliedSections = sections

            // Keep the layout's zoom scalar in lock-step with the live model EVERY call (`didSet`-guarded, so it
            // only invalidates when it actually moved). A pure zoom tick reflows the layout through here even when
            // the diffable apply below is skipped. (`sectionItemCounts` is set too for source compat, but the
            // layout no longer READS it — it lays out from the data source — so it can't desync the layout.)
            gridLayout?.sectionItemCounts = sections.map { $0.items.count }
            gridLayout?.rungPosition = model.visibleRungPosition

            // SKIP the contending apply when the section + item id STRUCTURE is unchanged from the last applied
            // snapshot. `updateUIView` re-runs on every `@Published zoomScale` publish (the `@ObservedObject` model
            // mutated by `applyPinch`), so without this guard a PURE zoom tick — same sections, same ids, only the
            // scale moved — would fire an ANIMATED `apply(animatingDifferences: true)` that contends with the
            // animation-free `invalidateLayout()` the pinch path drives, re-introducing the per-tick stutter the
            // pinch path deliberately avoids. A real change (arrival / retract / a Feed<->zoomed re-grain) shifts
            // the fingerprint and still applies.
            let fingerprint = Dictionary(sections.map { ($0.section, $0.items) }, uniquingKeysWith: { a, _ in a })
            if fingerprint == appliedFingerprint { return }
            appliedFingerprint = fingerprint

            // Flip the layout's STRUCTURAL zone to match the snapshot we are about to apply — set ONLY here, on a
            // real apply, so the layout's feed-vs-grid block can never lead the vended sections. (`rungPosition`
            // stays the per-tick SIZING input; this is the committed level that decided the section shape.)
            gridLayout?.appliedIsFeedZone = model.isFeedLevel

            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            for entry in sections {
                snapshot.appendSections([entry.section])
                snapshot.appendItems(diffableItems(entry.items), toSection: entry.section)
            }

            // Detect a ZONE FLIP — the cause of the stale cell SHAPE. A re-grain moves the same blob ids between
            // the `.feed` section and `.bucket` sections; diffable treats that as a MOVE, so the cell is REUSED
            // and its `UIHostingConfiguration` body does NOT re-evaluate `model.isFeedLevel` (SwiftUI saw no
            // change to THAT instance's data), keeping the stale 4:3/3:4 shape among the squares until a scroll
            // recycles it (Carl's "scroll away and back fixes it" tell).
            let nowFeed = model.isFeedLevel
            let zoneFlipped = appliedZoneWasFeed.map { $0 != nowFeed } ?? false
            appliedZoneWasFeed = nowFeed
            // The count of items the zone-flip follow-up WILL reconfigure (the whole snapshot), recorded
            // synchronously so the unit test reads it deterministically right after `rebuildSnapshot`.
            lastReconfiguredCount = zoneFlipped ? snapshot.itemIdentifiers.count : 0

            appliedCount += 1
            // Do NOT set `lastStreamBeansHidden` here — `refreshVisibleCellsIfBeansHiddenChanged` owns that
            // latch so a structural apply in the same `updateUIView` tick cannot skip the beans epoch re-apply.
            // Apply the STRUCTURAL change first (the section move). Then, on a zone flip, a SEPARATE follow-up
            // apply reconfigures EVERY item — NOT folded into the structural apply, because a `reconfigureItems`
            // on an id that is simultaneously being MOVED is skipped (the move animation wins), which is exactly
            // why a few moved cells kept the old shape. Reconfiguring in a second, settled apply re-runs the cell
            // registration for every realised cell, rebuilding its body at the new zone IN PLACE — no scroll.
            dataSource.apply(snapshot, animatingDifferences: animatingDifferences) { [weak self] in
                guard zoneFlipped, let self, let dataSource = self.dataSource else { return }
                self.collectionView?.layoutIfNeeded()
                var refresh = dataSource.snapshot()
                guard !refresh.itemIdentifiers.isEmpty else { return }
                refresh.reconfigureItems(refresh.itemIdentifiers)
                dataSource.apply(refresh, animatingDifferences: false)
            }
        }

        /// FEED-section apply over an EXPLICIT entry array — the Slice 0 entry point, kept so the Slice 0 tests
        /// (which drive a single feed section from a passed-in, possibly-shrunk array) still exercise the snapshot
        /// + the IndexPath ⇄ BlobID mapping. Production now always goes through `rebuildSnapshot` (zoom-aware);
        /// this is the narrow single-section path the tests assert against.
        func apply(_ entries: [StreamEntry], animatingDifferences: Bool) {
            guard let dataSource else { return }
            let ids = entries.map { $0.id }
            appliedSections = [(.feed, ids)]
            // Keep the fingerprint in step with this direct apply so a later `rebuildSnapshot` yielding the SAME
            // single feed section doesn't skip on a stale fingerprint (the two snapshot entry points must agree).
            appliedFingerprint = [.feed: ids]
            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            snapshot.appendSections([.feed])
            snapshot.appendItems(diffableItems(ids), toSection: .feed)
            gridLayout?.sectionItemCounts = [ids.count]
            // This path applies the single `.feed` section, so the layout's structural zone is the Feed zone.
            gridLayout?.appliedIsFeedZone = true
            dataSource.apply(snapshot, animatingDifferences: animatingDifferences)
        }

        /// The (section, ordered ids) model for the current zoom — the SINGLE place the feed-vs-bucket section
        /// shape is decided. Pure; also unit-tested. At the Feed floor a single `.feed` section over
        /// `model.visible`; zoomed, one `.bucket` section per `model.clusters()` group, keyed by the same
        /// `BucketScrollID` composite the eager grid uses (key + head + count).
        func currentSectionModel() -> [(section: Section, items: [BlobID])] {
            if model.isFeedLevel {
                return [(.feed, model.visible.map { $0.id })]
            }
            return model.clusters().map { cluster in
                let ids = cluster.entries.map { $0.id }
                let head = cluster.entries.first?.id ?? BlobID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0))
                let scrollID = BucketScrollID(key: cluster.key, head: head, count: cluster.entries.count)
                return (.bucket(scrollID), ids)
            }
        }

        /// The sections in order, as last applied — the SAME source of truth the IndexPath ⇄ BlobID mapping (and
        /// its tests) read from, not a re-derived model state that could have moved on between an apply and a
        /// scroll callback, and not the data source's possibly-not-yet-committed snapshot.
        func currentSections() -> [(section: Section, items: [BlobID])] { appliedSections }

        /// The flat feed item order across all applied sections — kept for the Slice 0 tests + the feed-level
        /// callers that reason about the whole visible list.
        func currentItems() -> [BlobID] { appliedSections.flatMap { $0.items } }

        /// The `StreamEntry` for a blob id, resolved off the live visible set. nil if the id has left the feed
        /// (a retract / expiry between an apply and a cell build) — the cell then renders empty rather than crash.
        private func entry(for id: BlobID) -> StreamEntry? {
            model.visible.first { $0.id == id }
        }

        /// The entries of the bucket section at `section`, in order — what the header label is built from. Empty
        /// for the Feed section (no headers there) or an out-of-range index (a stale supplementary callback).
        private func sectionEntries(at section: Int) -> [StreamEntry] {
            guard appliedSections.indices.contains(section) else { return [] }
            let ids = appliedSections[section].items
            let lookup = Dictionary(model.visible.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return ids.compactMap { lookup[$0] }
        }

        /// Map an `IndexPath` to its blob id via the applied snapshot (the inverse of the section build). nil for
        /// an out-of-range path (a stale callback after a shrink); used by `willDisplay` + prefetch.
        func blobID(at indexPath: IndexPath) -> BlobID? {
            guard appliedSections.indices.contains(indexPath.section) else { return nil }
            let items = appliedSections[indexPath.section].items
            guard items.indices.contains(indexPath.item) else { return nil }
            return items[indexPath.item]
        }

        // MARK: Delegate — on-appear decrypt

        /// The on-appear decrypt hook — the `UICollectionView` analogue of the eager row's `.onAppear`. As a cell
        /// is about to be shown we ask the model to decrypt that blob for DISPLAY (cache-fronted + de-duped +
        /// limiter-bounded inside the model). The hosted body then swaps the placeholder for the image reactively.
        func collectionView(_ collectionView: UICollectionView,
                            willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            guard let id = blobID(at: indexPath) else { return }
            model.ensureDecryptedForDisplay(id)
        }

        // MARK: Scroll — re-host the Timeline Spine + ViewTime heatmap onto the grid's scroll
        //
        // The eager grid drove the spine through SwiftUI `@State` (`applyAutoTrack` + the per-block geometry
        // reporters). The `UICollectionView` owns its own scroll, so the SAME two jobs run here on every scroll
        // tick — exactly the brief's "hook `scrollViewDidScroll` -> applyAutoTrack + the visible-cell share block":
        //   1. FEED → THUMB auto-track: publish the live scroll fraction + viewport-proportional thumb height to
        //      the model (the `gridScrollFraction` / `gridThumbHeightFraction` bridge), which the re-hosted spine
        //      binds to. Same pure `TimelineSpineGeometry` maths the eager path uses.
        //   2. ViewTime area shares + spine mark HEIGHTS: walk the laid-out cells, fold them into per-SECTION
        //      blocks (a feed photo = a one-member block; a bucket section = its member ids), each carrying its
        //      visible-area share AND its MEASURED rendered height, and hand them to `model.setVisibleBlocks`. The
        //      measured height is what fixes the masonry spine map (CROP-RELAX (b)) — the spine's
        //      `spineMarkWeights` prefers the measured height over the square-grid estimate.
        // PRIVACY: pure on-device UI — `scrollViewDidScroll` reads only laid-out frames + the model's in-memory
        // decrypt supply; no protocol, no server field, nothing synced.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            publishAutoTrack(scrollView)
            publishVisibleBlocks(scrollView)
        }

        /// FEED → THUMB (the auto-track half). Maps the collection view's live scroll offset onto the spine's
        /// scroll fraction + viewport-proportional thumb height via the model bridge, using the SAME pure geometry
        /// the eager path's `applyAutoTrack` / `recomputeThumbHeight` use. `offsetMinY` matches
        /// `autoTrackFraction`'s sign convention (0 at the top, negative as the content scrolls up) by negating the
        /// content offset against the top inset. The model stands the write down while the thumb is being dragged.
        private func publishAutoTrack(_ scrollView: UIScrollView) {
            let viewport = scrollView.bounds.height
            let content = scrollView.contentSize.height
            // The scrollable offset measured from the resting top (= -adjustedContentInset.top). 0 at rest,
            // growing positive as the feed scrolls up; negate to the `autoTrackFraction` convention.
            let offsetFromTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            model.gridPublishScroll(offsetMinY: -offsetFromTop, viewport: viewport, content: content)
        }

        /// ViewTime area shares + spine mark HEIGHTS (the visible-cell share block). Folds the laid-out cells into
        /// one `ViewTimeBlockShare` per SECTION — its member photo ids, the section's total visible-area share of
        /// the viewport, and the section's MEASURED rendered height (the union of its cell frames). At the Feed
        /// level each section is one photo (a one-member block, byte-identical accrual to the eager feed row); a
        /// bucket section carries all its photos so the dwell splits across them. Handing the MEASURED height to
        /// `model.setVisibleBlocks` is the masonry spine fix (CROP-RELAX (b)): the spine then maps a 2-up masonry
        /// section by its true variable-aspect column height, not the square-grid estimate.
        private func publishVisibleBlocks(_ scrollView: UIScrollView) {
            let viewport = scrollView.bounds.height
            guard viewport > 0, let cv = collectionView else { model.setVisibleBlocks([]); return }
            let layout = cv.collectionViewLayout
            // The visible window in CONTENT space (what the area share intersects against).
            let visibleTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            let visibleBottom = visibleTop + viewport

            var blocks: [ViewTimeBlockShare] = []
            blocks.reserveCapacity(appliedSections.count)
            for (sectionIndex, applied) in appliedSections.enumerated() {
                guard !applied.items.isEmpty else { continue }
                // Union the section's cell frames into one rect — its full rendered extent (the masonry's tallest
                // column falls straight out of the cells' max-Y). A section whose cells are not yet laid out (just
                // scrolled into existence) is skipped this tick; the next scroll tick measures it.
                var sectionRect: CGRect?
                for item in applied.items.indices {
                    let path = IndexPath(item: item, section: sectionIndex)
                    guard let attrs = layout.layoutAttributesForItem(at: path) else { continue }
                    sectionRect = sectionRect.map { $0.union(attrs.frame) } ?? attrs.frame
                }
                guard let rect = sectionRect else { continue }
                // Visible-area share = the section's on-screen vertical fraction of the viewport (the same area
                // weighting the eager `blockAreaReporter` emits — a full-bleed section ~1.0, a half-scrolled one
                // by its visible height, an off-screen one 0).
                let top = max(visibleTop, rect.minY)
                let bottom = min(visibleBottom, rect.maxY)
                let visibleH = max(0, bottom - top)
                let share = Double(visibleH / viewport)
                // The MEASURED rendered height (the masonry fix) — the union rect's height, the true extent the
                // spine weights its mark by. Independent of scroll position (it is the laid-out extent, not the
                // clipped-visible height), so a section's mark stays correctly sized whether on- or off-screen.
                blocks.append(ViewTimeBlockShare(members: applied.items, share: max(0, share),
                                                 height: rect.height))
            }
            model.setVisibleBlocks(blocks)
        }

        /// Run the FEED → THUMB + visible-block share/height publish ONCE OUTSIDE a scroll — after the first
        /// layout, a rung crossing, or a snapshot apply — so the spine is correct BEFORE the user scrolls (the
        /// eager path got this for free from its layout-driven preferences). `layoutIfNeeded` forces the layout to
        /// settle so the cell frames + content size are real, not stale. A no-op-safe wrapper over the two scroll
        /// publishers, driven from `updateUIView` + post-apply.
        func publishSpineState() {
            guard model.useCollectionViewGrid, let cv = collectionView else { return }
            cv.layoutIfNeeded()
            publishAutoTrack(cv)
            publishVisibleBlocks(cv)
        }

        // MARK: StreamGridScrolling — DRAG → FEED (the spine thumb drag / tap-to-jump scrolls the grid)

        /// DRAG → FEED: map a spine scroll fraction (0 = newest/top, 1 = oldest/bottom) onto the collection view's
        /// content offset and scroll there — the grid analogue of the eager path's `scrollFeed(to:proxy:)`. The
        /// fraction picks the target SECTION (the same `TimelineSpineGeometry.index(forFraction:count:)` mapping
        /// over the applied section count the spine marks use), and we scroll that section's TOP to the viewport
        /// top (matching the eager `.top` anchor), clamped to the scrollable range. Feeds the auto-track + share
        /// publish right after so the thumb + heatmap settle on the new position immediately (the model stands the
        /// auto-track down while `gridSpineIsDragging`, so this never fights the live drag).
        func scrollGrid(toFraction frac: CGFloat) {
            guard let cv = collectionView, !appliedSections.isEmpty else { return }
            let count = appliedSections.count
            guard let sectionIdx = TimelineSpineGeometry.index(forFraction: frac, count: count) else { return }
            cv.layoutIfNeeded()
            // The target = the FIRST item of the target section (its header pins just above it). Scroll that
            // cell's top to the viewport top. A section with no laid-out first cell (just re-grained) is skipped.
            let path = IndexPath(item: 0, section: sectionIdx)
            guard let attrs = cv.collectionViewLayout.layoutAttributesForItem(at: path) else { return }
            let headerH = StreamLayoutEstimate.headerHeight + StreamLayoutEstimate.headerToGridSpacing
            // Land the section header (if any) at the top, else the cell itself — subtract the header band when
            // zoomed (bucket sections carry a header); at the Feed level there is no header so the band is unused.
            let targetTop = attrs.frame.minY - (model.isFeedLevel ? 0 : headerH)
            let minY = -cv.adjustedContentInset.top
            let maxY = max(minY, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
            let clamped = min(maxY, max(minY, targetTop - cv.adjustedContentInset.top))
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: clamped), animated: false)
        }

        // MARK: Prefetch — warm the look-ahead window

        /// Warm the look-ahead the moment the collection view predicts these cells are coming, at `.utility` so it
        /// never contends with the visible cells' `.userInitiated` decrypts. We map each prefetch IndexPath to its
        /// blob id and warm it directly; the model's own `prefetchAround` (index-keyed look-ahead) is also nudged
        /// from the first FLAT index so the window matches the eager grid's behaviour.
        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            for indexPath in indexPaths {
                guard let id = blobID(at: indexPath) else { continue }
                model.ensureDecryptedForDisplay(id, priority: .utility)
            }
            if let first = indexPaths.compactMap({ flatIndex(of: $0) }).min() {
                model.prefetchAround(index: first)
            }
        }

        /// No-op on cancel: the model's `DecryptLimiter` cancels a suspended acquire when the cell leaves, so
        /// there is nothing extra to tear down here.
        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            // Intentionally empty — see the DecryptLimiter note above.
        }

        /// The FLAT index of an IndexPath across the applied sections — the index `model.prefetchAround` reasons
        /// in (it is index-keyed over the whole visible list, not per-section). nil for a stale out-of-range path.
        private func flatIndex(of indexPath: IndexPath) -> Int? {
            guard appliedSections.indices.contains(indexPath.section) else { return nil }
            var base = 0
            for s in 0..<indexPath.section { base += appliedSections[s].items.count }
            let flat = base + indexPath.item
            return flat
        }

        // MARK: Interactive pinch-zoom (Slice 1 — the crux)

        /// The cumulative `recognizer.scale` from the LAST tick — we derive the INCREMENTAL factor as
        /// `scale / lastScale` exactly as the eager path's `value / lastMagnification` does, so the model's
        /// `applyPinch` receives the same per-tick factor it expects. Reset to 1 on .began / .ended.
        private var lastPinchScale: CGFloat = 1

        /// FOCAL-POINT ANCHOR (build-1060+ continuous-column zoom). As the columns re-wrap under a pinch the photo
        /// under the user's fingers must NOT drift. On `.began` we capture the item nearest the pinch centroid and
        /// its on-screen Y (its `frame.midY - contentOffset.y`); on every tick after the layout re-computes we set
        /// `contentOffset.y` so that the SAME item's new `frame.midY` lands back at that on-screen Y (clamped to
        /// the valid content bounds). This pins the focal cell in place across a column crossing — the classic
        /// re-wrap drift trap. `nil` between gestures (no anchoring outside a live pinch).
        private var focalAnchorIndexPath: IndexPath?
        /// The on-screen Y (in the collection view's bounds space) the focal anchor cell's `midY` must hold for the
        /// life of the gesture — sampled once from the pinch centroid on `.began`. `nil` between gestures.
        private var focalAnchorScreenY: CGFloat?

        /// The zone this pinch gesture STARTED in — sampled ONCE on `.began` and held for the gesture's life, so a
        /// gesture can't grant itself crossing permission mid-flight (the guarded gate, founder choice (a)). A
        /// spread that REACHES the Feed floor only crosses into Focus if it BEGAN on the floor (`.boundary`); a
        /// spread that began up-stream (`.browse`) clamps at the floor with the boundary haptic. Mirrors the eager
        /// path's `pinchStartZone`. `nil` between gestures.
        private var pinchStartZone: FocusHandoff.GestureStartZone?

        /// One-shot latch so the CLAMP boundary haptic fires ONCE per gesture (not every `.changed` tick the spread
        /// is held against the floor). Mirrors the eager path's `firedBoundaryHaptic`. Reset on `.began` / `.ended`.
        private var firedBoundaryHaptic = false

        /// One-shot latch so the Feed->Focus CROSSING fires ONCE per gesture. The gate keeps routing `.enterFocus`
        /// every `.changed` tick while the fingers stay spread past the floor (Focus is a SwiftUI overlay — it does
        /// NOT cancel this live recognizer, and `.enterFocus` never moves `zoomScale`, so `isFeedLevel` stays true
        /// and the gate keeps returning `.enterFocus`). Without this latch the crossing would re-fire boundaryGate +
        /// navTap + select + decrypt + a fresh `withAnimation` EVERY frame. The eager path is immune via its
        /// `guard focusedID == nil else { return }`; this is the grid's equivalent. Reset on `.began` / `.ended`.
        private var crossedToFocusThisGesture = false

        /// TEST HOOK — the LAST pinch-gate outcome `applyZoom` routed to (so a unit test can assert a spread-past-
        /// floor reached `.enterFocus` and a confined spread reached `.clampAtFeedFloor`, without a live recognizer).
        /// Production never reads it. `nil` until the first routed tick.
        private(set) var lastPinchOutcome: FocusHandoff.StreamPinchOutcome?

        /// TEST HOOK — set true the moment the gate's `.enterFocus` branch fired the boundary haptic + invoked
        /// `onFocus` (the Feed<->Focus crossing). The SIM verifies the gate-haptic PATH is hit by reading this;
        /// the haptic FEEL itself is device-only. Production never reads it.
        private(set) var didEnterFocusViaPinch = false

        /// THE PINCH HANDLER. On every .changed tick: derive the incremental factor and route it through the gate
        /// (`FocusHandoff.streamPinch`). The continuous zoom rides the `.stream` branch — `model.applyPinch`, push
        /// `model.visibleRungPosition` onto the layout, `invalidateLayout()` so the cells smoothly grow / shrink +
        /// reflow columns under the fingers (pure frame math + a GPU rescale of the one cached <=1024px bitmap, NO
        /// re-decode — the transition that kills the thermal bug). A SPREAD-PAST-THE-FEED-FLOOR now crosses the
        /// GATE into Focus (peek/Focus/gate re-host): a gesture that BEGAN on the floor routes to `.enterFocus`,
        /// fires the boundary haptic, and raises Focus via `onFocus`; a gesture that began up-stream clamps at the
        /// floor with the boundary haptic (the hard stop). The start zone is sampled ONCE on `.began`. On .ended we
        /// settle to the resting rung (no snap — Carl 2026-06-30).
        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .began:
                lastPinchScale = recognizer.scale
                // Sample the start zone ONCE — at the floor the gesture sits ON the boundary (may cross into
                // Focus); above the floor it is a browse gesture (confined, clamps at the floor).
                let atFloor = model.isFeedLevel && model.zoomScale <= StreamZoomScale.minScale + 0.0001
                pinchStartZone = FocusHandoff.entryStartZone(isAtFeedFloor: atFloor)
                firedBoundaryHaptic = false
                crossedToFocusThisGesture = false
                didEnterFocusViaPinch = false
                // Capture the FOCAL ANCHOR — the cell under the pinch centroid + its on-screen Y — so the columns
                // can re-wrap under the fingers without the focal photo drifting (set every tick after the layout
                // re-computes, in `applyFocalAnchor`).
                captureFocalAnchor(recognizer: recognizer)
            case .changed:
                let raw = recognizer.scale
                let factor = lastPinchScale > 0 ? raw / lastPinchScale : 1
                lastPinchScale = raw
                applyZoom(factor: factor)
            case .ended, .cancelled, .failed:
                lastPinchScale = 1
                pinchStartZone = nil
                firedBoundaryHaptic = false
                crossedToFocusThisGesture = false
                focalAnchorIndexPath = nil    // no anchoring outside a live pinch — a fresh gesture re-captures
                focalAnchorScreenY = nil
                settleZoom()
            default:
                break
            }
        }

        /// Route ONE pinch tick through the zoom gate and apply it. The start zone (sampled once on `.began`,
        /// `pinchStartZone`) decides whether a spread that reaches the Feed floor CROSSES into Focus
        /// (`.boundary` — began on the floor) or CLAMPS at it (`.browse` — began up-stream). SELECT MODE forces
        /// the `.stream` arm: the column-density ramp still works (Carl's locked UX), but a spread never crosses
        /// into Focus — it just clamps at the floor. Every applied tick re-syncs the layout scalar + invalidates
        /// so the cells reflow live.
        private func applyZoom(factor: CGFloat) {
            let atFloor = model.isFeedLevel && model.zoomScale <= StreamZoomScale.minScale + 0.0001
            // The start zone was sampled on `.began`; default to `.browse` (confined — clamps at the floor) for
            // any tick that somehow arrives before a `.began` (defensive — never crosses by accident).
            let zone = pinchStartZone ?? .browse
            let routed = routePinch(factor: factor, isAtFeedFloor: atFloor, startZone: zone)
            lastPinchOutcome = routed
            switch routed {
            case .stream:
                let beforeFeed = model.isFeedLevel
                model.applyPinch(factor: factor)
                gridLayout?.rungPosition = model.visibleRungPosition
                // CONTINUOUS COLUMN-COUNT REFLOW (build-1060+). The >=3-column grid sizes cells off the continuous
                // `cellSize` ramp + a `round(continuousColumns)` justified column count, so a bare `invalidateLayout()`
                // IS the smooth reflow — the cells shrink/grow continuously and the column count flips at the
                // midpoint. The reflow then re-pins the focal anchor so the photo under the fingers doesn't drift as
                // the columns re-pack.
                reflowLayoutForZoomTick()
                // A Feed<->zoomed crossing changes the SECTION shape (one section ⇄ bucket sections), so the
                // snapshot must rebuild, not just the layout. Mid-gesture so the re-grain happens under the
                // fingers, animation-free (a diff each tick would stutter the pinch).
                if model.isFeedLevel != beforeFeed {
                    rebuildSnapshot(animatingDifferences: false)
                }
            case .enterFocus:
                // A spread that BEGAN on the Feed floor crosses the GATE into Focus. The grid pinch has no photo
                // under the fingers (the pinch is on the whole feed), so Focus opens on the SELECTED photo if
                // there is one, else the newest visible (top of the feed) — the same target the eager no-arg
                // `enterFocus()` resolves. The boundary haptic marks the crossing (the rung-detent tick stays OFF,
                // Carl removed it). The `onFocus` closure raises the existing `FocusModeView` (same overlay the
                // eager path + the double-tap use). One-shot per gesture via the `crossedToFocusThisGesture` latch
                // inside `enterFocusFromPinch`: the gate keeps routing `.enterFocus` every `.changed` tick while the
                // fingers stay spread past the floor — Focus is a SwiftUI OVERLAY that does NOT cancel this live
                // recognizer, and `.enterFocus` never moves `zoomScale`, so `isFeedLevel` stays true and the gate
                // never falls to `.stream`. The latch is what stops boundaryGate + onFocus from re-firing per frame
                // (the grid's equivalent of the eager path's `guard focusedID == nil else { return }`).
                enterFocusFromPinch()
            case .clampAtFeedFloor:
                // Confined to browse — a spread that began up-stream HOLDS at the Feed floor (the hard stop) and
                // buzzes the boundary haptic ONCE. The model already clamps to minScale, so not driving past the
                // floor IS the clamp; we only fire the haptic.
                if !firedBoundaryHaptic {
                    firedBoundaryHaptic = true
                    Haptics.boundaryGate()
                }
            }
        }

        /// The grid COLUMN COUNT at the current zoom + width — read off the SAME `StreamLayoutEstimate.columns`
        /// the layout lays out from, so "did the column count cross a boundary?" is answered against the truth the
        /// reflow will produce. At the Feed floor it is 1 (one big photo per row). Returns 1 for a zero width
        /// (degenerate, pre-layout) so a crossing is never falsely reported before the view has a size.
        func currentColumnCount() -> Int {
            guard let cv = collectionView else { return 1 }
            let feedWidth = max(0, cv.bounds.width - StreamView.contentHPadding * 2)
            guard feedWidth > 0 else { return 1 }
            if model.isFeedLevel { return 1 }
            return max(1, StreamLayoutEstimate.columns(feedWidth: feedWidth,
                                                       rungPosition: model.visibleRungPosition))
        }

        /// Reflow the layout for ONE continuous-zoom tick. The >=3-column grid sizes its cells off the continuous
        /// `cellSize` ramp + a `round(continuousColumns)` justified column count, so a bare `invalidateLayout()` IS
        /// the smooth reflow — the cells shrink/grow continuously and the column count flips at the perceptually-best
        /// midpoint. (The prior build-1060 attempt wrapped a column crossing in a 0.22s `UIView.animate`; that was
        /// clobbered by the per-tick invalidate and is gone.) We then FORCE the layout to recompute (`layoutIfNeeded`)
        /// and re-pin the focal anchor so the photo under the fingers doesn't drift as the columns re-pack — the
        /// `layoutIfNeeded` is required because `invalidateLayout` recomputes lazily, so without it the anchor would
        /// read STALE pre-invalidate frames and over/under-correct the offset.
        private func reflowLayoutForZoomTick() {
            guard let layout = gridLayout, let cv = collectionView else { return }
            layout.invalidateLayout()
            cv.layoutIfNeeded()   // force `prepare()` so the focal anchor reads the FRESH frames, not stale ones
            applyFocalAnchor()
        }

        /// Capture the FOCAL ANCHOR at the START of a pinch — the cell nearest the pinch centroid and the on-screen
        /// Y its `midY` currently sits at. Held for the gesture so every reflow tick can pin that cell in place
        /// (`applyFocalAnchor`). A centroid that lands in a gap (no cell) clears the anchor, so we simply don't
        /// anchor that gesture (the reflow still runs, just without the pin). Only meaningful in the grid zone — at
        /// the Feed floor the column count is 1 and there is nothing to re-wrap.
        private func captureFocalAnchor(recognizer: UIPinchGestureRecognizer) {
            guard let cv = collectionView else { focalAnchorIndexPath = nil; focalAnchorScreenY = nil; return }
            let centroid = recognizer.location(in: cv)   // the two-touch centroid in the cv's content space
            guard let indexPath = cv.indexPathForItem(at: centroid),
                  let attrs = cv.collectionViewLayout.layoutAttributesForItem(at: indexPath) else {
                focalAnchorIndexPath = nil
                focalAnchorScreenY = nil
                return
            }
            focalAnchorIndexPath = indexPath
            // On-screen Y = the cell's content-space midY minus the current scroll offset. Holding this constant
            // across the gesture is what keeps the focal photo under the fingers as the columns re-wrap.
            focalAnchorScreenY = attrs.frame.midY - cv.contentOffset.y
        }

        /// Re-pin the focal anchor after a reflow: set `contentOffset.y` so the anchor cell's NEW `frame.midY`
        /// lands back at the on-screen Y captured on `.began`, clamped to the valid content bounds. A no-op when no
        /// anchor is held (no live pinch, or the centroid was in a gap) or the anchor cell no longer has an
        /// attribute (it left the laid-out set). The IndexPath is stable in-zone (a pure pinch doesn't re-grain the
        /// gap-based sections), so the same cell is re-found every tick.
        private func applyFocalAnchor() {
            guard let cv = collectionView,
                  let indexPath = focalAnchorIndexPath,
                  let screenY = focalAnchorScreenY,
                  let attrs = cv.collectionViewLayout.layoutAttributesForItem(at: indexPath) else { return }
            let targetOffsetY = attrs.frame.midY - screenY
            // Clamp into the scrollable range so re-pinning can never over-scroll past either end.
            let minY = -cv.adjustedContentInset.top
            let maxY = max(minY, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
            let clamped = min(maxY, max(minY, targetOffsetY))
            guard abs(clamped - cv.contentOffset.y) > 0.01 else { return }
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: clamped), animated: false)
        }

        /// PURE pinch-gate routing (unit-tested): select mode forces `.stream` (the locked column ramp, never a
        /// Focus crossing); otherwise the `FocusHandoff.streamPinch` gate decides. Split from `applyZoom` so the
        /// gate path is testable without a live recognizer.
        func routePinch(factor: CGFloat, isAtFeedFloor: Bool,
                        startZone: FocusHandoff.GestureStartZone) -> FocusHandoff.StreamPinchOutcome {
            model.selectMode
                ? .stream
                : FocusHandoff.streamPinch(factor: factor, isAtFeedFloor: isAtFeedFloor, startZone: startZone)
        }

        /// Cross the GATE into Focus from the pinch — fire the boundary haptic, resolve the grid focus target
        /// (selected else newest visible), and raise Focus via `onFocus`. ONE-SHOT per gesture: the
        /// `crossedToFocusThisGesture` latch (set here, reset on the recognizer's `.began` / `.ended`) makes the
        /// SECOND and every later `.enterFocus` tick of the SAME spread a no-op, so boundaryGate + navTap + select +
        /// decrypt + a fresh `withAnimation` fire EXACTLY ONCE at the crossing rather than every frame the fingers
        /// stay past the floor. Marks `didEnterFocusViaPinch` so the SIM can verify the gate-haptic PATH is hit (the
        /// haptic feel itself is device-only). A no-op if the feed is empty (no target).
        private func enterFocusFromPinch() {
            guard !crossedToFocusThisGesture else { return }   // already crossed this gesture — don't re-fire
            guard let target = model.selectedID ?? model.visible.first?.id else { return }
            crossedToFocusThisGesture = true
            Haptics.boundaryGate()   // the gate CROSSING — heavy, distinct from the (removed) rung-detent tick
            didEnterFocusViaPinch = true
            onFocus(target)
        }

        /// Lift-off settle — CONTINUOUS ZOOM, NO SNAP (Carl 2026-06-30). The model's `zoomScale` STAYS exactly
        /// where the pinch left it — there is no animation back to an integer rung, so the photos stay the size
        /// your fingers left them (the "collapse on release" was the rung snap; this removes it). We only persist
        /// the nearest coarse level + flash the honest column-count readout (`settleZoomNoSnap`), then re-assert
        /// the layout at the RESTING `rungPosition` (no scale change, so this just commits the final frame). The
        /// grouping is gap-based + decoupled from zoom, so there is no bucket re-grain to settle onto here — the
        /// feed-vs-grid SECTION shape is still driven mid-gesture by `applyZoom` when the Feed floor is crossed.
        private func settleZoom() {
            model.settleZoomNoSnap(feedWidth: settleFeedWidth())
            gridLayout?.sectionItemCounts = appliedSections.map { $0.items.count }
            // No animated scale move — the rung position is already at rest (the pinch left it there). A single
            // invalidate commits the final layout at that resting size.
            gridLayout?.rungPosition = model.visibleRungPosition
            gridLayout?.invalidateLayout()
            collectionView?.layoutIfNeeded()
        }

        /// The feed CONTENT width (points) the column-count readout is computed against — the collection view's
        /// width minus the same horizontal gutters the layout uses, so the "N across" matches the rendered grid.
        private func settleFeedWidth() -> CGFloat {
            let width = collectionView?.bounds.width ?? 0
            return max(0, width - StreamView.contentHPadding * 2)
        }

        // MARK: Tap routing (peek / Focus re-host)

        /// The single-tap recognizer — held so the heart-bail delegate can identify it (the double-tap is allowed
        /// to receive everywhere; only the single tap must yield to the per-cell heart Button).
        weak var heartTap: UITapGestureRecognizer?

        /// SINGLE TAP on a cell. SELECT OFF -> PEEK that photo (raise the existing `StreamPeekOverlay` via the
        /// `onPeek` closure — the SAME overlay the eager grid uses); it does NOT select. SELECT ON -> TOGGLE that
        /// photo's membership in the multi-selection (`model.toggleSelection`) — NOT peek; the cell's lit border +
        /// checkmark (already driven off `model.isSelected`) flips reactively. A tap in a gap (no cell under the
        /// point) is ignored. The `require(toFail:)` on the double-tap means this only fires once the system has
        /// ruled out a second tap, so a double-tap never first flashes a peek/select.
        @objc func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            guard let id = cellID(under: recognizer) else { return }
            routeSingleTap(id)
        }

        /// DOUBLE-TAP a cell -> Focus DIRECTLY on it (Carl's locked rule: a grid double-tap falls straight into
        /// Focus, bypassing peek). Raises the existing `FocusModeView` via the `onFocus` closure. Suppressed in
        /// select mode (locked UX — a tap there only ever toggles selection, never opens Focus), matching the eager
        /// grid's `StreamCellTapGesture`, which attaches no count:2 recognizer when select is on.
        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard !model.selectMode else { return }
            guard let id = cellID(under: recognizer) else { return }
            routeDoubleTap(id)
        }

        /// PURE single-tap routing (unit-tested): SELECT ON -> TOGGLE the id in the multi-selection
        /// (`model.toggleSelection`, NOT peek); SELECT OFF -> PEEK the id through `onPeek`. Split from the recognizer
        /// so the select-vs-peek branch is testable without a live `UITapGestureRecognizer` + hit-test.
        func routeSingleTap(_ id: BlobID) {
            if model.selectMode {
                model.toggleSelection(id)
            } else {
                onPeek(id)
            }
        }

        /// PURE double-tap routing (unit-tested): suppressed in select mode (locked UX), else falls into Focus on
        /// the id through `onFocus`. Split from the recognizer so the tap-vs-double-tap routing is testable.
        func routeDoubleTap(_ id: BlobID) {
            guard !model.selectMode else { return }
            onFocus(id)
        }

        /// The blob id of the cell under a tap recognizer's location, or nil for a tap that landed in a gap /
        /// off any cell. Maps the hit IndexPath back through the applied snapshot.
        private func cellID(under recognizer: UITapGestureRecognizer) -> BlobID? {
            guard let cv = collectionView else { return nil }
            let point = recognizer.location(in: cv)
            guard let indexPath = cv.indexPathForItem(at: point) else { return nil }
            return blobID(at: indexPath)
        }

        // MARK: Drag-to-paint (the select-mode multi-select sweep)

        /// The paint pan — held so the delegate (`gestureRecognizerShouldBegin` + the scroll arbitration) can
        /// identify it. Installed in `makeUIView`; only ever begins while `model.selectMode`.
        weak var paintPan: UIPanGestureRecognizer?

        /// The polarity of the IN-PROGRESS paint sweep, sampled ONCE from the cell the drag began on (nil ⇒ no
        /// sweep this gesture). Mirrors `StreamView`'s `paintMode` state. The START cell sets it via
        /// `model.paintMode(startedOn:)` — begin on UNSELECTED ⇒ `.selecting`, on SELECTED ⇒ `.deselecting`.
        private var paintMode: StreamViewModel.PaintMode?

        /// The last cell the paint sweep applied to — so we don't re-apply (and re-haptic) the same cell on every
        /// move tick or every auto-scroll tick. `applyPaint` is idempotent too, but this keeps the haptic to one
        /// buzz per newly-crossed cell. nil ⇒ no cell painted yet this gesture.
        private var lastPaintedID: BlobID?

        /// The last finger location (in the collection view's own space) the sweep saw — held so the edge
        /// auto-scroll can RE-PAINT under a finger that is parked in an edge band while the content scrolls beneath
        /// it (the DragGesture only fires on MOVE, but auto-scroll must paint the rows that slide under a still
        /// finger). nil ⇒ no sweep finger down this gesture.
        private var lastPaintLocation: CGPoint?

        /// The repeating auto-scroll driver, live only while the painting finger sits in a top/bottom edge band.
        /// Each tick nudges the collection view's `contentOffset` by the live per-tick delta and re-paints the cell
        /// that arrived under the parked finger. Torn down on gesture end / view disappear.
        private var autoScrollTimer: Timer?

        /// The signed auto-scroll velocity (POINTS per second) the live timer applies: <0 scrolls toward the
        /// TOP/newest, >0 toward the BOTTOM/oldest, 0 ⇒ no auto-scroll this frame. Derived each move tick from the
        /// finger's depth into the edge band via `StreamPaintGeometry`'s ramp (the SAME tunables the eager grid
        /// uses), then scaled from the fraction-velocity into the collection view's scrollable point range.
        private var autoScrollVelocity: CGFloat = 0

        /// TEST HOOK — the COUNT of cells the LAST sweep actually painted (a real membership change). Unit tests
        /// read it to assert the start-cell polarity drives select-vs-deselect across the crossed cells.
        /// Production never reads it.
        private(set) var lastPaintedCount: Int = 0

        /// THE PAINT HANDLER. INERT outside select mode (the recognizer never begins there — see
        /// `gestureRecognizerShouldBegin`). On `.began` it samples the sweep polarity from the START cell via
        /// `model.paintMode(startedOn:)` and paints it; on each `.changed` it hit-tests the cell under the finger
        /// (the collection view's OWN `indexPathForItem(at:)` — cleaner than the eager grid's `CellFrameKey`
        /// preference map), paints it idempotently via `model.applyPaint(to:mode:)`, and updates the edge
        /// auto-scroll from the finger's depth into a band; on `.ended` it tears the auto-scroll down.
        @objc func handlePaintPan(_ recognizer: UIPanGestureRecognizer) {
            guard let cv = collectionView else { return }
            switch recognizer.state {
            case .began:
                let location = recognizer.location(in: cv)
                lastPaintLocation = location
                lastPaintedCount = 0
                guard model.selectMode, let startID = cellID(under: location) else { return }
                let mode = model.paintMode(startedOn: startID)
                paintMode = mode
                if model.applyPaint(to: startID, mode: mode) {
                    lastPaintedID = startID
                    lastPaintedCount += 1
                    Haptics.tap()
                }
            case .changed:
                let location = recognizer.location(in: cv)
                lastPaintLocation = location
                if let mode = paintMode, let id = cellID(under: location), id != lastPaintedID {
                    lastPaintedID = id
                    if model.applyPaint(to: id, mode: mode) {
                        lastPaintedCount += 1
                        Haptics.tap()
                    }
                }
                recomputeAutoScroll(fingerY: location.y)
            case .ended, .cancelled, .failed:
                endPaintSweep()
            default:
                break
            }
        }

        /// PURE start-cell polarity routing (unit-tested): sample the sweep mode from the cell the drag began on.
        /// Begin on an UNSELECTED cell ⇒ `.selecting`, on an already-SELECTED cell ⇒ `.deselecting`. A thin pass
        /// through `model.paintMode`, kept here so the start-cell rule is exercised on this surface without a live
        /// recognizer + hit-test.
        func paintStartMode(_ id: BlobID) -> StreamViewModel.PaintMode { model.paintMode(startedOn: id) }

        /// The blob id of the cell under a point in the collection view's coordinate space (the paint hit-test),
        /// or nil for a point in a gap / off any cell. Uses the collection view's OWN `indexPathForItem(at:)` —
        /// the cleaner hit-test the design calls for (no `CellFrameKey` preference map).
        private func cellID(under point: CGPoint) -> BlobID? {
            guard let cv = collectionView, let indexPath = cv.indexPathForItem(at: point) else { return nil }
            return blobID(at: indexPath)
        }

        /// End the paint sweep — tear down the auto-scroll timer + clear the sweep state so no paint state survives
        /// past the gesture (or a view disappear). Idempotent (a no-op if no sweep ran).
        func endPaintSweep() {
            stopAutoScroll()
            paintMode = nil
            lastPaintedID = nil
            lastPaintLocation = nil
        }

        // MARK: Edge auto-scroll — continue the sweep past a screenful

        /// Recompute the edge auto-scroll velocity from the finger's depth into the top/bottom band and start/stop
        /// the timer. Reuses `StreamPaintGeometry.autoScrollVelocity` (the SAME ramp + tunables the eager grid
        /// uses) for a signed FRACTION-per-second, then scales it into POINTS-per-second against the collection
        /// view's scrollable range so the band depth → speed feel matches. Outside both bands the velocity is 0 and
        /// the timer stops.
        private func recomputeAutoScroll(fingerY: CGFloat) {
            guard let cv = collectionView else { stopAutoScroll(); return }
            let viewport = cv.bounds.height
            let fraction = StreamPaintGeometry.autoScrollVelocity(
                fingerY: fingerY, viewportHeight: viewport,
                edgeZone: StreamView.PaintTuning.edgeZoneHeight,
                maxPerSecond: StreamView.PaintTuning.autoScrollMaxFractionPerSecond,
                rampExponent: StreamView.PaintTuning.autoScrollRampExponent)
            // Map the fraction velocity (per second) onto the scrollable POINT range. The eager grid's fraction
            // drives a `scrollFraction` 0...1 over the whole content; here the equivalent is the scrollable height
            // (contentSize - viewport + insets), so an identical fraction yields a proportional point speed.
            let scrollable = max(0, cv.contentSize.height - viewport
                                 + cv.adjustedContentInset.top + cv.adjustedContentInset.bottom)
            autoScrollVelocity = fraction * scrollable
            if autoScrollVelocity == 0 { stopAutoScroll() } else { startAutoScroll() }
        }

        /// Start (or keep alive) the repeating auto-scroll timer. Each tick nudges `contentOffset` by the live
        /// per-tick delta (velocity × tick), clamped to the scrollable range, then re-paints the cell that arrived
        /// under the parked finger (the sweep must paint rows that slide under a STILL finger).
        private func startAutoScroll() {
            guard autoScrollTimer == nil else { return }
            autoScrollTimer = Timer.scheduledTimer(
                withTimeInterval: StreamView.PaintTuning.autoScrollTick, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.autoScrollTick() }
            }
        }

        /// One auto-scroll tick — advance the offset and re-paint under the parked finger. The `contentOffset` is
        /// clamped to the scrollable range so we can't over-scroll past either end (the velocity then idles there).
        private func autoScrollTick() {
            guard let cv = collectionView, autoScrollVelocity != 0 else { return }
            let delta = autoScrollVelocity * CGFloat(StreamView.PaintTuning.autoScrollTick)
            let minY = -cv.adjustedContentInset.top
            let maxY = max(minY, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
            let newY = min(maxY, max(minY, cv.contentOffset.y + delta))
            guard newY != cv.contentOffset.y else { return }
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: newY), animated: false)
            repaintUnderParkedFinger()
        }

        /// RE-PAINT under a STATIONARY finger after an auto-scroll tick moved the content. The pan only fires on
        /// MOVE, but auto-scroll's whole point is to reach beyond a screenful with the finger PARKED at the edge.
        /// As the content scrolls, a new cell slides under the still finger; we re-hit-test the LAST finger
        /// location (in the collection view's space, which the moved content now maps to a new cell) and paint it.
        /// `lastPaintedID` guards re-painting the same cell, so a finger dwelling over one cell stays a no-op.
        private func repaintUnderParkedFinger() {
            guard model.selectMode, let mode = paintMode, let location = lastPaintLocation else { return }
            guard let id = cellID(under: location), id != lastPaintedID else { return }
            lastPaintedID = id
            if model.applyPaint(to: id, mode: mode) {
                lastPaintedCount += 1
                Haptics.tap()
            }
        }

        /// Tear down the auto-scroll timer + zero the velocity (the finger left the band, or the sweep ended).
        private func stopAutoScroll() {
            autoScrollTimer?.invalidate()
            autoScrollTimer = nil
            autoScrollVelocity = 0
        }

        // MARK: UIGestureRecognizerDelegate — let zoom + scroll coexist, keep the heart its own tap

        /// Let the pinch run SIMULTANEOUSLY with the collection view's own scroll pan (and any other recognizer),
        /// so zoom + scroll coexist — the eager path's `.simultaneousGesture` posture, now in UIKit. Without this
        /// the scroll pan would win arbitration and STARVE the pinch (the exact starvation the eager path's
        /// `.simultaneousGesture` was added to dodge).
        ///
        /// THE ONE EXCEPTION — the PAINT pan vs the SCROLL pan must be MUTUALLY EXCLUSIVE (return false). This alone
        /// does NOT decide which pan wins a shared vertical drag; the deterministic ordering comes from the
        /// `scrollPan.require(toFail: paintPan)` edge installed in `makeUIView` (the scroll only begins once the
        /// paint pan has failed). Together: in select mode a paint drag that began on a cell holds the scroll until
        /// the paint pan resolves, then OWNS the gesture (a paint sweep paints rather than scrolls — the locked
        /// rule); the paint pan stays simultaneous with the PINCH (you can zoom mid-sweep); and outside select mode
        /// the paint pan fails its `gestureRecognizerShouldBegin` instantly, so the scroll owns drags as today.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            let scrollPan = collectionView?.panGestureRecognizer
            if let paintPan,
               (gestureRecognizer === paintPan && other === scrollPan) ||
               (gestureRecognizer === scrollPan && other === paintPan) {
                return false   // paint vs scroll: exclusive — a paint sweep starves the scroll (locked rule)
            }
            return true
        }

        /// GATE the PAINT pan to BEGIN only while `model.selectMode` AND the drag began on a cell (not a gap). A
        /// `false` here lets the gesture fail so the collection view's own scroll pan owns the drag — which is the
        /// whole flag-OFF / select-OFF behaviour (the paint pan is simply never recognised there). Every OTHER
        /// recognizer (tap, double-tap, pinch, the scroll pan) returns the default `true`.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === paintPan else { return true }
            guard model.selectMode, let cv = collectionView else { return false }
            return cv.indexPathForItem(at: gestureRecognizer.location(in: cv)) != nil
        }

        /// Keep the per-cell HEART its OWN tap. The heart is a SwiftUI `Button` hosted inside the cell's
        /// `UIHostingConfiguration`; SwiftUI renders an interactive control under it. When the SINGLE-tap
        /// recognizer's touch lands on that control (or any descendant of it), we DON'T receive the touch — the
        /// heart's own tap toggles the favourite without peeking / Focusing the photo, exactly as in the eager row
        /// (where the heart is its own `Button` that consumes its tap). Only the single-tap recognizer is gated
        /// here (it is the one that would otherwise peek); the double-tap is left to receive normally — a genuine
        /// double-tap on the heart is not a gesture the heart claims, so it falls through to Focus harmlessly.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer === heartTap else { return true }
            guard let cv = collectionView else { return true }
            let hit = cv.hitTest(touch.location(in: cv), with: nil)
            // Walk up from the touched view; a tappable SwiftUI control surfaces as a `UIControl` (the heart
            // Button). If we are inside one, yield — let the heart own its tap.
            var view: UIView? = hit
            while let v = view, v !== cv {
                if v is UIControl { return false }
                view = v.superview
            }
            return true
        }
    }
}

// MARK: - StreamGridBucketHeader — the zoomed bucket-section header (one-line label)
//
// The supplementary view each bucket section hosts. It renders WHATEVER the model returns for the bucket's
// label — `model.bucketLabel(entries)` (the time RANGE / day token) — with NO label logic of its own. SEAM
// NOTE: the logical-window label fix is a SEPARATE stacked item; when it lands the model's `bucketLabel` changes
// and this header follows for free, no change here.
struct StreamGridBucketHeader: View {
    let text: String
    var body: some View {
        HStack {
            Text(text)
                .font(.system(size: 10.5, weight: .semibold)).tracking(0.3)
                .foregroundStyle(StreamingTheme.Palette.inkFaint)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("stream-grid-bucket-header")
    }
}

// MARK: - StreamGridCellBody — the per-cell SwiftUI body (PORTED near-verbatim from BigPhotoRow)
//
// The body each recycled `UICollectionViewCell` hosts via `UIHostingConfiguration`. It is the eager
// `BigPhotoRow`'s body ported near-verbatim so the cell shows the EXACT same photo + chrome: the decrypted image
// (else the `EncryptedScenePlaceholder` with its in-flight spinner), the lit-selected border, the YOURS /
// outbound pill, the multi-select checkmark, the unseen dot, the heart (the shared `HeartButton`, which consumes
// its OWN tap), and the click / live-ViewTime / timestamp labels.
//
// REACTIVITY — it holds `@ObservedObject var model`, so `model.decryptedImage(id)` flipping from nil to a real
// image (when the on-appear decrypt lands) re-renders THIS body, swapping the placeholder for the photo with no
// flicker, inside a reused cell.
//
// `isFeed` — the zone the body renders for: true for the Feed level (1-up big photo, full chrome); false for a
// zoomed-out thumb (a tighter corner radius, square aspect, the big bottom labels suppressed — a contact-sheet
// thumb, not a captioned row). The SAME body serves the whole zoom range without a second cell type.
//
// ZONE + BEANS AS EXPLICIT STORED VALUES (the stale-shape / stale-beans fix). `isFeed` and `beansHidden` are
// passed IN (captured from `model.isFeedLevel` / `model.streamBeansHidden` at cell-config time), NOT read
// reactively from the model inside the body. A `UIHostingConfiguration` only re-lays-out its hosted body when
// its CONTENT changes; a body that merely reads those flags internally is byte-identical across a flip (same
// `entry`, same `model` reference), so the host treats it as unchanged and keeps the OLD subtree — stale 4:3/3:4
// shapes among square thumbs (build 1173) or stale metadata capsules after spine expand (build 1179). With
// explicit stored values, a flip CHANGES the config, so the follow-up beans-epoch snapshot apply rebuilds every
// realised cell's body IN PLACE — no scroll (`reconfigureItems` / `reloadItems` alone were insufficient on device
// — build 1181). The body still observes `model` for the placeholder→image swap + chrome.
struct StreamGridCellBody: View {
    let entry: StreamEntry
    @ObservedObject var model: StreamViewModel
    /// Feed level (1-up big photo) vs a zoomed-out thumb. An EXPLICIT stored value (captured from
    /// `model.isFeedLevel` at config time), so a zone flip CHANGES the hosted content and a `reconfigureItems`
    /// rebuilds the body at the new shape — a reactively-read value would not change the config and the host
    /// would keep the stale frame.
    var isFeed: Bool = true
    /// Whether metadata capsules are suppressed (peek / Focus / expanded spine). An EXPLICIT stored value
    /// (captured from `model.streamBeansHidden` at config time), so a hide/show flip CHANGES the hosted content
    /// and a beans-epoch snapshot re-apply unmounts the capsule subtree — `reconfigureItems` / `reloadItems` both
    /// left stale overlays on screen even when the HUD reads hidden=1 (builds 1179 / 1181).
    var beansHidden: Bool = false

    /// Whether this cell shows the LIT border: select mode ⇒ the multi-selection set, else the single-selection.
    /// Identical rule to `BigPhotoRow.lit`.
    private var lit: Bool {
        model.selectMode ? model.isSelected(entry.id) : (entry.id == model.selectedID)
    }

    /// Per-photo metadata capsules along the bottom edge. Hidden while the timeline spine is expanded wide (E2).
    /// Reads `model.streamBeansHidden` REACTIVELY (same as `BigPhotoRow`) so a hide flip unmounts even when the
    /// diffable epoch re-apply / `reloadData` path is late — the stored `beansHidden` config value alone is not
    /// enough on device (#590, build 1184). Belt-and-suspenders opacity hides any ghost hosting layer.
    @ViewBuilder private var photoMetadataBean: some View {
        if !model.streamBeansHidden {
            VStack {
                Spacer()
                HStack {
                    Text(model.clickName(entry.clickID)).font(.system(size: 10))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.black.opacity(0.4))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1)))
                    Text(model.viewTimeLabel(entry.id)).font(.system(size: 10))
                        .monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.black.opacity(0.4))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1)))
                        .accessibilityIdentifier("stream-viewtime-\(entry.id.uuidString.prefix(4))")
                    if model.readState.isDownloaded(entry.id) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                            .foregroundStyle(.white)
                    }
                    Spacer()
                    Text("\(StreamViewModel.fmt(entry.uploadedAt)) · \(StreamViewModel.dayLabel(entry.uploadedAt))")
                        .font(.system(size: 10))
                }
                .foregroundStyle(Color.white.opacity(0.9))
                .padding(7)
                .background(LinearGradient(colors: [.black.opacity(0.5), .clear],
                                           startPoint: .bottom, endPoint: .top))
            }
            .transition(.opacity)
            .accessibilityIdentifier("stream-metadata-bean-\(entry.id.uuidString.prefix(4))")
        }
    }

    /// The corner radius — the big 14pt round for the Feed photo, a tighter 6pt for a zoomed thumb (a
    /// contact-sheet feel). The eager `ClusterBlock` thumbs use the same tighter round.
    private var cornerRadius: CGFloat { isFeed ? 14 : 6 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // FILL THE CELL FRAME via a greedy `Color.clear` BASE, then OVERLAY the photo scaled-to-fill + clipped
            // to that base. This is the load-bearing fix for the unequal-thumb artefact: a `UIHostingConfiguration`
            // host SELF-SIZES to its content, so an `Image.scaledToFill()` driving the size collapsed the cell to
            // the image's OWN aspect. `Color.clear.frame(maxWidth:.infinity, maxHeight:.infinity)` is GREEDY: it
            // fills WHATEVER frame the LAYOUT computed and DEFINES the host size, so the overlaid photo fills +
            // clips to exactly that frame. The LAYOUT owns the cell SHAPE (true-aspect crop-relax, Carl-approved
            // 2-up threshold): at >=3 columns the frame is a UNIFORM 1:1 SQUARE, so the photo fills + clips to a
            // square regardless of its own aspect (the shipped contact-sheet look, unchanged); at <=2 columns
            // (the 2-up masonry + the 1-up feed) the frame is the photo's TRUE ASPECT (`colWidth / (w/h)`), so the
            // SAME `scaledToFill` fills it edge-to-edge with NO crop — the photo shows its real shape (portrait
            // tall, landscape wide). One body serves both; the frame shape is the only difference.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    Group {
                        if let img = model.decryptedImage(entry.id) {
                            // REAL decrypted photo (PROTOCOL.md §11.3) — once a display-decrypt landed on device.
                            Image(uiImage: img).resizable().scaledToFill()
                        } else if model.bytesEncrypted {
                            EncryptedScenePlaceholder(big: isFeed, loading: model.displayDecrypting.contains(entry.id))
                        } else {
                            ScenePlaceholder(seed: entry.renderSeed, faceCount: entry.faceCount, big: isFeed)
                        }
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(lit ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2,
                                  lineWidth: lit ? 2 : 1))

            if entry.side == .outbound {
                Text("YOURS").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(StreamingTheme.Palette.lit)).padding(isFeed ? 8 : 4)
            }

            // SELECTED AFFORDANCE — a filled checkmark disc while select mode is on and this photo is picked.
            // Offset below the YOURS pill so the two never collide on an outbound photo. (Inert in Slice 1 beyond
            // mirroring the model's selection — the select gestures aren't wired to this surface yet.)
            if model.selectMode && model.isSelected(entry.id) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: isFeed ? 22 : 16, weight: .bold))
                    .foregroundStyle(Color.black, Color.white)
                    .padding(isFeed ? 8 : 4)
                    .padding(.top, entry.side == .outbound ? (isFeed ? 22 : 16) : 0)
                    .accessibilityIdentifier("stream-photo-checked-\(entry.id.uuidString.prefix(4))")
            }

            // HEART (Heart Slice A) — TOP-RIGHT, clear of the bottom labels. The SHARED `HeartButton`, which is
            // its own `Button` and so CONSUMES ITS OWN TAP — a tap toggles the heart without selecting/opening the
            // photo, exactly as in the eager row. The heart works because it is self-contained. Suppressed on a
            // zoomed THUMB (too small for a tappable heart — the contact-sheet thumb is browse-only at that size).
            if isFeed {
                HeartButton(filled: model.effectiveHearted(entry.id),
                            fillFraction: model.heartFillFraction(entry.id)) {
                    model.toggleFavourite(entry.id)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .topTrailing)
                .accessibilityIdentifier("stream-heart-\(entry.id.uuidString.prefix(4))")
            }

            if model.showHiddenPhotos && model.isPhotoHidden(entry.id) {
                StreamHideHUD(hidden: true, placement: .photoTopLeading) {
                    model.unhidePhoto(entry.id)
                }
                .padding(isFeed ? 8 : 4)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .accessibilityIdentifier("stream-unhide-\(entry.id.uuidString.prefix(4))")
            }

            // The unseen dot is an INBOUND cue
            // per-entry side so it stays correct in the merged `.both` feed.
            if !model.readState.isSeen(entry.id) && entry.side == .inbound {
                Circle().fill(Color.white).frame(width: 8, height: 8)
                    .shadow(color: .white.opacity(0.7), radius: 4)
                    .padding(.top, isFeed ? 42 : 6).padding(.trailing, isFeed ? 13 : 6)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
            }

            // The captioned bottom labels are a FEED-level affordance — a zoomed thumb is a bare contact-sheet
            // tile (the section header names the time bucket, so a per-thumb timestamp would be noise + too small
            // to read). Shown only at the Feed level. Hidden while the spine is expanded wide (E2).
            if isFeed {
                photoMetadataBean
                    .opacity(model.streamBeansHidden ? 0 : 1)
                    .allowsHitTesting(!model.streamBeansHidden)
            }
        }
        .opacity(model.photoTimelineOpacity(entry.id))
        .contentShape(Rectangle())
        .accessibilityIdentifier("stream-photo-\(entry.id.uuidString.prefix(4))")
    }
}
