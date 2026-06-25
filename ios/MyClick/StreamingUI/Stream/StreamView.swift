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
    @StateObject private var model: StreamViewModel
    let onBack: () -> Void

    @State private var scrollFraction: CGFloat = 0

    init(api: StreamRelayApiClient, readState: ReadStateStore, onBack: @escaping () -> Void) {
        _model = StateObject(wrappedValue: StreamViewModel(api: api, readState: readState))
        self.onBack = onBack
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                StreamingTheme.Palette.bg.ignoresSafeArea()

                VStack(spacing: 0) {
                    header
                    HStack(spacing: 0) {
                        TimelineSpine(model: model, scrollFraction: $scrollFraction)
                            .frame(width: StreamingTheme.Metrics.spineWidth)
                        feed
                    }
                }

                StreamActionToolbar(model: model, screenSize: geo.size)

                if let status = model.status {
                    StatusBanner(text: status, bottomInset: 72, accessibilityID: "stream-status")
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: model.status)
            .gesture(
                MagnificationGesture()
                    .onEnded { value in
                        if value > 1.25 { model.stepZoom(inward: true) }
                        else if value < 0.8 { model.stepZoom(inward: false) }
                    }
            )
            .task { await model.load() }
        }
    }

    // MARK: Header (title + direction toggle + filter pills + zoom readout)

    private var header: some View {
        VStack(spacing: 9) {
            HStack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(StreamingTheme.Palette.inkDim)
                }
                .accessibilityIdentifier("stream-back")
                Text("Stream").font(StreamingTheme.Fonts.title()).foregroundStyle(StreamingTheme.Palette.ink)
                Spacer()
                directionToggle
                if model.supportsArrivalSimulation {
                    Spacer().frame(width: 8)
                    Button(action: { model.injectArrival() }) {
                        Image(systemName: "plus.circle").font(.system(size: 16))
                            .foregroundStyle(StreamingTheme.Palette.inkDim)
                    }
                    .accessibilityIdentifier("stream-newarrival")
                }
            }
            pillRow
            zoomReadout
            if model.unseenVisibleCount == 0 && model.hiddenUnseenCount > 0 {
                HStack {
                    Text("All caught up here — \(model.hiddenUnseenCount) more under hidden Clicks")
                        .font(StreamingTheme.Fonts.caption(10)).foregroundStyle(StreamingTheme.Palette.inkFaint)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 9)
        .background(StreamingTheme.Palette.panel
            .overlay(Rectangle().fill(StreamingTheme.Palette.hairline2).frame(height: 1), alignment: .bottom))
    }

    private var directionToggle: some View {
        HStack(spacing: 2) {
            seg("↓ Inbound", on: model.side == .inbound) { model.side = .inbound; model.selectedID = nil }
            seg("↑ Outbound", on: model.side == .outbound) { model.side = .outbound; model.selectedID = nil }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.pillCorner).fill(Color.black.opacity(0.5))
            .overlay(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.pillCorner).strokeBorder(StreamingTheme.Palette.hairline2, lineWidth: 1)))
    }

    private func seg(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { withAnimation(.easeInOut(duration: 0.12)) { action() } }) {
            Text(text).font(.system(size: 11, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? StreamingTheme.Palette.ink : StreamingTheme.Palette.inkFaint)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7).fill(on ? StreamingTheme.Palette.panel2 : .clear)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(on ? StreamingTheme.Palette.lit : .clear, lineWidth: 1)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-dir-\(text.contains("In") ? "in" : "out")")
    }

    private var pillRow: some View {
        HStack(spacing: 6) {
            ForEach(model.clicks) { c in
                FilterPill(title: c.name, on: !model.isHidden(c.id)) {
                    withAnimation { model.toggleHidden(c.id) }
                }
            }
            Spacer()
        }
    }

    private var zoomReadout: some View {
        HStack(spacing: 6) {
            ForEach(StreamZoom.allCases, id: \.self) { z in
                let on = model.zoom == z
                Text(z.label)
                    .font(.system(size: 10, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? StreamingTheme.Palette.ink : StreamingTheme.Palette.inkFaint)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(on ? StreamingTheme.Palette.panel2 : .clear)
                        .overlay(Capsule().strokeBorder(on ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2, lineWidth: 1)))
                    .onTapGesture { model.setZoom(z) }
                    .accessibilityIdentifier("stream-zoom-\(z.label)")
            }
            Spacer()
            Text("pinch to zoom").font(.system(size: 9.5)).foregroundStyle(StreamingTheme.Palette.inkFaint)
        }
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
