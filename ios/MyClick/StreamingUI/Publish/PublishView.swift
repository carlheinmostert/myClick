import SwiftUI

// MARK: - PublishView — the PUBLISH (Light Table) production surface
//
// One large photo, paged sideways through the captures. Destination BANDS run along the bottom — the
// photo's contributing Clicks + a My Photos band. Arming lives on the bands. ONE downward flick
// Publishes to every armed band. Up-flick = Shred (the one red). Sideways = page. A no-armed flick
// fails loud (bounce + haptic + caption).
//
// THE FLOWING-RIVER BAND: a published glyph enters its band and drifts across + off the edge on a
// timer (position = on-band life left). Grabbing a still-drifting glyph back onto the table is the
// fast Retract.
//
// No business logic here — `PublishViewModel` owns it all. Renders in both portrait and landscape: the
// photo stage takes a fraction of the height and the band rack flows below; a wide layout simply gives
// the photo more width and keeps the bands full-width.

struct PublishView: View {
    @StateObject private var model: PublishViewModel
    let onBack: () -> Void

    @State private var dragOffset: CGSize = .zero
    @State private var bounceX: CGFloat = 0
    /// Which flowing glyph the user is currently catching (drag-back), and its live offset.
    @State private var caughtGlyph: BlobID?

    private let commitDistance: CGFloat = 90

    init(api: StreamRelayApiClient, blastRadius: [ClickID: Int] = [:], onBack: @escaping () -> Void) {
        _model = StateObject(wrappedValue: PublishViewModel(api: api, blastRadius: blastRadius))
        self.onBack = onBack
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack(alignment: .top) {
                StreamingTheme.Palette.bg.ignoresSafeArea()

                VStack(spacing: 0) {
                    header
                    photoStage(geo: geo, landscape: landscape)
                    bandRack
                }

                if dragOffset.height < -30 {
                    shredHint.transition(.opacity)
                }

                if let status = model.status {
                    StatusBanner(text: status, bottomInset: 8, accessibilityID: "publish-status")
                        .transition(.opacity)
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: model.status)
            .animation(.easeInOut(duration: 0.15), value: dragOffset)
            .task { await model.load() }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Button(action: onBack) {
                Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(StreamingTheme.Palette.inkDim)
            }
            .accessibilityIdentifier("publish-back")
            Text("Light Table").font(StreamingTheme.Fonts.title()).foregroundStyle(StreamingTheme.Palette.ink)
            Spacer()
            Text("flick down = publish · up = shred")
                .font(StreamingTheme.Fonts.caption(11)).foregroundStyle(StreamingTheme.Palette.inkFaint)
        }
        .padding(.horizontal, StreamingTheme.Metrics.gutter).padding(.top, 10).padding(.bottom, 8)
        .overlay(Rectangle().fill(StreamingTheme.Palette.hairline2).frame(height: 1), alignment: .bottom)
    }

    // MARK: The one large photo (page sideways, flick down/up)

    private func photoStage(geo: GeometryProxy, landscape: Bool) -> some View {
        ZStack {
            if let cap = model.current, !model.shredded.contains(cap.id) {
                photoCard(cap)
                    .offset(x: dragOffset.width + bounceX, y: max(dragOffset.height, -120))
                    .gesture(photoDrag)
                    .accessibilityIdentifier("publish-photo")
            } else {
                Text("Nothing on the table").foregroundStyle(StreamingTheme.Palette.inkFaint)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: geo.size.height * (landscape ? 0.42 : 0.50))
        .padding(.horizontal, landscape ? 60 : 18)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { pagerDots }
    }

    private func photoCard(_ cap: StreamCapture) -> some View {
        ZStack(alignment: .bottomLeading) {
            ScenePlaceholder(seed: cap.renderSeed, faceCount: cap.faceCount, big: true)
                .clipShape(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.cardCorner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.cardCorner, style: .continuous)
                    .strokeBorder(StreamingTheme.Palette.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 18, y: 10)

            HStack(spacing: 6) {
                if cap.contributingClickIDs.isEmpty {
                    Text("solo · no Click").font(StreamingTheme.Fonts.caption(11))
                        .foregroundStyle(StreamingTheme.Palette.inkDim)
                } else {
                    ForEach(cap.contributingClickIDs, id: \.self) { id in
                        Text(model.name(id))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(StreamingTheme.Palette.ink)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Color.black.opacity(0.4)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                    }
                }
            }
            .padding(12)
        }
    }

    private var pagerDots: some View {
        HStack(spacing: 6) {
            ForEach(Array(model.captures.enumerated()), id: \.element.id) { (i, cap) in
                Circle()
                    .fill(i == model.index ? StreamingTheme.Palette.lit : StreamingTheme.Palette.inkFaint.opacity(0.5))
                    .frame(width: i == model.index ? 7 : 5, height: i == model.index ? 7 : 5)
                    .opacity(model.shredded.contains(cap.id) ? 0.25 : 1)
            }
        }
        .padding(.bottom, 2)
    }

    private var photoDrag: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { v in dragOffset = v.translation }
            .onEnded { v in
                let dx = v.translation.width, dy = v.translation.height
                if dy < -commitDistance && abs(dy) > abs(dx) {
                    withAnimation { model.shredCurrent() }
                } else if dy > commitDistance && abs(dy) > abs(dx) {
                    let ok = model.flickPublish()
                    if !ok { bounce() }
                } else if abs(dx) > 60 && abs(dx) > abs(dy) {
                    model.page(by: dx < 0 ? 1 : -1)
                }
                dragOffset = .zero
            }
    }

    private func bounce() {
        withAnimation(.interpolatingSpring(stiffness: 600, damping: 8)) { bounceX = 14 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.interpolatingSpring(stiffness: 600, damping: 8)) { bounceX = 0 }
        }
    }

    private var shredHint: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up")
            Text("release to Shred")
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(StreamingTheme.Palette.shred)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
        .background(
            LinearGradient(colors: [StreamingTheme.Palette.shred.opacity(0.16), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 90).allowsHitTesting(false), alignment: .top)
        .allowsHitTesting(false)
    }

    // MARK: The destination bands

    private var bandRack: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel("STREAMS", trailing: "tap to arm · flick photo to send")
                .padding(.horizontal, 2)

            // A single shared clock drives every band's flow.
            TimelineView(.animation) { timeline in
                let now = timeline.date
                VStack(spacing: 7) {
                    ForEach(model.validBands) { band in
                        FlowingBand(
                            band: band,
                            isMyPhotos: model.isMyPhotos(band.id),
                            armed: model.isArmed(band.id),
                            glyphs: model.flowing[band.id] ?? [],
                            now: now,
                            onArmToggle: { withAnimation(.easeInOut(duration: 0.12)) { model.toggleArm(band.id) } },
                            onCatch: { glyph in withAnimation { model.retractFlowing(glyph, from: band.id) } }
                        )
                    }
                    .onChange(of: now) { _, t in model.reapFlowed(at: t) }
                }
            }

            if model.currentIsZeroClick {
                HStack {
                    Text("No Click to publish into").font(StreamingTheme.Fonts.caption(12)).italic()
                        .foregroundStyle(StreamingTheme.Palette.inkFaint)
                    Spacer()
                }
                .padding(.horizontal, 12).frame(height: 44)
                .background(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.bandCorner, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(StreamingTheme.Palette.hairline))
                .accessibilityIdentifier("publish-band-noclick")
            }
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.25)
            .overlay(Rectangle().fill(StreamingTheme.Palette.hairline).frame(height: 1), alignment: .top))
    }
}

// MARK: - FlowingBand — one Click's flowing-river band (a reusable design-system view)

/// A horizontal river: a published glyph enters at the upstream (leading) end and drifts to the
/// downstream (trailing) edge over its visible span. Position = on-band life left. A still-drifting
/// glyph is draggable back onto the table (the fast Retract); a tap on the band body arms/disarms it.
private struct FlowingBand: View {
    let band: StreamClick
    let isMyPhotos: Bool
    let armed: Bool
    let glyphs: [FlowingGlyph]
    let now: Date
    let onArmToggle: () -> Void
    let onCatch: (FlowingGlyph) -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(band.name).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(armed ? StreamingTheme.Palette.ink : StreamingTheme.Palette.inkDim)
                Text(isMyPhotos ? "save to Photos" : "\(glyphs.count) flowing")
                    .font(.system(size: 9.5)).foregroundStyle(StreamingTheme.Palette.inkFaint)
            }
            .frame(width: 84, alignment: .leading)

            // The river channel.
            GeometryReader { ch in
                ZStack(alignment: .leading) {
                    // Flow direction hint.
                    if !isMyPhotos {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9)).foregroundStyle(StreamingTheme.Palette.inkFaint.opacity(0.4))
                            .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 2)
                    }
                    ForEach(glyphs) { g in
                        let p = g.progress(at: now)
                        let span = max(0, ch.size.width - StreamingTheme.Metrics.glyph)
                        RiverGlyph(glyph: g, onCatch: { onCatch(g) })
                            .offset(x: CGFloat(p) * span)
                            .opacity(p > 0.92 ? (1 - (p - 0.92) / 0.08) : 1)   // fade as it slips off
                    }
                }
            }
            .frame(height: StreamingTheme.Metrics.glyph)
            .frame(maxWidth: .infinity)

            ArmDot(armed: armed)
        }
        .padding(.horizontal, 10).frame(height: StreamingTheme.Metrics.bandHeight)
        .background(
            RoundedRectangle(cornerRadius: StreamingTheme.Metrics.bandCorner, style: .continuous)
                .fill(armed ? StreamingTheme.Palette.panel2 : StreamingTheme.Palette.panel)
                .overlay(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.bandCorner, style: .continuous)
                    .strokeBorder(armed ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2, lineWidth: armed ? 1.5 : 1))
                .shadow(color: armed ? Color.white.opacity(0.08) : .clear, radius: 10))
        .contentShape(Rectangle())
        .onTapGesture { onArmToggle() }
        .accessibilityIdentifier("publish-band-\(band.name)")
    }
}

// MARK: - RiverGlyph — a drifting published copy; draggable back (the fast Retract)

private struct RiverGlyph: View {
    let glyph: FlowingGlyph
    let onCatch: () -> Void
    @State private var grab: CGSize = .zero

    var body: some View {
        ScenePlaceholder(seed: glyph.renderSeed, faceCount: glyph.faceCount, big: false)
            .frame(width: StreamingTheme.Metrics.glyph, height: StreamingTheme.Metrics.glyph)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(StreamingTheme.Palette.hairline, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                Image(systemName: "arrow.uturn.up")
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                    .padding(2).background(Circle().fill(Color.black.opacity(0.5)))
                    .padding(2)
            }
            .offset(grab)
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { v in grab = v.translation }
                    .onEnded { v in
                        // An upward grab back toward the table = catch it (the fast Retract).
                        if v.translation.height < -24 { onCatch() }
                        grab = .zero
                    }
            )
            .accessibilityIdentifier("publish-glyph-\(glyph.id.uuidString.prefix(4))")
    }
}
