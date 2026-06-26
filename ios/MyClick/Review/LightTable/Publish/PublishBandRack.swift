import SwiftUI

// MARK: - PublishBandRack — the §13 destination BANDS docked along the bottom of the REAL Light Table
//
// Replaces the old keep/develop drying line. Horizontal bands run along the bottom, one per the CURRENT
// photo's contributing Clicks (the ADR-0014 provenance set on `LightTableFrame`) + a My Photos band.
// Arming lives on the bands (tap to arm/disarm — STICKY across photos, INV-1); the downward Publish FLICK
// lives on the photo above (the host wires it to `LightTablePublishModel.flickPublish`). Each band doubles
// as a flowing river — a just-published glyph drifts downstream as it UPLOADS (position = real byte
// progress, INV-4) and departs only on server ack; catching a still-drifting glyph CANCELS the in-flight
// upload (the fast Retract).
//
// FUNCTIONAL COLOUR (INV-2, approved). This rack uses the two sanctioned functional colours on the band
// LABEL only: RED when a band is armed but this photo has zero faces for it (advisory — it still
// publishes), GREEN when a band is an unarmed candidate (this photo has faces for it). Everything else is
// the grey-on-frosted-Material standard. The colour is INSTRUCTIVE, never decorative.
//
// LAYOUT (INV-6). The bands are THIN (so more streams fit) and the rack docks HARD to the bottom of the
// screen. FEEL IS DEVICE-ONLY-TRUTH (held): the drift pacing, the catch threshold, the band material are
// first-pass — Carl tunes them on real glass.

struct PublishBandRack: View {
    @ObservedObject var model: LightTablePublishModel
    /// The frame the rack is armed for (the centred negative / loupe photo). nil → nothing on the table.
    let frame: LightTableFrame?
    /// Resolves a frame id to a small thumbnail for the flowing glyph (the real obscured pixels). The host
    /// passes the session's thumbnail for the frame; a nil return falls back to a neutral placeholder.
    let thumbnail: (UUID) -> CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: PublishMetrics.bandSpacing) {
            SectionLabel("STREAMS", trailing: "tap to arm · flick photo down to publish")
                .padding(.horizontal, 2)

            VStack(spacing: PublishMetrics.bandSpacing) {
                ForEach(model.validBands(for: frame)) { band in
                    PublishBand(
                        band: band,
                        isArmedButEmpty: model.isArmedButEmpty(band, frame: frame),
                        isCandidate: model.isCandidate(band, frame: frame),
                        pulseTick: model.rejectionPulse,
                        glyphs: model.flowing[band.id] ?? [],
                        coverage: coverageCount(band),
                        coverageCaption: coverageCaption(band),
                        thumbnail: thumbnail,
                        onArmToggle: {
                            withAnimation(.easeInOut(duration: 0.12)) { model.toggleArm(band.id, for: frame) }
                        },
                        onCatch: { glyph in
                            withAnimation { model.retractFlowing(glyph, from: band.id) }
                        }
                    )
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
                .padding(.horizontal, 12).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.bandCorner, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(StreamingTheme.Palette.hairline))
                .accessibilityIdentifier("lt-publish-band-noclick")
            }
        }
        .padding(.horizontal, 10).padding(.top, 7).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
        .overlay(Rectangle().fill(StreamingTheme.Palette.hairline).frame(height: 1), alignment: .top)
    }

    /// The band's per-photo recognised-face count (the number inside the coverage chip). 0 for My Photos.
    private func coverageCount(_ band: LightTablePublishBand) -> Int {
        if band.isMyPhotos { return 0 }
        guard let frame else { return 0 }
        return model.coverage(of: frame, in: band.id)
    }

    /// The band's sub-caption: My Photos says "save to Photos"; a Click shows how many flowing, or — when
    /// idle — leaves the count to the chip (no redundant "N people clear" prose; the chip carries it).
    private func coverageCaption(_ band: LightTablePublishBand) -> String {
        if band.isMyPhotos { return "save to Photos" }
        return ""
    }
}

// MARK: - PublishMetrics — the THIN-band layout (INV-6: thinner bands so more streams fit)

private enum PublishMetrics {
    static let bandHeight: CGFloat = 38      // was StreamingTheme.Metrics.bandHeight (58) — much thinner
    static let glyph: CGFloat = 28           // was StreamingTheme.Metrics.glyph (40)
    static let bandSpacing: CGFloat = 5
    static let labelWidth: CGFloat = 92
}

// MARK: - PublishBand — one band (a Click's flowing river, or My Photos)

private struct PublishBand: View {
    let band: LightTablePublishBand
    /// RED state (INV-2): armed but this photo has zero faces for the Click. Advisory — still publishes.
    let isArmedButEmpty: Bool
    /// GREEN state (INV-2): an unarmed candidate (this photo has faces for the Click).
    let isCandidate: Bool
    let pulseTick: Int
    let glyphs: [LightTableFlowingGlyph]
    let coverage: Int
    let coverageCaption: String
    let thumbnail: (UUID) -> CGImage?
    let onArmToggle: () -> Void
    let onCatch: (LightTableFlowingGlyph) -> Void

    @State private var pulse: CGFloat = 1

    /// The Click NAME is ALWAYS monochrome (build 890): the red/green functional signal moved entirely onto
    /// the coverage chip, so the name only rides the neutral armed/idle grey ramp — never alert/go. This
    /// keeps the app monochrome with colour confined to the smallest functional element (the `[# face]` chip).
    private var labelColour: Color {
        band.armed ? Color.primary : Color.secondary
    }

    /// The coverage chip carries the ENTIRE red/green signal now (build 890): RED when armed-but-empty
    /// (advisory — it still publishes), GREEN when an unarmed candidate (this photo has faces for it), else
    /// the neutral grey chip. My Photos has no chip, so this never colours it.
    private var chipColour: Color {
        if isArmedButEmpty { return StreamingTheme.Palette.alert }
        if isCandidate { return StreamingTheme.Palette.go }
        return Color.secondary
    }

    var body: some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(band.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(labelColour)
                        .lineLimit(1)
                    // The per-band coverage chip "[N face]" (INV-7). Build 890: ALWAYS shown for a Click band
                    // (including "[0 face]") so it is a predictable affordance — an absent chip was ambiguous
                    // (zero faces vs not-loaded). Still hidden for My Photos (a save, not a recognition
                    // target). The chip carries the red/green functional signal via `colour`.
                    if !band.isMyPhotos {
                        CoverageChip(count: coverage, colour: chipColour)
                    }
                }
                let sub = glyphs.isEmpty ? coverageCaption : "\(glyphs.count) flowing"
                if !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: PublishMetrics.labelWidth, alignment: .leading)

            // The river channel — glyph horizontal position = real upload progress (INV-4).
            GeometryReader { ch in
                ZStack(alignment: .leading) {
                    if !band.isMyPhotos {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 2)
                    }
                    ForEach(glyphs) { g in
                        let span = max(0, ch.size.width - PublishMetrics.glyph)
                        RiverGlyph(image: thumbnail(g.frameID),
                                   progress: g.progress,
                                   failed: g.phase == .failed,
                                   chasing: g.phase == .chasing,
                                   side: PublishMetrics.glyph,
                                   onCatch: { onCatch(g) })
                            .offset(x: CGFloat(g.progress) * span)
                            // Smoothly interpolate the offset/border between real progress callbacks so the
                            // motion reads as flow, never a stutter. A failed glyph freezes (no animation).
                            .animation(g.phase == .failed ? nil : .linear(duration: 0.18), value: g.progress)
                    }
                }
            }
            .frame(height: PublishMetrics.glyph)
            .frame(maxWidth: .infinity)

            ArmDot(armed: band.armed)
        }
        .padding(.horizontal, 9).frame(height: PublishMetrics.bandHeight)
        .background(
            RoundedRectangle(cornerRadius: StreamingTheme.Metrics.bandCorner, style: .continuous)
                .fill(band.armed ? StreamingTheme.Palette.panel2.opacity(0.6) : StreamingTheme.Palette.panel.opacity(0.4))
                .overlay(RoundedRectangle(cornerRadius: StreamingTheme.Metrics.bandCorner, style: .continuous)
                    .strokeBorder(band.armed ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline2,
                                  lineWidth: band.armed ? 1.5 : 1))
        )
        .scaleEffect(pulse)
        .contentShape(Rectangle())
        .onTapGesture { onArmToggle() }
        // The nothing-armed rejection pulses the bands ONCE. Device-only feel — first pass.
        .onChange(of: pulseTick) { _, _ in
            withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1.05 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1 }
            }
        }
        .accessibilityIdentifier("lt-publish-band-\(band.name)")
    }
}

// MARK: - CoverageChip — "[N <face>]" (INV-7): the count then the app-icon face glyph, inside the brackets

private struct CoverageChip: View {
    let count: Int
    /// Build 890: the chip now carries the band's ENTIRE red/green functional signal — RED (armed-but-empty
    /// advisory), GREEN (unarmed candidate), else neutral secondary. Applied to the count, the face glyph,
    /// AND the border, so the whole chip reads as the one coloured element while the Click name stays grey.
    let colour: Color

    var body: some View {
        HStack(spacing: 2) {
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(colour)
            IconFaceGlyph()
                .frame(width: 11, height: 11)
                .foregroundStyle(colour)
        }
        .padding(.horizontal, 5).padding(.vertical, 1)
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(colour, lineWidth: 1)
        )
        .accessibilityLabel("\(count) recognised")
    }
}

// MARK: - IconFaceGlyph — the fingerprint-face-in-shutter mark, lifted from the app icon
//
// A small reusable SwiftUI shape recreating the app-icon's face (ios/scripts/generate-app-icon.py): a round
// opening with two eyes, a straight vertical nose, and a gentle smile arc. Drawn as a single stroked/filled
// `Shape` in the CURRENT foreground colour so it inherits `.secondary` (grey) on the rack. First cut — Carl
// reviews live; the geometry mirrors the icon's eye/nose/smile fractions (eyes at ±0.30R/-0.20R, etc.).
struct IconFaceGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            let r = s / 2
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ZStack {
                // The round opening (the face outline).
                Circle().stroke(lineWidth: max(0.8, s * 0.07))
                // Eyes — two dots at ±0.30R horizontally, -0.20R vertically (icon fractions).
                Circle().frame(width: s * 0.14, height: s * 0.14)
                    .position(x: c.x - 0.30 * r, y: c.y - 0.20 * r)
                Circle().frame(width: s * 0.14, height: s * 0.14)
                    .position(x: c.x + 0.30 * r, y: c.y - 0.20 * r)
                // Straight vertical nose.
                Capsule()
                    .frame(width: max(0.8, s * 0.06), height: s * 0.22)
                    .position(x: c.x, y: c.y + 0.04 * r)
                // Gentle smile arc.
                SmileArc()
                    .stroke(lineWidth: max(0.8, s * 0.06))
                    .frame(width: s * 0.40, height: s * 0.22)
                    .position(x: c.x, y: c.y + 0.34 * r)
            }
        }
    }

    /// A shallow upward smile (a concave-up arc).
    private struct SmileArc: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                           control: CGPoint(x: rect.midX, y: rect.maxY * 1.4))
            return p
        }
    }
}

// MARK: - RiverGlyph — a drifting published copy whose OWN BORDER traces the upload; draggable back (Retract)
//
// The photo's rounded-rectangle border IS the progress track (Carl: "the border of the photo is the circuit
// that fills up"): the outline draws itself clockwise around the perimeter with the SAME 0...1 upload progress
// as the glyph's horizontal drift, fully closed as the glyph reaches the right edge. There is NO separate
// progress circle. A FAILED upload freezes the partial border + tints the error badge so a stuck glyph reads
// as "stuck", never delivered. An upward grab cancels the in-flight upload (the model decides cancel vs Retract).
//
// CHASE (build 891): once all bytes are sent but the server has NOT yet acked (`chasing`), the full border
// stays drawn AND a brighter short COMET segment laps the perimeter continuously (an indeterminate "still
// confirming" cue), driven by the rack's `TimelineView(.animation)` clock. On a fast link the lap is
// imperceptibly brief; on a slow link it visibly laps — an honest reflection of the slower confirmation. The
// chase is bounded strictly by the in-flight publish task: a server ack departs it, a failure freezes it.
private struct RiverGlyph: View {
    let image: CGImage?
    let progress: Double
    let failed: Bool
    /// Build 891: all bytes sent, AWAITING the server ack — render the looping comet over the full border.
    let chasing: Bool
    let side: CGFloat
    let onCatch: () -> Void
    @State private var grab: CGSize = .zero

    /// The single corner radius for BOTH the glyph clip and the tracing progress border — they must match so
    /// the stroke sits exactly on the photo's own perimeter.
    private static let corner: CGFloat = 6
    /// The chase comet: the fraction of the perimeter the bright highlight spans, and how many full laps it
    /// runs per second. Short + brisk so it reads as a "confirming" pulse, not a second progress track.
    private static let cometLength: Double = 0.22
    private static let cometLapsPerSecond: Double = 0.85

    var body: some View {
        glyphImage
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                .strokeBorder(StreamingTheme.Palette.hairline, lineWidth: 1))
            // The progress border — the photo's OWN rounded-rect outline traces clockwise with the upload's
            // real byte progress (the same 0...1 value that drives the drift), fully closed at completion.
            .overlay(
                RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                    .trim(from: 0, to: max(0.001, progress))
                    .stroke(failed ? StreamingTheme.Palette.alert : StreamingTheme.Palette.lit,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            )
            // The CHASE comet — only while awaiting the ack: a brighter short segment laps the full border.
            .overlay { if chasing { chaseComet } }
            .overlay(alignment: .topTrailing) {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : "arrow.uturn.up")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(failed ? StreamingTheme.Palette.alert : Color.white)
                    .padding(2).background(Circle().fill(Color.black.opacity(0.5)))
                    .padding(1)
            }
            .offset(grab)
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { v in grab = v.translation }
                    .onEnded { v in
                        // An upward grab back toward the table = catch it (cancel upload / fast Retract).
                        if v.translation.height < -22 { onCatch() }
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

    /// The looping chase comet: a brighter short arc of the SAME rounded-rect path that runs around the
    /// perimeter, position = (now * laps) mod 1. Ride the rack's `TimelineView(.animation)` clock so it
    /// loops without a stored timer. `trim` can't wrap past 1, so when the comet straddles the seam we draw
    /// it as two arcs (tail before 1, head from 0). Brighter than the steady border; same accent family.
    @ViewBuilder private var chaseComet: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let head = (t * Self.cometLapsPerSecond).truncatingRemainder(dividingBy: 1)
            let tailEnd = head + Self.cometLength
            ZStack {
                cometArc(from: head, to: min(tailEnd, 1))
                if tailEnd > 1 { cometArc(from: 0, to: tailEnd - 1) }   // wrap across the seam
            }
        }
    }

    /// One bright arc of the glyph's own border path, trimmed `from`...`to`.
    private func cometArc(from: Double, to: Double) -> some View {
        RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
            .trim(from: from, to: to)
            .stroke(StreamingTheme.Palette.litBright,
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
    }
}
