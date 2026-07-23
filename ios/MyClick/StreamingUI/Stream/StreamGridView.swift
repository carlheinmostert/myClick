import SwiftUI
import UIKit
import QuartzCore
import OSLog

// MARK: - StreamGridView — the UICollectionView-backed Stream grid (Stream grid rebuild, Slices 0 + 1)
//
// A `UIViewRepresentable` hosting a `UICollectionView`. It IS the Stream's render — `StreamView` mounts this for
// the WHOLE zoom range, unconditionally, for every user with photos. The `useCollectionViewGrid` dev flag it was
// once built behind is GONE (retired in `94194f6d`; see `StreamView.useGridFeed`), so there is no flag-OFF
// behaviour to compare against: the eager `LazyVStack` in `StreamView` no longer renders any photo, it only draws
// the entitlement-gate / heart-empty / constraint-empty screens.
//
// SLICE 0 proved: cell RECYCLING + our E2EE image supply feeding recycled cells + a FLICKER-FREE swap, at the
// Feed level only. SLICE 1 (this) adds the rest of the zoom range — the slice that KILLS THE THERMAL BUG:
//   1. A custom `StreamGridLayout` driven by ONE scalar (`model.visibleRungPosition`) that reads the SAME
//      `StreamLayoutEstimate` functions the Timeline Spine reads, so layout + spine stay 1:1.
//   2. ONE CONTINUOUS SECTION: the data source vends a SINGLE `.feed` section over `model.visible` (feed order) at
//      BOTH the Feed floor and every zoomed rung — bucket boundaries no longer split it into per-cluster sections
//      (that was the source of the header lines + ragged interior rows). The Feed-vs-grid difference is a pure
//      LAYOUT concern (`StreamGridLayout` reads `model.isFeedLevel`); a rung crossing reflows the layout, not the
//      section set. Bucket COUNTS stay available via `model.clusters()` for the spine ticks + scrub label.
//   3. INTERACTIVE PINCH-ZOOM: a `UIPinchGestureRecognizer` on the collection view (simultaneous with the scroll
//      pan) drives `model.applyPinch` every tick, sets the layout's `rungPosition`, and `invalidateLayout()`s —
//      cells smoothly grow / shrink and reflow columns under the fingers. Because the image is one cached
//      <=1024px bitmap, this is pure frame math + GPU rescale, NO re-decode. On lift-off it settles to the
//      nearest rung with the wave's easing.
//
// SELECT / FOCUS / GATE (this slice): the grid's gestures drive the SAME model verbs the eager grid uses — a
// SINGLE TAP (select OFF) TOGGLES the single selection via `model.select`, so the lit border reads "last TAPPED"
// and a single tap NEVER opens a photo; a DOUBLE-TAP selects AND falls into Focus via `onFocus` (a second
// `UITapGestureRecognizer`, no failure requirement — see the tap-routing block in `makeUIView`); and a SPREAD PAST
// THE FEED FLOOR crosses the guarded gate (`FocusHandoff.streamPinch`) into Focus with the boundary haptic. The
// per-cell HEART keeps its own tap (the single-tap recognizer yields over a `UIControl`); select mode swaps the
// single-tap verb for the multi-selection toggle. STILL OUT (later slices): select-paint wiring / the spine.
//
// PRIVACY — a pure on-device render surface. It reads the SAME in-memory decrypt supply the eager grid reads
// (`StreamViewModel`); it never touches the protocol, an RPC, Supabase, or any persistence schema. Raw frames of
// unconsented faces still never persist — this view only ever shows what the model already decrypted for display.
struct StreamGridView: UIViewRepresentable {
    /// The Stream's single, hoisted model (the SAME one the eager grid observes). `@ObservedObject` so a change
    /// to `model.visible` (or the zoom) re-runs `updateUIView`, which re-applies the snapshot + the layout scalar.
    @ObservedObject var model: StreamViewModel

    /// Raise the 1-up on this photo as a plain PEEK (not a Focus fall-through). Currently UNROUTED — no grid
    /// gesture reaches it, because a single tap only toggles the selection and the double tap goes to `onFocus`.
    /// `StreamView` passes its real `enterPeek(on:)`.
    var onPeek: (BlobID) -> Void = { _ in }
    /// DOUBLE-TAP (or a spread past the Feed floor) — open the unified 1-up viewer on this photo (raises
    /// `StreamPeekOverlay`). The ONLY way a grid gesture opens a photo. `StreamView` passes its real
    /// `enterPeek(on:)`.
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
        // Wire the autoplay controller to the model's decrypt supply (both main-actor here).
        context.coordinator.autoplay.model = model

        // PULL-TO-REFRESH — the eager path's SwiftUI `.refreshable` (a native spinning-wheel affordance) never
        // carried over when the Stream re-hosted onto this `UICollectionView` (the grid became the only render
        // path, so `.refreshable` on the now-dead `ScrollView` path stopped ever mounting). A
        // `UIRefreshControl` is the direct UIKit equivalent: same spinning-wheel affordance, same
        // `model.refresh()` call (fail-loud on error lives inside `refresh()` itself — a status flash, no
        // silent swallow), ended on the main actor once the async refresh completes.
        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(context.coordinator, action: #selector(Coordinator.handlePullToRefresh), for: .valueChanged)
        collectionView.refreshControl = refreshControl

        // INTERACTIVE PINCH-ZOOM (Slice 1) — a `UIPinchGestureRecognizer` on the collection view. The
        // coordinator is its delegate so it can run SIMULTANEOUSLY with the scroll pan (zoom + scroll coexist,
        // as the eager path's `.simultaneousGesture` does). The whole continuous zoom rides this recognizer.
        let pinch = UIPinchGestureRecognizer(target: context.coordinator,
                                             action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = context.coordinator
        collectionView.addGestureRecognizer(pinch)

        // TAP ROUTING (select / Focus re-host). Two `UITapGestureRecognizer`s:
        //   - DOUBLE-TAP (count: 2) -> select the cell AND fall into Focus on it (Carl's locked rule: the double
        //     tap is the ONLY way a grid gesture opens a photo).
        //   - SINGLE-TAP (count: 1) -> TOGGLE the tapped cell's SINGLE selection (select OFF), or its multi-
        //     selection membership (select ON). It carries NO `require(toFail:)` on the double-tap: both taps route
        //     to the SAME surface (the grid, never an overlay), so holding every single tap for the ~250ms it takes
        //     to rule out a second tap bought nothing and taxed every tap in the grid with that delay. Without the
        //     edge a double tap delivers `tap1, tap2, double`, and the extra tap-2 delivery is absorbed downstream
        //     (`routeSingleTap`) rather than by the recognizer graph — see there for why that is order-safe.
        // The per-cell HEART Button hosts its own SwiftUI tap inside the cell's `UIHostingConfiguration`; the
        // single-tap recognizer's delegate (`gestureRecognizer(_:shouldReceive:)`) bails over the heart so the
        // heart keeps consuming its own tap (it must not select/Focus when you tap the favourite).
        let doubleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator
        collectionView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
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
        DispatchQueue.main.async {
            context.coordinator.publishSpineState()
            // Resolve the initial autoplay slots once the first layout has settled (so cell frames + the zoom
            // zone are real) — otherwise nothing autoplays until the first scroll.
            context.coordinator.refreshAutoplay()
        }
        return collectionView
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        #if DEBUG || MYCLICK_DEVELOPER
        let _probeT0 = StreamScrollPerfProbe.shared.isActive ? CACurrentMediaTime() : nil
        defer { if let t = _probeT0 { StreamScrollPerfProbe.shared.recordUpdate(ms: (CACurrentMediaTime() - t) * 1000) } }
        #endif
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
        context.coordinator.autoplay.model = model
        // X59 — while a grid pinch is LIVE the pinch path (`applyZoom`) OWNS the layout scalar, the zone flip, and
        // the reflow, driven off the Coordinator-local live scale. Any unrelated `@Published` churn (a decrypt
        // landing, the ~1 Hz `viewTimes` tick) still re-runs `updateUIView`, but it MUST NOT stomp the live gesture:
        // `syncLayoutRungPosition` would snap `rungPosition` back to the frozen `model.visibleRungPosition`, and
        // `rebuildSnapshot` would run its O(feed) pass + reset the zone. So skip ALL of it — the layout re-sync, the
        // snapshot re-apply, the cell-shape/beans refresh, and the spine publish — for the gesture's life. Every one
        // reconciles the instant the pinch ends: `endGridPinch()` flips `gridPinchActive` back to false, `settleZoom`
        // already refreshed the spine once, and the final committed model state flows through a full `updateUIView`.
        // This is the reactive-fan-out gate that makes the pinch smooth (Apple Photos does none of this per frame).
        guard !model.gridPinchActive else { return }
        context.coordinator.syncLayoutRungPosition()
        let snapshotApplied = context.coordinator.rebuildSnapshot(animatingDifferences: true)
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
        // #608 — gate this to REAL layout moves (a structural apply / a zoom-rung change). Pure background churn —
        // a decrypt landing, the ~1 Hz ViewTime tick, a selection / peek / selectMode flip — no longer fans out the
        // O(all-items) `publishVisibleBlocks` walk here. The scroll hooks keep the spine synced on scroll settle
        // (`scrollViewDidEndDragging` / `...DidEndDecelerating` publish `publishVisibleBlocks`).
        if snapshotApplied || context.coordinator.spineRungMovedSinceLastPublish() {
            DispatchQueue.main.async { context.coordinator.publishSpineState() }
        }
        // AUTOPLAY reconcile. A real change — a new arrival (`snapshotApplied`) or a zoom-rung move — re-resolves
        // the slots (full candidate walk). Pure background churn (a decrypt landing, the ~1 Hz ViewTime tick)
        // does only the cheap attach-only pass, so a tapped / autoplaying cell whose stream JUST decrypted starts
        // without the O(visible) walk. Skipped entirely mid-scroll (the scroll-settle hooks own that).
        if !model.feedIsScrolling {
            if snapshotApplied
                || context.coordinator.autoplayRungMovedSinceLastResolve()
                || context.coordinator.autoplaySuppressionChangedSinceLastResolve()
                || context.coordinator.autoplayMotionRecognitionChangedSinceLastResolve()
                || context.coordinator.autoplayEnabledChangedSinceLastResolve() {
                // FIX 6a — a newly-recognised motion clip re-runs the FULL candidate walk (not just the attach-only
                // pass), so a clip that decrypts while the feed sits still becomes an autoplay candidate + slot.
                context.coordinator.refreshAutoplay()
            } else {
                context.coordinator.autoplay.reconcileAttachments()
            }
        }
    }

    /// Tear down any live paint auto-scroll timer when SwiftUI removes the representable (the Stream surface left,
    /// or the flag flipped off mid-sweep), so a repeating timer can't outlive the view. The coordinator's
    /// `endPaintSweep` is idempotent (a no-op if no sweep was running).
    static func dismantleUIView(_ uiView: UICollectionView, coordinator: Coordinator) {
        coordinator.endPaintSweep()
        // SPINE RE-HOST: drop the scroll target so the model never forwards a spine drag into a torn-down grid.
        coordinator.model.attachGridScroller(nil)
        // Tear down every autoplay player so none outlives the grid surface.
        coordinator.autoplay.teardown()
    }

    // MARK: - Coordinator — owns the diffable data source + the delegate / prefetch / pinch hooks

    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching,
                             UIGestureRecognizerDelegate, StreamGridScrolling {
        /// Fail-loud channel for AN-T8 sticky-flick snap misses (empty clusters / missing layout attrs).
        private static let spotlightFlickLog = Logger(subsystem: "camera.myclick", category: "stream-spotlight-flick")

        private(set) var model: StreamViewModel
        private var onPeek: (BlobID) -> Void
        private var onFocus: (BlobID) -> Void
        private var dataSource: UICollectionViewDiffableDataSource<Section, Item>?
        private weak var collectionView: UICollectionView?

        /// The grid's ≤2-slot muted-looping autoplay controller (owns the `AVPlayer`s, driven by the pure
        /// `StreamAutoplayPolicy`). Lives on the Coordinator so it OUTLIVES cell reuse — players never leak on a
        /// recycle. Its `model` is wired from `makeUIView` / `updateUIView` (both main-actor).
        let autoplay = StreamAutoplayController()

        /// The zoom rung `refreshAutoplay` last resolved the autoplay slots at, so a background-churn
        /// `updateUIView` (a decrypt landing, the ~1 Hz ViewTime tick) does the cheap attach-only reconcile while
        /// a real zoom-rung move does the full candidate walk. `nan` until the first resolve.
        private var lastAutoplayRung: CGFloat = .nan

        /// The `autoplaySuppressed` state `refreshAutoplay` last resolved at. A flip (a one-up peek / Focus opening
        /// or closing) re-runs the full resolve, so grid autoplay STANDS DOWN while a full-screen overlay is up and
        /// REBUILDS on return. Standing down is a debounced TEARDOWN, not a pause — see
        /// `StreamAutoplayController.zoneActive`. The overlay runs its OWN autoplaying looping player
        /// (`StreamProtectedVideoSurface.autoplays`), so nothing is handed over: two independent players, only one
        /// alive at a time. `nil` until the first resolve.
        private var lastAutoplaySuppressed: Bool?

        /// The `motionRecognitionEpoch` `refreshAutoplay` last resolved at (FIX 6a). A move means a visible clip
        /// became known-motion (its decrypt landed / a video-cache hit), so the churn path re-runs the full
        /// candidate walk — otherwise a clip that decrypts while the feed sits still never becomes a slot. `-1`
        /// until the first resolve so the first churn after launch re-resolves.
        private var lastAutoplayMotionEpoch: Int = -1

        /// AF72 — the `autoplayEnabled` preference `refreshAutoplay` last resolved at. Flipping the Settings toggle
        /// mutates `model.autoplayEnabled` (a `@Published`), which re-runs `updateUIView`; this latch makes that a
        /// FULL re-resolve so the grid stops (or resumes) auto-playing instantly with no stale players, instead of
        /// falling into the cheap attach-only path. `nil` until the first resolve.
        private var lastAutoplayEnabled: Bool?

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

        /// TEST HOOK — the running count of Feed<->zoom ZONE-FLIP visible-cell reshapes triggered by
        /// `refreshVisibleCellShapesIfZoneChanged` (each crossing fires exactly one `reconfigureVisibleCells`;
        /// a call at the SAME zone fires none). Unit tests read it to assert the on-screen cells are reshaped on a
        /// zone flip — the mechanism that keeps a portrait selfie from rendering tall among square thumbs — and
        /// NOT within the same zone, now that this reshape lives here rather than in `rebuildSnapshot`'s
        /// (fingerprint-gated, now single-section-inert) zone-flip follow-up. Production never reads it.
        private(set) var zoneShapeReconfigureCount: Int = 0

        init(model: StreamViewModel, onPeek: @escaping (BlobID) -> Void, onFocus: @escaping (BlobID) -> Void) {
            self.model = model
            self.onPeek = onPeek
            self.onFocus = onFocus
        }

        func attach(collectionView: UICollectionView) { self.collectionView = collectionView }

        /// PULL-TO-REFRESH — the `UIRefreshControl`'s `.valueChanged` target. Mirrors the eager path's
        /// `.refreshable { await model.refresh() }` exactly: same model call, same fail-loud behaviour (a status
        /// flash on error lives inside `refresh()`). Ends the spinner on the main actor once the awaited refresh
        /// completes, success or failure — otherwise the wheel would spin forever.
        @objc func handlePullToRefresh() {
            Task { @MainActor [weak self] in
                await self?.model.refresh()
                self?.collectionView?.refreshControl?.endRefreshing()
            }
        }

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

        /// #608 — the rung the spine was last published at, so pure background churn (a decrypt landing, the ~1 Hz
        /// ViewTime tick, a selection / peek flip) that does NOT move the layout skips the O(all-items) spine
        /// re-publish. A zoom tick moves the rung and re-publishes; scroll settle re-publishes via the scroll hooks.
        private var lastSpineRung: CGFloat = .nan
        func spineRungMovedSinceLastPublish() -> Bool {
            let r = model.visibleRungPosition
            guard lastSpineRung.isNaN || abs(r - lastSpineRung) > 0.0001 else { return false }
            lastSpineRung = r
            return true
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
            zoneShapeReconfigureCount += 1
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
                    // RE-TARGET the autoplay slots against the rebuilt cells. Every item was just deleted +
                    // re-inserted and then torn down again by `reloadData()`; any id that churn still dropped from
                    // the target is now sitting in its ~1.5 s grace window with a warm player. Re-resolving HERE —
                    // inside the apply's completion, not on a guessed delay — lands well inside that window, so the
                    // id is re-targeted and the reconcile CANCELS the grace and REUSES the player (`ap_reuse`)
                    // instead of letting it fire and release a clip mid-playback. Nothing else would: this re-apply
                    // moves neither the zoom rung, `autoplaySuppressed`, nor `rebuildSnapshot`'s BlobID-only
                    // fingerprint, so every re-resolve gate in `updateUIView` reads false for a beans flip.
                    // `layoutIfNeeded()` FIRST — the candidate walk reads `indexPathsForVisibleItems`, which
                    // `reloadData()` leaves empty until the next layout pass; resolving against it unlaid would
                    // target nothing and park the very players this is here to keep.
                    cv.layoutIfNeeded()
                    self.refreshAutoplay()
                }
            }
        }

        /// TEST HOOK — flat blob ids in the current diffable snapshot (for unit tests). Production never reads it.
        func currentDiffableItems() -> [Item] {
            dataSource?.snapshot().itemIdentifiers ?? []
        }

        // MARK: Data source + cell / header registration

        /// Host a grid cell via `UIHostingConfiguration`. TWO body types — core-only vs core+metadata — so a
        /// hide/show flip never reuses a hosting tree that ever contained the capsule subtree (build 1186 / #592:
        /// #591's reactive gate + reloadData still left ghost capsule pixels on device).
        private func configureGridCell(_ cell: UICollectionViewCell,
                                       entry: StreamEntry,
                                       isFeed: Bool,
                                       beansHidden: Bool) {
            cell.backgroundColor = .clear
            cell.contentView.clipsToBounds = true
            cell.contentView.layer.masksToBounds = true
            cell.contentConfiguration = nil
            cell.contentView.subviews.forEach { $0.removeFromSuperview() }
            if beansHidden {
                cell.contentConfiguration = UIHostingConfiguration {
                    StreamGridCellCore(entry: entry, model: model, autoplay: autoplay, isFeed: isFeed)
                        .id("\(entry.id.uuidString)-core")
                }
                .margins(.all, 0)
            } else {
                cell.contentConfiguration = UIHostingConfiguration {
                    StreamGridCellBody(entry: entry, model: model, autoplay: autoplay, isFeed: isFeed)
                        .id("\(entry.id.uuidString)-full")
                }
                .margins(.all, 0)
            }
        }

        func makeDataSource(for collectionView: UICollectionView) {
            // TWO cell registrations (beans hidden vs visible) so diffable hands each state a DIFFERENT reuse
            // pool — a single registration can keep stale `UIHostingConfiguration` capsule layers painted even
            // after delete+insert + reloadData (#591, build 1186). `isFeed` is captured EXPLICITLY from the live
            // `model.isFeedLevel` (the stale-shape fix — see `StreamGridCellCore`).
            let cellRegBeansHidden = UICollectionView.CellRegistration<UICollectionViewCell, Item> {
                [weak self] cell, _, item in
                guard let self, let entry = self.entry(for: item.blobID) else {
                    cell.contentConfiguration = nil
                    return
                }
                self.configureGridCell(cell, entry: entry, isFeed: self.model.isFeedLevel, beansHidden: true)
            }
            let cellRegBeansVisible = UICollectionView.CellRegistration<UICollectionViewCell, Item> {
                [weak self] cell, _, item in
                guard let self, let entry = self.entry(for: item.blobID) else {
                    cell.contentConfiguration = nil
                    return
                }
                self.configureGridCell(cell, entry: entry, isFeed: self.model.isFeedLevel, beansHidden: false)
            }

            // NO bucket-section header supplementary — the zoomed grid is now ONE CONTINUOUS RUN of items with no
            // per-bucket sections and no header lines (the bucket boundaries no longer drive the collection view;
            // they stay available as cluster counts for the spine ticks + scrub label — see `StreamBucketBoundaries`).
            let source = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
                collectionView, indexPath, id in
                if id.beansHidden {
                    return collectionView.dequeueConfiguredReusableCell(using: cellRegBeansHidden,
                                                                        for: indexPath,
                                                                        item: id)
                }
                return collectionView.dequeueConfiguredReusableCell(using: cellRegBeansVisible,
                                                                    for: indexPath,
                                                                    item: id)
            }
            dataSource = source
        }

        // MARK: Snapshot build — feed (one section) vs zoomed (bucket sections)

        /// Build the snapshot for the CURRENT feed and apply it. It is now ALWAYS ONE continuous `.feed` section
        /// over `model.visible` (feed order) — at BOTH the Feed floor and every zoomed rung; the bucket boundaries
        /// no longer split it into per-cluster sections. The Feed-vs-grid difference is a pure LAYOUT concern, synced
        /// onto the layout here via `appliedIsFeedZone` + `rungPosition` every call, so the layout and the snapshot
        /// stay in lock-step off the same model state.
        @discardableResult
        func rebuildSnapshot(animatingDifferences: Bool) -> Bool {
            guard let dataSource else { return false }
            let sections = currentSectionModel()
            appliedSections = sections

            // Keep the layout's zoom scalar in lock-step with the live model EVERY call (`didSet`-guarded, so it
            // only invalidates when it actually moved). A pure zoom tick reflows the layout through here even when
            // the diffable apply below is skipped. (`sectionItemCounts` is set too for source compat, but the
            // layout no longer READS it — it lays out from the data source — so it can't desync the layout.)
            gridLayout?.sectionItemCounts = sections.map { $0.items.count }
            gridLayout?.rungPosition = model.visibleRungPosition
            // Sync the layout's STRUCTURAL zone EVERY call, BEFORE the fingerprint guard. With the single continuous
            // `.feed` section the item set is identical across a Feed<->zoomed crossing, so the fingerprint does NOT
            // move on a zoom crossing — but the ZONE still must flip (feed 1-up ⇄ grid thumbs) or the layout would
            // keep laying out the old shape. (`appliedIsFeedZone`'s didSet invalidates only when it actually
            // changed, so re-setting the same value every tick is cheap.) `rungPosition` above stays the per-tick
            // SIZING input; this is the structural zone selector the layout reads in `prepare()`.
            gridLayout?.appliedIsFeedZone = model.isFeedLevel

            // SKIP the contending apply when the section + item id STRUCTURE is unchanged from the last applied
            // snapshot. `updateUIView` re-runs on every `@Published zoomScale` publish (the `@ObservedObject` model
            // mutated by `applyPinch`), so without this guard a PURE zoom tick — same section, same ids, only the
            // scale moved — would fire an ANIMATED `apply(animatingDifferences: true)` that contends with the
            // animation-free `invalidateLayout()` the pinch path drives, re-introducing the per-tick stutter the
            // pinch path deliberately avoids. A real change (arrival / retract) shifts the fingerprint and still applies.
            let fingerprint = Dictionary(sections.map { ($0.section, $0.items) }, uniquingKeysWith: { a, _ in a })
            if fingerprint == appliedFingerprint { return false }
            appliedFingerprint = fingerprint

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
            return true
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

        /// The (section, ordered ids) model — now ALWAYS ONE continuous `.feed` section over the whole visible feed,
        /// in feed order, at BOTH the Feed floor and every zoomed rung. Bucket boundaries no longer split the
        /// collection view into per-cluster sections (the source of the header lines + ragged interior rows); the
        /// Feed-vs-grid distinction is a pure LAYOUT concern now (`StreamGridLayout` reads `model.isFeedLevel`). The
        /// per-bucket cluster COUNTS are not lost — they stay computable via `model.clusters()` and feed the spine
        /// ticks + scrub label through `StreamBucketBoundaries` (later tasks). Pure; unit-tested.
        func currentSectionModel() -> [(section: Section, items: [BlobID])] {
            [(.feed, model.visible.map { $0.id })]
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
            #if DEBUG || MYCLICK_DEVELOPER
            let _probeT0 = StreamScrollPerfProbe.shared.isActive ? CACurrentMediaTime() : nil
            defer { if let t = _probeT0 { StreamScrollPerfProbe.shared.recordHandler(ms: (CACurrentMediaTime() - t) * 1000) } }
            #endif
            // X59 — while a grid pinch is live the focal-anchor re-pin drives `setContentOffset` every tick, which
            // echoes through here. Skip BOTH spine publishes for the gesture's life (same shape as the
            // `feedIsScrolling` defer below); they run once on `.ended` via `settleZoom`'s `publishSpineState`.
            guard !model.gridPinchActive else { return }
            publishAutoTrack(scrollView)
            // X31 — defer the per-section layoutAttributes walk while scrolling; flush on drag/decel end.
            if !model.feedIsScrolling { publishVisibleBlocks(scrollView) }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            model.setFeedScrolling(true)
            #if DEBUG || MYCLICK_DEVELOPER
            StreamScrollPerfProbe.shared.begin("scroll")
            #endif
        }

        // AN-T8 sticky flick — the clean UIScrollView hook for velocity-on-release.
        // `velocity` is points/millisecond (UIScrollView.h) — see `StreamSpotlightScrollIntent`.
        // Mutating `targetContentOffset` is what stops free coast at the next bucket edge.
        // Fail loud (log + leave UIKit's free coast) when cluster geometry or layout attributes cannot
        // resolve a snap target; never invent a silent fallback snap.
        func scrollViewWillEndDragging(_ scrollView: UIScrollView,
                                       withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard !model.gridPinchActive else { return }
            switch StreamSpotlightScrollIntent.classify(velocityY: velocity.y) {
            case .continuous:
                return
            case .flick(let direction):
                applyStickyFlickSnap(scrollView: scrollView,
                                     direction: direction,
                                     targetContentOffset: targetContentOffset)
            }
        }

        /// Snap `targetContentOffset` to the next day-period bucket EDGE under the viewport-top guide,
        /// light that bucket, and fire a selection haptic. See `StreamSpotlightScrollIntent` for the guide.
        private func applyStickyFlickSnap(scrollView: UIScrollView,
                                          direction: StreamSpotlightScrollIntent.Direction,
                                          targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            let groups = model.clusters()
            let clusterCounts = groups.map { $0.entries.count }
            guard !clusterCounts.isEmpty else {
                Self.spotlightFlickLog.error("sticky flick: empty day-period clusters — leaving free coast")
                return
            }
            let guideItem = visibleIndexRange(for: scrollView).first
            guard let targetItem = StreamSpotlightScrollIntent.snapTargetItemIndex(
                guideItemIndex: guideItem,
                direction: direction,
                clusterCounts: clusterCounts
            ) else {
                Self.spotlightFlickLog.error(
                    "sticky flick: no next bucket edge (guideItem=\(guideItem, privacy: .public) dir=\(String(describing: direction), privacy: .public)) — leaving free coast")
                return
            }
            guard let path = flatIndexPath(forItem: targetItem) else {
                Self.spotlightFlickLog.error(
                    "sticky flick: no IndexPath for item \(targetItem, privacy: .public) — leaving free coast")
                return
            }
            guard let cv = (scrollView as? UICollectionView) ?? collectionView else {
                Self.spotlightFlickLog.error("sticky flick: no collection view — leaving free coast")
                return
            }
            cv.layoutIfNeeded()
            guard let attrs = cv.collectionViewLayout.layoutAttributesForItem(at: path) else {
                Self.spotlightFlickLog.error(
                    "sticky flick: no layout attrs for item \(targetItem, privacy: .public) — leaving free coast")
                return
            }
            // Same viewport-top landing as `scrollGrid(toFraction:)` — bucket EDGE under the guide.
            let targetTop = attrs.frame.minY
            let minY = -cv.adjustedContentInset.top
            let maxY = max(minY, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
            let clamped = min(maxY, max(minY, targetTop - cv.adjustedContentInset.top))
            targetContentOffset.pointee = CGPoint(x: scrollView.contentOffset.x, y: clamped)

            let targetBucket = StreamBucketBoundaries.bucketIndex(forItem: targetItem,
                                                                  clusterCounts: clusterCounts)
            if groups.indices.contains(targetBucket) {
                model.applyFlickSpotlightBucketKey(groups[targetBucket].key)
            } else {
                Self.spotlightFlickLog.error(
                    "sticky flick: bucket \(targetBucket, privacy: .public) out of groups — offset snapped, key not lit")
            }
            Haptics.selectionTick()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                model.setFeedScrolling(false)
                flushScrollPublish(scrollView)
                publishVisibleBlocks(scrollView)
                refreshAutoplay()   // resolve the ≤2 autoplay slots once the scroll has settled
                #if DEBUG || MYCLICK_DEVELOPER
                StreamScrollPerfProbe.shared.end()
                #endif
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            model.setFeedScrolling(false)
            flushScrollPublish(scrollView)
            publishVisibleBlocks(scrollView)
            refreshAutoplay()   // resolve the ≤2 autoplay slots once the scroll has settled
            #if DEBUG || MYCLICK_DEVELOPER
            StreamScrollPerfProbe.shared.end()
            #endif
        }

        /// A cell left the screen — drop it from the autoplay slots immediately so its player tears down
        /// ("pause anything scrolled off-screen"), without waiting for the scroll-settle resolve.
        func collectionView(_ collectionView: UICollectionView,
                            didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            guard let id = blobID(at: indexPath) else { return }
            // Only a LIVE slot can be parked at all (`cellWentOffScreen` no-ops for anything else), so gate the
            // geometry read on the target: at most `StreamAutoplayPolicy.maxConcurrent` ids ever reach it, and a
            // plain scroll's end-display storm stays O(1) per cell.
            guard autoplay.currentTarget.contains(id) else { return }
            // AN END-DISPLAY IS NOT PROOF THE PHOTO LEFT THE SCREEN. A `streamBeansHidden` flip — which the spine
            // drives BY ITSELF (it expands on scroll, then idle-collapses ~1.5 s later, no touch required) — folds a
            // new beans epoch into the diffable item id, so every item is DELETED + RE-INSERTED at the SAME index
            // path (#589/#590 need that; it is not the thing to remove). That fires an end-display for a cell that is
            // still on screen and whose frame never moved. Parking it there dropped the id from the target and the
            // grace window released its player ~1.5 s later, MID-PLAYBACK — so a clip never survived long enough to
            // reach the end of itself and loop (build 1847: 75 of 96 grace-fires had no preceding reuse; 1.5 s
            // idle-collapse + 1.5 s grace ≈ the observed ~3 s cycle).
            //
            // So ask the LAYOUT, not the cell lifecycle: is this item's frame still inside the viewport? That is the
            // SAME question `autoplayCandidates(in:)` asks of the same rect, which is the point — an end-display can
            // no longer park an id that the very next resolve would immediately re-target. It is also independent of
            // whether UIKit happens to re-insert the cell before or after firing this callback, which a visible-set
            // membership check would be at the mercy of. FAIL-CLOSED: no attributes (the item genuinely left the
            // feed) parks it, exactly as an off-screen frame does.
            let stillOnScreen = collectionView.layoutAttributesForItem(at: indexPath)
                .map { $0.frame.intersects(viewportRect(in: collectionView)) } ?? false
            if !stillOnScreen { autoplay.cellWentOffScreen(id) }
        }

        // MARK: - Autoplay slot resolution (the ≤2 rolling cap driven by StreamAutoplayPolicy)

        /// Resolve the autoplay slots from the CURRENT on-screen media cells, and reconcile the players. Called on
        /// a scroll / zoom SETTLE + the first layout + an arrival (never per gesture tick).
        func refreshAutoplay() {
            guard let cv = collectionView else { return }
            lastAutoplayRung = model.visibleRungPosition
            lastAutoplaySuppressed = model.autoplaySuppressed
            lastAutoplayMotionEpoch = model.motionRecognitionEpoch
            lastAutoplayEnabled = model.autoplayEnabled
            let candidates = autoplayCandidates(in: cv)
            let cols = autoplayColumns(in: cv)
            // The zone is a PLAYBACK question only: a 1-up peek / Focus owns playback, so the grid stands down.
            // No column term — autoplay runs at EVERY grid level, and `StreamAutoplayPolicy.maxConcurrent` (2) is
            // what protects the decoder ceiling, not the zoom rung. At 4-across with 6 clips on screen the policy
            // still plays only the 2 best-placed; the rest stay posters.
            let zoneActive = !model.autoplaySuppressed
            autoplay.updateCandidates(candidates, zoneActive: zoneActive)
            // FIX 6b — record this resolve to the on-device diagnostic file channel so the next device run can
            // pinpoint exactly where autoplay stalls (zone → candidates → target → attached players). `currentTarget`
            // + `playing` are read AFTER `updateCandidates` has resolved + reconciled them.
            let candLines = candidates.map { cand -> StreamAutoplayDiagnostic.Candidate in
                let id = cand.id
                let mode: String = model.isLivePhotoBlob(id) ? "live"
                    : (model.decryptedVideoURL(id) != nil ? "video" : "motion?")
                let decrypted = model.decryptedVideoURL(id) != nil || model.decryptedImage(id) != nil
                return .init(idPrefix: String(id.uuidString.prefix(8)), mode: mode, decrypted: decrypted)
            }
            StreamAutoplayDiagnostic.record(zoneActive: zoneActive, columns: cols, candidates: candLines,
                                            targetCount: autoplay.currentTarget.count,
                                            playersCount: autoplay.playing.count)
        }

        /// True once the zoom rung has moved since the last `refreshAutoplay` — the latch that lets a
        /// background-churn `updateUIView` skip the candidate walk while a real zoom crossing re-resolves.
        func autoplayRungMovedSinceLastResolve() -> Bool {
            let r = model.visibleRungPosition
            return lastAutoplayRung.isNaN || abs(r - lastAutoplayRung) > 0.0001
        }

        /// True once a one-up peek / Focus flip happened since the last resolve — so the full resolve re-runs and
        /// grid autoplay stands down (overlay up) or rebuilds (overlay down). Standing down tears the players down on
        /// a debounce; it does not pause them (`StreamAutoplayController.zoneActive`).
        func autoplaySuppressionChangedSinceLastResolve() -> Bool {
            lastAutoplaySuppressed != model.autoplaySuppressed
        }

        /// FIX 6a — true once a blob became known-motion since the last resolve (a video/Live decrypt landed, or a
        /// video-cache hit). Without this, a clip that decrypts while the feed sits STILL (no scroll/zoom settle to
        /// re-run the candidate walk) never becomes an autoplay candidate — the device stall. Cheap O(1) epoch
        /// compare, so the churn path can re-resolve exactly when a clip's kind is newly known.
        func autoplayMotionRecognitionChangedSinceLastResolve() -> Bool {
            lastAutoplayMotionEpoch != model.motionRecognitionEpoch
        }

        /// AF72 — true once the user's grid-autoplay preference flipped since the last resolve, so toggling it in
        /// Settings re-resolves the slots instantly (stops auto-playing, or resumes) rather than falling into the
        /// cheap attach-only churn path with stale players. `nil` first-resolve reads as changed.
        func autoplayEnabledChangedSinceLastResolve() -> Bool {
            lastAutoplayEnabled != model.autoplayEnabled
        }

        /// The viewport in CONTENT coordinates — the ONE rect every autoplay visibility question is measured
        /// against, so the `didEndDisplaying` park decision and the candidate walk cannot drift apart into
        /// disagreeing about what is on screen (an id parked by one and re-targeted by the other churns its player).
        private func viewportRect(in cv: UICollectionView) -> CGRect {
            CGRect(origin: cv.contentOffset, size: cv.bounds.size)
        }

        /// The current column count the layout + spine read — reported by the FIX 6b diagnostic so a device trace
        /// shows the grid level each resolve ran at. Reads the SAME `StreamLayoutEstimate.columns` the layout +
        /// spine read.
        private func autoplayColumns(in cv: UICollectionView) -> Int {
            let width = cv.bounds.width - cv.adjustedContentInset.left - cv.adjustedContentInset.right
            return StreamLayoutEstimate.columns(feedWidth: max(1, width), rungPosition: model.visibleRungPosition)
        }

        /// The on-screen MOTION cells (video / Live) with visibility = the fraction of the cell on screen. Feed
        /// order (index-path ascending) is preserved, so `StreamAutoplayPolicy`'s stable tie-break IS feed order.
        ///
        /// FIX 6a — motion is recognised via `model.isMotionMediaBlob`, the PRE-DECRYPT signal, NOT
        /// `cellCaptureMode` (which reads `.video` only AFTER the movie URL exists). So an UNDECRYPTED clip is
        /// still a candidate; once it becomes a slot target the controller's reconcile kicks its
        /// `ensureDecryptedForDisplay` and attaches the player when the URL lands. This closes the catch-22 where
        /// an undecrypted clip read as `.photo`, never became a candidate, and its decrypt was never kicked by
        /// autoplay.
        private func autoplayCandidates(in cv: UICollectionView) -> [StreamAutoplayPolicy.Candidate<BlobID>] {
            let visible = viewportRect(in: cv)
            var out: [StreamAutoplayPolicy.Candidate<BlobID>] = []
            for ip in cv.indexPathsForVisibleItems.sorted() {
                guard let id = blobID(at: ip) else { continue }
                guard model.isMotionMediaBlob(id) else { continue }
                guard let attr = cv.layoutAttributesForItem(at: ip), attr.frame.height > 0 else { continue }
                let inter = attr.frame.intersection(visible)
                let frac = inter.isNull ? 0 : max(0, inter.height) / attr.frame.height
                // A2 — tag the candidate's kind so the policy can bias equal-visibility slots toward plain VIDEOS
                // (slower to prepare, no instant poster) over Live Photos. A Live is known via `isLivePhotoBlob`;
                // any other motion blob reads as a video for the bias (harmless if it later resolves to a Live).
                out.append(.init(id: id, visibility: min(1, frac), isVideo: !model.isLivePhotoBlob(id)))
            }
            return out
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
            // FIX 3 — the spine handle + white viewport box now derive from the on-screen item INDEX range, read
            // exactly from `indexPathsForVisibleItems`, not the scroll offset in points.
            let vis = visibleIndexRange(for: scrollView)
            // AN-T5 — live per-cell visible-area shares drive the spotlight (and, via `currentTopGroupKey`, the
            // scrub caption). Same geometry ViewTime accrual reads; feedWidth sizes the one-row hysteresis bar.
            let feedWidth = max(0, scrollView.bounds.width - StreamView.contentHPadding * 2)
            model.gridPublishScroll(offsetMinY: -offsetFromTop, viewport: viewport, content: content,
                                    firstVisibleIndex: vis.first, visibleCount: vis.count, total: vis.total,
                                    visibleShares: currentOnScreenPhotoShares(),
                                    feedWidth: feedWidth)
        }

        private func flushScrollPublish(_ scrollView: UIScrollView) {
            let viewport = scrollView.bounds.height
            let content = scrollView.contentSize.height
            let offsetFromTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            let vis = visibleIndexRange(for: scrollView)
            let feedWidth = max(0, scrollView.bounds.width - StreamView.contentHPadding * 2)
            model.gridFlushScrollPublish(offsetMinY: -offsetFromTop, viewport: viewport, content: content,
                                         firstVisibleIndex: vis.first, visibleCount: vis.count, total: vis.total,
                                         visibleShares: currentOnScreenPhotoShares(),
                                         feedWidth: feedWidth)
        }

        /// FIX 3 — the on-screen item range for the spine handle + white viewport box: the SMALLEST visible flat
        /// item index (the top-most / newest on-screen photo — the grid lays newest-first), the COUNT of visible
        /// cells, and the total item count. The continuous single `.feed` section makes every grid item a photo in
        /// `model.visible` order, so `flatIndex(of:)` maps a visible cell straight onto its index in the feed. This
        /// is the EXACT index the marks are laid on — no height estimate — which is the whole point of the fix.
        private func visibleIndexRange(for scrollView: UIScrollView) -> (first: Int, count: Int, total: Int) {
            let total = appliedSections.reduce(0) { $0 + $1.items.count }
            guard let cv = (scrollView as? UICollectionView) ?? collectionView else { return (0, 0, total) }
            let visibleFlat = cv.indexPathsForVisibleItems.compactMap { flatIndex(of: $0) }
            return (visibleFlat.min() ?? 0, visibleFlat.count, total)
        }

        /// ViewTime area shares + spine mark HEIGHTS (the visible-cell share block). Folds the laid-out cells into
        /// `ViewTimeBlockShare`s — each carrying its member photo ids, its visible-area share of the viewport, and
        /// its MEASURED rendered height (the union of its cell frames). Handing the MEASURED height to
        /// `model.setVisibleBlocks` is the masonry spine fix (CROP-RELAX (b)): the spine maps a 2-up masonry block
        /// by its true variable-aspect column height, not the square-grid estimate.
        ///
        /// BLOCK GRANULARITY IS DECOUPLED FROM THE COLLECTION-VIEW SECTION COUNT (must-fix 1). The grid is ONE
        /// continuous `.feed` section at every zoom, but the ViewTime blocks must NOT be one giant block over the
        /// whole feed — that folded the dwell across ALL members (so the zoomed heatmap accrued ~uniformly instead
        /// of weighting on-screen dwell) and filed the WHOLE content height under the single newest head (so the
        /// newest spine mark ballooned). Instead:
        ///   • FEED FLOOR — ONE BLOCK PER PHOTO, each filing its own measured frame under its own id (AF48). The
        ///     pre-single-section path got this for free (a feed photo WAS a section, so a per-SECTION fold was a
        ///     per-photo fold); folding per-section after the single-section change silently folded the WHOLE feed
        ///     into one block filed under the newest id, ballooning the newest mark.
        ///   • ZOOMED — the visible items are partitioned into ONE BLOCK PER RENDERED ROW (AF59), chunked by the
        ///     SAME `StreamLayoutEstimate.itemsPerRow` count the layout breaks its rows on and `spineMarks`
        ///     partitions its marks by. Each row files ONE measured height under its head id, which is exactly the
        ///     id its mark carries — so the marks and the measured heights are the same partition and no mark can
        ///     inherit another shape's height. (It chunked per GAP-CLUSTER before the marks moved onto the rows.)
        private func publishVisibleBlocks(_ scrollView: UIScrollView) {
            model.setVisibleBlocks(currentOnScreenBlocks())
        }

        /// C13 (StreamGridScrolling) — the photos ACTUALLY on screen right now, as ViewTime BLOCKS (a feed run / a
        /// gap-cluster), each carrying its member ids + a MEASURED rendered height. `publishVisibleBlocks` files
        /// these into `model.setVisibleBlocks` on a scroll-settle / structural apply / zoom change so the Timeline
        /// Spine can weight each mark's HEIGHT by its block's on-screen extent (the masonry spine fix). Pure read of
        /// the laid-out cell frames — no mutation, no publish. Empty when the collection view has no usable viewport
        /// yet.
        ///
        /// NOTE (AF42/AF43): device ViewTime ACCRUAL no longer rides these blocks' even-split area share — the
        /// model pulls `currentOnScreenPhotoShares()` (per-on-screen-CELL true area) each ~1 Hz tick instead. These
        /// blocks now drive the spine mark HEIGHTS (and, on the mock/test path with no grid attached, the legacy
        /// `setVisibleBlocks` accrual the sampler unit tests exercise directly).
        func currentOnScreenBlocks() -> [ViewTimeBlockShare] {
            guard let cv = collectionView, cv.bounds.height > 0 else { return [] }
            let viewport = cv.bounds.height
            let layout = cv.collectionViewLayout
            // The visible window in CONTENT space (what the area share intersects against).
            let visibleTop = cv.contentOffset.y + cv.adjustedContentInset.top
            let visibleBottom = visibleTop + viewport
            return model.isFeedLevel
                ? feedFloorBlocks(layout: layout, visibleTop: visibleTop, visibleBottom: visibleBottom,
                                  viewport: viewport)
                : rowBlocks(layout: layout, itemsPerRow: laidOutItemsPerRow(in: cv), visibleTop: visibleTop,
                            visibleBottom: visibleBottom, viewport: viewport)
        }

        /// How many photos the CURRENTLY LAID-OUT grid flows onto one row — `StreamLayoutEstimate.itemsPerRow`, the
        /// same closed form `StreamGridLayout.prepareFlowIn` breaks its rows on and `spineMarks` partitions its
        /// marks by (AF59). Read against the width `prepare()` derives, and against the LAYOUT's own rung position
        /// rather than the model's: a live pinch drives the layout ahead of `model.zoomScale`, and partitioning the
        /// frames by the wrong count would union across two rows and file a double-height block under a row head.
        private func laidOutItemsPerRow(in cv: UICollectionView) -> Int {
            let feedWidth = max(0, cv.bounds.width - StreamView.contentHPadding * 2)
            return StreamLayoutEstimate.itemsPerRow(feedWidth: feedWidth,
                                                    rungPosition: gridLayout?.rungPosition ?? model.visibleRungPosition)
        }

        /// AF42/AF43 (StreamGridScrolling) — the ViewTime ACCRUAL shares: one entry per ON-SCREEN cell carrying its
        /// OWN visible-area fraction of the viewport (ADR-0022 §2.6). Unlike `currentOnScreenBlocks()` — which folds
        /// a ZOOMED bucket into ONE block whose share is split EVENLY across all its members (right for the spine's
        /// mark-HEIGHT weighting, WRONG for accrual: an even split hands every member, on-screen and off, an
        /// identical 1/N of each second — back when the Feed floor folded that way too, dwelling reddened nothing
        /// (AF42) while every photo slowly auto-loved into an all-red column spine (AF43)) — this measures each
        /// visible cell's TRUE on-screen area. A cell filling the screen earns ~1.0; a tile earns its fraction; an off-screen cell is
        /// absent (earns 0, stays black). The shares sum to at most 1.0 (the visible cells partition the viewport;
        /// chrome / gaps are the remainder). Pure read of the laid-out cell frames — no mutation, safe at 1 Hz.
        func currentOnScreenPhotoShares() -> [ViewTimeAreaShare] {
            guard let cv = collectionView, cv.bounds.width > 0, cv.bounds.height > 0 else { return [] }
            let top = cv.contentOffset.y + cv.adjustedContentInset.top
            let bottom = top + cv.bounds.height
            let left = cv.contentOffset.x + cv.adjustedContentInset.left
            let right = left + cv.bounds.width
            let viewportArea = (right - left) * (bottom - top)
            guard viewportArea > 0 else { return [] }
            let layout = cv.collectionViewLayout
            var out: [ViewTimeAreaShare] = []
            out.reserveCapacity(cv.indexPathsForVisibleItems.count)
            for indexPath in cv.indexPathsForVisibleItems {
                guard let id = blobID(at: indexPath),
                      let attrs = layout.layoutAttributesForItem(at: indexPath) else { continue }
                let f = attrs.frame
                let visW = max(0, min(right, f.maxX) - max(left, f.minX))
                let visH = max(0, min(bottom, f.maxY) - max(top, f.minY))
                let share = Double((visW * visH) / viewportArea)
                if share > 0 { out.append(ViewTimeAreaShare(blobID: id, share: share)) }
            }
            return out
        }

        /// FEED FLOOR blocks (AF48): ONE BLOCK PER PHOTO — each feed photo files its OWN measured frame under its
        /// OWN id. A Feed-level `ViewTimeBlockShare` is one-member BY CONTRACT (`spineMarks` emits one mark per
        /// visible photo, and the model keys `blockHeights` off `members.first`), and the pre-single-section path
        /// honoured that for free: each feed photo was its own SECTION, so folding per-section WAS folding per
        /// photo. Once the grid became ONE continuous `.feed` section at every rung, the very same per-section
        /// fold silently became a fold over the WHOLE FEED — one block carrying every id, whose height is the
        /// union of every cell frame, filed under `members.first` (the NEWEST id). The newest mark's weight was
        /// then the entire feed's height while every other mark fell back to the flat `feedRowHeight` estimate, so
        /// the newest mark ballooned and swallowed the track.
        ///
        /// Folding per PHOTO restores the spine's 1:1 mark ⇄ block invariant: the feed cells are full-width at the
        /// photo's TRUE ASPECT, so each mark is now weighted by its own photo's rendered height (a portrait mark is
        /// honestly taller than a landscape one) rather than by a uniform estimate. It also drops the even 1/N
        /// split at this level — each photo carries its own on-screen area share, matching what
        /// `currentOnScreenPhotoShares()` measures for accrual. Note the per-item walk is load-bearing here: the
        /// layout's O(1) `sectionRect` union is precisely the ballooning quantity, so it cannot back this level.
        private func feedFloorBlocks(layout: UICollectionViewLayout, visibleTop: CGFloat, visibleBottom: CGFloat,
                                     viewport: CGFloat) -> [ViewTimeBlockShare] {
            var blocks: [ViewTimeBlockShare] = []
            blocks.reserveCapacity(appliedSections.reduce(0) { $0 + $1.items.count })
            var flatBase = 0
            for applied in appliedSections {
                for (offset, id) in applied.items.enumerated() {
                    let item = flatBase + offset
                    if let block = blockShare(members: [id], itemIndices: item..<(item + 1), layout: layout,
                                              visibleTop: visibleTop, visibleBottom: visibleBottom,
                                              viewport: viewport) {
                        blocks.append(block)
                    }
                }
                flatBase += applied.items.count
            }
            return blocks
        }

        /// ZOOMED blocks (AF59): partition the ONE continuous section into ONE BLOCK PER RENDERED ROW, chunking the
        /// flat item list by the SAME `StreamLayoutEstimate.itemsPerRow` count `spineMarks` partitions its marks by
        /// — so every mark has exactly one block, keyed on the same row head, and each block unions exactly one
        /// row's frames.
        ///
        /// This MUST track the marks. It filed per GAP-CLUSTER before, which per-row marks make lethal:
        /// `spineMarkWeights` prefers `blockHeights[mark.id]`, so a row head that happened to coincide with a
        /// cluster head would inherit that cluster's whole multi-row height while every other row fell back to the
        /// one-row estimate — one mark swallowing the track.
        private func rowBlocks(layout: UICollectionViewLayout, itemsPerRow perRow: Int, visibleTop: CGFloat,
                               visibleBottom: CGFloat, viewport: CGFloat) -> [ViewTimeBlockShare] {
            // The ids come from the APPLIED snapshot, so `members` and the flat item indices are the same list by
            // construction — a row can never union a frame belonging to a neighbouring row.
            let ids = appliedSections.flatMap { $0.items }
            guard !ids.isEmpty, perRow > 0 else { return [] }
            var blocks: [ViewTimeBlockShare] = []
            blocks.reserveCapacity((ids.count + perRow - 1) / perRow)
            for start in stride(from: 0, to: ids.count, by: perRow) {
                let range = start..<min(start + perRow, ids.count)
                if let block = blockShare(members: Array(ids[range]), itemIndices: range, layout: layout,
                                          visibleTop: visibleTop, visibleBottom: visibleBottom, viewport: viewport) {
                    blocks.append(block)
                }
            }
            return blocks
        }

        /// Fold a CONTIGUOUS range of flat item indices (all in the single continuous section) into ONE
        /// `ViewTimeBlockShare` with the given member ids: unions their laid-out cell frames, then computes the
        /// block's on-screen area share of the viewport and its FULL measured rendered height (the union rect's
        /// height — the true extent the spine weights its mark by, independent of scroll position). `members` is
        /// passed EXPLICITLY (not derived from the range) so a zoomed bucket's `members.first` is the bucket HEAD
        /// the spine keys on, even though the flat range is newest-first within the cluster. Returns nil if none
        /// of the items are laid out yet (a bucket just scrolled into existence is measured next scroll tick).
        private func blockShare(members: [BlobID], itemIndices: Range<Int>, layout: UICollectionViewLayout,
                                visibleTop: CGFloat, visibleBottom: CGFloat, viewport: CGFloat) -> ViewTimeBlockShare? {
            var rect: CGRect?
            for item in itemIndices {
                guard let path = flatIndexPath(forItem: item),
                      let attrs = layout.layoutAttributesForItem(at: path) else { continue }
                rect = rect.map { $0.union(attrs.frame) } ?? attrs.frame
            }
            guard let r = rect else { return nil }
            // Visible-area share = the block's on-screen vertical fraction of the viewport (the same area weighting
            // the eager `blockAreaReporter` emits — a full-bleed block ~1.0, a half-scrolled one by its visible
            // height, an off-screen one 0).
            let top = max(visibleTop, r.minY)
            let bottom = min(visibleBottom, r.maxY)
            let visibleH = max(0, bottom - top)
            let share = Double(visibleH / viewport)
            return ViewTimeBlockShare(members: members, share: max(0, share), height: r.height)
        }

        /// Run the FEED → THUMB + visible-block share/height publish ONCE OUTSIDE a scroll — after the first
        /// layout, a rung crossing, or a snapshot apply — so the spine is correct BEFORE the user scrolls (the
        /// eager path got this for free from its layout-driven preferences). `layoutIfNeeded` forces the layout to
        /// settle so the cell frames + content size are real, not stale. A no-op-safe wrapper over the two scroll
        /// publishers, driven from `updateUIView` + post-apply.
        func publishSpineState() {
            guard let cv = collectionView else { return }
            cv.layoutIfNeeded()
            publishAutoTrack(cv)
            publishVisibleBlocks(cv)
        }

        // MARK: StreamGridScrolling — DRAG → FEED (the spine thumb drag / tap-to-jump scrolls the grid)

        /// DRAG → FEED: map a spine scroll fraction (0 = newest/top, 1 = oldest/bottom) onto the collection view's
        /// content offset and scroll there — the grid analogue of the eager path's `scrollFeed(to:proxy:)`. With the
        /// single continuous section the old fraction→SECTION mapping would always resolve to section 0 (the top),
        /// so the fraction now picks the target ITEM (the same `TimelineSpineGeometry.index(forFraction:count:)`
        /// mapping, over the flat item count), and we scroll that item's TOP to the viewport top (the eager `.top`
        /// anchor), clamped to the scrollable range.
        ///
        /// OCD14 — THE JUMP MUST RE-PUBLISH ITSELF. `setContentOffset` does fire `scrollViewDidScroll`, but that
        /// publish is WORTHLESS on a jump: it runs SYNCHRONOUSLY inside the offset change, BEFORE the collection
        /// view re-lays-out, so `publishAutoTrack`'s `visibleIndexRange` reads `indexPathsForVisibleItems` — still
        /// the PRE-jump cells. The fraction it publishes equals the one already on the bridge, the bridge deadband
        /// rejects it, and the thumb never moves. (The drag path never showed this because the drag writes
        /// `scroll.fraction` itself on the way in; only tap-to-jump depends on this feedback loop for the answer.)
        /// So settle the layout and publish again from the REAL post-jump visible set — the same
        /// `layoutIfNeeded`-then-publish shape `publishSpineState` exists for. `publishSpineState` (not a bare
        /// `publishAutoTrack`) because a programmatic jump fires neither `scrollViewDidEndDragging` nor
        /// `scrollViewDidEndDecelerating`, so the ViewTime block shares + measured mark heights for the
        /// newly-visible region have no other publish path either.
        ///
        /// Skipped while `gridSpineIsDragging`: a live drag calls this EVERY tick and already owns the fraction
        /// (the model stands the auto-track down for the drag's life), so re-publishing would only add an
        /// O(visible) `layoutAttributes` walk per tick for an answer that is discarded.
        func scrollGrid(toFraction frac: CGFloat) {
            guard let cv = collectionView, !appliedSections.isEmpty else { return }
            let total = appliedSections.reduce(0) { $0 + $1.items.count }
            guard total > 0,
                  let itemIdx = TimelineSpineGeometry.index(forFraction: frac, count: total),
                  let path = flatIndexPath(forItem: itemIdx) else { return }
            cv.layoutIfNeeded()
            guard let attrs = cv.collectionViewLayout.layoutAttributesForItem(at: path) else { return }
            // No headers in the continuous grid — land the target cell's TOP at the viewport top directly.
            let targetTop = attrs.frame.minY
            let minY = -cv.adjustedContentInset.top
            let maxY = max(minY, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
            let clamped = min(maxY, max(minY, targetTop - cv.adjustedContentInset.top))
            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: clamped), animated: false)
            guard !model.gridSpineIsDragging else { return }
            publishSpineState()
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

        /// Convert a FLAT item index (across the applied sections in order) to its IndexPath — the inverse of
        /// `flatIndex(of:)`, used by the spine's DRAG → FEED scroll. nil for an out-of-range index. With the single
        /// continuous section this is just `IndexPath(item: flat, section: 0)`, but it stays section-correct through
        /// the transient multi-section apply window too.
        private func flatIndexPath(forItem flat: Int) -> IndexPath? {
            guard flat >= 0 else { return nil }
            var remaining = flat
            for (s, sec) in appliedSections.enumerated() {
                if remaining < sec.items.count { return IndexPath(item: remaining, section: s) }
                remaining -= sec.items.count
            }
            return nil
        }

        // MARK: Interactive pinch-zoom (Slice 1 — the crux)
        //
        // TODO (X59 follow-ups — deliberately NOT in this change, tracked separately):
        //   #3 LAYOUT-ANCHORED FOCAL OFFSET — anchor the focal cell inside `StreamGridLayout.prepare()` (via a
        //      target content-offset the layout returns) rather than the post-hoc `setContentOffset` re-pin in
        //      `applyFocalAnchor`, so the focal photo can never micro-drift between the invalidate and the re-pin.
        //   #4 O(visible) LAYOUT — make `StreamGridLayout` compute only the on-screen rows per invalidate instead
        //      of the whole feed, so a pinch over a very large library stays O(visible), not O(all-photos).

        /// The cumulative `recognizer.scale` from the LAST tick — we derive the INCREMENTAL factor as
        /// `scale / lastScale` exactly as the eager path's `value / lastMagnification` does, so the model's
        /// `applyPinch` receives the same per-tick factor it expects. Reset to 1 on .began / .ended.
        private var lastPinchScale: CGFloat = 1

        /// X59 — the Coordinator-local LIVE pinch scale. The whole gesture drives the layout off THIS plain
        /// (non-`@Published`) value instead of `model.zoomScale`, so a pinch tick reflows the cells WITHOUT fanning
        /// a `@Published zoomScale` mutation out through SwiftUI (which forced a full `updateUIView` + SwiftUI
        /// re-eval + an O(feed) `rebuildSnapshot` EVERY frame — the jank Apple Photos never pays). Seeded from
        /// `model.zoomScale` on `.began` (`beginPinch`) and committed back into the model EXACTLY ONCE on `.ended`
        /// (`settleZoom`). `private(set)` so a unit test can read the committed value; only the pinch path writes it.
        private(set) var livePinchScale: CGFloat = StreamZoomScale.minScale

        /// The continuous rung POSITION for the live pinch scale — the layout's per-tick sizing input mid-gesture
        /// (the analogue of `model.visibleRungPosition`, read off `livePinchScale` so it tracks the finger, not the
        /// frozen model).
        private var livePinchRungPosition: CGFloat { StreamZoomScale.rungPosition(forScale: livePinchScale) }

        /// Whether the live pinch scale sits in the Feed-floor zone — mirrors `StreamViewModel.isFeedLevel`
        /// (`visibleRungPosition < 0.5`) exactly, off `livePinchScale`. Drives the mid-pinch imperative Feed<->grid
        /// layout-zone flip.
        private var livePinchIsFeed: Bool { livePinchRungPosition < 0.5 }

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
                beginPinch()
                // Capture the FOCAL ANCHOR — the cell under the pinch centroid + its on-screen Y — so the columns
                // can re-wrap under the fingers without the focal photo drifting (set every tick after the layout
                // re-computes, in `applyFocalAnchor`).
                captureFocalAnchor(recognizer: recognizer)
            case .changed:
                let raw = recognizer.scale
                let factor = lastPinchScale > 0 ? raw / lastPinchScale : 1
                lastPinchScale = raw
                #if DEBUG || MYCLICK_DEVELOPER
                let _pinchT0 = CACurrentMediaTime()
                applyZoom(factor: factor)
                StreamScrollPerfProbe.shared.recordHandler(ms: (CACurrentMediaTime() - _pinchT0) * 1000)
                #else
                applyZoom(factor: factor)
                #endif
            case .ended, .cancelled, .failed:
                lastPinchScale = 1
                endPinch()
            default:
                break
            }
        }

        /// X59 — the `.began` lifecycle, split out of `handlePinch` so a unit test can drive a pinch without a live
        /// `UIPinchGestureRecognizer` (whose `.state`/`.scale` can't be synthesised). SEEDS the live scale from the
        /// committed model scale, CLOSES the reactive gate (`beginGridPinch` — `updateUIView` then early-returns the
        /// heavy per-tick work), samples the start zone ONCE (at the floor the gesture sits ON the boundary and may
        /// cross into Focus; above it, a confined browse that clamps at the floor), and resets the per-gesture latches.
        func beginPinch() {
            #if DEBUG || MYCLICK_DEVELOPER
            StreamScrollPerfProbe.shared.begin("pinch")
            #endif
            // X59 snap (Carl 2026-07-13): a fresh pinch during the settle-snap animation TAKES OVER — cancel the
            // snap and keep the live scale where the animation had reached (don't reseed from the not-yet-committed
            // `model.zoomScale`, which still holds the pre-gesture value until `settleZoom` runs).
            let wasSnapping = snapLink != nil
            cancelSnapAnimation()
            if !wasSnapping { livePinchScale = model.zoomScale }
            model.beginGridPinch()
            // Sample the start zone ONCE — at the floor the gesture sits ON the boundary (may cross into Focus);
            // above the floor it is a browse gesture (confined, clamps at the floor).
            let atFloor = livePinchIsFeed && livePinchScale <= StreamZoomScale.minScale + 0.0001
            pinchStartZone = FocusHandoff.entryStartZone(isAtFeedFloor: atFloor)
            firedBoundaryHaptic = false
            crossedToFocusThisGesture = false
            didEnterFocusViaPinch = false
        }

        /// X59 — the `.ended` lifecycle (also the unit-test entry point — see `beginPinch`). Clears the per-gesture
        /// latches + the focal anchor, SETTLES (commits the live scale into the model exactly once + refreshes the
        /// spine once — `settleZoom`), then REOPENS the reactive gate (`endGridPinch`) LAST, so the single coalesced
        /// `updateUIView` that follows sees the committed state and reconciles snapshot / cell shapes / spine in one pass.
        func endPinch() {
            #if DEBUG || MYCLICK_DEVELOPER
            StreamScrollPerfProbe.shared.end()
            #endif
            pinchStartZone = nil
            firedBoundaryHaptic = false
            crossedToFocusThisGesture = false
            // X59 SNAP-TO-GRID ON RELEASE (Carl 2026-07-13 — reinstating a settle-snap, but to whole COLUMNS, not
            // ladder rungs). Continuous while the fingers move; on lift-off ease to the nearest whole-column grid so
            // it never rests on a half-column with a clipped trailing thumb. The focal anchor stays pinned THROUGH
            // the animation (cleared in `stepSnapAnimation` on completion) so the photo under the fingers doesn't
            // drift as it settles. A target within a hair of the current scale (already whole, or parked in Focus at
            // the floor) skips the animation and settles at once.
            if let target = nearestWholeColumnScale(), abs(target - livePinchScale) > 0.001 {
                beginSnapAnimation(to: target)
            } else {
                focalAnchorIndexPath = nil    // no anchoring outside a live pinch — a fresh gesture re-captures
                focalAnchorScreenY = nil
                settleZoom()
                model.endGridPinch()
            }
        }

        // MARK: X59 settle-snap to the nearest whole-column grid

        /// A `CADisplayLink` driving the release settle-snap. Non-nil ONLY while the snap is animating; a fresh
        /// `.began` or the snap's own completion invalidates it.
        private var snapLink: CADisplayLink?
        private var snapStart: CFTimeInterval = 0
        private var snapFromScale: CGFloat = StreamZoomScale.minScale
        private var snapToScale: CGFloat = StreamZoomScale.minScale
        private let snapDuration: CFTimeInterval = 0.24

        /// The continuous scale whose flow-in layout lands EXACTLY on the NEAREST whole column count to where the
        /// pinch left off — the settle-snap target. `nil` when there is no collection view yet. At the Feed floor
        /// the nearest whole count is 1, so this returns ~`minScale` (a no-op snap that leaves the 1-up untouched).
        private func nearestWholeColumnScale() -> CGFloat? {
            guard let cv = collectionView else { return nil }
            let feedWidth = max(0, cv.bounds.width - StreamView.contentHPadding * 2)
            guard feedWidth > 0 else { return nil }
            let c = StreamLayoutEstimate.continuousColumns(feedWidth: feedWidth, rungPosition: livePinchRungPosition)
            let k = max(1, Int(c.rounded()))
            let pos = StreamLayoutEstimate.rungPosition(forColumns: k, feedWidth: feedWidth)
            return StreamZoomScale.scale(forRungPosition: pos)
        }

        /// Start the settle-snap: ease `livePinchScale` from where the fingers left it to the nearest whole-column
        /// `target` over `snapDuration` (ease-out cubic), reflowing the grid every frame so the thumbs glide into a
        /// clean grid. The grid-pinch gate stays CLOSED (we defer `model.endGridPinch()` to the animation's final
        /// frame) so `updateUIView` doesn't fight the animation, and the focal anchor stays pinned through the settle.
        private func beginSnapAnimation(to target: CGFloat) {
            cancelSnapAnimation()
            snapFromScale = livePinchScale
            snapToScale = target
            snapStart = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(stepSnapAnimation))
            link.add(to: .main, forMode: .common)
            snapLink = link
        }

        /// One frame of the settle-snap. On the final frame it clears the focal anchor, commits the snapped scale
        /// into the model (`settleZoom`), and REOPENS the grid-pinch gate (`endGridPinch`) — the same lift-off
        /// bookkeeping the no-snap path did inline, now deferred to the end of the animation.
        @objc private func stepSnapAnimation() {
            let elapsed = CACurrentMediaTime() - snapStart
            let t = snapDuration > 0 ? min(1, elapsed / snapDuration) : 1
            let eased = 1 - pow(1 - CGFloat(t), 3)     // ease-out cubic
            livePinchScale = snapFromScale + (snapToScale - snapFromScale) * eased
            gridLayout?.rungPosition = livePinchRungPosition
            reflowLayoutForZoomTick()
            if t >= 1 {
                cancelSnapAnimation()
                focalAnchorIndexPath = nil
                focalAnchorScreenY = nil
                settleZoom()
                model.endGridPinch()
            }
        }

        /// Tear down the snap display link — on completion, or when a fresh pinch takes over. Idempotent.
        private func cancelSnapAnimation() {
            snapLink?.invalidate()
            snapLink = nil
        }

        /// Route ONE pinch tick through the zoom gate and apply it. The start zone (sampled once on `.began`,
        /// `pinchStartZone`) decides whether a spread that reaches the Feed floor CROSSES into Focus
        /// (`.boundary` — began on the floor) or CLAMPS at it (`.browse` — began up-stream). SELECT MODE forces
        /// the `.stream` arm: the column-density ramp still works (Carl's locked UX), but a spread never crosses
        /// into Focus — it just clamps at the floor. Every applied tick re-syncs the layout scalar + invalidates
        /// so the cells reflow live.
        func applyZoom(factor: CGFloat) {
            // X59 — everything reads the Coordinator-local LIVE scale, never `@Published model.zoomScale` (which
            // stays frozen at its pre-gesture value until the `.ended` commit). `atFloor` + the start-zone gate +
            // the layout reflow all derive from `livePinchScale`.
            let atFloor = livePinchIsFeed && livePinchScale <= StreamZoomScale.minScale + 0.0001
            // The start zone was sampled on `.began`; default to `.browse` (confined — clamps at the floor) for
            // any tick that somehow arrives before a `.began` (defensive — never crosses by accident).
            let zone = pinchStartZone ?? .browse
            let routed = routePinch(factor: factor, isAtFeedFloor: atFloor, startZone: zone)
            lastPinchOutcome = routed
            switch routed {
            case .stream:
                let beforeFeed = livePinchIsFeed
                // Drive the LIVE scale (a plain value) — NOT `model.applyPinch`, which would mutate `@Published
                // zoomScale` and fan a full SwiftUI re-eval + an O(feed) `rebuildSnapshot` out EVERY gesture frame
                // (the X59 jank). The layout rides `rungPosition` off the live scale, so the cells still grow /
                // shrink + reflow columns smoothly under the fingers (pure frame math + a GPU rescale of the one
                // cached bitmap, no re-decode).
                livePinchScale = StreamZoomScale.applyPinch(base: livePinchScale, factor: factor)
                gridLayout?.rungPosition = livePinchRungPosition
                // MID-PINCH Feed<->grid crossing: flip the layout FRAME zone IMPERATIVELY. This is the ONE structural
                // thing that must still happen live — the frames must reflow feed-1up ⇄ grid-thumb under the fingers.
                // The heavier reconciliation a crossing used to trigger here — `rebuildSnapshot` (an O(feed) map +
                // fingerprint) and the cell-BODY chrome reshape (`refreshVisibleCellShapesIfZoneChanged`) — is gated
                // off during the pinch and runs ONCE on `.ended`, when the committed model state flows through a full
                // `updateUIView`. The single continuous `.feed` section spans both zones, so NO snapshot re-apply is
                // needed to cross — only this zone selector, whose `didSet` reflows the frames.
                if livePinchIsFeed != beforeFeed {
                    gridLayout?.appliedIsFeedZone = livePinchIsFeed
                }
                // CONTINUOUS COLUMN-COUNT REFLOW (build-1060+). The >=3-column grid sizes cells off the continuous
                // `cellSize` ramp + a `round(continuousColumns)` justified column count, so a bare `invalidateLayout()`
                // IS the smooth reflow — the cells shrink/grow continuously and the column count flips at the
                // midpoint. The reflow then re-pins the focal anchor so the photo under the fingers doesn't drift as
                // the columns re-pack.
                reflowLayoutForZoomTick()
            case .enterFocus:
                // A spread that BEGAN on the Feed floor crosses the GATE into Focus. The grid pinch has no photo
                // under the fingers (the pinch is on the whole feed), so Focus opens on the SELECTED photo if
                // there is one, else the newest visible (top of the feed) — the same target the eager no-arg
                // `enterFocus()` resolves. The boundary haptic marks the crossing (the rung-detent tick stays OFF,
                // Carl removed it). The `onFocus` closure raises the unified 1-up overlay (same surface the
                // eager path + the double-tap use). One-shot per gesture via the `crossedToFocusThisGesture` latch
                // inside `enterFocusFromPinch`: the gate keeps routing `.enterFocus` every `.changed` tick while the
                // fingers stay spread past the floor — Focus is a SwiftUI OVERLAY that does NOT cancel this live
                // recognizer, and the `.enterFocus` branch never drives `livePinchScale`, so `livePinchIsFeed` stays
                // true and the gate never falls to `.stream`. The latch is what stops boundaryGate + onFocus from re-firing per frame
                // (the grid's equivalent of the eager path's `guard focusedID == nil else { return }`).
                enterFocusFromPinch()
            case .clampAtFeedFloor:
                // Confined to browse — a spread that began up-stream HOLDS at the Feed floor (the hard stop) and
                // buzzes the boundary haptic ONCE. The live scale already clamps to minScale (and this branch never
                // drives it), so not driving past the floor IS the clamp; we only fire the haptic.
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
            // X59 — COMMIT the live scale into the model EXACTLY ONCE, now that the gesture ended (the whole gesture
            // drove the layout off `livePinchScale` and never published `zoomScale`). `setZoomScaleDuringPinch`
            // writes the clamped scale; `settleZoomNoSnap` then persists the coarse level + flashes the honest
            // readout — both read `zoomScale`, so the commit MUST precede them.
            model.setZoomScaleDuringPinch(livePinchScale)
            model.settleZoomNoSnap(feedWidth: settleFeedWidth())
            gridLayout?.sectionItemCounts = appliedSections.map { $0.items.count }
            // No animated scale move — the rung position is already at rest (the pinch left it there). Re-assert the
            // resting rung + zone off the just-committed model, then a single invalidate commits the final frame.
            gridLayout?.rungPosition = model.visibleRungPosition
            gridLayout?.appliedIsFeedZone = model.isFeedLevel
            gridLayout?.invalidateLayout()
            collectionView?.layoutIfNeeded()
            // X59 — refresh the spine + ViewTime heatmap ONCE on lift-off (the per-tick publishes were gated off
            // during the pinch via `gridPinchActive`). Reads the settled layout committed just above.
            publishSpineState()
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

        /// How long after a single tap a second tap on the SAME cell is read as tap-2 of a double tap and toggles
        /// SILENTLY. Deliberately looser than UIKit's ~0.3s double-tap interval: that interval is measured tap-1-UP
        /// to tap-2-DOWN, whereas what we compare is tap-1-UP to tap-2-UP, so an unhurried double tap's second
        /// action can land well past 0.3s. Erring loose costs at worst ONE missing buzz on a deliberate re-tap of
        /// the same cell inside the window; erring tight would put a spurious third buzz on an ordinary double tap.
        private static let doubleTapHapticWindow: TimeInterval = 0.4

        /// The id + time of the last single tap that reached the single-select toggle. The only signal available
        /// for spotting tap-2 of a double tap before the double-tap action has fired (see `routeSingleTap`).
        private var lastSingleTap: (id: BlobID, at: TimeInterval)?

        /// Whether a single tap on `id` at `now` is tap-2 of a double tap — the SAME cell tapped again inside the
        /// window. PURE (the previous tap is passed in) so the window rule is unit-testable without a live
        /// recognizer. Drives the HAPTIC only; see `routeSingleTap` for why it must never decide state.
        static func isSecondTap(of previous: (id: BlobID, at: TimeInterval)?,
                                id: BlobID, at now: TimeInterval) -> Bool {
            guard let previous, previous.id == id else { return false }
            return now - previous.at < doubleTapHapticWindow
        }

        /// SINGLE TAP on a cell. SELECT OFF -> TOGGLE that photo's SINGLE selection (`model.select`): a tap lights
        /// an unselected cell's border, a tap on the lit one clears it. It does NOT open the photo — only the
        /// double tap does. SELECT ON -> TOGGLE that photo's membership in the multi-selection
        /// (`model.toggleSelection`); the cell's lit border + checkmark (already driven off `model.isSelected`)
        /// flips reactively. A tap in a gap (no cell under the point) is ignored. With no `require(toFail:)` on the
        /// double-tap this fires the instant a finger lifts, including for tap-2 of a double tap — `routeSingleTap`
        /// absorbs that delivery.
        @objc func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            guard let id = cellID(under: recognizer) else { return }
            routeSingleTap(id)
        }

        /// DOUBLE-TAP a cell -> Focus DIRECTLY on it (Carl's locked rule: the double tap is the only way a grid
        /// gesture opens a photo). Opens the unified 1-up overlay via the `onFocus` closure, which selects the id
        /// on the way through (`model.peek` force-sets `selectedID`). Suppressed in select mode (locked UX — a tap
        /// there only ever toggles selection, never opens Focus), matching the eager grid's `StreamCellTapGesture`,
        /// which attaches no count:2 recognizer when select is on.
        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard !model.selectMode else { return }
            guard let id = cellID(under: recognizer) else { return }
            routeDoubleTap(id)
        }

        /// Single-tap routing, split from the recognizer so the branch is testable without a live
        /// `UITapGestureRecognizer` + hit-test (`at` is injectable for the same reason). SELECT ON -> TOGGLE the id
        /// in the multi-selection (`model.toggleSelection`). SELECT OFF -> TOGGLE the SINGLE selection
        /// (`model.select`); it never opens the 1-up.
        ///
        /// HAPTICS ACROSS A DOUBLE TAP. With no `require(toFail:)` edge UIKit delivers `tap1, tap2, double`, and it
        /// does NOT contractually order tap-2's single-tap action against the double-tap action. A double tap must
        /// buzz exactly twice: tap-1's select buzz is irreducible (it fired before a second tap existed) and
        /// `peek()` adds the open buzz, so tap-2's is the one that has to go — under BOTH orders.
        ///   - DOUBLE first: `model.select`'s peek guard makes tap-2 bail whole, state and buzz together.
        ///   - SINGLE first: the guard cannot help (no peek is open yet), so we spot tap-2 here — a second tap on
        ///     the SAME id inside `doubleTapHapticWindow` — and toggle it SILENTLY.
        /// It still TOGGLES: the window is a haptic heuristic and must never decide state, so a mis-window costs a
        /// buzz, never a wrong border. The transient it leaves in that order (tap-2 clears the selection, then
        /// `peek()` re-sets it) never paints — both land in the SAME runloop turn, so SwiftUI coalesces them into
        /// one render.
        func routeSingleTap(_ id: BlobID, at now: TimeInterval = CACurrentMediaTime()) {
            if model.selectMode {
                model.toggleSelection(id)
                return
            }
            let silent = Self.isSecondTap(of: lastSingleTap, id: id, at: now)
            lastSingleTap = (id, now)
            model.select(id, silent: silent)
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
            // AF99b — the SAME "Stream paint auto-scroll" switch the eager `StreamView` copy reads. One feature,
            // two implementations (eager grid + collection view), so one switch: an A/B that disarmed only one
            // of them would leave the other ticking and read as "no change". Consulted at the schedule point.
            guard AppSettings.storedTickStreamAutoScroll() else { return }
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

// MARK: - StreamGridCellCore / StreamGridCellBody — per-cell SwiftUI bodies (PORTED from BigPhotoRow)
//
// `StreamGridCellCore` — photo + chrome WITHOUT metadata capsules. Hosted alone when beans are hidden.
// `StreamGridCellBody` — core + metadata capsules (Feed level only). Hosted when beans are visible.
//
// TWO hosting trees (not one body with an `if !hidden` branch) because `UIHostingConfiguration` on device can
// keep painting capsule layers even after SwiftUI unmounts them (#591, build 1186). The Coordinator picks the
// registration + body type from `Item.beansHidden` at config time.
//
// `isFeed` is an EXPLICIT stored value (captured from `model.isFeedLevel` at config time) — the stale-shape fix.
struct StreamGridCellCore: View {
    let entry: StreamEntry
    @ObservedObject var model: StreamViewModel
    /// The grid's ≤2-slot autoplay controller (owned by the Coordinator). Drives muted looping motion + the
    /// tap-to-play affordance for a video / Live cell; unused for a still photo.
    @ObservedObject var autoplay: StreamAutoplayController
    /// Feed level (1-up big photo) vs a zoomed-out thumb. Captured at cell-config time (see header comment).
    var isFeed: Bool = true

    /// Whether this cell shows the LIT border: select mode ⇒ the multi-selection set, else the single-selection.
    private var lit: Bool {
        model.selectMode ? model.isSelected(entry.id) : (entry.id == model.selectedID)
    }

    private var cornerRadius: CGFloat { isFeed ? 14 : 6 }

    var body: some View {
        // CURRENT-GROUP SPOTLIGHT: this cell's lit/recede treatment (single home: `StreamGroupSpotlight`). Read
        // ONCE; `opacity` is a MULTIPLIER folded onto `photoTimelineOpacity` below so the two never fight.
        let spotlight = model.spotlightTreatment(for: entry.id)
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    Group {
                        if model.bytesEncrypted {
                            // Motion media (video / Live) routes through the autoplay surface — muted looping in
                            // its ≤2-slot, a static thumbnail + tap-to-play otherwise. Stills keep the plain
                            // protected-media path. FIX 6a — route on the PRE-DECRYPT `isMotionMediaBlob` signal so
                            // a known clip mounts the autoplay surface (poster + play glyph) before its movie URL
                            // lands; a still simply never routes here.
                            if model.isMotionMediaBlob(entry.id) {
                                StreamGridAutoplayMedia(model: model, autoplay: autoplay,
                                                        id: entry.id, isFeed: isFeed)
                            } else {
                                StreamProtectedMediaContent(model: model, id: entry.id, big: isFeed)
                            }
                        } else {
                            ScenePlaceholder(seed: entry.renderSeed, faceCount: entry.faceCount, big: isFeed)
                        }
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(lit ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2,
                                  lineWidth: lit ? 2 : 1))

            // The per-cell "YOURS" tag is RETIRED — redundant with the Outbound / Inbound (Yours) toggle. Its
            // old top-left slot is now free, so the select checkmark no longer needs to dodge it.
            if model.selectMode && model.isSelected(entry.id) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: isFeed ? 22 : 16, weight: .bold))
                    .foregroundStyle(Color.black, Color.white)
                    .padding(isFeed ? 8 : 4)
                    .accessibilityIdentifier("stream-photo-checked-\(entry.id.uuidString.prefix(4))")
            }

            // MOTION AFFORDANCE — the centre play glyph (video) / Live rings (Live) and the muted looping
            // autoplay now live INSIDE `StreamGridAutoplayMedia` (the media overlay above), so the dormant
            // press-and-hold `StreamLiveHoldRing` is no longer mounted here. The tap-to-play button is a
            // `UIControl`, so the grid's single-tap yields to it exactly as it does for the heart / eye below.

        }
        // STATE CUES — MIRROR THE ONE-UP VIEW (Task 2): the heart (or the unseen "new" dot that shares its slot)
        // on the RIGHT edge vertically centred, and the always-present hide/unhide toggle on the LEFT edge — the
        // SAME placement the one-up `StreamHeartHUD` / `StreamHideHUD` use. At Feed level these are the interactive
        // `HeartButton` + the full `HideButton` toggle (a tap loves / hides WITHOUT opening one-up — hide a visible
        // photo, unhide a hidden one, straight from the grid); on a zoomed-out thumb they are the compact
        // non-interactive cue (see `StreamPhotoStateCorner`).
        //
        // FIX 2 — the two cues are TWO SEPARATE `.overlay` modifiers with DISTINCT stable identities, NOT two
        // adjacent same-type ZStack siblings. As adjacent siblings the LEADING eye did not render at Feed level on
        // device (the heart still did) — the #591/#592 `UIHostingConfiguration` ghost/mount class this file has
        // fought: the second same-type subtree was dropped on cell reconfigure. Distinct `.overlay` nodes + `.id`
        // give each cue its own identity so both mount reliably. Each self-aligns to its edge via its internal
        // `.frame(maxWidth:.infinity,…)`, so `.overlay` (centre by default) still pins it edge-centred.
        .overlay {
            StreamPhotoStateCorner(model: model, id: entry.id, isFeed: isFeed, edge: .trailing)
                .id("stream-state-trailing-\(entry.id.uuidString)")
        }
        .overlay {
            StreamPhotoStateCorner(model: model, id: entry.id, isFeed: isFeed, edge: .leading)
                .id("stream-state-leading-\(entry.id.uuidString)")
        }
        // COMBINED spotlight: dim (× existing opacity, never clobbering the show-hidden dim) + desaturate.
        // Animated by KEYING on `currentTopGroupKey`, so it GLIDES only when the top bucket changes — not on
        // every scroll tick. Monochrome + blur-free by construction (see `StreamGroupSpotlight`). NO scale swell:
        // the lit group is signalled by brightness + colour alone, so highlighted cells never enlarge into each
        // other when the grid is zoomed out (AF20).
        .opacity(model.photoTimelineOpacity(entry.id) * spotlight.opacity)
        .saturation(spotlight.saturation)
        .animation(.easeInOut(duration: StreamGroupSpotlight.animationDuration), value: model.currentTopGroupKey)
        .contentShape(Rectangle())
        .accessibilityIdentifier("stream-photo-\(entry.id.uuidString.prefix(4))")
    }
}

/// Per-photo metadata capsules (click name, ViewTime, timestamp). NEVER hosted when beans are hidden (the
/// Core-vs-Body cell swap unmounts the whole tree during peek / Focus / spine — the device-ghost-safe hide).
///
/// TRANSIENT AT REST (2026-07-14): even when hosted (Body cell, beans not hidden), the bean is a BROWSING aid,
/// not a permanent fixture — it fades in while the feed is actively SCROLLING and fades back out when the feed
/// comes to rest, so returning to the one-column feed (e.g. after a zoom round-trip into 1-up / Focus) leaves a
/// clean cell instead of a stuck metadata capsule. Driven by OPACITY (the view stays MOUNTED) rather than an
/// `if` branch, so it can never leave a stale `UIHostingConfiguration` capsule layer painted on device (the
/// #591 / build-1186 class of bug). `feedIsScrolling` flips only on drag/decel begin+end (not per frame), so
/// this is a cheap reactive read.
private struct StreamGridCellMetadataBean: View {
    let entry: StreamEntry
    @ObservedObject var model: StreamViewModel

    var body: some View {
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
        // TRANSIENT: visible only while the feed is actively scrolling; fades out at rest so the resting
        // one-column feed (and the return from a 1-up / Focus round-trip) is clean, not a stuck capsule.
        .opacity(model.feedIsScrolling ? 1 : 0)
        .animation(.easeInOut(duration: 0.22), value: model.feedIsScrolling)
        .allowsHitTesting(false)
        .accessibilityIdentifier("stream-metadata-bean-\(entry.id.uuidString.prefix(4))")
    }
}

/// Full cell body: core photo + Feed-level metadata capsules.
struct StreamGridCellBody: View {
    let entry: StreamEntry
    @ObservedObject var model: StreamViewModel
    @ObservedObject var autoplay: StreamAutoplayController
    var isFeed: Bool = true

    var body: some View {
        StreamGridCellCore(entry: entry, model: model, autoplay: autoplay, isFeed: isFeed)
            .overlay {
                if isFeed {
                    // The metadata bean sits at the very bottom edge — the retired bottom info bar no longer
                    // occupies that line, and the relocated state cues (heart / eye) now live on the vertical
                    // edges, so the bean needs no lift. It is transient (fades in only while scrolling).
                    StreamGridCellMetadataBean(entry: entry, model: model)
                }
            }
    }
}
