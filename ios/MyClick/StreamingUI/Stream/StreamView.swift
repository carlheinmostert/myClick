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

    @Environment(\.scenePhase) private var scenePhase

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

    init(model: StreamViewModel, onBack: @escaping () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    var body: some View {
        GeometryReader { _ in
            ZStack(alignment: .top) {
                StreamingTheme.Palette.bg.ignoresSafeArea()

                // The Stream surface is now just THREE things (§15.2 / #494): the LEFT-EDGE timeline spine, the
                // vertical photo FEED, and the ONE floating pill (the overlay below). No top app bar, no bottom
                // action bar — all chrome moved into the pill.
                HStack(spacing: 0) {
                    TimelineSpine(model: model,
                                  scrollFraction: $scrollFraction,
                                  thumbHeightFraction: $thumbHeightFraction,
                                  isDragging: $isDraggingThumb,
                                  // DEV-ONLY (Item 4): a secret double-tap on the scrubber thumb zeroes ALL
                                  // ViewTime so the heatmap can be re-tested from black. `#if DEBUG` so the
                                  // closure is nil on the production (Release / App Store / TestFlight) build —
                                  // the gesture is then never even attached (see SecretResetGesture).
                                  onSecretReset: secretViewTimeReset)
                        .frame(width: StreamingTheme.Metrics.spineWidth)
                    feed
                }
                .padding(.top, 8)

                if let status = model.status {
                    StatusBanner(text: status, bottomInset: 72, accessibilityID: "stream-status")
                        .transition(.opacity)
                }
            }
            // THE ONE FLOATING PILL — the Stream's consolidated chrome (Inbound|Outbound direction, the per-Click
            // display filters, the Feed/5-min/30-min/Day zoom, and the selected-photo Download / Retract), all on
            // the SAME FloatingToolPill the camera and Light Table use (§15.2 / #494). Mounted in its own
            // full-screen reader (`.ignoresSafeArea`) so it free-floats + drags edge to edge, exactly like the
            // camera pill. Its rest position persists per-orientation under the `.stream` surface key.
            .overlay {
                GeometryReader { proxy in
                    FloatingToolPill(
                        surface: .stream,
                        tools: [],
                        safeFrame: streamPillSafeFrame(proxy: proxy),
                        coordinateSpaceName: Self.streamPillSpace,
                        restFor: { AppSettings.storedPillRest(for: $0, orientation: $1) },
                        onRestChanged: { AppSettings.storedSetPillRest($2, for: $0, orientation: $1) },
                        streamChrome: streamChrome
                    )
                    .coordinateSpace(name: Self.streamPillSpace)
                }
                .ignoresSafeArea()
            }
            .animation(.easeInOut(duration: 0.2), value: model.status)
            .gesture(
                MagnificationGesture()
                    .onEnded { value in
                        if value > 1.25 { model.stepZoom(inward: true) }
                        else if value < 0.8 { model.stepZoom(inward: false) }
                    }
            )
            // IDEMPOTENT (Task A): the hoisted model survives surface switches, so a re-mount of this view
            // must NOT wipe the cache or re-list. `loadIfNeeded` loads exactly once (the first mount);
            // subsequent mounts refresh the entry list in place WITHOUT clearing `decryptedImages` /
            // `displayDecrypting`, so returning to the Stream shows the already-decrypted feed instantly.
            // Load the feed (once), then warm the WHOLE feed into the on-disk cache in the background
            // (bounded, .utility) so a later cold relaunch renders entirely from cache with no network
            // (Stream-speed full-feed warming). The visible rows already decrypted at .userInitiated render
            // first; warming trickles in the rest behind them.
            .task { await model.loadIfNeeded(); model.warmEntireFeed() }
            // ViewTime gating (ADR-0022 Slice B). The Stream's on-screen gate tracks this view's lifetime;
            // the active gate tracks scenePhase; the unlocked gate tracks protected-data availability. The
            // sampler accrues ONLY while all three hold and pauses instantly the moment any drops.
            .onAppear {
                model.setStreamOnScreen(true)
                model.setAppActive(scenePhase == .active)
                model.setDeviceUnlocked(UIApplication.shared.isProtectedDataAvailable)
            }
            .onDisappear { model.setStreamOnScreen(false) }
            .onChange(of: scenePhase) { _, phase in model.setAppActive(phase == .active) }
            // Device LOCK / UNLOCK — protected data becomes unavailable on lock, available on unlock. These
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
            isOutbound: model.side == .outbound,
            setOutbound: { wantsOutbound in
                model.side = wantsOutbound ? .outbound : .inbound
                model.selectedID = nil
            },
            clicks: clicks.map { c in
                StreamPillChrome.ClickChip(id: c.id.uuidString, name: c.name, on: !model.isHidden(c.id))
            },
            toggleClick: { idString in
                if let c = clicks.first(where: { $0.id.uuidString == idString }) {
                    withAnimation { model.toggleHidden(c.id) }
                }
            },
            zoomLabels: StreamZoom.allCases.map { $0.label },
            zoomIndex: model.zoom.rawValue,
            setZoom: { idx in if let z = StreamZoom(rawValue: idx) { model.setZoom(z) } },
            selectedLabel: sel.map { "\(model.clickName($0.clickID)) · \(StreamViewModel.fmt($0.uploadedAt))" },
            canDownload: sel != nil,
            canRetract: sel?.side == .outbound,
            onDownload: { if let s = sel { model.download(s.id) } },
            onRetract: { if let s = sel { model.retract(s.id) } }
        )
    }

    // MARK: The feed
    //
    // SLICE A (ADR-0022 §2.5) — the dead-wire scroll fix. The feed is wrapped in a `ScrollViewReader` so the
    // Spine thumb's drag can `scrollTo` a feed anchor. Two guarded directions keep the drag and the
    // auto-track from fighting (the `isDraggingThumb` guard):
    //   - DRAG → FEED: `.onChange(of: scrollFraction)` fires `scrollTo` ONLY while the thumb is being dragged.
    //   - FEED → THUMB: the scroll-offset reader writes `scrollFraction` ONLY while NOT dragging.
    // The viewport-proportional thumb height (`viewport / content`) is computed from the measured content +
    // viewport heights the reader reports.

    private var feed: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                ScrollOffsetReader()
                    .frame(height: 0)
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.entitlementGated {
                        entitlementGate
                    } else {
                        switch model.zoom {
                        case .feed: feedLevel
                        default: clusteredLevels
                        }
                    }
                    Color.clear.frame(height: 80)   // room for the floating bar
                }
                .padding(.horizontal, 10).padding(.top, 10)
                // Measure the CONTENT height (for the viewport-proportional thumb).
                .background(GeometryReader { g in
                    Color.clear.preference(key: FeedContentHeightKey.self, value: g.size.height)
                })
            }
            .coordinateSpace(name: "streamFeed")
            // PULL-TO-REFRESH (Item 3) — drag the feed down past the top to re-pull the Stream (the same pull
            // as a reload). `.refreshable` is the native ScrollView top-overscroll gesture: it composes with
            // the feed's own vertical scroll + the pinch zoom and with the Spine thumb's DragGesture (which
            // lives on a SIBLING view, not this ScrollView), so none starves another. Fail-loud lives in
            // `model.refresh()` (a status flash on error — no silent swallow).
            .refreshable { await model.refresh() }
            // Measure the VIEWPORT height (for the viewport-proportional thumb).
            .background(GeometryReader { g in
                Color.clear.preference(key: FeedViewportHeightKey.self, value: g.size.height)
            })
            .onPreferenceChange(ScrollOffsetKey.self) { off in
                // FEED → THUMB (auto-track) — suppressed while the user is dragging the thumb (the drag owns
                // `scrollFraction`). The guard + the fraction mapping are the pure, unit-tested helpers.
                guard TimelineSpineGeometry.autoTrackAllowed(isDragging: isDraggingThumb) else { return }
                let f = TimelineSpineGeometry.autoTrackFraction(
                    offsetMinY: off, viewport: feedViewportHeight, content: feedContentHeight)
                if abs(f - scrollFraction) > 0.002 { scrollFraction = f }
            }
            .onPreferenceChange(FeedContentHeightKey.self) { h in
                feedContentHeight = h
                recomputeThumbHeight()
            }
            .onPreferenceChange(FeedViewportHeightKey.self) { h in
                feedViewportHeight = h
                recomputeThumbHeight()
            }
            // ROW AREA SHARES → the ViewTime sampler (Slice B). Aggregate the per-row visible-area shares the
            // reporters emit and hand them to the model each layout/scroll. The sampler reads this snapshot
            // each tick to split the eligible second across the on-screen photos by area.
            .onPreferenceChange(RowAreaShareKey.self) { shares in
                model.setAreaShares(shares.map { ViewTimeAreaShare(blobID: $0.blobID, share: $0.share) })
            }
            // DRAG → FEED (the dead-wire fix). A `scrollFraction` change DURING a thumb drag scrolls the feed
            // to the matching anchor. Guarded by `isDraggingThumb` so the programmatic scroll's own offset
            // change (which the reader would otherwise echo back) cannot re-enter and fight the drag.
            .onChange(of: scrollFraction) { _, frac in
                guard TimelineSpineGeometry.dragScrollAllowed(isDragging: isDraggingThumb) else { return }
                scrollFeed(to: frac, proxy: proxy)
            }
        }
    }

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

    /// Scroll the feed to the anchor matching `frac` (0 = newest/top, 1 = oldest/bottom). Maps the fraction
    /// onto the visible feed's index and `scrollTo`s that row's id at the top. Newest-first ordering means
    /// `frac == 0` is the first row (Now) and `frac == 1` is the last (oldest), matching the Spine's
    /// top=Now orientation (§2.1).
    private func scrollFeed(to frac: CGFloat, proxy: ScrollViewProxy) {
        let items = model.visible
        guard let idx = TimelineSpineGeometry.index(forFraction: frac, count: items.count) else { return }
        proxy.scrollTo(items[idx].id, anchor: .top)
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

    @ViewBuilder private var feedLevel: some View {
        let items = model.visible
        let dividers = dividerIndices(items)
        ForEach(Array(items.enumerated()), id: \.element.id) { (i, p) in
            if dividers.contains(i) {
                Text(StreamViewModel.dayLabel(p.uploadedAt))
                    .font(.system(size: 11, weight: .semibold)).tracking(0.5)
                    .foregroundStyle(StreamingTheme.Palette.inkFaint)
                    .padding(.vertical, 2)
            }
            // Plumb the per-row index so the row can drive `prefetchAround` on appear (Part b — prefetch).
            // `.id(p.id)` makes the row a `scrollTo` anchor for the Spine thumb drag (Slice A). A
            // geometry overlay reports its visible-area share for the ViewTime sampler (Slice B).
            BigPhotoRow(entry: p, index: i, model: model)
                .id(p.id)
                .background(rowAreaReporter(for: p.id))
        }
    }

    /// A zero-cost geometry probe behind a feed row that reports the row's VISIBLE-area share of the feed
    /// viewport (Slice B — ViewTime area weighting). It emits one `RowAreaShare` keyed by blob id; the feed
    /// aggregates them and hands the lot to the sampler each layout/scroll. The share is the fraction of the
    /// FEED VIEWPORT's area the row's on-screen portion covers — a full-bleed photo filling the viewport is
    /// ~1.0, a half-scrolled one is by its visible height, an off-screen one is 0 (and so emits nothing).
    private func rowAreaReporter(for id: BlobID) -> some View {
        GeometryReader { g in
            let rowFrame = g.frame(in: .named("streamFeed"))
            // The feed viewport in the same space is roughly (0 ..< viewportHeight) on y; intersect.
            let top = max(0, rowFrame.minY)
            let bottom = min(feedViewportHeight, rowFrame.maxY)
            let visibleH = max(0, bottom - top)
            let share = feedViewportHeight > 0 ? Double(visibleH / feedViewportHeight) : 0
            Color.clear.preference(key: RowAreaShareKey.self,
                                   value: share > 0.001 ? [RowAreaShare(blobID: id, share: share)] : [])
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

    @ViewBuilder private var clusteredLevels: some View {
        ForEach(model.clusters(), id: \.key) { cluster in
            ClusterRow(entries: cluster.entries, zoom: model.zoom, model: model) {
                model.stepZoom(inward: true)
            }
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

    var body: some View { StreamView(model: model, onBack: onBack) }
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

// MARK: - Slice A — viewport-proportional thumb plumbing (content + viewport heights)

/// The feed's CONTENT height (the LazyVStack's measured height). With the viewport height it gives the
/// viewport-proportional thumb (`viewport / content`) and the true scrollable span for auto-track.
private struct FeedContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The feed's VIEWPORT height (the visible ScrollView height).
private struct FeedViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Slice B — per-row visible-area share plumbing (ViewTime area weighting)

/// One feed row's visible-area share of the feed viewport, emitted by the row's geometry reporter.
struct RowAreaShare: Equatable {
    let blobID: BlobID
    let share: Double
}

/// Collects every visible feed row's `RowAreaShare` into one array the feed hands to the ViewTime sampler.
private struct RowAreaShareKey: PreferenceKey {
    static var defaultValue: [RowAreaShare] = []
    static func reduce(value: inout [RowAreaShare], nextValue: () -> [RowAreaShare]) {
        value.append(contentsOf: nextValue())
    }
}

// MARK: - A big feed photo row

private struct BigPhotoRow: View {
    let entry: StreamEntry
    /// This row's index in the visible feed — drives `prefetchAround` (Part b — prefetch the look-ahead).
    let index: Int
    @ObservedObject var model: StreamViewModel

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
                    .strokeBorder(entry.id == model.selectedID ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2,
                                  lineWidth: entry.id == model.selectedID ? 2 : 1))

            if !model.readState.isSeen(entry.id) && model.side == .inbound {
                Circle().fill(Color.white).frame(width: 8, height: 8)
                    .shadow(color: .white.opacity(0.7), radius: 4).padding(8)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if entry.side == .outbound {
                Text("YOURS").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(StreamingTheme.Palette.lit)).padding(8)
            }

            VStack {
                Spacer()
                HStack {
                    Text(model.clickName(entry.clickID)).font(.system(size: 10))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.black.opacity(0.4))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1)))
                    // LIVE VIEWTIME READOUT (Item 2) — the photo's current ViewTime in seconds (persisted +
                    // live accumulator, the same number the Spine heatmap uses), incrementing ~1 Hz while you
                    // dwell. Matches the source-Click label's font + capsule treatment, placed right beside it.
                    // ON-DEVICE ONLY (ADR-0022 §3) — it never leaves the device.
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
                .background(LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .bottom, endPoint: .top))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.select(entry.id) }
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

// MARK: - A zoomed-out cluster row

private struct ClusterRow: View {
    let entries: [StreamEntry]
    let zoom: StreamZoom
    @ObservedObject var model: StreamViewModel
    let onOverflow: () -> Void

    private var cap: Int { zoom == .fiveMin ? 5 : zoom == .thirtyMin ? 6 : 8 }
    private var thumb: CGFloat { zoom == .fiveMin ? 104 : zoom == .thirtyMin ? 58 : 34 }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(StreamingTheme.Palette.inkDim)
                Spacer()
                Text("\(entries.count) photo\(entries.count == 1 ? "" : "s")")
                    .font(.system(size: 10.5)).foregroundStyle(StreamingTheme.Palette.inkFaint)
            }
            .padding(.horizontal, 2)
            HStack(spacing: 5) {
                ForEach(entries.prefix(cap)) { p in clusterThumb(p) }
                if entries.count > cap {
                    Button(action: onOverflow) {
                        Text("+\(entries.count - cap)")
                            .font(.system(size: 12)).foregroundStyle(StreamingTheme.Palette.inkDim)
                            .frame(width: thumb, height: thumb)
                            .background(RoundedRectangle(cornerRadius: 11)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                                .foregroundStyle(StreamingTheme.Palette.hairline))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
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
                .frame(width: thumb, height: thumb)
                .clipShape(RoundedRectangle(cornerRadius: zoom == .day ? 7 : 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: zoom == .day ? 7 : 11, style: .continuous)
                    .strokeBorder(p.id == model.selectedID ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2,
                                  lineWidth: p.id == model.selectedID ? 2 : 1))
            if !model.readState.isSeen(p.id) && model.side == .inbound {
                Circle().fill(Color.white).frame(width: 5, height: 5)
                    .shadow(color: .white.opacity(0.7), radius: 3).padding(3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.select(p.id) }
    }

    private var label: String {
        if zoom == .day { return StreamViewModel.dayLabel(entries.first?.uploadedAt ?? Date()) }
        guard let first = entries.first, let last = entries.last else { return "" }
        if entries.count > 1 { return "\(StreamViewModel.fmt(first.uploadedAt))–\(StreamViewModel.fmt(last.uploadedAt))" }
        return StreamViewModel.fmt(first.uploadedAt)
    }
}
