import SwiftUI

// MARK: - PublishBandRack — the §13 destination BANDS along the bottom of the REAL Light Table
//
// Replaces the old keep/develop drying line (`DryingLine`). Horizontal bands run along the bottom, one per
// the CURRENT photo's contributing Clicks (the ADR-0014 provenance set on `LightTableFrame`) + a My Photos
// band. Arming lives on the bands (tap to arm/disarm); the downward Publish FLICK lives on the photo above
// (the host wires it to `LightTablePublishModel.flickPublish`). Each band doubles as a flowing river — a
// just-published glyph drifts downstream across it and off the edge; catching a still-drifting glyph back
// onto the table is the FAST Retract.
//
// FEEL IS DEVICE-ONLY-TRUTH (held). The drift pacing, the glyph-catch threshold, the rejection pulse, and the
// band material are all FIRST-PASS — Carl tunes them on real glass. This file wires the STRUCTURE; it does not
// claim the feel is done.
//
// GREY-TEXT STANDARD. This rack is chrome on the frosted Light Table surface, so its labels are `.secondary`
// (grey on frosted Material), not white — matching the grey-text-on-transparent standard. Monochrome only;
// the one sanctioned colour (Shred red) is NOT used here (publish/retract are not destructive).

struct PublishBandRack: View {
    @ObservedObject var model: LightTablePublishModel
    /// The frame the rack is armed for (the centred negative / loupe photo). nil → nothing on the table.
    let frame: LightTableFrame?
    /// Resolves a frame id to a small thumbnail for the flowing glyph (the real obscured pixels). The host
    /// passes the session's thumbnail for the frame; a nil return falls back to a neutral placeholder.
    let thumbnail: (UUID) -> CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel("STREAMS", trailing: "tap to arm · flick photo down to publish")
                .padding(.horizontal, 2)

            // One shared clock drives every band's flow.
            TimelineView(.animation) { timeline in
                let now = timeline.date
                VStack(spacing: 7) {
                    ForEach(model.validBands(for: frame)) { band in
                        PublishBand(
                            band: band,
                            armed: model.isArmed(band.id),
                            pulsing: model.tiedTopBands.contains(band.id),
                            pulseTick: model.rejectionPulse,
                            glyphs: model.flowing[band.id] ?? [],
                            coverage: coverageText(band),
                            now: now,
                            thumbnail: thumbnail,
                            onArmToggle: {
                                withAnimation(.easeInOut(duration: 0.12)) { model.toggleArm(band.id, for: frame) }
                            },
                            onCatch: { glyph in
                                withAnimation { model.retractFlowing(glyph, from: band.id) }
                            }
                        )
                    }
                    .onChange(of: now) { _, t in model.reapFlowed(at: t) }
                }
            }

            if model.isZeroClick(frame) {
                // Fail-closed: a solo / Normal-Mode shot is un-publishable to a Click by construction.
                HStack {
                    Text("No Click to publish into")
                        .font(StreamingTheme.Fonts.caption(12)).italic()
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12).frame(height: 44)
                .background(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.bandCorner, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(StreamingTheme.Palette.hairline))
                .accessibilityIdentifier("lt-publish-band-noclick")
            }
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
        .overlay(Rectangle().fill(StreamingTheme.Palette.hairline).frame(height: 1), alignment: .top)
    }

    /// The band's coverage sub-label — for a Click, how many of this photo's people would stay clear in it.
    private func coverageText(_ band: LightTablePublishBand) -> String {
        if band.isMyPhotos { return "save to Photos" }
        guard let frame else { return "" }
        let c = model.coverage(of: frame, in: band.id)
        return c == 1 ? "1 person clear" : "\(c) people clear"
    }
}

// MARK: - PublishBand — one band (a Click's flowing river, or My Photos)

private struct PublishBand: View {
    let band: LightTablePublishBand
    let armed: Bool
    let pulsing: Bool
    let pulseTick: Int
    let glyphs: [LightTableFlowingGlyph]
    let coverage: String
    let now: Date
    let thumbnail: (UUID) -> CGImage?
    let onArmToggle: () -> Void
    let onCatch: (LightTableFlowingGlyph) -> Void

    @State private var pulse: CGFloat = 1

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(band.name)
                    .font(.system(size: 12, weight: .semibold))
                    // On the frosted rack: grey when idle, brighter (still on-Material) when armed.
                    .foregroundStyle(armed ? .primary : .secondary)
                Text(band.isMyPhotos ? coverage : (glyphs.isEmpty ? coverage : "\(glyphs.count) flowing"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 96, alignment: .leading)

            // The river channel.
            GeometryReader { ch in
                ZStack(alignment: .leading) {
                    if !band.isMyPhotos {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 2)
                    }
                    ForEach(glyphs) { g in
                        let p = g.progress(at: now)
                        let span = max(0, ch.size.width - StreamingTheme.Metrics.glyph)
                        RiverGlyph(image: thumbnail(g.frameID), onCatch: { onCatch(g) })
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
                .fill(armed ? StreamingTheme.Palette.panel2.opacity(0.6) : StreamingTheme.Palette.panel.opacity(0.4))
                .overlay(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.bandCorner, style: .continuous)
                    .strokeBorder(armed ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2,
                                  lineWidth: armed ? 1.5 : 1))
        )
        .scaleEffect(pulse)
        .contentShape(Rectangle())
        .onTapGesture { onArmToggle() }
        // The tie/zero-armed rejection pulses the tied bands ONCE (§13.2). Device-only feel — first pass.
        .onChange(of: pulseTick) { _, _ in
            guard pulsing else { return }
            withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1.06 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1 }
            }
        }
        .accessibilityIdentifier("lt-publish-band-\(band.name)")
    }
}

// MARK: - RiverGlyph — a drifting published copy (the real obscured thumbnail); draggable back (fast Retract)

private struct RiverGlyph: View {
    let image: CGImage?
    let onCatch: () -> Void
    @State private var grab: CGSize = .zero

    var body: some View {
        glyphImage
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
            .accessibilityIdentifier("lt-publish-glyph")
    }

    @ViewBuilder private var glyphImage: some View {
        if let image {
            Image(decorative: image, scale: 1, orientation: .up)
                .resizable().scaledToFill()
        } else {
            // A neutral placeholder if the thumbnail isn't resolvable (never the raw original).
            StreamingTheme.Palette.panel2
        }
    }
}
