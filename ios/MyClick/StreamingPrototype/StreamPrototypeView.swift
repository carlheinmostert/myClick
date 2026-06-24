#if DEBUG
import SwiftUI

/// THROWAWAY PROTOTYPE — the STREAM (receive) surface.
///
/// A vertical scrolling feed of mock photos, newest at top, scroll down = older. A LEFT-EDGE timeline spine
/// rendered as a COVERAGE HEATMAP (bright = unseen, dim = seen — brightness, not colour) projects each
/// photo's own seen-state and updates as photos scroll into view; a draggable scrubber jumps across time.
/// PINCH zooms out through a time-bucket ladder (feed -> ~5-min -> ~30-min -> day) and pinch-in to a single
/// photo. The on-screen Action toolbar (a floating draggable pill with a grip) offers Download + Retract
/// (Retract only on the Outbound side); two-tap arm-confirm. New arrivals appear at the top WITHOUT moving
/// the scroll position.
struct StreamPrototypeView: View {
    @StateObject private var model = StreamModel()
    let onBack: () -> Void

    /// The scroll offset of the feed, mirrored so the heatmap spine + scrubber can reflect the viewport.
    @State private var scrollFraction: CGFloat = 0      // 0 = top (newest), 1 = bottom (oldest)
    /// Live pinch magnification accumulator for the zoom ladder.
    @State private var pinchAccum: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                ProtoColor.bg.ignoresSafeArea()

                VStack(spacing: 0) {
                    header
                    HStack(spacing: 0) {
                        TimelineSpine(model: model, scrollFraction: $scrollFraction)
                            .frame(width: 46)
                        feed
                    }
                }

                // Floating Action toolbar (the FloatingToolPill analogue): free-float, draggable by its grip.
                ActionToolbar(model: model, screenSize: geo.size)

                // Status line.
                if let status = model.status {
                    VStack {
                        Spacer()
                        Text(.init(status))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ProtoColor.ink)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Capsule().fill(Color.black.opacity(0.78)))
                            .padding(.bottom, 72)
                            .accessibilityIdentifier("proto-stream-status")
                    }
                    .transition(.opacity).allowsHitTesting(false)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: model.status)
            // Pinch anywhere on the feed body changes the zoom level (the time-bucket ladder).
            .gesture(
                MagnificationGesture()
                    .onChanged { value in pinchAccum = value }
                    .onEnded { value in
                        if value > 1.25 { stepZoom(inward: true) }       // pinch-IN = zoom in (toward feed/loupe)
                        else if value < 0.8 { stepZoom(inward: false) }  // pinch-OUT = zoom out (wider buckets)
                        pinchAccum = 1
                    }
            )
        }
    }

    private func stepZoom(inward: Bool) {
        let next = model.zoom.rawValue + (inward ? -1 : 1)
        guard let z = StreamZoom(rawValue: max(0, min(3, next))), z != model.zoom else { return }
        withAnimation(.easeInOut(duration: 0.22)) { model.zoom = z }
        model.flash(z == .feed ? "Feed — the actual photos" : "Zoomed out · grouped by \(z.name)")
        Haptics.tap()
    }

    // MARK: header (title + direction toggle + filter pills)

    private var header: some View {
        VStack(spacing: 9) {
            HStack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ProtoColor.inkDim)
                }
                .accessibilityIdentifier("proto-stream-back")
                Text("Stream").font(.system(size: 15, weight: .semibold)).foregroundStyle(ProtoColor.ink)
                Spacer()
                directionToggle
                Spacer().frame(width: 8)
                Button(action: { model.newArrival() }) {
                    Image(systemName: "plus.circle").font(.system(size: 16))
                        .foregroundStyle(ProtoColor.inkDim)
                }
                .accessibilityIdentifier("proto-stream-newarrival")
                Button(action: { withAnimation { model.reset(); scrollFraction = 0 } }) {
                    Text("Reset").font(.system(size: 12)).foregroundStyle(ProtoColor.inkFaint)
                }
            }
            pillRow
            zoomReadout
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 9)
        .background(ProtoColor.panel.overlay(Rectangle().fill(ProtoColor.hairline2).frame(height: 1), alignment: .bottom))
    }

    private var directionToggle: some View {
        HStack(spacing: 2) {
            seg("↓ Inbound", on: model.dir == .inbound) { model.dir = .inbound; model.selectedID = nil }
            seg("↑ Outbound", on: model.dir == .outbound) { model.dir = .outbound; model.selectedID = nil }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.5))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(ProtoColor.hairline2, lineWidth: 1)))
    }

    private func seg(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { withAnimation(.easeInOut(duration: 0.12)) { action() } }) {
            Text(text).font(.system(size: 11, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? ProtoColor.ink : ProtoColor.inkFaint)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7).fill(on ? ProtoColor.panel2 : .clear)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(on ? ProtoColor.lit : .clear, lineWidth: 1)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("proto-dir-\(text.contains("In") ? "in" : "out")")
    }

    private var pillRow: some View {
        HStack(spacing: 6) {
            ForEach(model.clicks, id: \.self) { c in
                let on = !model.hidden.contains(c)
                Button(action: { withAnimation { model.toggleHidden(c) } }) {
                    HStack(spacing: 5) {
                        Circle().fill(on ? Color.white : ProtoColor.inkFaint).frame(width: 6, height: 6)
                        Text(c).font(.system(size: 11))
                    }
                    .foregroundStyle(on ? ProtoColor.ink : ProtoColor.inkFaint)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().strokeBorder(on ? ProtoColor.lit : ProtoColor.hairline, lineWidth: 1))
                    .opacity(on ? 1 : 0.55)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    private var zoomReadout: some View {
        HStack(spacing: 6) {
            ForEach(StreamZoom.allCases, id: \.self) { z in
                let on = model.zoom == z
                Text(z.name)
                    .font(.system(size: 10, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? ProtoColor.ink : ProtoColor.inkFaint)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(on ? ProtoColor.panel2 : .clear)
                        .overlay(Capsule().strokeBorder(on ? ProtoColor.lit : ProtoColor.hairline2, lineWidth: 1)))
                    .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { model.zoom = z } }
            }
            Spacer()
            Text("pinch to zoom").font(.system(size: 9.5)).foregroundStyle(ProtoColor.inkFaint)
        }
    }

    // MARK: the feed (scroll position reported up so the spine tracks it)

    private var feed: some View {
        ScrollViewReader { _ in
            ScrollView(.vertical, showsIndicators: false) {
                ScrollOffsetReader()
                    .frame(height: 0)
                LazyVStack(alignment: .leading, spacing: 12) {
                    switch model.zoom {
                    case .feed:
                        feedLevel
                    default:
                        clusteredLevels
                    }
                    Color.clear.frame(height: 80) // room for the floating bar
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .background(
                    GeometryReader { inner in
                        Color.clear.preference(key: ContentHeightKey.self, value: inner.size.height)
                    }
                )
            }
            .coordinateSpace(name: "streamFeed")
            .onPreferenceChange(ScrollOffsetKey.self) { off in
                updateScrollFraction(off)
            }
        }
    }

    @ViewBuilder private var feedLevel: some View {
        let items = model.visible
        let withDividers = dividerIndices(items)
        ForEach(Array(items.enumerated()), id: \.element.id) { (i, p) in
            if withDividers.contains(i) {
                Text(StreamModel.dayOf(p.t))
                    .font(.system(size: 11, weight: .semibold)).tracking(0.5)
                    .foregroundStyle(ProtoColor.inkFaint)
                    .padding(.vertical, 2)
            }
            BigPhotoRow(photo: p, model: model)
        }
    }

    /// Indices that should be preceded by a day divider.
    private func dividerIndices(_ items: [StreamPhoto]) -> Set<Int> {
        var set = Set<Int>()
        var lastDay: String?
        for (i, p) in items.enumerated() {
            let d = StreamModel.dayOf(p.t)
            if d != lastDay { set.insert(i); lastDay = d }
        }
        return set
    }

    @ViewBuilder private var clusteredLevels: some View {
        let items = model.visible
        let size = model.zoom.bucketMinutes
        let groups = Dictionary(grouping: items) { $0.t / size }
        let keys = groups.keys.sorted(by: >)
        ForEach(keys, id: \.self) { k in
            let arr = (groups[k] ?? []).sorted { $0.t < $1.t } // earliest left
            ClusterRow(photos: arr, zoom: model.zoom, model: model) {
                stepZoom(inward: true)
            }
        }
    }

    private func updateScrollFraction(_ rawOffset: CGFloat) {
        // rawOffset is negative as you scroll down. Map to 0..1 over the content height.
        // We don't have exact content height here without a preference; the spine reads scrollFraction
        // and the BigPhotoRow marks seen on appear, so an approximate fraction is fine for the prototype feel.
        let f = max(0, min(1, -rawOffset / 1400))
        if abs(f - scrollFraction) > 0.002 { scrollFraction = f }
    }
}

// MARK: - Scroll offset plumbing

private struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
private struct ContentHeightKey: PreferenceKey {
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

// MARK: - The big feed photo

private struct BigPhotoRow: View {
    let photo: StreamPhoto
    @ObservedObject var model: StreamModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            ProtoScene(seed: photo.id, faceCount: photo.faceCount, big: true)
                .frame(maxWidth: .infinity)
                .aspectRatio(4.0/3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(photo.id == model.selectedID ? ProtoColor.lit : ProtoColor.hairline2,
                                  lineWidth: photo.id == model.selectedID ? 2 : 1))

            // Unseen dot (bright = not yet seen).
            if !photo.seen {
                Circle().fill(Color.white)
                    .frame(width: 8, height: 8)
                    .shadow(color: .white.opacity(0.7), radius: 4)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            // YOURS tag for outbound.
            if photo.dir == .outbound {
                Text("YOURS").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(ProtoColor.lit))
                    .padding(8)
            }

            // Meta strip.
            VStack {
                Spacer()
                HStack {
                    Text(photo.click).font(.system(size: 10))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.black.opacity(0.4))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1)))
                    Spacer()
                    Text("\(StreamModel.fmt(photo.t)) · \(StreamModel.dayOf(photo.t))").font(.system(size: 10))
                }
                .foregroundStyle(Color.white.opacity(0.9))
                .padding(7)
                .background(LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .bottom, endPoint: .top))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedID = photo.id
            model.markSeen(photo.id)         // opening selects + marks seen
            model.flash("Selected \(photo.click) · \(StreamModel.fmt(photo.t))")
            Haptics.tap()
        }
        .onAppear {
            // Approximate the "seen on dwell" rule: mark seen shortly after a row appears in the viewport.
            let id = photo.id
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                model.markSeen(id)
            }
        }
        .accessibilityIdentifier("proto-stream-photo-\(photo.id)")
    }
}

// MARK: - A zoomed-out cluster row

private struct ClusterRow: View {
    let photos: [StreamPhoto]
    let zoom: StreamZoom
    @ObservedObject var model: StreamModel
    let onOverflow: () -> Void

    private var cap: Int { zoom == .fiveMin ? 5 : zoom == .thirtyMin ? 6 : 8 }
    private var thumb: CGFloat { zoom == .fiveMin ? 104 : zoom == .thirtyMin ? 58 : 34 }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(ProtoColor.inkDim)
                Spacer()
                Text("\(photos.count) photo\(photos.count == 1 ? "" : "s")")
                    .font(.system(size: 10.5)).foregroundStyle(ProtoColor.inkFaint)
            }
            .padding(.horizontal, 2)
            HStack(spacing: 5) {
                ForEach(photos.prefix(cap)) { p in
                    clusterThumb(p)
                }
                if photos.count > cap {
                    Button(action: onOverflow) {
                        Text("+\(photos.count - cap)")
                            .font(.system(size: 12)).foregroundStyle(ProtoColor.inkDim)
                            .frame(width: thumb, height: thumb)
                            .background(RoundedRectangle(cornerRadius: 11)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                                .foregroundStyle(ProtoColor.hairline))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func clusterThumb(_ p: StreamPhoto) -> some View {
        ZStack(alignment: .topTrailing) {
            ProtoScene(seed: p.id, faceCount: p.faceCount, big: false)
                .frame(width: thumb, height: thumb)
                .clipShape(RoundedRectangle(cornerRadius: zoom == .day ? 7 : 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: zoom == .day ? 7 : 11, style: .continuous)
                    .strokeBorder(p.id == model.selectedID ? ProtoColor.lit : ProtoColor.hairline2,
                                  lineWidth: p.id == model.selectedID ? 2 : 1))
            if !p.seen {
                Circle().fill(Color.white).frame(width: 5, height: 5)
                    .shadow(color: .white.opacity(0.7), radius: 3).padding(3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selectedID = p.id; model.markSeen(p.id); Haptics.tap() }
    }

    private var label: String {
        if zoom == .day { return StreamModel.dayOf(photos.first?.t ?? 0) }
        guard let first = photos.first, let last = photos.last else { return "" }
        if photos.count > 1 { return "\(StreamModel.fmt(first.t))–\(StreamModel.fmt(last.t))" }
        return StreamModel.fmt(first.t)
    }
}

// MARK: - The left-edge timeline spine (coverage heatmap + scrubber)

private struct TimelineSpine: View {
    @ObservedObject var model: StreamModel
    @Binding var scrollFraction: CGFloat
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let H = geo.size.height
            let items = model.visible
            ZStack(alignment: .top) {
                ProtoColor.panel.opacity(0.4)
                    .overlay(Rectangle().fill(ProtoColor.hairline2).frame(width: 1), alignment: .trailing)

                // One band per photo, tiled top->bottom (newest top). Bright = unseen, dim = seen.
                if !items.isEmpty {
                    let segH = max(3, (H - 16) / CGFloat(items.count))
                    ForEach(Array(items.enumerated()), id: \.element.id) { (i, p) in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(spineColor(p))
                            .frame(width: 8, height: segH - 1)
                            .shadow(color: !p.seen && model.dir == .inbound ? .white.opacity(0.5) : .clear, radius: 4)
                            .offset(x: 0, y: 8 + CGFloat(i) * segH)
                            .frame(maxWidth: .infinity)
                    }
                    // Day tick + label at the first photo of each day.
                    dayTicks(items: items, H: H)
                }

                // The draggable scrubber handle = current viewport.
                let handleH: CGFloat = 38
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.white.opacity(dragging ? 0.18 : 0.10))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(ProtoColor.lit, lineWidth: 1))
                    .overlay(
                        VStack(spacing: 2) {
                            ForEach(0..<2, id: \.self) { _ in
                                Capsule().fill(ProtoColor.inkFaint).frame(width: 12, height: 2)
                            }
                        }
                    )
                    .frame(width: 42, height: handleH)
                    .shadow(color: .white.opacity(0.12), radius: 8)
                    .offset(y: 8 + scrollFraction * (H - 16 - handleH))
                    .gesture(
                        DragGesture()
                            .onChanged { v in
                                dragging = true
                                let y = v.location.y - 8 - handleH / 2
                                scrollFraction = max(0, min(1, y / (H - 16 - handleH)))
                            }
                            .onEnded { _ in dragging = false }
                    )
                    .accessibilityIdentifier("proto-spine-scrubber")
            }
        }
    }

    private func spineColor(_ p: StreamPhoto) -> Color {
        if model.dir == .outbound {
            // Outbound: bright = soonest to expire (newest publishes are furthest out -> dim;
            // for the prototype we just read recency as a stand-in).
            return Color.white.opacity(0.18)
        }
        return p.seen ? Color.white.opacity(0.15) : Color.white.opacity(0.95)
    }

    @ViewBuilder private func dayTicks(items: [StreamPhoto], H: CGFloat) -> some View {
        let segH = max(3, (H - 16) / CGFloat(items.count))
        var lastDay: String? = nil
        ForEach(Array(items.enumerated()), id: \.element.id) { (i, p) in
            let d = StreamModel.dayOf(p.t)
            if d != lastDay {
                let _ = (lastDay = d)
                Text(d == "Today" ? "T" : "Y")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(ProtoColor.ink)
                    .shadow(color: .black, radius: 3)
                    .offset(x: 16, y: 8 + CGFloat(i) * segH - 4)
            }
        }
    }
}

// MARK: - The floating Action toolbar (FloatingToolPill analogue)

private struct ActionToolbar: View {
    @ObservedObject var model: StreamModel
    let screenSize: CGSize

    @State private var pos: CGPoint = .zero
    @State private var placed = false
    /// Two-tap arm-confirm state: which action is armed (waiting for the confirming tap).
    @State private var armed: String?
    @State private var armTask: Task<Void, Never>?

    var body: some View {
        let p = model.selectedPhoto()
        HStack(spacing: 2) {
            // Context (selected photo).
            Text(p.map { "\($0.click) · \(StreamModel.fmt($0.t))" } ?? "select a photo")
                .font(.system(size: 10.5))
                .foregroundStyle(p == nil ? ProtoColor.inkFaint : ProtoColor.inkDim)
                .italic(p == nil)
                .lineLimit(1)
                .frame(maxWidth: 120)
                .padding(.leading, 10)

            Rectangle().fill(ProtoColor.hairline2).frame(width: 1, height: 30).padding(.horizontal, 4)

            actionButton(key: "dl", label: "Download", systemImage: "square.and.arrow.down",
                         enabled: p != nil) { commitDownload(p) }
            actionButton(key: "rt", label: "Retract", systemImage: "arrow.uturn.backward",
                         enabled: p?.dir == .outbound) { commitRetract(p) }

            // Grip (drag to free-float).
            VStack(spacing: 3) {
                ForEach(0..<2, id: \.self) { _ in Capsule().fill(ProtoColor.inkFaint).frame(width: 13, height: 2) }
            }
            .padding(.horizontal, 9)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { v in
                        placed = true
                        pos = CGPoint(
                            x: min(max(v.location.x, 90), screenSize.width - 90),
                            y: min(max(v.location.y, 120), screenSize.height - 40)
                        )
                    }
            )
            .accessibilityIdentifier("proto-toolbar-grip")
        }
        .padding(.vertical, 5).padding(.trailing, 4)
        .background(
            Capsule().fill(Color(red: 0x14/255, green: 0x17/255, blue: 0x1b/255).opacity(0.97))
                .overlay(Capsule().strokeBorder(ProtoColor.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.55), radius: 16, y: 8)
        )
        .position(placed ? pos : CGPoint(x: screenSize.width / 2, y: screenSize.height - 40))
        .accessibilityIdentifier("proto-action-toolbar")
        .onChange(of: model.selectedID) { _, _ in clearArm() }
    }

    private func actionButton(key: String, label: String, systemImage: String, enabled: Bool, commit: @escaping () -> Void) -> some View {
        let isArmed = armed == key
        return Button(action: {
            guard enabled else {
                if key == "rt" { model.flash("Retract is outbound-only") }
                return
            }
            if isArmed { commit(); clearArm() }
            else { arm(key) }
        }) {
            VStack(spacing: 2) {
                Image(systemName: systemImage).font(.system(size: 17))
                Text(isArmed ? "confirm?" : label)
                    .font(.system(size: 9))
                    .foregroundStyle(isArmed ? ProtoColor.lit : ProtoColor.inkDim)
            }
            .foregroundStyle(ProtoColor.ink)
            .frame(minWidth: 54)
            .padding(.vertical, 7).padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 18)
                .fill(isArmed ? Color.white.opacity(0.08) : .clear)
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(isArmed ? ProtoColor.lit : .clear, lineWidth: 1)))
            .opacity(enabled ? 1 : 0.3)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("proto-action-\(key)")
    }

    private func arm(_ key: String) {
        armed = key
        Haptics.tap()
        armTask?.cancel()
        armTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            clearArm()
        }
    }
    private func clearArm() { armed = nil; armTask?.cancel() }

    private func commitDownload(_ p: StreamPhoto?) { model.download() }
    private func commitRetract(_ p: StreamPhoto?) { model.retract() }
}
#endif
