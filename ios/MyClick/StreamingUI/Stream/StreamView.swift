import SwiftUI

// MARK: - StreamView — the STREAM (receive) production surface
//
// A vertical scrolling feed of the actual photos, newest at top. A LEFT-EDGE timeline-spine coverage
// heatmap (bright = unseen, cools as photos dwell) + a draggable scrubber. PINCH zooms out through a
// time-bucket ladder (feed → 5-min → 30-min → day) and pinch-in to the feed/single photo.
//
// ONE SHARED PILL (item 1) — the bespoke top header + bottom Action toolbar are GONE, consolidated into the
// shared `FloatingToolPill` (the same one the viewfinder + Light Table use). The pill carries: a SELECT-PHOTO
// mode toggle, DOWNLOAD + (outbound-only) RETRACT actions (item 1); a 3-state DIRECTION multi-toggle —
// Inbound / Outbound / All (item 2a); a CLICKS multi-select dropdown (item 2b); and a 4-state ZOOM multi-toggle
// — Feed / 5-min / 30-min / Day (item 4). Navigation OUT is the CameraStreamShell edge-cross (`onBack`), not a
// header chevron. New arrivals are anchor-preserving (the viewport never jumps).
//
// No business logic here — `StreamViewModel` owns it all. Renders in both orientations: the spine + feed
// sit side by side; a wide layout just gives the feed more width.

struct StreamView: View {
    @StateObject private var model: StreamViewModel
    let onBack: () -> Void

    @State private var scrollFraction: CGFloat = 0
    /// SELECT-PHOTO mode (item 1) — the pill's selection-mode toggle. While ON, the Stream is in "pick a photo"
    /// state: tapping a feed photo selects it (the same tap that always selected), and the pill's Download /
    /// Retract actions act on that selection. OFF is plain browsing. A local view state — it gates nothing in the
    /// model; selection itself is the model's `selectedID`.
    @State private var selectMode = false

    init(api: StreamRelayApiClient, readState: ReadStateStore, onBack: @escaping () -> Void) {
        _model = StateObject(wrappedValue: StreamViewModel(api: api, readState: readState))
        self.onBack = onBack
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                StreamingTheme.Palette.bg.ignoresSafeArea()

                // The feed reclaims the full height (item 3) — the top header band is gone; only the spine + feed
                // remain. The "All caught up under hidden Clicks" honesty line moves to a slim, unobtrusive top strip.
                VStack(spacing: 0) {
                    if model.unseenVisibleCount == 0 && model.hiddenUnseenCount > 0 {
                        caughtUpStrip
                    }
                    HStack(spacing: 0) {
                        TimelineSpine(model: model, scrollFraction: $scrollFraction)
                            .frame(width: StreamingTheme.Metrics.spineWidth)
                        feed
                    }
                }

                // The dev-only synthetic-arrival affordance, formerly the header `+`. Kept as a tiny top-trailing
                // control (only against the Mock client; hidden against the live relay).
                if model.supportsArrivalSimulation {
                    Button(action: { model.injectArrival() }) {
                        Image(systemName: "plus.circle").font(.system(size: 18))
                            .foregroundStyle(StreamingTheme.Palette.inkDim)
                            .padding(10)
                    }
                    .accessibilityIdentifier("stream-newarrival")
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                if let status = model.status {
                    StatusBanner(text: status, bottomInset: 72, accessibilityID: "stream-status")
                        .transition(.opacity)
                }

                // THE ONE SHARED PILL (items 1 / 2 / 4). It free-floats + drags + persists its rest exactly like
                // on the camera + Light Table — the Stream just vends a different tool set (`streamTools`). The
                // named coordinate space rides the full-screen reader so the bar drags edge to edge.
                FloatingToolPill(
                    surface: .stream,
                    tools: streamTools,
                    safeFrame: pillSafeFrame(geo: geo),
                    coordinateSpaceName: Self.streamPillSpace,
                    // The Stream view holds no `AppSettings` instance, so it reads/writes the per-surface rest
                    // through the construction-free statics (the same path the Light Table uses), against the
                    // ONE UserDefaults store the viewfinder writes.
                    restFor: { AppSettings.storedPillRest(for: $0, orientation: $1) },
                    onRestChanged: { AppSettings.storedSetPillRest($2, for: $0, orientation: $1) }
                )
                .coordinateSpace(name: Self.streamPillSpace)
            }
            .animation(.easeInOut(duration: 0.2), value: model.status)
            .gesture(
                // PINCH-TO-ZOOM stays (item 4 — only the "pinch to zoom" hint text was removed). The zoom ladder
                // ALSO lives on the pill now as a 4-state multi-toggle; both drive the same `stepZoom`.
                MagnificationGesture()
                    .onEnded { value in
                        if value > 1.25 { model.stepZoom(inward: true) }
                        else if value < 0.8 { model.stepZoom(inward: false) }
                    }
            )
            .task { await model.load() }
        }
    }

    /// The named coordinate space the Stream's pill measures its centre + drag against (mirrors the viewfinder's
    /// `viewfinderPillSpace` / the Light Table's `tablePillSpace`).
    static let streamPillSpace = "streamPillSpace"

    /// The safe FRAME the Stream pill free-floats + clamps inside, in the pill's coordinate space. The Stream
    /// owns the whole screen (no shutter / power bands to inset), so this is the geometry's full safe-area rect.
    private func pillSafeFrame(geo: GeometryProxy) -> CGRect {
        CGRect(origin: .zero, size: geo.size).inset(by: UIEdgeInsets(
            top: geo.safeAreaInsets.top, left: geo.safeAreaInsets.leading,
            bottom: geo.safeAreaInsets.bottom, right: geo.safeAreaInsets.trailing))
    }

    // MARK: The Stream tool set (item 1 / 2 / 4) — vended to the shared pill

    /// The Stream's pill tools, in bar order: the SELECT-PHOTO mode toggle, the 3-state DIRECTION multi-toggle
    /// (item 2a), the CLICKS dropdown (item 2b), the 4-state ZOOM multi-toggle (item 4), then the DOWNLOAD +
    /// (outbound-only) RETRACT actions (item 1). Toggles/multi-toggles/dropdowns sit above the card divider;
    /// the two actions sit below it, behind the same arm-confirm gate the Light Table actions use.
    private var streamTools: [PillTool] {
        let selected = model.selectedEntry()
        return [
            // SELECT PHOTO — a selection-MODE toggle (item 1). ON = the Stream is in "pick a photo" state; the
            // actions then act on the selected photo. Selecting is still a tap on a feed photo.
            PillTool.toggle(spec: .streamSelect,
                            isOn: { selectMode },
                            activate: { selectMode.toggle() }),
            // DIRECTION — the 3-state multi-toggle (item 2a): Inbound / Outbound / All. The pill cycles it; the
            // model re-fetches for the new direction.
            PillTool.multiToggle(spec: .streamDirection,
                                 multiIndex: { model.directionIndex },
                                 activate: { model.cycleDirection() }),
            // CLICKS — the multi-select dropdown (item 2b). "All" when every Click is shown, else a count; the
            // panel lists each Click as an on/off row, wired to the model's hidden-Click filter.
            PillTool.dropdown(spec: .streamClicks,
                              options: {
                                  model.clicks.map { DropdownSpec.Option(id: $0.id.uuidString, label: $0.name) }
                              },
                              isOn: { idString in
                                  guard let id = UUID(uuidString: idString) else { return false }
                                  return !model.isHidden(id)            // shown == not hidden
                              },
                              toggle: { idString in
                                  guard let id = UUID(uuidString: idString) else { return }
                                  model.toggleHidden(id)
                              }),
            // ZOOM — the 4-state multi-toggle (item 4): Feed / 5-min / 30-min / Day. Tap cycles it; the pinch
            // gesture still drives the same ladder.
            PillTool.multiToggle(spec: .streamZoom,
                                 multiIndex: { model.zoom.rawValue },
                                 activate: { model.cycleZoom() }),
            // DOWNLOAD — an action that crosses the on-device decrypt boundary; arm-confirm gated (item 1).
            // Disabled until a photo is selected. Its confirm cue names what it does.
            PillTool(id: "stream-download", glyph: "square.and.arrow.down", label: "Download", kind: .action,
                     requiresConfirm: true,
                     isEnabled: { selected != nil },
                     confirmCuePrefix: "Tap again to download this photo",
                     confirmCueCount: { 0 },
                     activate: { if let p = model.selectedEntry() { model.download(p.id) } }),
            // RETRACT — outbound-only (item 1): you can only pull back your OWN publishes. Disabled (so it can't
            // arm) whenever the selection is not an outbound photo, matching today's enablement. Arm-confirm gated.
            PillTool(id: "stream-retract", glyph: "arrow.uturn.backward", label: "Retract", kind: .action,
                     requiresConfirm: true,
                     isEnabled: { model.selectedEntry()?.side == .outbound },
                     confirmCuePrefix: "Tap again to retract your photo",
                     confirmCueCount: { 0 },
                     activate: { if let p = model.selectedEntry() { model.retract(p.id) } }),
        ]
    }

    // MARK: The "all caught up" honesty strip (moved off the dead header, item 3)

    private var caughtUpStrip: some View {
        HStack {
            Text("All caught up here — \(model.hiddenUnseenCount) more under hidden Clicks")
                .font(StreamingTheme.Fonts.caption(10)).foregroundStyle(StreamingTheme.Palette.inkFaint)
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(StreamingTheme.Palette.panel
            .overlay(Rectangle().fill(StreamingTheme.Palette.hairline2).frame(height: 1), alignment: .bottom))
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
            BigPhotoRow(entry: p, model: model)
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
    @ObservedObject var model: StreamViewModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if let img = model.decryptedImage(entry.id) {
                    // REAL decrypted photo (PROTOCOL.md §11.3) — rendered once Download decrypted it on device.
                    Image(uiImage: img).resizable().scaledToFill()
                } else if model.bytesEncrypted {
                    EncryptedScenePlaceholder(big: true)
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
                    EncryptedScenePlaceholder(big: false)
                } else {
                    ScenePlaceholder(seed: p.renderSeed, faceCount: p.faceCount, big: false)
                }
            }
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
