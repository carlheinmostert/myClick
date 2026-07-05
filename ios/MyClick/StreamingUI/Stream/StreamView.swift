import SwiftUI

// MARK: - StreamView — the STREAM (receive) production surface
//
// A vertical scrolling feed of the actual photos, newest at top. A LEFT-EDGE timeline-spine coverage
// heatmap (bright = unseen, cools as photos dwell) + a draggable scrubber. PINCH zooms out through a
// time-bucket ladder (feed → 5-min → 30-min → day) and pinch-in to the feed/single photo. The floating
// Action toolbar offers Download + outbound-only Retract (two-tap arm-confirm). Inbound|Outbound toggle
// + per-Click filter pills. New arrivals are anchor-preserving (the viewport never jumps).
//
// No business logic here — `StreamViewModel` owns it all. Renders in both orientations: the spine + feed
// sit side by side; a wide layout just gives the feed more width.

struct StreamView: View {
    // The model is OWNED EXTERNALLY and injected (Task A — model hoist). The ring's `RingNavShell` holds
    // a single long-lived `StreamViewModel` in a `@StateObject` holder so leaving + returning to the
    // Stream reuses the SAME model (its filters AND its in-memory decrypt cache persist; no re-list /
    // re-decrypt on return). The heavy VIEW still mounts/unmounts with the surface (a co-mounted Stream
    // collapses the live camera — see RingNavShell). The dev rig path injects its model via
    // `StreamViewHosting`, which owns the `@StateObject` for that (rig-only) lifetime.
    @ObservedObject var model: StreamViewModel
    let onBack: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase

    /// Whether the live "Matrix" streaming backdrop (MatrixBackdrop) should animate. Driven by the SAME
    /// on-screen + scene-active lifecycle the feed already uses (`setStreamOnScreen` / `scenePhase`), so the
    /// always-on rain pauses the instant the Stream leaves the screen or the app backgrounds — it never
    /// animates off-screen. True only while the Stream is on-screen AND the app is active.
    @State private var backdropActive = false

    /// The scrubber position (0 = Now/top, 1 = oldest/bottom). The Spine's drag WRITES it; the feed's
    /// `ScrollViewReader` READS it to `scrollTo` (the dead-wire fix, ADR-0022 §2.5). The feed-driven
    /// auto-track also writes it — but ONLY while not dragging (the guard below).
    @State private var scrollFraction: CGFloat = 0

    /// The viewport-proportional thumb height as a fraction of the track (ADR-0022 §2.5): `viewport /
    /// content`. Computed from the feed's content height vs its visible height; 1.0 when everything fits.
    @State private var thumbHeightFraction: CGFloat = 1

    /// The drag-vs-auto-track guard (ADR-0022 §2.5). True while the finger is down on the Spine thumb. While
    /// true the feed's scroll-offset preference must NOT write `scrollFraction` (the drag owns it); while
    /// false a programmatic `scrollTo` from a drag must NOT be re-triggered by the resulting offset change.
    @State private var isDraggingThumb = false

    /// The feed's measured content + viewport heights, for the viewport-proportional thumb. Updated from the
    /// scroll-offset reader.
    @State private var feedViewportHeight: CGFloat = 0
    @State private var feedContentHeight: CGFloat = 0

    /// The continuous `zoomScale` sampled at finger-down. The grid pinch maps each cumulative
    /// `MagnificationGesture` value back to this base, so the same finger distance lands at the same zoom even
    /// when a hot device drops gesture frames.
    @State private var pinchBaseScale: CGFloat?

    /// THE GUARDED GATE (the Feed↔Focus detent). Which world the CURRENT Stream pinch gesture started in,
    /// sampled ONCE on the first `.onChanged` tick and held for the gesture's life (reset to nil on end). A
    /// gesture that began UP in browse is confined — a spread clamps at the Feed floor and cannot enter Focus;
    /// only a gesture that began ON the floor crosses. See `FocusHandoff.entryStartZone`.
    @State private var pinchStartZone: FocusHandoff.GestureStartZone?

    /// Latches that this gesture has already fired the heavy boundary haptic at the clamp, so a confined spread
    /// held against the Feed floor buzzes ONCE, not every tick. Reset on gesture end.
    @State private var firedBoundaryHaptic = false

    /// If Focus/Peek owns the start of a simultaneous pinch, the Stream ignores that whole physical gesture until
    /// finger-up. This preserves the required hard stop at the Focus/Feed boundary when Focus closes mid-pinch.
    @State private var outerPinchGate = StreamOuterPinchGate()

    /// FOCUS MODE — the full-screen single-photo viewer that floats OVER the Stream. Non-nil ⇒ open, on that
    /// photo. You fall into it by DOUBLE-TAPPING a feed photo, or by continuing to SPREAD once the Stream's
    /// pinch has already collapsed to the Feed floor (the continuous handoff: buckets → Feed → into the photo).
    /// The overlay owns its own pinch/pan/browse gestures (it sits above the ScrollView, so it is not starved).
    @State private var focusedID: BlobID?

    /// PEEK MODE (item 4) — the photo currently popped to feed-size over the hazy grid, or nil. A single tap on
    /// a thumb (with SELECT off) raises it; a tap-out drops it. The model holds the authoritative `peekedID`
    /// (for exclusive ViewTime accrual); this `@State` mirror lets the overlay animate in/out. Double-tap or a
    /// pinch-into-peek hands UP to Focus (which floats above Peek).
    @State private var peekedID: BlobID?

    // MARK: - Paint multi-select (the Apple-Photos drag-to-select sweep)
    //
    // ONLY active while SELECT mode is on. A one-finger drag that BEGINS on a photo paints selection across every
    // cell it crosses (the start cell sets the polarity — see `StreamViewModel.paintMode`). It composes with the
    // two-finger pinch as a `.simultaneousGesture` so the column-density ramp is never starved, and it self-drives
    // the feed scroll while the finger sits in the top/bottom edge zone so the whole set stays reachable in one
    // sweep. In peek/normal mode this gesture is inert (it only paints when `model.selectMode`), so the existing
    // scroll / peek-swipe behaviour is unchanged.

    /// Live map of every rendered grid/feed cell's frame in the `.global` coordinate space, collected via
    /// `CellFrameKey`. The paint drag hit-tests the finger location (also read in `.global`) against THIS to find
    /// the cell under the finger on each tick. Empty until the first layout pass; a missing cell (off-screen /
    /// mid-scroll) simply isn't hit.
    @State private var cellFrames: [BlobID: CGRect] = [:]

    /// The polarity of the IN-PROGRESS paint sweep, sampled ONCE from the cell the drag began on (nil ⇒ no sweep
    /// armed yet this gesture). Held for the gesture's life so the whole sweep adds-or-removes consistently.
    @State private var paintMode: StreamViewModel.PaintMode?

    /// The last cell the paint sweep applied to — so we don't re-apply (and re-haptic) the same cell on every tick
    /// while the finger dwells inside one thumb. Reset on gesture end.
    @State private var lastPaintedID: BlobID?

    /// The last finger location (in `.global` space) the paint sweep saw — held so the edge auto-scroll can RE-PAINT
    /// under a STATIONARY finger. While the finger parks in an edge band the feed scrolls but the gesture's
    /// `.onChanged` never re-fires (the finger isn't moving), so without this the rows that slide under the parked
    /// finger would be skipped. After each auto-scroll tick relays the cells we re-hit-test at THIS location and
    /// paint the newly-arrived cell. Nil ⇒ no sweep finger down this gesture.
    @State private var lastPaintLocation: CGPoint?

    /// PAINT-OWNS-THE-SCROLL-WIRE flag — held true for the LIFE of a paint sweep so the DRAG → FEED `scrollFraction`
    /// wire stays open (the edge auto-scroll can move the feed) and the FEED → THUMB auto-track stands down (no echo
    /// fight). DELIBERATELY SEPARATE from `isDraggingThumb`: that flag is the thumb-scrub signal the spine overlay
    /// observes to REVEAL/expand itself + pin open + suppress its idle-hide. Routing the paint wire through its OWN
    /// flag keeps a paint sweep from spuriously revealing the spine, while still holding the scroll wire open. The
    /// DRAG → FEED + auto-track guards accept EITHER flag; only the spine-reveal / idle-hide read `isDraggingThumb`.
    @State private var isPaintScrolling = false

    /// The repeating auto-scroll driver, live only while the painting finger is parked in an edge zone. Each tick
    /// nudges `scrollFraction` (with `isPaintScrolling` held true so the existing DRAG → FEED wire scrolls the
    /// feed) toward the top/bottom so the sweep can run past a screenful. Nil when the finger is in the dead zone.
    @State private var autoScrollTimer: Timer?
    /// The signed auto-scroll velocity the live timer is applying (>0 scrolls toward the OLDEST/bottom, <0 toward
    /// NEWEST/top), as a `scrollFraction` delta per tick. 0 ⇒ no auto-scroll this frame.
    @State private var autoScrollVelocity: CGFloat = 0
    /// The feed viewport's height (points), so the edge-zone test (and the auto-scroll ramp) know where the
    /// top/bottom bands are. Seeded from the measured viewport height.
    @State private var paintViewportHeight: CGFloat = 0
    /// The feed viewport's GLOBAL top (minY), so a finger location read in `.global` space can be converted to a
    /// feed-local Y (`fingerY - originY`) for the edge-zone test. The paint gesture + cell frames both read
    /// `.global`, so the band test must subtract this origin.
    @State private var paintViewportOriginY: CGFloat = 0

    /// DEVICE-FEEL TUNABLES (paint multi-select) — exposed as named constants so Carl can tune the sweep on glass.
    enum PaintTuning {
        /// The drag distance (points) before the paint gesture engages. Deliberately TINY so the sweep feels
        /// instant — it must beat the feed's scroll for ownership the moment the finger moves in select mode.
        static let minimumDistance: CGFloat = 2
        /// Shrinks each cell's hit rect inwards (points) before the finger-location test, so a finger grazing the
        /// gap between two thumbs doesn't paint both. 0 ⇒ the full cell frame is the hit target.
        static let hitTestInset: CGFloat = 3
        /// The height (points) of the auto-scroll bands at the TOP and BOTTOM of the viewport. While the painting
        /// finger sits inside a band the feed auto-scrolls so the sweep continues past a screenful.
        static let edgeZoneHeight: CGFloat = 90
        /// The auto-scroll tick interval (seconds) — the repeating timer's period. ~60 fps.
        static let autoScrollTick: TimeInterval = 1.0 / 60.0
        /// The MAX auto-scroll speed as a `scrollFraction` delta per SECOND, reached at the very edge of the
        /// viewport. The per-tick delta is this × `autoScrollTick`, ramped by how deep into the band the finger is.
        static let autoScrollMaxFractionPerSecond: CGFloat = 0.55
        /// The ramp curve exponent for the edge-zone depth → speed mapping. 1 = linear; >1 eases in (gentle near
        /// the band's inner edge, fast at the very edge) so a finger resting just inside the band crawls.
        static let autoScrollRampExponent: CGFloat = 1.6
    }

    // MARK: - Sliver ⇄ expanding spine overlay (Item 4 + 4-refine)
    //
    // The spine is no longer a fixed HStack column — the feed is FULL-WIDTH and the spine renders as a
    // translucent frosted OVERLAY pinned to the feed's leading edge. It is ALWAYS present in one of two visual
    // states (4-refine — no longer ever fully gone):
    //   - COLLAPSED SLIVER (default): a slim ~`sliverWidth` strip showing a faint COMPRESSED heatmap + a
    //     position tick. Photos stay full-width; the sliver barely occludes.
    //   - EXPANDED full ~spineWidth spine: the grabbable thumb, full-size heatmap, day ticks, tap-to-jump track.
    // It EXPANDS on scroll / a left-edge touch, then COLLAPSES back to the sliver after `idleHideDelay` idle.
    // The width + opacity animate between the two. Throughout,
    // the scrub-to-scroll, the feed→thumb auto-track, the heatmap, and the dev double-tap reset stay reachable
    // when expanded.

    /// Whether the spine is EXPANDED (full spine) vs the collapsed sliver. Default false ⇒ the always-visible
    /// sliver. Expanded by a scroll or a left-edge touch; collapsed back after `idleHideDelay`.
    @State private var spineExpanded = false

    /// The current idle-collapse work item. Cancelled + replaced on every reveal signal so the countdown
    /// restarts; cancelled outright (not replaced) while the thumb is being dragged so the spine never collapses
    /// from under an active scrub.
    @State private var hideWorkItem: DispatchWorkItem?

    /// TAP-TO-JUMP plumbing (Item 6). A tap on the EXPANDED spine's cold track bumps `jumpToken` and stores the
    /// tapped `jumpFraction`; the feed's `ScrollViewReader` watches `jumpToken` and animates `scrollFeed(to:)`.
    /// A token (not the fraction alone) so two taps at the SAME fraction still each fire a jump.
    @State private var jumpToken = 0
    @State private var jumpFraction: CGFloat = 0

    /// Seconds of idle (no scroll, no spine interaction) after which the spine collapses back to the sliver.
    private static let idleHideDelay: TimeInterval = 1.5
    /// The collapsed-sliver width — a slim always-visible strip (4-refine).
    private static let sliverWidth: CGFloat = 5
    /// The width of the thin, leading-edge affordance that EXPANDS the spine on a tap or a swipe-right while it
    /// is the collapsed sliver. Deliberately narrow so it never blocks the photos' normal vertical scroll or
    /// taps. Covers the sliver, so a tap on the sliver expands it (reveal-then-jump — Item 6).
    private static let edgeRevealWidth: CGFloat = 18
    /// The feed `content`'s horizontal padding (each side). Centralised because TWO things depend on it: the
    /// rendered grid width inside `ClusterBlock`, and the deterministic per-block height the LazyVStack reserves
    /// (Item 2 clip fix) — they MUST use the same inset or the spine drifts from the blocks.
    static let contentHPadding: CGFloat = 10

    init(model: StreamViewModel, onBack: @escaping () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    var body: some View {
        GeometryReader { root in
            // FULL-WIDTH FEED (Item 4) — the spine is no longer a fixed HStack column that steals width; the
            // feed now uses the WHOLE surface width and the spine renders as a transient frosted overlay on top
            // of its leading edge. So the GRID content width is the full surface width minus the feed's own
            // horizontal padding — the TRUE width the `ClusterBlock` grid wraps inside. The spine's pre-measure
            // column estimate (`spineMarkWeights(feedWidth:)`) reads this SAME full content width as the
            // deterministic per-block height (Item 2 clip fix) does inside `scrollBody` (where `outer.size.width`
            // is now the full width), so the spine marks and the blocks they map to still agree 1:1 on column
            // count → row count → height. (Before the overlay change this subtracted `spineWidth`; dropping that
            // subtraction is the single feed-width source update the full-width feed needs — keep the two reads
            // identical or the marks mis-size / the zoomed clip fix breaks.)
            let gridContentWidth = max(0, root.size.width - Self.contentHPadding * 2)
            // The Stream content ZStack and the floating-pill overlay are factored into sub-views so this `body`
            // stays a SHORT modifier chain — the prior single mega-expression here tripped SourceKit's "unable
            // to type-check this expression in reasonable time" (the Item-4 overlays + onAppear growth pushed it
            // over). Smaller, separately-typed sub-views keep the build fast and robust.
            streamContent(gridContentWidth: gridContentWidth)
            // PEEK overlay (item 4) — the tapped photo popped to feed-size over a frosted grid. BELOW the pill
            // and Focus so the pill stays reachable and a double-tap/pinch can hand UP to Focus over the peek.
            .overlay { peekOverlay }
            .overlay { pillOverlay(root: root) }
            // FOCUS MODE overlay — the full-screen single-photo viewer, floated above EVERYTHING (feed, spine,
            // pill) so its own pinch/pan/browse gestures are not starved by the feed's ScrollView. Present only
            // while a photo is focused. It dismisses back to the Feed (continuous pinch-in / swipe-down / close).
            .overlay { focusOverlay }
            .overlay(alignment: .topTrailing) {
                if settings.showStreamBeansDiagnostic {
                    StreamBeansDiagnosticBadge(
                        model: model,
                        localSpineExpanded: spineExpanded,
                        localPeek: peekedID != nil,
                        localFocus: focusedID != nil,
                        useGridFeed: useGridFeed
                    )
                }
            }
#if MYCLICK_DEVELOPER || DEBUG
            .overlay(alignment: .top) {
                NotifCacheWarmBanner()
                    .padding(.top, 6)
            }
#endif
            .animation(.easeInOut(duration: 0.2), value: model.status)
            // CONTINUOUS ZOOM (Item 6) — the pinch drives the continuous scale the WHOLE gesture, not just at
            // discrete >1.25/<0.8 thresholds. `MagnificationGesture.value` is cumulative from the gesture's
            // start (1.0 at touch-down), so the grid path maps it against the scale sampled at finger-down. That
            // keeps zoom proportional to finger distance even when a hot device drops gesture frames.
            // On lift-off the collection grid leaves the continuous scale where the fingers ended; the legacy
            // eager path still settles onto the nearest friendly rung.
            //
            // SIMULTANEOUS (pinch starvation fix) — attach the two-finger pinch as a `.simultaneousGesture` rather
            // than a plain `.gesture`. A plain `.gesture` is the lowest-priority modifier, so the feed's inner
            // `ScrollView` wins gesture arbitration and STARVES the pinch — `applyPinch` never fires. As a
            // simultaneous gesture the two-finger pinch runs ALONGSIDE the one-finger scroll instead of losing to
            // it, so zoom and scroll coexist. Spine-thumb drag and pull-to-refresh are unaffected.
            //
            // FOCUS HANDOFF (focus mode): once the scale has collapsed to the Feed FLOOR, a further SPREAD does
            // not just sit at the floor — it can fall INTO the photo. But the seam is GUARDED (founder choice
            // (a)): a single continuous pinch can NOT cross it. A spread that REACHES the floor while the gesture
            // STARTED up-stream clamps at the floor (with a heavy boundary haptic, once); only a NEW pinch that
            // began ON the floor crosses into Focus. The zone the gesture started in is sampled once on the first
            // tick (`pinchStartZone`) and held for the gesture's life. The routing is the pure
            // `FocusHandoff.streamPinch`.
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        // Overlay ownership is gesture-scoped, not tick-scoped. If Focus/Peek saw the start of this
                        // physical pinch, keep the Stream out until `.onEnded`, even if that overlay closes mid-gesture.
                        guard outerPinchGate.shouldHandleTick(overlayOwnsPinch: focusedID != nil || peekedID != nil)
                        else { return }
                        // GRID PATH (Stream grid rebuild, Slice 1) — the `UICollectionView` grid's
                        // `UIPinchGestureRecognizer` is DISABLED (build 1189): the full-screen pill overlay's
                        // `GeometryReader` starves UIKit pinch delivery to the collection view, so THIS outer
                        // `MagnificationGesture` drives `model.applyPinch` for the grid too. The grid reflows via
                        // `updateUIView` → `syncLayoutRungPosition` (the layout's `rungPosition` didSet invalidates).
                        // Flag OFF ⇒ the eager `ScrollView` path below is byte-for-byte unchanged.
                        // Already in Focus? The overlay owns the pinch; ignore here.
                        guard focusedID == nil else { return }
                        // PEEKING? The peek overlay (a descendant in this simultaneous-gesture tree) owns the
                        // pinch — its own spread hands UP to Focus on the PEEKED photo. Without this symmetric
                        // bail-out (mirroring the `focusedID == nil` guard above) the same two-finger spread
                        // double-dispatches: this outer gesture would either mutate the hazy grid's `zoomScale`
                        // hidden BEHIND the peek (violating the slice's "exit preserves zoom" contract) or race
                        // the peek's `onFocus(liveID)` by entering Focus on a DIFFERENT photo (the no-arg
                        // newest/selected variant). While peeking, the peek overlay is the sole pinch owner.
                        guard peekedID == nil else { return }
                        // Sample the start zone ONCE, on the first tick — held for the gesture's life so the
                        // gesture can't grant itself crossing permission mid-flight.
                        let baseScale = pinchBaseScale ?? {
                            let scale = model.zoomScale
                            pinchBaseScale = scale
                            model.beginGridPinch()
                            return scale
                        }()
                        let zone = pinchStartZone ?? {
                            let z = FocusHandoff.entryStartZone(isAtFeedFloor: isAtFeedFloor)
                            pinchStartZone = z
                            return z
                        }()
                        let targetScale = StreamZoomScale.applyCumulativePinch(base: baseScale,
                                                                                magnification: value)
                        let targetAtFeedFloor = targetScale <= StreamZoomScale.minScale + 0.0001
                        // SELECT MODE never enters Focus (locked UX: select mode keeps the grid pinch zoom-RAMP but
                        // never crosses into Focus). When select is on, force the gesture down the `.stream` arm so
                        // the continuous column-density ramp still works (Carl confirmed: keep the ramp), but the
                        // Feed↔Focus handoff is suppressed — a spread just clamps at the Feed floor.
                        let routed: FocusHandoff.StreamPinchOutcome = model.selectMode
                            ? .stream
                            : FocusHandoff.streamPinch(factor: value,
                                                       isAtFeedFloor: targetAtFeedFloor,
                                                       startZone: zone)
                        switch routed {
                        case .enterFocus:
                            Haptics.boundaryGate()   // the gate CROSSING — heavy, distinct from the rung tick
                            enterFocus()
                        case .clampAtFeedFloor:
                            // Hard stop: confined to browse, hold at the floor. Buzz the boundary ONCE.
                            if !firedBoundaryHaptic {
                                firedBoundaryHaptic = true
                                Haptics.boundaryGate()
                            }
                            // Do NOT drive the model past the floor — it already clamps to minScale, so simply
                            // not entering Focus IS the clamp.
                            model.setZoomScaleDuringPinch(StreamZoomScale.minScale)
                        case .stream:
                            model.applyCumulativePinch(baseScale: baseScale, magnification: value)
                        }
                    }
                    .onEnded { _ in
                        let endedBaseScale = pinchBaseScale
                        pinchBaseScale = nil
                        let outerPinchWasSuppressed = outerPinchGate.suppressedUntilEnd
                        outerPinchGate.endGesture()
                        pinchStartZone = nil
                        firedBoundaryHaptic = false
                        // Only settle the zoom when this outer gesture actually drove it — never while
                        // Focus or Peek owns the pinch (settling here would snap the hazy grid's rung behind a
                        // live peek, the same "exit preserves zoom" violation the onChanged guard prevents).
                        //
                        // ONE SETTLE, BOTH RENDER PATHS, SCREEN TRUTH (F10, 2026-07-03). Two prior designs both
                        // moved the zoom at release: (1) the legacy eager branch snapped to the nearest integer
                        // rung — but the whole 2–3-column band sits BETWEEN rung 0 (Feed 1-up) and rung 1 (the
                        // 4-across sheet), so every release there flew back to 4 columns; (2) re-applying the
                        // `.onEnded` magnification imports LIFT-OFF NOISE — the fingers roll ~2–7% as they leave
                        // the glass, which exceeds the ~4%-of-travel width of the 3-column band, so a held
                        // 3-column release still kicked into 4. The last `.onChanged` tick already wrote the
                        // scale the user is LOOKING AT; release must keep exactly that — persist + flash only,
                        // no scale write of any kind (the no-snap rule, Carl 2026-06-30, taken all the way).
                        // `endedBaseScale == nil` means no `.onChanged` tick ever drove the model this gesture
                        // (e.g. a two-finger tap) — nothing moved, so nothing settles (and no spurious flash).
                        if !outerPinchWasSuppressed, focusedID == nil, peekedID == nil,
                           endedBaseScale != nil {
                            model.settleZoomNoSnap(feedWidth: gridContentWidth)
                        }
                        model.endGridPinch()
                    }
            )
            // PAINT MULTI-SELECT (the Apple-Photos drag-to-select sweep) — a one-finger drag across the grid in
            // SELECT mode paints selection onto every cell it crosses. Attached as a SECOND `.simultaneousGesture`
            // so it runs ALONGSIDE the two-finger pinch (the column-density ramp is never starved) and alongside
            // the feed's own scroll. A tiny `minimumDistance` makes it engage the instant the finger moves. The
            // whole gesture is INERT unless `model.selectMode` — in peek/normal mode the body just bails on the
            // first tick, so the existing scroll / peek-swipe behaviour is untouched. The frame map it hit-tests
            // against is collected by `CellFrameKey` in the `.global` space (the same space the location reads).
            .simultaneousGesture(
                DragGesture(minimumDistance: PaintTuning.minimumDistance, coordinateSpace: .global)
                    .onChanged { value in handlePaintDrag(at: value.location) }
                    .onEnded { _ in endPaintDrag() }
            )
            // CELL FRAMES → the paint hit-test map. Every rendered grid/feed cell reports its frame in the
            // `.global` space via `CellFrameKey`; we fold the array of (id, rect) pairs into the lookup the
            // paint sweep tests the finger location against. Cheap — it only re-fires when a cell's frame moves
            // (a scroll or a zoom-rung relayout), and the reduce keeps the LAST frame reported for each id.
            .onPreferenceChange(CellFrameKey.self) { pairs in
                var map: [BlobID: CGRect] = [:]
                map.reserveCapacity(pairs.count)
                for pair in pairs { map[pair.id] = pair.rect }
                cellFrames = map
                // EDGE AUTO-SCROLL REACHABILITY: the cells just relaid out (a scroll moved them). If a paint sweep
                // is armed with the finger parked in an edge band, re-hit-test the parked finger against the new
                // frames so the row that slid under it gets painted — without this, parking at the edge selects
                // nothing (the gesture's `.onChanged` only fires while the finger MOVES).
                repaintUnderParkedFinger()
            }
            // IDEMPOTENT (Task A): the hoisted model survives surface switches, so a re-mount of this view
            // must NOT wipe the cache or re-list. `loadIfNeeded` loads exactly once (the first mount);
            // subsequent mounts refresh the entry list in place WITHOUT clearing `decryptedImages` /
            // `displayDecrypting`, so returning to the Stream shows the already-decrypted feed instantly.
            // Load the feed (once), then warm the WHOLE feed into the on-disk cache in the background
            // (bounded, .utility) so a later cold relaunch renders entirely from cache with no network
            // (Stream-speed full-feed warming). The visible rows already decrypted at .userInitiated render
            // first; warming trickles in the rest behind them.
            .task {
                await model.loadIfNeeded()
                model.warmEntireFeed()
                await NotifKeyCacheRefresher.warmCacheForStreamClicks()
            }
            // ViewTime gating (ADR-0022 Slice B). The Stream's on-screen gate tracks this view's lifetime;
            // the active gate tracks scenePhase; the unlocked gate tracks protected-data availability. The
            // sampler accrues ONLY while all three hold and pauses instantly the moment any drops.
            .onAppear {
                model.setStreamOnScreen(true)
                model.setAppActive(scenePhase == .active)
                model.setDeviceUnlocked(UIApplication.shared.isProtectedDataAvailable)
                // The live backdrop animates only while the Stream is on-screen AND the app is active — same
                // gating as ViewTime accrual, so the rain never runs off-screen or in the background.
                backdropActive = scenePhase == .active
                syncRingNavSpineState()
                // E1 — reset scroll-reveal seeding on every Stream open so the first layout tick does not
                // auto-expand the spine (the eager path + the CV grid path both seed on first offset sample).
                lastRevealOffset = nil
                lastGridRevealOffset = nil
#if DEBUG
                // Sim-only E2 visual verify: `-StreamingUIStream -StreamE2SimVerify` auto-expands the spine after
                // load so CI / headless sim can screenshot capsules gone without manual left-edge tap.
                if ProcessInfo.processInfo.arguments.contains("-StreamE2SimVerify") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                        withAnimation(.easeOut(duration: 0.22)) { spineExpanded = true }
                        model.publishTimelineSpineRingNavState(shows: showsTimelineSpine, expanded: true)
                    }
                }
#endif
            }
            .onDisappear {
                model.setStreamOnScreen(false)
                backdropActive = false   // pause the live backdrop the instant the Stream leaves the screen
                cancelHideTimer()   // no orphaned timer firing into a torn-down view
                model.publishTimelineSpineRingNavState(shows: false, expanded: false)
                // Same discipline for the PAINT auto-scroll timer: a programmatic surface switch (the hoisted model
                // survives without a re-mount, see header) can drop this view mid-sweep — with the finger parked in
                // an edge band and no `.onEnded` delivered — leaving the repeating timer firing into a torn-down
                // view and `isPaintScrolling` stuck true (which suppresses the feed→thumb auto-track). Mirror
                // `endPaintDrag`'s teardown so no paint state survives the disappear (it no-ops if no sweep ran).
                endPaintDrag()
            }
            .onChange(of: scenePhase) { _, phase in
                model.setAppActive(phase == .active)
                // Pause/resume the backdrop with the app's active state (it only animates while foregrounded).
                backdropActive = phase == .active
            }
            // PEEK SINGLE-SOURCE-OF-TRUTH — the model owns the authoritative `peekedID` (the value the overlay
            // displays + the ViewTime sampler accrues to). The local `@State peekedID` mirror only gates the
            // overlay's mount/animation. When the model drops the peek on its OWN — a reload/retract that finds
            // the peeked blob gone from the live set (remote retract / expiry / re-blur) — the view must follow,
            // or the overlay sits over a vanished photo. Observe the model and re-sync the mirror: when the
            // model nils it, animate the overlay out; when it changes id (a browse), keep the mirror in step.
            .onChange(of: model.peekedID) { _, newValue in
                guard peekedID != newValue else { return }
                if newValue == nil {
                    withAnimation(.easeOut(duration: 0.16)) { peekedID = nil }
                } else {
                    peekedID = newValue
                }
            }
            .onChange(of: peekedID) { _, _ in
                collapseTimelineSpineIfHidden()
                syncRingNavSpineState()
            }
            .onChange(of: focusedID) { _, newValue in
                model.setStreamFocusedPhoto(newValue)
                collapseTimelineSpineIfHidden()
                syncRingNavSpineState()
            }
            .onChange(of: spineExpanded) { _, _ in syncRingNavSpineState() }
            // Device LOCK / UNLOCK
            // fire even while the Stream stays mounted (a lock while looking), so accrual pauses on lock.
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                model.setDeviceUnlocked(false)
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                model.setDeviceUnlocked(true)
            }
        }
    }

    // MARK: Focus Mode (the full-screen single-photo viewer over the Stream)

    /// True when the Stream's continuous zoom is sitting on the Feed FLOOR — the finest rung, per-photo, with
    /// the scale at its minimum. ONLY here can a further spread fall into a photo (a spread while buckets are
    /// still visible just keeps collapsing them toward Feed). Both conditions so a spread can't over-shoot the
    /// floor into Focus before the buckets have fully collapsed.
    private var isAtFeedFloor: Bool {
        model.isFeedLevel && model.zoomScale <= StreamZoomScale.minScale + 0.0001
    }

    /// Whether to render the `UICollectionView` grid — the Stream's ONE photo render path (the dev flag and the
    /// legacy eager grid were retired 2026-07-03; a device stuck on the persisted flag was how the F10 fixes
    /// silently missed their target). False ONLY for the entitlement-gate / heart-empty states, whose honest
    /// empty screens still render through the old `feed` branch — `model.visible` is empty in both, so no photo
    /// grid ever mounts there.
    private var useGridFeed: Bool {
        !model.entitlementGated && !model.heartFilterEmpty
    }

    /// Spine is hidden only during peek or Focus overlays — NOT at the Feed floor. Row E incorrectly gated on
    /// `!isFeedLevel`, which unmounted the spine in the multi-photo grid (E2/E3).
    private var showsTimelineSpine: Bool {
        peekedID == nil && focusedID == nil
    }

    /// Fall INTO a photo from the Feed.
    /// is on the whole feed), so we focus the SELECTED photo if there is one, else the newest visible (top of
    /// the feed). Double-tap entry passes the exact tapped id via `enterFocus(on:)`.
    private func enterFocus() {
        let target = model.selectedID ?? model.visible.first?.id
        guard let id = target else { return }
        enterFocus(on: id)
    }

    /// Open Focus Mode on a specific photo (the double-tap entry). Selects it (so browse + seen state track),
    /// decrypts it for display, and raises the overlay with a gentle fade.
    private func enterFocus(on id: BlobID) {
        model.select(id)
        model.ensureDecryptedForDisplay(id)
        Haptics.navTap()
        withAnimation(.easeOut(duration: 0.18)) { focusedID = id }
    }

    /// PEEK a photo (item 4 — the select-OFF single tap). Pops it to feed-size over the hazy grid via the model
    /// (which also accrues ViewTime to it exclusively + decrypts it). A gentle fade raises the overlay.
    private func enterPeek(on id: BlobID) {
        model.peek(id)
        withAnimation(.easeOut(duration: 0.18)) { peekedID = id }
    }

    // MARK: Paint multi-select (the Apple-Photos drag-to-select sweep)

    /// One paint-drag tick (`.onChanged`). INERT unless select mode is on — in peek/normal mode this bails on the
    /// first tick so the feed scroll / peek-swipe is untouched. On the FIRST live tick it samples the sweep
    /// polarity from the cell under the finger (the start cell sets select-vs-deselect for the whole sweep); on
    /// every tick it hit-tests the cell under the finger and paints it, and drives the edge auto-scroll.
    private func handlePaintDrag(at location: CGPoint) {
        guard model.selectMode else { return }
        // Remember the finger location so the edge auto-scroll can re-paint under a parked finger (see
        // `repaintUnderParkedFinger`). The finger may now sit STILL inside an edge band while the feed scrolls.
        lastPaintLocation = location
        let hit = paintCell(at: location)

        // ARM the sweep on the first tick that lands on a cell — the start cell decides select-vs-deselect. If the
        // drag began in a gap (no cell), we wait for the first cell the finger reaches to set the polarity.
        if paintMode == nil {
            guard let startID = hit else { updateAutoScroll(for: location); return }
            let mode = model.paintMode(startedOn: startID)
            paintMode = mode
            // While painting, OWN the scroll wire (the DRAG → FEED guard) so the edge auto-scroll can move the
            // feed; the feed→thumb auto-track is suppressed for the gesture's life (it resumes on end). This uses
            // the paint-specific `isPaintScrolling` flag — NOT `isDraggingThumb` — so the sweep never spuriously
            // reveals/expands the spine (the spine observes only `isDraggingThumb`).
            isPaintScrolling = true
            if model.applyPaint(to: startID, mode: mode) { lastPaintedID = startID; Haptics.tap() }
            else { lastPaintedID = startID }
            updateAutoScroll(for: location)
            return
        }

        // STEADY STATE — paint the cell under the finger (skipping the one we just painted so a dwell doesn't
        // re-buzz), then update the edge auto-scroll from the finger's depth into the top/bottom band.
        if let mode = paintMode, let id = hit, id != lastPaintedID {
            lastPaintedID = id
            if model.applyPaint(to: id, mode: mode) { Haptics.tap() }
        }
        updateAutoScroll(for: location)
    }

    /// End the paint sweep (`.onEnded`) — tear down the auto-scroll timer, release the scroll wire, and clear the
    /// per-gesture state so the next sweep re-samples its own start cell. NO-OP when no sweep is in flight: this
    /// runs on ANY feed drag-end (the simultaneous gesture fires even with select mode OFF) and from `.onDisappear`,
    /// so it must not touch the scroll wire unless a paint sweep actually owned it — otherwise a plain feed drag
    /// would clobber the (separate) `isPaintScrolling` flag (and, before the split, the thumb-scrub flag).
    private func endPaintDrag() {
        guard isPaintScrolling || paintMode != nil || autoScrollTimer != nil else { return }
        stopAutoScroll()
        paintMode = nil
        lastPaintedID = nil
        lastPaintLocation = nil
        // Release the paint scroll-wire ownership so the feed→thumb auto-track resumes. Uses the paint-specific
        // flag, never `isDraggingThumb`, so ending a sweep can't disturb a genuine thumb-scrub (the two are
        // separate signals — paint owns one finger on the grid, the thumb owns the spine).
        isPaintScrolling = false
    }

    /// RE-PAINT under a STATIONARY finger after the edge auto-scroll moves the feed. The paint sweep is driven by
    /// the DragGesture's `.onChanged`, which only fires when the finger MOVES — but the whole point of edge
    /// auto-scroll is to reach beyond a screenful with the finger PARKED at the viewport edge. As the feed scrolls,
    /// fresh rows slide under the stationary finger; without this they'd be skipped (the gesture never re-fires).
    /// Called when `cellFrames` relays (the scroll settled the cells into new positions) while a sweep is armed: we
    /// re-hit-test the LAST finger location and paint the newly-arrived cell. `lastPaintedID` already guards against
    /// re-painting (and re-haptic-ing) the same cell, so a finger dwelling over one thumb stays a no-op.
    private func repaintUnderParkedFinger() {
        guard model.selectMode, let mode = paintMode, let location = lastPaintLocation else { return }
        guard let id = paintCell(at: location), id != lastPaintedID else { return }
        lastPaintedID = id
        if model.applyPaint(to: id, mode: mode) { Haptics.tap() }
    }

    /// Hit-test the cell under a finger location (in the `.global` space). Returns the id of the cell whose
    /// inset frame contains the point, or nil in a gap / off any cell. The inset (`hitTestInset`) keeps a finger
    /// grazing the gutter between thumbs from painting both.
    private func paintCell(at location: CGPoint) -> BlobID? {
        for (id, rect) in cellFrames where rect.insetBy(dx: PaintTuning.hitTestInset,
                                                        dy: PaintTuning.hitTestInset).contains(location) {
            return id
        }
        return nil
    }

    /// Recompute the edge auto-scroll velocity from the finger's depth into the top/bottom band, and start/stop
    /// the repeating timer accordingly. The deeper the finger sits in a band, the faster the feed scrolls (a
    /// ramped curve so a finger resting just inside the band crawls). Outside both bands the velocity is 0 and
    /// the timer is torn down — no scroll.
    private func updateAutoScroll(for location: CGPoint) {
        let viewport = paintViewportHeight
        guard viewport > 0 else { stopAutoScroll(); return }
        // The location reads `.global`; convert to a feed-local Y (0 at the viewport top) for the band test.
        let localY = location.y - paintViewportOriginY
        autoScrollVelocity = StreamPaintGeometry.autoScrollVelocity(
            fingerY: localY, viewportHeight: viewport,
            edgeZone: PaintTuning.edgeZoneHeight,
            maxPerSecond: PaintTuning.autoScrollMaxFractionPerSecond,
            rampExponent: PaintTuning.autoScrollRampExponent)
        if autoScrollVelocity == 0 { stopAutoScroll() } else { startAutoScroll() }
    }

    /// Start (or keep alive) the repeating auto-scroll timer. Each tick nudges `scrollFraction` by the live
    /// per-tick delta (velocity × tick); the existing DRAG → FEED `.onChange(of: scrollFraction)` wire (which we
    /// hold open via `isPaintScrolling`) animates the feed to the new fraction. Clamped to 0...1.
    private func startAutoScroll() {
        guard autoScrollTimer == nil else { return }
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: PaintTuning.autoScrollTick, repeats: true) { _ in
            Task { @MainActor in
                let delta = autoScrollVelocity * CGFloat(PaintTuning.autoScrollTick)
                guard delta != 0 else { return }
                scrollFraction = max(0, min(1, scrollFraction + delta))
            }
        }
    }

    /// Tear down the auto-scroll timer + zero the velocity (the finger left the band, or the sweep ended).
    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        autoScrollVelocity = 0
    }

    /// The PEEK overlay (item 4) — present only while a photo is peeked AND not focused (Focus floats above
    /// Peek). The model owns the `peekedID`; this mirrors it into a local `@State` so SwiftUI animates the
    /// overlay in/out. Tap-out / double-tap / pinch are wired inside `StreamPeekOverlay`.
    @ViewBuilder
    private var peekOverlay: some View {
        if let id = peekedID, focusedID == nil {
            StreamPeekOverlay(
                model: model,
                peekedID: id,
                onDismiss: { model.endPeek(); withAnimation(.easeOut(duration: 0.16)) { peekedID = nil } },
                onFocus: { fid in
                    // Double-tap / pinch-into-peek hands UP to Focus mode. Close the peek (the overlay) first,
                    // then raise Focus on the same photo.
                    model.endPeek()
                    peekedID = nil
                    enterFocus(on: fid)
                },
                active: backdropActive
            )
            .transition(.opacity)
            .ignoresSafeArea()
        }
    }

    /// The Focus overlay — present only while a photo is focused. A `Binding` into `focusedID` lets the viewer
    /// swap the displayed photo IN PLACE as you browse; `onClose` clears it (back to the Feed). The pinch the
    /// handoff used to enter is reset on close so the Stream doesn't immediately re-trigger.
    @ViewBuilder
    private var focusOverlay: some View {
        if let id = focusedID {
            FocusModeView(
                model: model,
                focusedID: Binding(get: { id }, set: { focusedID = $0 }),
                onClose: {
                    pinchBaseScale = nil
                    model.endGridPinch()
                    withAnimation(.easeOut(duration: 0.18)) { focusedID = nil }
                },
                active: backdropActive
            )
            .transition(.opacity)
            .ignoresSafeArea()
        }
    }

    // MARK: Body sub-views (kept separate so `body` type-checks fast — issue #3)

    /// The Stream content ZStack: the full-width FEED with the auto-hiding spine + edge-reveal overlays, the
    /// status banner, and the DEBUG auto-track HUD. Factored out of `body` so each is its own (smaller) typed
    /// expression — the combined mega-chain tripped SourceKit's type-check timeout once the Item-4 overlays
    /// landed.
    private func streamContent(gridContentWidth: CGFloat) -> some View {
        ZStack(alignment: .top) {
            StreamingTheme.Palette.bg.ignoresSafeArea()

            // THE LIVE "MATRIX" STREAMING BACKDROP — a subtle top-to-bottom glyph rain BEHIND the photos, to
            // signify a live stream. It is the vertical cousin of the Light Table PublishView "flowing-river
            // band" (same monochrome streaming-theme ink + system font), re-oriented to FALL DOWNWARD (the
            // Stream runs Now→past, top→bottom). It sits between the near-black ground and the feed, so it
            // shows only through the dark gaps and never competes with the actual photos (low opacity). It is
            // cheap (a single Canvas, a fixed small column count) and PAUSES when `backdropActive` is false —
            // tied below to the same on-screen / scene-active gates the feed uses, so it never animates
            // off-screen.
            MatrixBackdrop(active: backdropActive)

            // The Stream surface is now just THREE things (§15.2 / #494): the vertical photo FEED (full width),
            // the auto-hiding LEFT-EDGE timeline spine (a transient overlay on the feed's leading edge), and the
            // ONE floating pill (the overlay further below). No top app bar, no bottom action bar — all chrome
            // moved into the pill.
            //
            // DEV GRID (Stream grid rebuild, Slice 1 + spine re-host). When the dev flag is ON the WHOLE zoom range
            // renders through the `UICollectionView`-backed `StreamGridView`. The Timeline Spine + the ViewTime
            // heatmap are NOW re-hosted onto the grid's own scroll (the prior slice left them inert): the grid's
            // `scrollViewDidScroll` publishes the auto-track fraction + thumb proportion + the visible-block area
            // shares/heights through the model bridge, and the spine's drag / tap-to-jump scroll the collection
            // view through `model.gridRequestScroll`. So the SAME spine + edge-reveal overlays mount here, bound to
            // the grid bridge instead of the eager `@State`. With the flag OFF this whole branch is dead and the
            // eager path below is byte-for-byte the wave's behaviour.
            if useGridFeed {
                StreamGridView(model: model,
                               onPeek: { enterPeek(on: $0) },
                               onFocus: { enterFocus(on: $0) },
                               onRefresh: { await model.refresh() })
                    .padding(.top, 8)
                    .accessibilityIdentifier("stream-collectionview-grid")
                    .overlay(alignment: .leading) {
                        if showsTimelineSpine { gridSpineOverlay(gridContentWidth: gridContentWidth) }
                    }
                    .overlay(alignment: .leading) {
                        if showsTimelineSpine { edgeRevealAffordance }
                    }
            } else {
                feed
                    .padding(.top, 8)
                    .overlay(alignment: .leading) {
                        if showsTimelineSpine { spineOverlay(gridContentWidth: gridContentWidth) }
                    }
                    .overlay(alignment: .leading) {
                        if showsTimelineSpine { edgeRevealAffordance }
                    }
            }

            if let status = model.status {
                StatusBanner(text: status, bottomInset: 72, accessibilityID: "stream-status")
                    .transition(.opacity)
            }
        }
    }

    /// THE ONE FLOATING PILL — the Stream's consolidated chrome (Inbound|Outbound direction, the per-Click
    /// display filters, the Feed/5-min/30-min/Day zoom, and the selected-photo Download / Retract), all on the
    /// SAME FloatingToolPill the camera and Light Table use (§15.2 / #494). Mounted in its own full-screen
    /// reader (`.ignoresSafeArea`) so it free-floats + drags edge to edge, exactly like the camera pill. Its
    /// rest position persists per-orientation under the `.stream` surface key. Factored out of `body` so the
    /// big initializer is its own typed expression (issue #3).
    /// The floating Stream pill. Uses the root `GeometryReader`'s proxy (passed in) instead of nesting another
    /// full-screen reader here — a nested reader sat above the grid and starved UIKit pinch delivery to the
    /// `UICollectionView` (build 1189). The pill still free-floats in the root coordinate space.
    private func pillOverlay(root: GeometryProxy) -> some View {
        Group {
            if !model.streamBeansHidden {
                FloatingToolPill(
                    surface: .stream,
                    tools: [],
                    safeFrame: streamPillSafeFrame(proxy: root),
                    coordinateSpaceName: Self.streamPillSpace,
                    restFor: { AppSettings.storedPillRest(for: $0, orientation: $1) },
                    onRestChanged: { AppSettings.storedSetPillRest($2, for: $0, orientation: $1) },
                    streamChrome: streamChrome
                )
                .coordinateSpace(name: Self.streamPillSpace)
                .frame(width: root.size.width, height: root.size.height)
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: model.streamBeansHidden)
    }

    // MARK: The one floating pill — chrome consolidation (§15.2 / #494)

    private static let streamPillSpace = "streamPill"

    /// The device-true safe frame the Stream pill free-floats + clamps inside. Insets the full reader so the
    /// default top-centre rest clears the Dynamic Island and the pill never tucks under a screen edge; the user
    /// can then drag it anywhere on-screen (the rest persists per-orientation).
    private func streamPillSafeFrame(proxy: GeometryProxy) -> CGRect {
        let f = proxy.frame(in: .local)
        let top: CGFloat = 56
        let bottom: CGFloat = 40
        let side: CGFloat = 8
        return CGRect(x: f.minX + side, y: f.minY + top,
                      width: max(0, f.width - side * 2),
                      height: max(0, f.height - top - bottom))
    }

    /// Build the pill's Stream chrome from the live model — pure closures into `StreamViewModel`, rebuilt each
    /// render so the pill always reads the current direction / filters / zoom / selection.
    private var streamChrome: StreamPillChrome {
        let clicks = model.clicks
        let sel = model.selectedEntry()
        return StreamPillChrome(
            // DIRECTION (item 5) — the tri-state button (Both / In / Out). The glyph + word come straight off
            // the enum; a tap cycles `Both -> In -> Out -> Both` via the model.
            directionGlyph: model.side.directionGlyph,
            directionWord: model.side.directionWord,
            cycleDirection: { withAnimation { model.cycleSide() } },
            // SELECT (item 5) — the toolbar toggle. OFF: tap peeks; ON: tap multi-selects.
            selectOn: model.selectMode,
            setSelectMode: { on in withAnimation { model.setSelectMode(on) } },
            selectionCount: model.batchDownloadCount,
            canBatchDownload: model.batchDownloadCount > 0,
            onBatchDownload: { model.batchDownloadSelected() },
            clicks: clicks.map { c in
                StreamPillChrome.ClickChip(id: c.id.uuidString, name: c.name, on: !model.isHidden(c.id))
            },
            toggleClick: { idString in
                if let c = clicks.first(where: { $0.id.uuidString == idString }) {
                    withAnimation { model.toggleHidden(c.id) }
                }
            },
            // HEART FILTER (Heart Slice A) — one toggle: off = show all, on = show only effectively-hearted.
            heartFilterOn: model.heartFilterOn,
            setHeartFilter: { on in withAnimation { model.heartFilterOn = on } },
            showHiddenPhotos: model.showHiddenPhotos,
            setShowHiddenPhotos: { on in withAnimation { model.showHiddenPhotos = on } },
            selectedLabel: sel.map { "\(model.clickName($0.clickID)) · \(StreamViewModel.fmt($0.uploadedAt))" },
            canDownload: sel != nil,
            canRetract: sel?.side == .outbound,
            onDownload: { if let s = sel { model.download(s.id) } },
            onRetract: { if let s = sel { model.retract(s.id) } }
        )
    }

    // MARK: The sliver ⇄ expanding spine overlay (Item 4 + 4-refine + Item 6)

    /// The spine as a frosted overlay pinned to the feed's leading edge, ALWAYS present (4-refine). It renders
    /// either as the slim COLLAPSED sliver (`collapsed: !spineExpanded`) or the full EXPANDED spine; the `.frame`
    /// width + opacity animate between the two. The frosted (`.ultraThinMaterial`) backdrop lets the full-width
    /// photo show through under it. The model's `spineMarks` / `spineMarkWeights(feedWidth:)` read the SAME full
    /// grid content width the feed blocks use, so the marks stay 1:1 with the blocks even though the feed is
    /// full-width.
    private func spineOverlay(gridContentWidth: CGFloat) -> some View {
        TimelineSpine(model: model,
                      scrollFraction: $scrollFraction,
                      thumbHeightFraction: $thumbHeightFraction,
                      isDragging: $isDraggingThumb,
                      // DEV-ONLY (Item 4): a secret double-tap on the scrubber thumb zeroes ALL ViewTime so the
                      // heatmap can be re-tested from black. `#if DEBUG` so the closure is nil on the production
                      // build — the gesture is then never even attached (see SecretResetGesture).
                      onSecretReset: secretViewTimeReset,
                      feedWidth: gridContentWidth,
                      collapsed: !spineExpanded,
                      sliverWidth: Self.sliverWidth,
                      // TAP-TO-JUMP (Item 6): a tap on the expanded spine's cold track jumps the feed there. Only
                      // wired when expanded — the collapsed sliver's tap EXPANDS instead (reveal-then-jump), and
                      // the edge affordance below owns that.
                      onTrackJump: spineExpanded ? { frac in jumpFeed(to: frac) } : nil)
            // The frosted layer: a translucent material backdrop so the photo shows through, with the marks +
            // thumb (or the compressed sliver) on top. Width ANIMATES between the sliver and the full spine.
            .background(.ultraThinMaterial)
            .frame(width: spineExpanded ? StreamingTheme.Metrics.spineWidth : Self.sliverWidth)
            .opacity(spineExpanded ? 1 : 0.85)
            .padding(.top, 8)
            // Any interaction with the spine itself (a scrub, the dev double-tap) re-expands + re-arms the idle
            // countdown — but NOT while the thumb is mid-drag (that pins it open until release).
            .onChange(of: isDraggingThumb) { _, dragging in
                if dragging { cancelHideTimer() } else { expandSpine() }
            }
            .animation(.easeInOut(duration: 0.22), value: spineExpanded)
            .accessibilityIdentifier("stream-spine-overlay")
    }

    /// The spine overlay RE-HOSTED onto the `UICollectionView` grid (Stream grid rebuild — spine re-host). It is
    /// the SAME `TimelineSpine` view + the same frosted leading-edge styling + the same sliver⇄expand lifecycle as
    /// `spineOverlay`, with TWO wires re-routed onto the grid bridge instead of the eager `@State`:
    ///   - FEED → THUMB: the thumb position + height read `model.gridScrollFraction` / `model.gridThumbHeightFraction`,
    ///     which the grid's `scrollViewDidScroll` publishes. A binding into `gridScrollFraction` lets the thumb's
    ///     drag write a target fraction the model forwards to the grid (below). `isDragging` writes the model's
    ///     drag guard so the grid stands its auto-track down during a scrub.
    ///   - DRAG → FEED / TAP-TO-JUMP: a `scrollFraction` change WHILE dragging, or a track tap, calls
    ///     `model.gridRequestScroll(toFraction:)` → the Coordinator scrolls the collection view (the grid analogue
    ///     of the eager `scrollFeed`). The reveal / idle-collapse share the SAME `spineExpanded` state + helpers.
    private func gridSpineOverlay(gridContentWidth: CGFloat) -> some View {
        // Bind the spine's `scrollFraction` to the model bridge, but intercept WRITES (a thumb drag) to forward
        // them to the grid: the model publishes the live fraction on scroll; the drag writes a target the grid
        // honours. `isDragging` drives both the model's auto-track guard and the spine reveal / idle-pin.
        let fractionBinding = Binding<CGFloat>(
            get: { model.gridScrollFraction },
            set: { newValue in
                model.gridScrollFraction = newValue
                // Only a live thumb drag should SCROLL the grid; a published auto-track write must not echo back.
                if isDraggingThumb { model.gridRequestScroll(toFraction: newValue) }
            })
        let draggingBinding = Binding<Bool>(
            get: { isDraggingThumb },
            set: { dragging in
                isDraggingThumb = dragging
                model.gridSpineIsDragging = dragging
            })
        return TimelineSpine(model: model,
                             scrollFraction: fractionBinding,
                             thumbHeightFraction: Binding(get: { model.gridThumbHeightFraction },
                                                          set: { model.gridThumbHeightFraction = $0 }),
                             isDragging: draggingBinding,
                             onSecretReset: secretViewTimeReset,
                             feedWidth: gridContentWidth,
                             collapsed: !spineExpanded,
                             sliverWidth: Self.sliverWidth,
                             // TAP-TO-JUMP: a tap on the expanded spine's cold track scrolls the grid there.
                             onTrackJump: spineExpanded ? { frac in gridJump(to: frac) } : nil)
            .background(.ultraThinMaterial)
            .frame(width: spineExpanded ? StreamingTheme.Metrics.spineWidth : Self.sliverWidth)
            .opacity(spineExpanded ? 1 : 0.85)
            .padding(.top, 8)
            .onChange(of: isDraggingThumb) { _, dragging in
                if dragging { cancelHideTimer() } else { expandSpine() }
            }
            // The grid publishes its scroll offset on every scroll tick; reveal only on genuine user movement
            // (mirrors the eager `applyAutoTrack` E1 seeding — the first layout sample must not expand).
            .onChange(of: model.gridScrollOffsetMinY) { _, offset in
                let decision = TimelineSpineGeometry.scrollRevealDecision(
                    offsetMinY: offset, lastOffset: lastGridRevealOffset)
                lastGridRevealOffset = decision.lastOffset
                if decision.reveal && !isDraggingThumb && !isPaintScrolling { expandSpine() }
            }
            .animation(.easeInOut(duration: 0.22), value: spineExpanded)
            .accessibilityIdentifier("stream-spine-overlay")
    }

    /// TAP-TO-JUMP on the re-hosted grid spine — scroll the grid to the tapped fraction + re-arm the idle collapse.
    /// The grid analogue of `jumpFeed`; routes through the model bridge to the Coordinator's `scrollGrid`.
    private func gridJump(to frac: CGFloat) {
        model.gridRequestScroll(toFraction: frac)
        scheduleHide(after: Self.idleHideDelay)
        Haptics.tap()
    }

    /// The thin, leading-edge affordance that EXPANDS the spine — present ONLY while it is the collapsed sliver
    /// (once expanded, the spine's own thumb/marks/track own the edge). A tap expands (reveal-then-jump: the
    /// sliver tap never jumps — Item 6); a swipe-RIGHT expands. A `minimumDistance` horizontal drag + a tap so a
    /// vertical scroll passes straight through to the feed (the SwiftUI gesture-starvation class — this strip
    /// must never starve the feed's vertical scroll or taps). It sits OVER the sliver, so tapping the sliver
    /// expands it.
    @ViewBuilder
    private var edgeRevealAffordance: some View {
        if !spineExpanded {
            Color.clear
                .frame(width: Self.edgeRevealWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .accessibilityIdentifier("stream-spine-edge-reveal")
                .accessibilityLabel("Show timeline")
                .onTapGesture { expandSpine() }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 12)
                        .onEnded { v in
                            // Expand ONLY on a rightward, predominantly-horizontal swipe; a vertical drag is left
                            // to the feed's scroll (we don't consume it).
                            if v.translation.width > 12 && abs(v.translation.width) > abs(v.translation.height) {
                                expandSpine()
                            }
                        }
                )
        }
    }

    /// TAP-TO-JUMP (Item 6) — bump the jump token + store the fraction so the feed's `ScrollViewReader` animates
    /// `scrollFeed(to:)` there. Also re-arms the idle-collapse countdown (a jump is an interaction). Reuses the
    /// existing zoom-aware scroll path, so it works at the feed level AND zoomed out.
    private func jumpFeed(to frac: CGFloat) {
        jumpFraction = frac
        jumpToken &+= 1
        scheduleHide(after: Self.idleHideDelay)
        Haptics.tap()
    }

    private func collapseTimelineSpineIfHidden() {
        guard !showsTimelineSpine else { return }
        hideWorkItem?.cancel()
        hideWorkItem = nil
        if spineExpanded {
            withAnimation(.easeInOut(duration: 0.22)) { spineExpanded = false }
            syncRingNavSpineState()
        }
    }

    /// Publishes timeline spine overlay state to the hoisted model so RingNavShell can inset the Stream wrap
    /// peanut handle only while the spine is expanded wide (zero when collapsed/hidden).
    private func syncRingNavSpineState() {
        model.publishTimelineSpineRingNavState(shows: showsTimelineSpine, expanded: spineExpanded)
    }

    private func expandSpine() {
        guard showsTimelineSpine else { return }
        guard TimelineSpineGeometry.revealOnSignal() else { return }
        if !spineExpanded {
            withAnimation(.easeOut(duration: 0.22)) { spineExpanded = true }
        }
        // Publish immediately — do not rely on `.onChange(of: spineExpanded)` alone; bean hide must land in the
        // same runloop as the expand animation (E2, build 1173).
        syncRingNavSpineState()
        scheduleHide(after: Self.idleHideDelay)
    }

    /// (Re)arm the idle-collapse countdown: cancel any pending collapse and schedule a fresh one `delay` seconds
    /// out. Suppressed while the thumb is being dragged — the pure guard `idleHideTimerShouldArm(isDraggingThumb:)`
    /// keeps the spine expanded until the user releases + goes idle (the timer re-arms on the drag-end
    /// `expandSpine`). The collapse itself animates the width + opacity back to the sliver.
    private func scheduleHide(after delay: TimeInterval) {
        cancelHideTimer()
        guard TimelineSpineGeometry.idleHideTimerShouldArm(isDraggingThumb: isDraggingThumb) else { return }
        let work = DispatchWorkItem {
            // Never collapse mid-scrub — a drag that began after the timer armed re-checks here.
            guard !isDraggingThumb else { return }
            withAnimation(.easeInOut(duration: 0.25)) { spineExpanded = false }
            syncRingNavSpineState()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Cancel any pending idle-collapse (without scheduling a new one). Used when a drag starts so the spine
    /// stays expanded for the whole scrub.
    private func cancelHideTimer() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
    }

    // MARK: The feed
    //
    // SLICE A (ADR-0022 §2.5) — the dead-wire scroll fix, BIDIRECTIONAL. The feed is wrapped in a
    // `ScrollViewReader` so the Spine thumb's drag can `scrollTo` a feed anchor. Two guarded directions keep
    // the drag and the auto-track from fighting (the `isDraggingThumb` guard):
    //   - DRAG → FEED: `.onChange(of: scrollFraction)` fires `scrollTo` ONLY while the thumb is being dragged.
    //   - FEED → THUMB: the scroll-offset signal writes `scrollFraction` ONLY while NOT dragging.
    //
    // THIRD-ATTEMPT FIX (DELIVERABLE 2): the FEED → THUMB half was DEAD ON DEVICE through two prior attempts —
    // both relied on a `GeometryReader` + `.coordinateSpace(name:)` + `.frame(in: .named(...)).minY` probe to
    // report the live scroll offset, and on Carl's iOS that probe did NOT update its reported minY during a
    // UIScrollView scroll (the offset signal never changed, so the thumb sat still). The earlier comments
    // invoked a "Light Table proven teleport-space pattern" that does NOT exist anywhere in the repo. We now
    // drive the auto-track from Apple's `onScrollGeometryChange` (iOS 18+), which fires reliably on every
    // UIScrollView scroll, and keep the old named-space minY preference ONLY as the iOS < 18 fallback.

    private var feed: some View {
        // The named `streamFeed` coordinate space now serves TWO consumers: on iOS < 18 it backs the fallback
        // auto-track minY probe; on every OS it backs the per-block ViewTime area share (`blockAreaReporter`).
        // It sits on the enclosing, non-scrolling `ScrollViewReader` so the per-block frames are measured
        // against a fixed origin (an off-screen block reads share 0). The iOS 18+ auto-track no longer depends
        // on it at all.
        GeometryReader { outer in
            ScrollViewReader { proxy in
                scrollBody(outer: outer, proxy: proxy)
            }
            // must-fix 4 — the named space sits on the ENCLOSING, NON-SCROLLING `ScrollViewReader` (the fixed
            // child of `outer`), NOT on the ScrollView. So the in-content `ScrollOffsetReader` and the per-block
            // `blockAreaReporter` measure their `minY` against a fixed origin that the scroll content moves
            // relative to. On iOS < 18 (the FALLBACK path) this drives the FEED → THUMB auto-track; on iOS 18+
            // the `onScrollGeometryChange` modifier drives it instead and this space serves only the per-block
            // ViewTime area probe.
            .coordinateSpace(name: "streamFeed")
        }
    }

    /// The feed's scroll body, factored out so the `@ViewBuilder` `if #available` branch (iOS 18+
    /// `onScrollGeometryChange` vs the legacy preference reader) stays readable. Both branches drive the SAME
    /// `applyAutoTrack` mapping; only the OFFSET SOURCE differs.
    @ViewBuilder
    private func scrollBody(outer: GeometryProxy, proxy: ScrollViewProxy) -> some View {
        // The grid content width = this feed column (`outer.size.width`) minus the content's horizontal padding.
        // It drives the DETERMINISTIC per-block height (Item 2 clip fix) so the LazyVStack reserves the real
        // height of off-screen bucket blocks and the feed extends to the true (oldest) bottom — no clip.
        let gridContentWidth = max(0, outer.size.width - Self.contentHPadding * 2)
        let scroll = ScrollView(.vertical, showsIndicators: false) {
            // A fixed-size offset probe at the TOP of the scroll content (FALLBACK source on iOS < 18). Its
            // minY in `streamFeed` is 0 at rest and goes NEGATIVE as the content scrolls up — the true scroll
            // offset for the legacy preference path.
            ScrollOffsetReader()
                .frame(height: 0)
            content(gridContentWidth: gridContentWidth)
        }
        // PULL-TO-REFRESH (Item 3) — unchanged. Composes with the feed scroll, the pinch, and the Spine thumb
        // drag (a sibling view). Fail-loud lives in `model.refresh()`.
        .refreshable { await model.refresh() }

        if #available(iOS 18.0, *) {
            // PRIMARY (DELIVERABLE 2) — Apple's reliable scroll-geometry signal. `onScrollGeometryChange` fires
            // on EVERY scroll on a real UIScrollView (the GeometryReader/named-space minY probe did NOT update
            // mid-scroll on Carl's iOS — the dead wire). We read `contentOffset.y` (0 at top, POSITIVE as the
            // feed scrolls up) and the geometry's own `contentSize` / `containerSize` so the auto-track no
            // longer depends on the preference-measured content/viewport at all. We NEGATE the offset to match
            // `autoTrackFraction`'s sign convention (`offsetMinY`: 0 at top, negative scrolling up). Works in
            // both orientations (the geometry is orientation-agnostic — it reports the live scroll metrics).
            commonWiring(scroll
                .onScrollGeometryChange(for: ScrollProbe.self) { geo in
                    ScrollProbe(offsetY: geo.contentOffset.y,
                                content: geo.contentSize.height,
                                container: geo.containerSize.height)
                } action: { _, p in
                    applyAutoTrack(offsetMinY: -p.offsetY, viewport: p.container,
                                   content: p.content)
                },
                outer: outer, proxy: proxy)
        } else {
            // FALLBACK (iOS < 18) — the legacy GeometryReader/named-space minY preference. Unchanged behaviour
            // so nothing regresses on iOS 17. `applyAutoTrack` is fed the preference minY + the
            // content-height preference + the enclosing reader's viewport.
            commonWiring(scroll
                .onPreferenceChange(ScrollOffsetKey.self) { off in
                    applyAutoTrack(offsetMinY: off, viewport: outer.size.height,
                                   content: feedContentHeight)
                },
                outer: outer, proxy: proxy)
        }
    }

    /// The wiring shared by BOTH scroll branches: the content-height preference (thumb proportion + the
    /// fallback's auto-track span), the per-block ViewTime area share, the DRAG → FEED programmatic scroll, and
    /// the viewport @State lockstep. Applied to whichever offset-sourced ScrollView the `if #available` picked,
    /// so the two branches differ ONLY in their offset source.
    private func commonWiring(_ scroll: some View, outer: GeometryProxy, proxy: ScrollViewProxy) -> some View {
        scroll
            .onPreferenceChange(FeedContentHeightKey.self) { h in
                feedContentHeight = h
                recomputeThumbHeight()
            }
            // BLOCK AREA SHARES → the ViewTime sampler (Slice B / Item 7b). Each visible block (a feed row or a
            // wrapped bucket) reports its visible-area share; the model splits each block's share across its
            // member photos so a bucket's dwell divides across the photos in it.
            .onPreferenceChange(BlockAreaShareKey.self) { blocks in
                model.setVisibleBlocks(blocks.map {
                    ViewTimeBlockShare(members: $0.members, share: $0.share, height: $0.height)
                })
            }
            // DRAG → FEED (the dead-wire fix). A `scrollFraction` change DURING a thumb drag OR a paint sweep
            // scrolls the feed to the matching anchor. Guarded so the programmatic scroll's own offset echo cannot
            // re-enter and fight the drag. EITHER flag opens the wire: `isDraggingThumb` (the thumb scrub) or
            // `isPaintScrolling` (the paint edge auto-scroll) — the latter holds the wire open WITHOUT revealing
            // the spine.
            .onChange(of: scrollFraction) { _, frac in
                guard TimelineSpineGeometry.dragScrollAllowed(isDragging: isDraggingThumb || isPaintScrolling)
                else { return }
                scrollFeed(to: frac, proxy: proxy)
            }
            // TAP-TO-JUMP → FEED (Item 6). A tap on the expanded spine's cold track bumps `jumpToken`; here the
            // ScrollViewReader ANIMATES the feed to the stored fraction via the SAME zoom-aware `scrollFeed(to:)`
            // path the thumb drag uses (feed photo anchors + zoomed-out cluster-head anchors). Animated, not a
            // teleport. Decoupled from the drag path (its own token) so it never fights the scrub guard.
            .onChange(of: jumpToken) { _, _ in
                withAnimation(.easeInOut(duration: 0.3)) { scrollFeed(to: jumpFraction, proxy: proxy) }
            }
            // The enclosing reader IS the viewport; keep the @State in lockstep so the thumb height (which reads
            // `feedViewportHeight`) stays correct across rotation / pill layout changes.
            .onAppear {
                feedViewportHeight = outer.size.height
                paintViewportHeight = outer.size.height
                paintViewportOriginY = outer.frame(in: .global).minY
                recomputeThumbHeight()
            }
            .onChange(of: outer.size.height) { _, h in feedViewportHeight = h; paintViewportHeight = h; recomputeThumbHeight() }
            .onChange(of: outer.frame(in: .global).minY) { _, y in paintViewportOriginY = y }
    }

    /// The feed's LazyVStack content (shared by both the iOS 18+ and the fallback branches). `gridContentWidth`
    /// is the width the `ClusterBlock` grid wraps inside (the feed column minus this content's horizontal
    /// padding); the zoomed levels use it to reserve a DETERMINISTIC height per bucket block so the LazyVStack
    /// never under-measures off-screen blocks and clips the bottom (Item 2).
    private func content(gridContentWidth: CGFloat) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if model.entitlementGated {
                entitlementGate
            } else if model.heartFilterEmpty {
                // HONEST EMPTY STATE (Heart Slice A) — the heart filter is on but nothing is hearted yet. Never
                // a blank feed.
                heartFilterEmptyState
            } else if model.isFeedLevel {
                feedLevel
            } else {
                clusteredLevels(gridContentWidth: gridContentWidth)
            }
            Color.clear.frame(height: 80)   // room for the floating bar
        }
        .padding(.horizontal, Self.contentHPadding).padding(.top, 10)
        // Measure the CONTENT height (for the viewport-proportional thumb + the auto-track span).
        // Item 8: this now reflects the WRAPPED bucket heights (the grid grows downward), so the
        // thumb-proportional height and the auto-track fraction stay correct when zoomed out.
        .background(GeometryReader { g in
            Color.clear.preference(key: FeedContentHeightKey.self, value: g.size.height)
        })
    }

    /// The FEED → THUMB auto-track step, shared by BOTH offset sources (iOS 18+ `onScrollGeometryChange` and the
    /// iOS < 18 preference reader). Suppressed while the thumb is being dragged (the drag owns `scrollFraction`);
    /// publishes the new fraction only past the 0.002 deadband (so the programmatic scroll's own offset echo
    /// cannot thrash). The pure mapping is unit-tested in `TimelineSpineGeometryTests`.
    private func applyAutoTrack(offsetMinY: CGFloat, viewport: CGFloat, content: CGFloat) {
        let f = TimelineSpineGeometry.autoTrackFraction(
            offsetMinY: offsetMinY, viewport: viewport, content: content)
        // AUTO-HIDE REVEAL (Item 4) — the user is scrolling, so show the spine and (re)arm the idle countdown.
        // This is the EXISTING per-scroll signal the brief points at (`onScrollGeometryChange` / the fallback
        // preference), so the spine reveals on every real scroll. We reveal only when the offset genuinely moved
        // (past the auto-track deadband) so a layout-only settle pass does not spuriously reveal (E1). A thumb
        // drag keeps it visible via the overlay's own `isDraggingThumb` onChange, so we don't double-reveal here. A
        // PAINT edge auto-scroll also moves the offset, but it must NOT reveal the spine — suppress it via
        // `isPaintScrolling` so a paint sweep never expands the spine through this scroll path either.
        let decision = TimelineSpineGeometry.scrollRevealDecision(
            offsetMinY: offsetMinY, lastOffset: lastRevealOffset)
        lastRevealOffset = decision.lastOffset
        if decision.reveal && !isDraggingThumb && !isPaintScrolling { expandSpine() }
        // Stand the auto-track DOWN during a thumb drag OR a paint sweep — both drive `scrollFraction`
        // programmatically, so the resulting offset echo must not write it back and fight them.
        guard TimelineSpineGeometry.autoTrackAllowed(isDragging: isDraggingThumb || isPaintScrolling) else { return }
        if abs(f - scrollFraction) > 0.002 { scrollFraction = f }
    }

    /// The last scroll offset that triggered a spine reveal — nil until the first post-open sample seeds without
    /// revealing (E1). Subsequent ticks reveal only after `scrollRevealMoveDeadband` movement.
    @State private var lastRevealOffset: CGFloat?

    /// Grid-path mirror of `lastRevealOffset` for the CV scroll bridge.
    @State private var lastGridRevealOffset: CGFloat?

    /// DEV-ONLY (Item 4): the secret-reset closure handed to the Spine's double-tap. `#if DEBUG` returns a
    /// real closure (zero all ViewTime, fail-loud via a status flash); the Release build returns `nil`, so the
    /// Spine never even attaches the double-tap gesture (defence in depth on the build gate).
    private var secretViewTimeReset: (() -> Void)? {
        #if DEBUG
        return {
            do {
                let n = try model.resetAllViewTimes()
                model.flash("ViewTime reset — \(n) photo\(n == 1 ? "" : "s") back to 0")
                Haptics.tap()
            } catch {
                // FAIL-LOUD (no silent fallbacks): a partial / failed disk zero surfaces.
                model.flash("ViewTime reset failed")
                Haptics.cutTear()
            }
        }
        #else
        return nil
        #endif
    }

    /// The viewport-proportional thumb height (ADR-0022 §2.5): `viewport / content`, clamped. 1.0 when
    /// everything fits (a full, non-scrolling thumb); a small value when deeply zoomed in / a long feed.
    private func recomputeThumbHeight() {
        thumbHeightFraction = TimelineSpineGeometry.thumbHeightFraction(
            viewport: feedViewportHeight, content: feedContentHeight)
    }

    /// Scroll the feed to the anchor matching `frac` (0 = newest/top, 1 = oldest/bottom). `frac == 0` is the
    /// top (Now) and `frac == 1` the bottom (oldest), matching the Spine's top=Now orientation (§2.1).
    ///
    /// ZOOM-AWARE (must-fix: the spine drag was dead when zoomed out). The anchor set differs by level:
    ///   - FEED level: the flat `visible` photo rows each carry `.id(p.id)`, so map the fraction onto a photo
    ///     index and `scrollTo` that row.
    ///   - ZOOMED OUT: the rendered hierarchy is wrapped bucket BLOCKS, each carrying `.id(headID)` — NOT the
    ///     flat photo ids. Mapping onto a `visible[idx].id` then hands `scrollTo` an id with no matching `.id()`
    ///     in the view tree (a documented no-op), so the drag did nothing once you pinched out. Map onto
    ///     `clusters()` (the SAME newest-first bucket order the spine marks use) and `scrollTo` the bucket HEAD
    ///     id — the id the block anchors on and `spineMarks` emits — so the thumb drag scrolls the bucket grid.
    /// The non-optional HEAD `BlobID` a wrapped bucket block anchors on for `scrollTo` (must-fix: scrub-to-
    /// scroll when zoomed out). `clusters()` never yields an empty bucket, so the head is always present; the
    /// all-zero UUID is a never-an-anchor-target fallback solely to keep the type non-optional (matching the
    /// `BlobID` `proxy.scrollTo` receives) and stable across renders (no identity churn).
    private func clusterHeadID(_ cluster: (key: Int, entries: [StreamEntry])) -> BlobID {
        cluster.entries.first?.id ?? BlobID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0))
    }

    /// The bucket block's SwiftUI identity AND its `scrollTo` anchor — a COMPOSITE of the bucket key, the head
    /// photo id, and the member COUNT (build 1023 drop-bug fix). The prior `.id(headID)` used ONLY the head
    /// photo id, which is STABLE across zoom rungs (the oldest photo heads its singleton bucket at a fine rung
    /// AND the big bucket at a coarse rung). `setRung`'s 0.2s scale animation ramps `visibleRung` through the
    /// intermediate rungs, so the ForEach rebuilds at each — and SwiftUI's matched-identity carried a STALE
    /// 1-entry ClusterBlock forward into the coarse rung (the device repro: clu=1 c0=20 yet the block rendered
    /// 1 photo). Folding the key + count into the identity means a bucket with different membership is NEVER
    /// matched as "the same view", so it is rebuilt fresh with all its photos. `scrollFeed` builds the SAME
    /// composite so the scrub-to-scroll anchor still resolves.
    private func clusterScrollID(_ cluster: (key: Int, entries: [StreamEntry])) -> BucketScrollID {
        BucketScrollID(key: cluster.key, head: clusterHeadID(cluster), count: cluster.entries.count)
    }

    private func scrollFeed(to frac: CGFloat, proxy: ScrollViewProxy) {
        if model.isFeedLevel {
            let items = model.visible
            guard let idx = TimelineSpineGeometry.index(forFraction: frac, count: items.count) else { return }
            proxy.scrollTo(items[idx].id, anchor: .top)
        } else {
            let buckets = model.clusters()
            guard let idx = TimelineSpineGeometry.index(forFraction: frac, count: buckets.count) else { return }
            proxy.scrollTo(clusterScrollID(buckets[idx]), anchor: .top)
        }
    }

    private var entitlementGate: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.fill").font(.system(size: 26)).foregroundStyle(StreamingTheme.Palette.inkDim)
            Text("\(model.waitingCount) photos waiting")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(StreamingTheme.Palette.ink)
            Text("Subscribe to receive them. We never show a teaser — only the honest count.")
                .font(StreamingTheme.Fonts.caption(12)).foregroundStyle(StreamingTheme.Palette.inkFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
        .accessibilityIdentifier("stream-entitlement-gate")
    }

    /// HONEST EMPTY STATE (Heart Slice A) — shown when the heart filter is on but nothing is hearted yet, so the
    /// feed is never just blank.
    private var heartFilterEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "heart").font(.system(size: 26)).foregroundStyle(StreamingTheme.Palette.inkDim)
            Text("No hearts yet")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(StreamingTheme.Palette.ink)
            Text("Tap the heart on a photo, or let one fill as you look — then it shows up here.")
                .font(StreamingTheme.Fonts.caption(12)).foregroundStyle(StreamingTheme.Palette.inkFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
        .accessibilityIdentifier("stream-heart-filter-empty")
    }

    @ViewBuilder private var feedLevel: some View {
        let items = model.visible
        let dividers = dividerIndices(items)
        ForEach(Array(items.enumerated()), id: \.element.id) { (i, p) in
            if dividers.contains(i) {
                HStack {
                    Spacer(minLength: 0)
                    Text(StreamViewModel.dayLabel(p.uploadedAt))
                        .font(.system(size: 11, weight: .semibold)).tracking(0.5)
                        .foregroundStyle(StreamingTheme.Palette.inkFaint)
                }
                .padding(.vertical, 2)
            }
            // Plumb the per-row index so the row can drive `prefetchAround` on appear (Part b — prefetch).
            // `.id(p.id)` makes the row a `scrollTo` anchor for the Spine thumb drag (Slice A). A
            // geometry overlay reports its visible-area share for the ViewTime sampler (Slice B / Item 7b — a
            // Feed row is a one-member block).
            BigPhotoRow(entry: p, index: i, model: model, onFocus: { enterFocus(on: $0) },
                        onPeek: { enterPeek(on: $0) })
                .id(p.id)
                .background(blockAreaReporter(members: [p.id]))
        }
    }

    /// A zero-cost geometry probe behind a BLOCK (a feed row or a wrapped bucket) that reports the block's
    /// VISIBLE-area share of the feed viewport (Slice B / Item 7b) AND its full rendered height (must-fix 3).
    /// It emits one `BlockAreaShare` carrying the block's member photo ids; the model splits the share evenly
    /// across the members so a bucket's dwell divides across the photos in it. The share is the fraction of the
    /// FEED VIEWPORT's area the block's on-screen portion covers — a full-bleed photo is ~1.0, a half-scrolled
    /// one is by its visible height, an off-screen one is 0 (so it earns no ViewTime). It is emitted for EVERY
    /// block (even an off-screen one) so the spine can weight its mark by the block's full height regardless of
    /// scroll position. At the Feed level `members == [one id]` ⇒ the single photo gets full credit, identical
    /// accrual to the old per-row path (a 0-share block accrues nothing).
    private func blockAreaReporter(members: [BlobID]) -> some View {
        GeometryReader { g in
            let frame = g.frame(in: .named("streamFeed"))
            // The feed viewport in the same space is roughly (0 ..< viewportHeight) on y; intersect.
            let top = max(0, frame.minY)
            let bottom = min(feedViewportHeight, frame.maxY)
            let visibleH = max(0, bottom - top)
            let share = feedViewportHeight > 0 ? Double(visibleH / feedViewportHeight) : 0
            // The block's FULL rendered height (not the clipped-visible height) — the spine weights each mark
            // by this so its height is a true 1:1 map of the wrapped block on screen (must-fix 3). Reported for
            // every block, even one scrolled off-screen (share 0), so the spine can size marks for the whole
            // feed, not just the on-screen portion.
            Color.clear.preference(key: BlockAreaShareKey.self,
                                   value: [BlockAreaShare(members: members, share: max(0, share),
                                                          height: g.size.height)])
        }
    }

    private func dividerIndices(_ items: [StreamEntry]) -> Set<Int> {
        var set = Set<Int>()
        var last: String?
        for (i, p) in items.enumerated() {
            let d = StreamViewModel.dayLabel(p.uploadedAt)
            if d != last { set.insert(i); last = d }
        }
        return set
    }

    @ViewBuilder private func clusteredLevels(gridContentWidth: CGFloat) -> some View {
        // `clusters()` never yields an empty bucket (the grouping only emits keys that have entries), so each
        // cluster has a head; the `scrollTo` anchor below uses that head's non-optional id (it MUST match the
        // `BlobID` type `proxy.scrollTo` is handed in `scrollFeed`, not an `Optional<BlobID>`).
        ForEach(model.clusters(), id: \.key) { cluster in
            // ITEM 8 — each bucket renders as a WRAPPED block (a downward-growing grid), so a 14-photo bucket
            // never overflows the right edge. The block reports its TOTAL on-screen area share for the ViewTime
            // split (Item 7b), and its measured height feeds the content-height preference so the thumb +
            // auto-track (Item 5) stay correct. The spine mark for this bucket spans the block's full vertical
            // extent (Item 8) — driven by `memberCount` in `spineMarks`.
            ClusterBlock(entries: cluster.entries, bucketLabel: model.bucketLabel(cluster.entries),
                         feedWidth: gridContentWidth, model: model, onFocus: { enterFocus(on: $0) },
                         onPeek: { enterPeek(on: $0) })
                // ITEM 2 (clip fix) — RESERVE a DETERMINISTIC MINIMUM height so the enclosing LazyVStack reserves
                // sane space for OFF-SCREEN blocks (the lazy parent can't measure a nested LazyVGrid it hasn't
                // built, so without this the scrollable content was too short and the OLDEST buckets at the
                // bottom were clipped/unreachable when zoomed above Feed). `StreamLayoutEstimate.blockHeight` is
                // the SAME estimator the spine marks use (header + ceil(count/cols) rows of 76pt cells, 5pt
                // spacing), mirroring `ClusterBlock`'s grid.
                //
                // FOLLOW-UP FIX (coarse-rung clip): this is now a `minHeight`, NOT a fixed `height`. A fixed
                // height CLIPPED a large single bucket — at 1-week/1-day all photos collapse into ONE bucket of
                // ~40 photos; if the estimate came out short (or the grid laid out more rows than estimated) the
                // fixed frame chopped the LazyVGrid to the rows that fit, so only ~one row rendered and the feed
                // content measured smaller than the viewport. A MINIMUM lets the block grow to its TRUE laid-out
                // height (every photo renders, no inner clip) while STILL reserving at least the estimate for
                // off-screen blocks — strictly better than the fixed height on both counts. `width` is the grid
                // content width (the full feed width minus this content's padding) — identical to the spine's
                // column estimate, so spine marks and blocks stay 1:1.
                .frame(minHeight: StreamLayoutEstimate.blockHeight(memberCount: cluster.entries.count,
                                                                   feedWidth: gridContentWidth,
                                                                   isFeedLevel: false,
                                                                   rungPosition: model.visibleRungPosition),
                       alignment: .top)
                // SCRUB-TO-SCROLL ANCHOR + STALE-VIEW FIX (build 1023). The block carries a `scrollTo` anchor
                // AND its SwiftUI identity as one COMPOSITE id (`clusterScrollID` = key + head + count). It must
                // include the member count + bucket key, NOT just the head photo id: the head id is stable across
                // zoom rungs, so a head-only `.id()` let SwiftUI's matched-identity carry a STALE 1-entry block
                // from an intermediate rung (during `setRung`'s scale animation) into the coarse rung — the
                // device drop-bug (clu=1 c0=20, yet 1 photo rendered). The composite changes whenever the
                // bucketing changes, so the block is rebuilt fresh with ALL its photos. `scrollFeed` builds the
                // same id so the spine drag's `proxy.scrollTo` still resolves the anchor.
                .id(clusterScrollID(cluster))
                .background(blockAreaReporter(members: cluster.entries.map { $0.id }))
        }
    }
}

// MARK: - StreamViewHosting — owns the model for callers without a long-lived holder (the dev rig)
//
// `StreamView` now takes its `StreamViewModel` as an `@ObservedObject` (Task A — model hoist), so the
// ring's `RingNavShell` can hold ONE long-lived model across surface switches. Callers that DON'T hold a
// long-lived model (the dev `StreamingUIRoot`, whose `StreamView` is mounted once for the rig's lifetime)
// use this thin wrapper, which owns the model in a `@StateObject` and builds it from the api + readState —
// preserving the previous `StreamView(api:readState:onBack:)` behaviour exactly.
struct StreamViewHosting: View {
    @StateObject private var model: StreamViewModel
    let onBack: () -> Void

    init(api: StreamRelayApiClient, readState: ReadStateStore, onBack: @escaping () -> Void) {
        _model = StateObject(wrappedValue: StreamViewModel(api: api, readState: readState))
        self.onBack = onBack
    }

    var body: some View {
        StreamView(model: model, onBack: onBack)
        #if DEBUG
        // DEV-ONLY true-aspect crop-relax sim harness: under `-StreamingUIGridAspectSeed`, force the new grid ON
        // and seed mixed portrait/landscape decrypted images + aspects so the camera-less simulator can VISUALLY
        // verify the masonry crop-relax (the mock relay otherwise renders aspect-less placeholders). Pure
        // on-device render seed — no relay/Supabase/persistence. Re-seed after each load so a reload's image
        // clear is repopulated.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-StreamingUIGridAspectSeed") else { return }
            await model.loadIfNeeded()
            model.seedMixedAspectImagesForSim()
            // Optionally PARK at a specific continuous rung position so the bench can screenshot the 2-up masonry
            // (e.g. 0.7) or a >=3-up square grid (e.g. 4.0) deterministically — the sim can't drive a real pinch.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-StreamingUIGridPos"), i + 1 < args.count,
               let pos = Double(args[i + 1]) {
                model.setScaleForSimRungPosition(CGFloat(pos))
            }
            // Optional spine-expanded seed for sim screenshots of E2 bean hide (metadata capsules must unmount
            // when HUD reads hidden=1 on the CV grid path). Pair with `-StreamingUIGridAspectSeed`.
            if ProcessInfo.processInfo.arguments.contains("-StreamingUISpineExpandedSeed") {
                model.publishTimelineSpineRingNavState(shows: true, expanded: true)
            }
        }
        #endif
    }
}

// MARK: - Scroll offset plumbing

private struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
private struct ScrollOffsetReader: View {
    var body: some View {
        GeometryReader { geo in
            Color.clear.preference(key: ScrollOffsetKey.self,
                                   value: geo.frame(in: .named("streamFeed")).minY)
        }
    }
}

/// The iOS 18+ `onScrollGeometryChange` probe value (DELIVERABLE 2) — the live UIScrollView scroll metrics the
/// feed → thumb auto-track reads. `Equatable` so SwiftUI only fires the action when one of these actually
/// changes (a cheap, exact change signal — unlike the named-space minY preference that did NOT update
/// mid-scroll on device). `offsetY` is 0 at the top and grows POSITIVE as the feed scrolls up (the view negates
/// it to match `autoTrackFraction`'s sign).
struct ScrollProbe: Equatable {
    let offsetY: CGFloat
    let content: CGFloat
    let container: CGFloat
}

/// The COMPOSITE identity + `scrollTo` anchor of a zoomed-out bucket block (build 1023 drop-bug fix). Folds
/// the bucket `key`, the `head` photo id, and the member `count` into one `Hashable` so a bucket whose
/// membership or granularity changes is a DIFFERENT SwiftUI identity — never matched to a stale block from
/// another zoom rung during the pinch/`setRung` scale animation. `scrollFeed` rebuilds the same value so the
/// spine-drag `proxy.scrollTo` still finds the block.
struct BucketScrollID: Hashable {
    let key: Int
    let head: BlobID
    let count: Int
}

// MARK: - Slice A — viewport-proportional thumb plumbing (content + viewport heights)

/// The feed's CONTENT height (the LazyVStack's measured height, INCLUDING the wrapped bucket blocks — Item 8).
/// With the viewport height it gives the viewport-proportional thumb (`viewport / content`) and the true
/// scrollable span for the auto-track (Item 5). The VIEWPORT height is now the enclosing `GeometryReader`'s
/// own height (read directly), so no separate viewport preference key is needed.
private struct FeedContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Slice B / Item 7b — per-BLOCK visible-area share plumbing (ViewTime area weighting + split accrual)

/// One on-screen BLOCK's visible-area share of the feed viewport, emitted by the block's geometry reporter. A
/// block is a single big-photo feed row (Feed level, one member) OR a wrapped zoomed-out bucket (Item 8, every
/// photo in the bucket). The model splits the block's share evenly across its members (Item 7b) so a bucket's
/// dwell divides across the photos in it — which is what makes the heatmap glow when zoomed out.
struct BlockAreaShare: Equatable {
    let members: [BlobID]
    let share: Double
    /// The block's FULL rendered height in points (must-fix 3) — the spine weights each mark by this so a
    /// wrapped bucket's mark spans the same fraction of the spine that the block spans of the feed. Defaulted
    /// for the Feed-row call sites that pre-date the height plumbing (a feed row's exact height is uniform, so
    /// equal weights remain equal at the Feed level regardless).
    var height: CGFloat = 0
}

/// Collects every visible block's `BlockAreaShare` into one array the feed hands to the ViewTime sampler.
private struct BlockAreaShareKey: PreferenceKey {
    static var defaultValue: [BlockAreaShare] = []
    static func reduce(value: inout [BlockAreaShare], nextValue: () -> [BlockAreaShare]) {
        value.append(contentsOf: nextValue())
    }
}

// MARK: - Paint multi-select plumbing (cell-frame map + auto-scroll ramp)

/// One rendered cell's id + frame (in the `.global` space), the unit the paint sweep's hit-test map is built
/// from. `Equatable` so SwiftUI only re-fires the collector when a frame actually moves (a scroll / zoom relayout).
struct CellFrame: Equatable {
    let id: BlobID
    let rect: CGRect
}

/// Collects every visible grid/feed cell's `CellFrame` into one array the view folds into the paint hit-test
/// lookup. Append-reduce, mirroring `BlockAreaShareKey`.
private struct CellFrameKey: PreferenceKey {
    static var defaultValue: [CellFrame] = []
    static func reduce(value: inout [CellFrame], nextValue: () -> [CellFrame]) {
        value.append(contentsOf: nextValue())
    }
}

private extension View {
    /// Report this cell's frame (in the `.global` space) into `CellFrameKey`, so the paint sweep can hit-test
    /// the finger against it. A transparent background `GeometryReader` — no layout impact.
    func reportsCellFrame(_ id: BlobID) -> some View {
        background(
            GeometryReader { geo in
                Color.clear.preference(key: CellFrameKey.self,
                                       value: [CellFrame(id: id, rect: geo.frame(in: .global))])
            }
        )
    }
}

/// The pure geometry of the paint sweep's edge auto-scroll — factored out so it is unit-testable away from the
/// gesture. Maps a finger's vertical position to a signed `scrollFraction` velocity (per second): negative (scroll
/// toward the NEWEST/top) when the finger is in the TOP band, positive (toward the OLDEST/bottom) in the BOTTOM
/// band, 0 in the dead zone between them. The deeper into a band the finger sits, the faster — ramped by
/// `rampExponent` so a finger just inside the band crawls and one at the very edge runs.
enum StreamPaintGeometry {
    static func autoScrollVelocity(fingerY: CGFloat, viewportHeight: CGFloat,
                                   edgeZone: CGFloat, maxPerSecond: CGFloat,
                                   rampExponent: CGFloat) -> CGFloat {
        guard viewportHeight > 0, edgeZone > 0 else { return 0 }
        // Clamp the band so the two zones never overlap on a short viewport (each gets at most half the height).
        let band = min(edgeZone, viewportHeight / 2)
        guard band > 0 else { return 0 }
        if fingerY < band {
            // TOP band — scroll toward the NEWEST (fraction → 0), so a NEGATIVE velocity. Depth: 0 at the band's
            // inner edge, 1 at the very top (and beyond, clamped — a finger dragged past the top keeps max speed).
            let depth = max(0, min(1, (band - fingerY) / band))
            return -maxPerSecond * pow(depth, rampExponent)
        }
        if fingerY > viewportHeight - band {
            // BOTTOM band — scroll toward the OLDEST (fraction → 1), a POSITIVE velocity.
            let depth = max(0, min(1, (fingerY - (viewportHeight - band)) / band))
            return maxPerSecond * pow(depth, rampExponent)
        }
        return 0
    }
}

// MARK: - A big feed photo row

private struct BigPhotoRow: View {
    let entry: StreamEntry
    /// This row's index in the visible feed — drives `prefetchAround` (Part b — prefetch the look-ahead).
    let index: Int
    @ObservedObject var model: StreamViewModel
    /// DOUBLE-TAP a feed photo to fall into Focus Mode (the full-screen single-photo viewer). A SINGLE tap
    /// PEEKS (select OFF) or MULTI-SELECTS (select ON); the double-tap is registered at HIGHER priority so it is
    /// never consumed as two single taps.
    var onFocus: (BlobID) -> Void = { _ in }
    /// SINGLE-TAP with select mode OFF (item 4) — PEEK this photo (the view raises the peek overlay).
    var onPeek: (BlobID) -> Void = { _ in }

    /// Whether this row shows the LIT border: select mode ⇒ the multi-selection set, else the single-selection.
    private var lit: Bool {
        model.selectMode ? model.isSelected(entry.id) : (entry.id == model.selectedID)
    }

    /// Per-photo metadata capsules along the bottom edge (click name, ViewTime, timestamp). Hidden while the
    /// timeline spine is expanded wide or during 1-up peek / Focus overlays (E2/E7).
    @ViewBuilder private var photoMetadataBean: some View {
        if !model.streamBeansHidden {
            VStack {
                Spacer()
                HStack {
                    Text(model.clickName(entry.clickID)).font(.system(size: 10))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.black.opacity(0.4))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1)))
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
                .background(LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .bottom, endPoint: .top))
            }
            .transition(.opacity)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if let img = model.decryptedImage(entry.id) {
                    // REAL decrypted photo (PROTOCOL.md §11.3) — rendered once Download decrypted it on device.
                    Image(uiImage: img).resizable().scaledToFill()
                } else if model.bytesEncrypted {
                    EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(entry.id))
                } else {
                    ScenePlaceholder(seed: entry.renderSeed, faceCount: entry.faceCount, big: true)
                }
            }
                .frame(maxWidth: .infinity)
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(lit ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2,
                                  lineWidth: lit ? 2 : 1))

            if entry.side == .outbound {
                Text("YOURS").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(StreamingTheme.Palette.lit)).padding(8)
            }

            // SELECTED AFFORDANCE (item 5) — a filled checkmark disc, top-leading, while select mode is on and
            // this photo is picked. Monochrome (white fill, dark glyph). Offset below the YOURS pill so the two
            // never collide on an outbound photo.
            if model.selectMode && model.isSelected(entry.id) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Color.black, Color.white)
                    .padding(8)
                    .padding(.top, entry.side == .outbound ? 22 : 0)
                    .accessibilityIdentifier("stream-photo-checked-\(entry.id.uuidString.prefix(4))")
            }

            // HEART (Heart Slice A) — TOP-RIGHT corner (founder-explicit), clear of the bottom labels + the
            // bottom-right timestamp. A light/white outline with a subtle shadow so it reads on any photo, and a
            // DARK-RED ViewTime fill rising bottom-to-top, brimming at the keep threshold. Its OWN Button +
            // stop-propagation, so a tap toggles the heart WITHOUT selecting/opening the photo (the row's
            // tap-gesture does not also fire — a Button consumes its own tap).
            HeartButton(filled: model.effectiveHearted(entry.id),
                        fillFraction: model.heartFillFraction(entry.id),
                        isAccumulating: model.isAutoLoveAccumulating(entry.id)) {
                model.toggleFavourite(entry.id)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .topTrailing)
            .accessibilityIdentifier("stream-heart-\(entry.id.uuidString.prefix(4))")

            if model.showHiddenPhotos && model.isPhotoHidden(entry.id) {
                StreamHideHUD(hidden: true, placement: .photoTopLeading) {
                    model.unhidePhoto(entry.id)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .accessibilityIdentifier("stream-unhide-\(entry.id.uuidString.prefix(4))")
            }

            // The unseen dot is an INBOUND cue (you don't track "seen" on your own publishes). Keyed off the
            // per-entry side so it stays correct in the merged `.both` feed (inbound photos keep their dot,
            // outbound photos never show one), not the view-wide `model.side`.
            if !model.readState.isSeen(entry.id) && entry.side == .inbound {
                Circle().fill(Color.white).frame(width: 8, height: 8)
                    .shadow(color: .white.opacity(0.7), radius: 4)
                    .padding(.top, 42).padding(.trailing, 13)   // BELOW the top-right heart, never overlapping
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
            }

            photoMetadataBean
        }
        .opacity(model.photoTimelineOpacity(entry.id))
        .contentShape(Rectangle())
        // PAINT HIT-TEST FRAME — report this feed photo's frame
        // sweep can paint it when the finger crosses it (the big-photo Feed level is paintable too).
        .reportsCellFrame(entry.id)
        // TAP ARBITRATION. SELECT MODE ON: double-tap-to-Focus is suppressed (locked UX — a tap only ever toggles
        // selection), so we attach ONLY the single-tap; with no count:2 sibling to arbitrate against, SwiftUI
        // fires it IMMEDIATELY (no double-tap-detection delay) so selecting feels instant. SELECT MODE OFF: attach
        // the count:2 (Focus) BEFORE count:1 (Peek) pair so the double-tap wins arbitration — SwiftUI resolves the
        // higher-count tap when both are present (the single tap is then deliberately delayed to disambiguate).
        .modifier(StreamCellTapGesture(
            selectMode: model.selectMode,
            onSingleTap: { model.selectMode ? model.toggleSelection(entry.id) : onPeek(entry.id) },
            onDoubleTap: { onFocus(entry.id) }))
        .onAppear {
            // Decrypt this photo for DISPLAY (lazy, on-appear) so the row shows the real image instead of the
            // "Encrypted" placeholder. No save — that's the gated Download action. Then prefetch the
            // look-ahead window (Part b) so the next few rows are warm (cache-fronted + de-duped +
            // limiter-bounded) before they scroll into view.
            model.ensureDecryptedForDisplay(entry.id)
            model.prefetchAround(index: index)
            // The dwell rule (≥50% in viewport for ~400ms) approximated as a short post-appear delay.
            let id = entry.id
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                model.markSeen(id)
            }
        }
        .accessibilityIdentifier("stream-photo-\(entry.id.uuidString.prefix(4))")
    }
}

// MARK: - HeartButton (Heart Slice A) — the per-photo heart with a dark-red ViewTime fill
//
// A white-filled heart with a warm outline so it reads on any photo, plus a DARK-RED fill that rises bottom-to-top
// as the photo's ViewTime accrues (clipped to the heart shape), brimming at the keep threshold.
// `filled` is the EFFECTIVE hearted state (manual choice wins; an auto-full counts) — when effectively hearted
// the heart shows a full solid dark-red regardless of the fill gauge, so the "kept" state always reads clearly.
// Its OWN `Button`, so a tap toggles the heart WITHOUT selecting/opening the photo (a Button consumes its own
// tap; the row's `onTapGesture` does not also fire).
//
// SHARED (Stream wave-2): Focus mode reuses this SAME component so the heart's fill/level is a single source of
// truth — the grid row, the peek, and the Focus overlay all render an identical heart for a given photo.
struct HeartButton: View {
    /// The EFFECTIVE hearted state — drives the solid-vs-gauge appearance.
    let filled: Bool
    /// The bottom-to-top ViewTime fill fraction (0...1) for the gauge sub-state (not-yet-kept photos).
    let fillFraction: Double
    /// True only while ViewTime is actively accruing toward automatic love for this photo.
    var isAccumulating: Bool = false
    let onTap: () -> Void

    private let size: CGFloat = 22

    /// THE 100% PUMP (Stream wave-2). A ONE-SHOT celebratory pulse when the heart reaches FULL — 3 quick springy
    /// beats over ~0.45s scaling ~1.0 → 1.5 → 1.0, with a single LIGHT haptic on the first beat — then it
    /// settles. It is a COMPLETION signal, not an engagement loop: it fires ONCE on the `false → true` transition
    /// (whether full was reached by dwell crossing the keep threshold or by a manual tap) and never loops or
    /// re-fires while the heart STAYS full. `pumpScale` is the live multiplier the glyph rides; the rising-edge
    /// rule is the pure `StreamHeart.shouldPump`.
    @State private var pumpScale: CGFloat = 1.0
    @State private var accumulatingScale: CGFloat = 1.0
    @State private var pumpGlow = false
    @State private var pumpRippleScale: CGFloat = 0.85
    @State private var pumpRippleOpacity: Double = 0

    var body: some View {
        Button(action: onTap) {
            ZStack {
                if pumpRippleOpacity > 0.001 {
                    Circle()
                        .stroke(StreamHeart.fillColour.opacity(0.42), lineWidth: 1.4)
                        .frame(width: size + 20, height: size + 20)
                        .scaleEffect(pumpRippleScale)
                        .opacity(pumpRippleOpacity)
                        .transition(.identity)
                }
                Image(systemName: "heart.fill")
                    .resizable().scaledToFit()
                    .frame(width: size, height: size)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)

                // The DARK-RED fill, clipped to the heart shape, rising bottom-to-top. When effectively hearted
                // the heart is FULL solid dark-red; otherwise it fills to the ViewTime gauge fraction.
                GeometryReader { g in
                    let frac = filled ? 1.0 : max(0, min(1, fillFraction))
                    StreamHeart.fillColour
                        .frame(height: g.size.height * frac)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .mask(Image(systemName: "heart.fill").resizable().scaledToFit().frame(width: size, height: size))
                .frame(width: size, height: size)

                // Warm outline on top, with a subtle shadow for legibility on any photo.
                Image(systemName: "heart")
                    .resizable().scaledToFit()
                    .frame(width: size, height: size)
                    .foregroundStyle(StreamHeart.fillColour)
                    .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)
            }
            .frame(width: size + 12, height: size + 12)   // a comfortable tap target around the glyph
            .contentShape(Rectangle())
            .scaleEffect(pumpScale * accumulatingScale)
            .shadow(color: StreamHeart.fillColour.opacity(pumpGlow ? 0.55 : 0), radius: 10)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filled ? "Hearted" : "Heart")
        .onAppear { updateAccumulatingPulse(isAccumulating) }
        .onChange(of: isAccumulating) { _, active in updateAccumulatingPulse(active) }
        // Fire the one-shot pump on the rising edge into full (false → true). Never on the fall-back-out, never
        // while it stays full — a completion signal, not a loop.
        .onChange(of: filled) { wasFilled, isFilled in
            if isFilled { accumulatingScale = 1.0 }
            if StreamHeart.shouldPump(wasFilled: wasFilled, isFilled: isFilled) { pump() }
        }
    }

    /// The one-shot celebratory pulse: a light haptic on the FIRST beat, then 3 quick springy beats
    /// (~1.0 → 1.5 → 1.0 over ~0.45s) and settle. Guarded by the rising-edge `onChange` so it never loops.
    private func pump() {
        Haptics.keepLanded()
        let beat = 0.15
        accumulatingScale = 1.0
        pumpGlow = true
        pumpRippleScale = 0.85
        pumpRippleOpacity = 0.45
        // Beat 1: spring up to the peak.
        withAnimation(.spring(response: beat, dampingFraction: 0.58)) { pumpScale = 1.5 }
        withAnimation(.easeOut(duration: 0.42)) {
            pumpRippleScale = 1.55
            pumpRippleOpacity = 0
        }
        // Beat 2: settle back toward rest…
        DispatchQueue.main.asyncAfter(deadline: .now() + beat) {
            withAnimation(.spring(response: beat, dampingFraction: 0.6)) { pumpScale = 1.04 }
            // Beat 3: a small final bob to rest, so the pulse reads as three quick beats then still.
            DispatchQueue.main.asyncAfter(deadline: .now() + beat) {
                withAnimation(.spring(response: beat, dampingFraction: 0.75)) { pumpScale = 1.0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + beat) {
                    withAnimation(.easeOut(duration: 0.18)) { pumpGlow = false }
                }
            }
        }
    }

    private func updateAccumulatingPulse(_ active: Bool) {
        guard !filled else {
            withAnimation(.easeOut(duration: 0.18)) { accumulatingScale = 1.0 }
            return
        }
        if active {
            accumulatingScale = 1.0
            withAnimation(.easeInOut(duration: 0.68).repeatForever(autoreverses: true)) {
                accumulatingScale = 1.12
            }
        } else {
            withAnimation(.easeOut(duration: 0.18)) { accumulatingScale = 1.0 }
        }
    }
}

// MARK: - A zoomed-out bucket as a WRAPPED grid block (Item 8 — EAGER, non-lazy)
//
// Each time-bucket renders as a header + a downward-growing grid of thumbnails, so EVERY photo in the bucket
// stays on screen — a 14-photo bucket wraps into multiple rows instead of overflowing the right edge (the
// screenshot-confirmed bug).
//
// THE DROP-BUG FIX (build 1023): the grid was a `LazyVGrid` NESTED inside the feed's `LazyVStack`. Nested
// lazy containers do NOT instantiate all of their inner cells on device — the outer lazy parent only builds
// the inner grid's visible window, so at coarse zoom whole buckets dropped photos and at 1-week only a single
// photo rendered (full-width, feed-style). The cure is an EAGER, non-lazy grid: we compute the column count
// from the feed width with the SAME `floor((width + spacing)/(cell + spacing))` formula `StreamLayoutEstimate`
// uses (so the spine marks and blocks agree on column → row → height), chunk the entries into rows of `cols`,
// and render a plain `VStack` of `HStack` rows. Every photo is unconditionally instantiated, so nothing drops
// at any zoom; the block's intrinsic height is then its true laid-out height. The `.frame(minHeight:)` floor
// in `clusteredLevels` is kept only as a reserve for off-screen blocks — the eager grid never needs it to
// reach its real height.
private struct ClusterBlock: View {
    let entries: [StreamEntry]
    let bucketLabel: String
    /// The grid content width (the feed column minus its h-padding) — drives the EAGER column count so the
    /// chunked rows match `StreamLayoutEstimate.columns(feedWidth:rung:)` exactly (spine ⇄ block lock-step).
    let feedWidth: CGFloat
    @ObservedObject var model: StreamViewModel
    /// DOUBLE-TAP a thumbnail in a zoomed-out bucket to fall straight into Focus Mode on that photo.
    var onFocus: (BlobID) -> Void = { _ in }
    /// SINGLE-TAP a thumbnail with select mode OFF (item 4) — PEEK it (the view raises the peek overlay).
    var onPeek: (BlobID) -> Void = { _ in }

    /// The grid cell size — rides the CONTINUOUS pinch position (Item 3 — the single size axis), NOT the snapped
    /// rung, so the photos grow / shrink SMOOTHLY across the whole pinch with no per-rung cliff: ~76pt at the
    /// finest grid position, interpolating DOWN to the ~48pt floor toward the coarse end (more thumbs per page)
    /// and UP toward `feedWidth` (1-up = Feed) as the position nears the Feed floor. Read from
    /// `StreamLayoutEstimate.cellSize(forRungPosition:feedWidth:)` — the SINGLE source of truth shared with the
    /// spine's height estimate, so the rendered grid and the spine marks agree 1:1 (desyncing reintroduces the
    /// clip bugs). `model.zoomScale` is `@Published`, so this re-evaluates on every pinch tick, not just at a
    /// rung crossing.
    private var cell: CGFloat {
        StreamLayoutEstimate.cellSize(forRungPosition: model.visibleRungPosition, feedWidth: feedWidth)
    }
    private let cellSpacing: CGFloat = StreamLayoutEstimate.cellSpacing

    /// The EAGER column count: `floor((width + spacing)/(cell + spacing))`, floored at 1. IDENTICAL to
    /// `StreamLayoutEstimate.columns(feedWidth:rungPosition:)` so the spine's mark-height estimate and the
    /// rendered grid agree 1:1 on columns → rows → height — at EVERY point on the continuous pinch ramp (the
    /// cell shrinks, more columns fit; it grows toward 1-up, fewer fit).
    private var cols: Int {
        StreamLayoutEstimate.columns(feedWidth: feedWidth, rungPosition: model.visibleRungPosition)
    }

    /// The entries chunked into rows of `cols` — the eager grid's rows. Every photo is in exactly one row, so
    /// the `VStack`/`HStack` render instantiates ALL of them (no lazy drop).
    private var rows: [[StreamEntry]] {
        guard !entries.isEmpty else { return [] }
        return stride(from: 0, to: entries.count, by: cols).map { start in
            Array(entries[start..<min(start + cols, entries.count)])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 0)
                Text(bucketLabel).font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(StreamingTheme.Palette.inkDim)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.horizontal, 2)
            // EAGER WRAP DOWNWARD: every photo is laid out in a plain (non-lazy) VStack of HStack rows, so a
            // nested lazy container can never drop inner cells. Nothing runs off the right edge (Item 8); the
            // block takes its true intrinsic height.
            VStack(alignment: .leading, spacing: cellSpacing) {
                ForEach(Array(rows.enumerated()), id: \.offset) { (_, row) in
                    HStack(spacing: cellSpacing) {
                        ForEach(row) { p in clusterThumb(p) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func clusterThumb(_ p: StreamEntry) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let img = model.decryptedImage(p.id) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else if model.bytesEncrypted {
                    EncryptedScenePlaceholder(big: false, loading: model.displayDecrypting.contains(p.id))
                } else {
                    ScenePlaceholder(seed: p.renderSeed, faceCount: p.faceCount, big: false)
                }
            }
                .onAppear { model.ensureDecryptedForDisplay(p.id) }
                .frame(width: cell, height: cell)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    // SELECT ON: the multi-selection set drives a LIT border (item 5); else the single-selection
                    // border, unchanged. Monochrome (a white-fill checkmark + lit stroke, no colour-code).
                    .strokeBorder(thumbLit(p.id) ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2,
                                  lineWidth: thumbLit(p.id) ? 2 : 1))
            // Per-entry side (not `model.side`) so the merged `.both` feed dots inbound thumbs only.
            if !model.readState.isSeen(p.id) && p.side == .inbound {
                Circle().fill(Color.white).frame(width: 5, height: 5)
                    .shadow(color: .white.opacity(0.7), radius: 3).padding(3)
            }
            // SELECTED AFFORDANCE (item 5) — a filled checkmark disc in the corner while select mode is on and
            // this photo is picked. Monochrome (white fill, dark glyph).
            if model.selectMode && model.isSelected(p.id) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.black, Color.white)
                    .padding(4)
                    .accessibilityIdentifier("stream-thumb-checked-\(p.id.uuidString.prefix(4))")
            }
        }
        .contentShape(Rectangle())
        // PAINT HIT-TEST FRAME — report this thumb's frame (in `.global` space) so the drag-to-select sweep
        // can find the cell under the finger. No layout impact (a transparent background reader).
        .reportsCellFrame(p.id)
        // TAP ARBITRATION (see `StreamCellTapGesture`). SELECT MODE ON: only the single-tap is attached, so it
        // fires IMMEDIATELY (no double-tap-detection delay) — selecting feels instant. SELECT MODE OFF: count:2
        // (Focus) before count:1 (Peek) so the double-tap wins arbitration.
        .modifier(StreamCellTapGesture(
            selectMode: model.selectMode,
            onSingleTap: { model.selectMode ? model.toggleSelection(p.id) : onPeek(p.id) },
            onDoubleTap: { onFocus(p.id) }))
    }

    /// Whether this thumb shows the LIT border: the multi-selection set in select mode, else the single-selection.
    private func thumbLit(_ id: BlobID) -> Bool {
        model.selectMode ? model.isSelected(id) : (id == model.selectedID)
    }
}

// MARK: - StreamCellTapGesture — the select-aware tap arbitration for a Stream cell (instant select tap)
//
// A photo cell wants two tap behaviours that arbitrate differently depending on select mode:
//   - SELECT MODE OFF: a single tap PEEKS, a double tap falls into FOCUS. Both are present, so SwiftUI must
//     wait out the double-tap window before firing the single tap (the unavoidable disambiguation delay) — that
//     is correct here, peek-vs-focus genuinely needs it.
//   - SELECT MODE ON: double-tap-to-Focus is suppressed (locked UX — a tap only ever toggles selection). So we
//     attach ONLY the single-tap. With no count:2 sibling to arbitrate against, SwiftUI fires it IMMEDIATELY,
//     and selecting feels instant — no phantom double-tap delay on every pick.
// Factored into one modifier so both cell views (the Feed big-photo row + the zoomed-out thumb) share the exact
// same select-aware arbitration.
private struct StreamCellTapGesture: ViewModifier {
    let selectMode: Bool
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void

    func body(content: Content) -> some View {
        if selectMode {
            // SELECT ON: single tap only ⇒ fires immediately (instant select).
            content.onTapGesture { onSingleTap() }
        } else {
            // SELECT OFF: count:2 (Focus) BEFORE count:1 (Peek) so the double-tap wins arbitration.
            content
                .onTapGesture(count: 2) { onDoubleTap() }
                .onTapGesture { onSingleTap() }
        }
    }
}

// MARK: - StreamPeekOverlay (item 4) — the tapped photo popped to feed-size over a frosted grid
//
// A single tap on a thumb (with SELECT off) raises this: the photo pops to FEED-SIZE (1-up) above the grid, the
// grid behind goes hazy (`.ultraThinMaterial`). It is NOT Focus — there is no zoom/pan here; it is the
// quick-look. A vertical SWIPE flips through the grid photos STAYING in peek, reusing the item-13 slide (the
// current photo exits the TOP, the next slides in from the BOTTOM, and vice-versa). The peeked photo keeps its
// HEART (the favourite tap works) and accrues ViewTime EXCLUSIVELY (the model wires the sampler to `peekedID`).
// A tap on the hazy backdrop dismisses back to the same zoomed-out grid (the zoom level is untouched). A
// DOUBLE-TAP or a PINCH hands UP to Focus mode.
private struct StreamPeekOverlay: View {
    @ObservedObject var model: StreamViewModel
    /// The id the overlay was raised on (the presence anchor). The LIVE displayed id is `model.peekedID` — a
    /// browse flips it in place, and the overlay re-keys off it so the slide animates. Falls back to this anchor
    /// if the model somehow cleared mid-frame (defensive; the parent unmounts on a nil model `peekedID`).
    let peekedID: BlobID
    let onDismiss: () -> Void
    let onFocus: (BlobID) -> Void
    /// Drives the Matrix rain behind the frosted backdrop — tied to the SAME on-screen/scene-active liveness
    /// gate the feed's backdrop uses, so the rain pauses the instant the Stream leaves the screen or the app
    /// backgrounds (the peek can only exist while the Stream is on-screen). Defaults false so a static frame
    /// renders if a caller forgets to wire it.
    var active: Bool = false

    /// The currently-displayed peek id — the model's live value, anchored to the raise id as a fallback.
    private var liveID: BlobID { model.peekedID ?? peekedID }

    /// Which way the last browse moved, so the slide picks its edges (item-13 asymmetry): browsing to the OLDER
    /// photo (finger up) sends the current one out the TOP and brings the next in from the BOTTOM; browsing
    /// NEWER reverses it. Re-set on each browse before the id swap so the transition reads the right direction.
    @State private var lastBrowse: FocusBrowse.BrowseDirection = .older
    /// Guards the one-shot per-drag browse so one long swipe doesn't page several photos.
    @State private var browsedThisDrag = false
    /// Guards the one-shot per-pinch hand-off to Focus (cleanup a — mirrors `browsedThisDrag`). `MagnificationGesture`
    /// fires `.onChanged` every tick a spread is held; without this latch `onFocus` would fire on EVERY tick past the
    /// 1.04 threshold for the whole gesture, not once. Set true on the first crossing, reset on gesture end.
    @State private var focusedThisPinch = false
    /// Horizontal one-up triage drag. Same contract as Focus: right loves, left hides, and the card advances.
    @State private var horizontalDrag: CGFloat = 0
    @State private var triageThresholdCrossed = false

    var body: some View {
        GeometryReader { geo in
            let aperture = geo.size
            ZStack {
                // The HAZY backdrop — a frosted "sanded-up" blur over the grid. A tap here dismisses the peek. It
                // sits at the BOTTOM so it obscures the live grid behind the popup; the dark rain layers just ABOVE
                // it so the glyphs read crisply ON the frosted glass rather than being smeared by its blur.
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }
                    .accessibilityIdentifier("stream-peek-backdrop")

                // The DARK Matrix rain, ON the frosted glass (above the material, below the photo) so it reads as
                // crisp digital rain falling through the sanded-up backdrop. DARK glyphs (near-black) are used
                // because the frosted layer is LIGHT — light rain would wash out. Same component as the feed/Focus
                // rain (no fork — only the ink swaps); `allowsHitTesting(false)` lets a tap fall through to the
                // material's dismiss. It pauses with `active` like every other surface, so no clock runs off-screen.
                MatrixBackdrop(active: active, ink: .dark, maxOpacity: 0.5)

                fivePhotoWheel(aperture: aperture)

                // The 1-up photo, sized to the feed width with the standard 4:3 frame. Keyed by the LIVE id with an
                // ASYMMETRIC slide so a browse animates current-out-top / next-in-bottom (item-13).
                peekPhoto
                    .offset(x: displayedHorizontalDrag)
                    .rotationEffect(.degrees(Double(displayedHorizontalDrag / max(aperture.width, 1)) * 4))
                    .id(liveID)
                    .transition(slide)
                    .padding(.horizontal, 16)
            }
            .overlay(alignment: .trailing) {
                StreamHeartHUD(filled: model.effectiveHearted(liveID),
                               fillFraction: model.heartFillFraction(liveID),
                               isAccumulating: model.isAutoLoveAccumulating(liveID),
                               activationProgress: loveDropTargetProgress,
                               placement: .screenTrailingCenter(trailingInset: 12),
                               onTap: { model.toggleFavourite(liveID) })
                    .id(liveID)
                    .accessibilityIdentifier("stream-peek-heart")
            }
            .overlay(alignment: .leading) {
                StreamHideHUD(hidden: model.isPhotoHidden(liveID),
                              placement: .screenLeadingCenter(leadingInset: 12),
                              activationProgress: hideDropTargetProgress) {
                    if model.isPhotoHidden(liveID) {
                        model.unhidePhoto(liveID)
                    } else {
                        model.hidePhoto(liveID)
                    }
                }
                .accessibilityIdentifier("stream-peek-hide")
            }
            // PINCH-into-peek hands UP to Focus
            // (cleanup a): `onFocus` fires ONCE per pinch gesture via the `focusedThisPinch` latch (mirroring the
            // `browsedThisDrag` one-shot in the browse path) — not on every `.onChanged` tick the spread is held.
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        guard !focusedThisPinch, value > 1.04 else { return }
                        focusedThisPinch = true
                        onFocus(liveID)
                    }
                    .onEnded { _ in focusedThisPinch = false }
            )
            // VERTICAL SWIPE flips through the grid; HORIZONTAL swipe performs one-up triage. Both stay in peek.
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        if abs(value.translation.width) > abs(value.translation.height) {
                            handleTriageDrag(value.translation.width)
                            return
                        }
                        guard !browsedThisDrag else { return }
                        let dy = value.translation.height
                        if case .browse(let dir) = FocusBrowse.action(isSnapped: true, verticalTranslation: dy) {
                            lastBrowse = dir
                            // Animate the id swap so the keyed `.transition(slide)` runs (current out, next in). The
                            // model's `peekNeighbour` flips `peekedID`; wrapping it in `withAnimation` drives the
                            // keyed transition off that change.
                            withAnimation(.easeInOut(duration: 0.22)) {
                                if model.peekNeighbour(dir) { browsedThisDrag = true; Haptics.selectionTick() }
                            }
                        }
                    }
                    .onEnded { _ in
                        if abs(horizontalDrag) > 0 { finishTriageDrag(aperture: aperture) }
                        browsedThisDrag = false
                    }
            )
        }
        .onAppear { warmWheelNeighbours() }
        .onChange(of: liveID) { _, _ in
            horizontalDrag = 0
            triageThresholdCrossed = false
            warmWheelNeighbours()
        }
        .accessibilityIdentifier("stream-peek")
    }

    /// The approved one-up carousel: two newer side/undercards, active foreground, and two older side/undercards.
    /// The active photo keeps the same feed-sized 4:3 presentation; these cards are visual context only.
    private func fivePhotoWheel(aperture: CGSize) -> some View {
        ZStack {
            ForEach(wheelCards()) { card in
                adjacentCard(id: card.id, slot: card.slot, aperture: aperture)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.22), value: liveID)
    }

    private func adjacentCard(id: BlobID, slot: Int, aperture: CGSize) -> some View {
        let layout = StreamTriageCarousel.layout(for: slot, apertureHeight: aperture.height)
        let treatment = StreamTriageCarousel.sidecarTreatment(for: slot)
        return Group {
            if let img = model.decryptedImage(id) {
                Image(uiImage: img).resizable().scaledToFill()
            } else if model.bytesEncrypted {
                EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(id))
            } else if let entry = model.visible.first(where: { $0.id == id }) {
                ScenePlaceholder(seed: entry.renderSeed, faceCount: entry.faceCount, big: true)
            } else {
                EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(id))
            }
        }
        .frame(width: aperture.width * 0.84, height: min(170, aperture.height * 0.20))
        .background(Color.black)
        .saturation(treatment.saturation)
        .brightness(treatment.brightness)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color.black.opacity(treatment.tintOpacity)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(StreamingTheme.Palette.hairline2, lineWidth: 1))
        .scaleEffect(layout.scale)
        .offset(y: layout.yOffset)
        .zIndex(layout.zIndex)
    }

    private func wheelCards() -> [StreamTriageCarousel.Card] {
        StreamTriageCarousel.cards(focusedID: liveID, in: model.visible.map(\.id))
    }

    private func warmWheelNeighbours() {
        for card in wheelCards() {
            model.ensureDecryptedForDisplay(card.id, priority: .utility)
        }
    }

    private var loveDropTargetProgress: CGFloat {
        horizontalDrag > 0 ? FocusTriage.progress(horizontalTranslation: horizontalDrag) : 0
    }

    private var hideDropTargetProgress: CGFloat {
        horizontalDrag < 0 ? FocusTriage.progress(horizontalTranslation: horizontalDrag) : 0
    }

    private var displayedHorizontalDrag: CGFloat {
        FocusTriage.cardOffset(horizontalTranslation: horizontalDrag)
    }

    private func handleTriageDrag(_ dx: CGFloat) {
        horizontalDrag = dx
        let crossed = FocusTriage.action(horizontalTranslation: dx) != nil
        if crossed && !triageThresholdCrossed { Haptics.selectionTick() }
        triageThresholdCrossed = crossed
    }

    private func finishTriageDrag(aperture: CGSize) {
        guard let action = FocusTriage.action(horizontalTranslation: horizontalDrag) else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { horizontalDrag = 0 }
            triageThresholdCrossed = false
            return
        }
        let current = liveID
        let next = nextTriageTarget()
        withAnimation(.easeIn(duration: 0.16)) {
            horizontalDrag = action.sign * (aperture.width + 140)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            applyTriage(action, to: current)
            triageThresholdCrossed = false
            horizontalDrag = 0
            guard let next else {
                onDismiss()
                return
            }
            model.peek(next)
        }
    }

    private func applyTriage(_ action: FocusTriage.Action, to id: BlobID) {
        switch action {
        case .hide:
            model.hidePhoto(id)
        case .love:
            model.lovePhoto(id)
        }
    }

    private func adjacentID(_ direction: FocusBrowse.BrowseDirection) -> BlobID? {
        FocusBrowse.neighbour(of: liveID, in: model.visible.map(\.id), direction: direction)
    }

    private func nextTriageTarget() -> BlobID? {
        adjacentID(.older) ?? adjacentID(.newer)
    }

    /// The 1-up peeked photo: the decrypted image (or the encrypted placeholder), the heart (favourite works),
    /// and the source-Click + live ViewTime labels — the same readouts the feed row carries, in a tap-to-focus
    /// surface. A SINGLE tap ON THE PHOTO hands up to Focus (the progressive zoom: grid-tap -> peek, peek-photo-tap
    /// -> Focus, backdrop-tap -> grid). It wins over the backdrop's single-tap dismiss because the photo sits ABOVE
    /// the backdrop in the ZStack and a `contentShape(Rectangle())` makes the whole photo frame hit-test the tap.
    private var peekPhoto: some View {
        let id = liveID
        return Group {
            if let img = model.decryptedImage(id) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(id))
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(StreamingTheme.Palette.hairline2, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { onFocus(id) }
    }

    /// The item-13 asymmetric slide: on a browse to OLDER the current photo exits the TOP and the next enters
    /// from the BOTTOM; browsing NEWER mirrors it. A `.move` insertion/removal pair gives the up/down flip.
    private var slide: AnyTransition {
        switch lastBrowse {
        case .older:
            return .asymmetric(insertion: .move(edge: .bottom), removal: .move(edge: .top))
        case .newer:
            return .asymmetric(insertion: .move(edge: .top), removal: .move(edge: .bottom))
        }
    }
}
