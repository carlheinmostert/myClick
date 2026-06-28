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

    @State private var scrollFraction: CGFloat = 0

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
                    TimelineSpine(model: model, scrollFraction: $scrollFraction)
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

    private var feed: some View {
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
        }
        .coordinateSpace(name: "streamFeed")
        .onPreferenceChange(ScrollOffsetKey.self) { off in
            let f = max(0, min(1, -off / 1400))
            if abs(f - scrollFraction) > 0.002 { scrollFraction = f }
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
            BigPhotoRow(entry: p, index: i, model: model)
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
