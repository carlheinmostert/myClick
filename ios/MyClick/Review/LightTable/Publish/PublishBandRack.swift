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
// LAYOUT (INV-6, build 893 — OPEN LANES). The bands are now full-bleed horizontal LANES: no per-band card,
// no rounded corners, no inter-band gaps — separated only by a 1px hairline. An ARMED lane gets a very faint
// white tint and an ambient MATRIX-RAIN animation behind the name (the "it's live" indicator); content + flow
// run edge to edge. A left-aligned MONOCHROME iOS switch is the arm/disarm affordance (replaces the arm dot).
// The per-photo upload glyph (border-trace + chase + fail-loud + retract) still rides ON TOP, unchanged. FEEL
// IS DEVICE-ONLY-TRUTH: speed/density/rows are first-cut constants — Carl tunes them on real glass.

struct PublishBandRack: View {
    @ObservedObject var model: LightTablePublishModel
    /// The frame the rack is armed for (the centred negative / loupe photo). nil → nothing on the table.
    let frame: LightTableFrame?
    /// Resolves a frame id to a small thumbnail for the flowing glyph (the real obscured pixels). The host
    /// passes the session's thumbnail for the frame; a nil return falls back to a neutral placeholder.
    let thumbnail: (UUID) -> CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("STREAMS", trailing: "toggle to arm · flick photo down to publish")
                .padding(.horizontal, 12).padding(.bottom, 6)

            // OPEN LANES: zero spacing, a hairline divider between each. Full-bleed, edge to edge.
            let bands = model.validBands(for: frame)
            VStack(spacing: 0) {
                ForEach(Array(bands.enumerated()), id: \.element.id) { index, band in
                    if index > 0 {
                        Rectangle().fill(StreamingTheme.Palette.hairline2).frame(height: 1)
                    }
                    PublishBand(
                        band: band,
                        isArmedButEmpty: model.isArmedButEmpty(band, frame: frame),
                        isCandidate: model.isCandidate(band, frame: frame),
                        pulseTick: model.rejectionPulse,
                        glyphs: model.flowing[band.id] ?? [],
                        coverage: coverageCount(band),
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
            // BUILD 898 — the TELEPORTER overlay. Spans the lanes VStack PLUS a tall channel zone rising above
            // it (the photo drains from up there, the converging Matrix channel funnels down into each target
            // lane's MIDDLE, where the glyph reconstitutes bottom-up). Active only while a teleport is running;
            // a single TimelineView(.animation) Canvas, glyphs pre-resolved per frame for 60fps.
            .overlay(alignment: .bottom) {
                if let teleport = model.teleport {
                    TeleportOverlay(teleport: teleport,
                                    bands: bands,
                                    laneHeight: PublishMetrics.bandHeight,
                                    laneMiddleX: PublishMetrics.lanePadH + PublishMetrics.labelWidth
                                        + (PublishMetrics.glyph / 2) + 14,
                                    thumbnail: thumbnail)
                        .allowsHitTesting(false)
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
                .accessibilityIdentifier("lt-publish-band-noclick")
            }
        }
        .padding(.top, 7).padding(.bottom, 8)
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
}

// MARK: - PublishMetrics — the OPEN-LANE layout (build 893)

private enum PublishMetrics {
    static let bandHeight: CGFloat = 44      // a touch taller so the matrix rows have room to breathe
    static let glyph: CGFloat = 28
    static let labelWidth: CGFloat = 118     // toggle + name + chip column
    static let lanePadH: CGFloat = 12        // full-bleed content inset
}

// MARK: - PublishBand — one open LANE (a Click's flowing river, or the Apple Photos lane)
//
// Build 893: full-bleed lane, no card. Left-aligned monochrome toggle arms/disarms; an armed lane runs an
// ambient MATRIX-RAIN behind a floating name + coverage chip; the per-photo upload glyph rides on top.

private struct PublishBand: View {
    let band: LightTablePublishBand
    /// RED state (INV-2): armed but this photo has zero faces for the Click. Advisory — still publishes.
    let isArmedButEmpty: Bool
    /// GREEN state (INV-2): an unarmed candidate (this photo has faces for the Click).
    let isCandidate: Bool
    let pulseTick: Int
    let glyphs: [LightTableFlowingGlyph]
    let coverage: Int
    let thumbnail: (UUID) -> CGImage?
    let onArmToggle: () -> Void
    let onCatch: (LightTableFlowingGlyph) -> Void

    @State private var pulse: CGFloat = 1

    /// The lane LABEL: the Apple Photos special lane is a single line "Apple Photos" (no subtitle); a Click
    /// lane shows its decrypted name.
    private var laneName: String { band.isMyPhotos ? "Apple Photos" : band.name }

    /// The Click NAME is ALWAYS monochrome (build 890): the red/green functional signal moved entirely onto
    /// the coverage chip, so the name only rides the neutral armed/idle grey ramp — never alert/go.
    private var labelColour: Color {
        band.armed ? Color.primary : Color.secondary
    }

    /// The coverage chip carries the ENTIRE red/green signal. Build 895: GREEN means simply "this shot has
    /// faces for this Click" — armed OR not (decoupled from `isCandidate`, which was unarmed-only and left an
    /// armed-with-faces band wrongly grey). The rule:
    ///   - coverage > 0            → GREEN (faces present, regardless of armed state)
    ///   - coverage == 0 + armed   → RED (advisory: armed but no recognised faces — it still publishes)
    ///   - coverage == 0 + unarmed → grey (neutral)
    /// ORDERING is unchanged — it still uses `isCandidate` (unarmed-with-faces float-up); only the COLOUR
    /// rule changed here. Apple Photos has no chip, so this never colours it.
    private var chipColour: Color {
        if coverage > 0 { return StreamingTheme.Palette.go }
        if band.armed { return StreamingTheme.Palette.alert }
        return Color.secondary
    }

    var body: some View {
        ZStack(alignment: .leading) {
            // (1) The ambient armed-flow — a Matrix rain edge to edge, ONLY when armed, BEHIND everything.
            if band.armed {
                MatrixFlow()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // (2) Name + chip float ON TOP of the stream, left-aligned after the toggle, with a dark glow so
            //     they stay legible over the moving glyphs.
            HStack(spacing: 9) {
                MonochromeToggle(isOn: band.armed, onToggle: onArmToggle)
                    .accessibilityIdentifier("lt-publish-arm-\(laneName)")

                HStack(spacing: 5) {
                    Text(laneName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(labelColour)
                        .lineLimit(1)
                    if !band.isMyPhotos {
                        CoverageChip(count: coverage, colour: chipColour)
                    }
                }
                // The dark glow / shadow that keeps the floating name legible over the Matrix rain.
                .shadow(color: .black.opacity(0.9), radius: 3, x: 0, y: 0)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, PublishMetrics.lanePadH)

            // (3) The per-photo upload glyph rides on TOP. Build 898: it now ENTERS at the lane MIDDLE (the
            //     teleporter reconstitutes it there), SITS there through sealing / uploading / chasing — the
            //     border-trace + chase comet are on the glyph's own border, so they read in place — and on
            //     DELIVERED flows off to the right edge as it departs. A TELEPORTING glyph is drawn by the
            //     teleport overlay, so it is SKIPPED here until the teleport completes.
            GeometryReader { ch in
                let half = PublishMetrics.glyph / 2
                let midX = PublishMetrics.labelWidth + 14 + half          // matches the overlay's laneMiddleX
                let endX = max(midX, ch.size.width - PublishMetrics.lanePadH - half)
                ForEach(glyphs.filter { !$0.teleporting }) { g in
                    // Sit at the middle until delivered; on delivery glide off to the right as it departs.
                    let x = g.phase == .delivered ? endX : midX
                    RiverGlyph(image: thumbnail(g.frameID),
                               progress: g.progress,
                               failed: g.phase == .failed,
                               // Build 897: the SEALING phase chases the SAME comet as awaiting-ack, so the
                               // glyph is never static while the off-main seal runs.
                               chasing: g.phase == .chasing || g.phase == .sealing,
                               side: PublishMetrics.glyph,
                               onCatch: { onCatch(g) })
                        .position(x: x, y: ch.size.height / 2)
                        // Ease the border fill between real progress callbacks; glide on departure. Frozen on fail.
                        .animation(g.phase == .failed ? nil : .easeInOut(duration: 0.3), value: x)
                        .animation(g.phase == .failed ? nil : .linear(duration: 0.18), value: g.progress)
                }
            }
        }
        .frame(height: PublishMetrics.bandHeight)
        .frame(maxWidth: .infinity)
        // An armed lane gets a very faint white tint; un-armed lanes flat. No card, no rounded corners.
        .background(band.armed ? Color.white.opacity(0.025) : Color.clear)
        .clipped()
        .scaleEffect(pulse)
        .contentShape(Rectangle())
        // Whole-row tap still toggles arming (the toggle is the explicit affordance; the row is a convenience).
        .onTapGesture { onArmToggle() }
        // The nothing-armed rejection pulses the lanes ONCE. Device-only feel — first pass.
        .onChange(of: pulseTick) { _, _ in
            withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1.03 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1 }
            }
        }
        .accessibilityIdentifier("lt-publish-band-\(laneName)")
    }
}

// MARK: - MonochromeToggle — the left-aligned iOS-style arm switch, rendered MONOCHROME (never iOS-green)
//
// Build 893: replaces the ArmDot. A standard iPhone switch shape (rounded track + sliding knob), but the ON
// track is near-white (the app's `lit`), the OFF track is grey — keeping the rack monochrome. Bound to the
// lane's armed state; the knob slides + the track crossfades on toggle.
private struct MonochromeToggle: View {
    let isOn: Bool
    let onToggle: () -> Void

    private let trackW: CGFloat = 36
    private let trackH: CGFloat = 21
    private var knob: CGFloat { trackH - 4 }

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? StreamingTheme.Palette.lit : Color.white.opacity(0.18))
                .frame(width: trackW, height: trackH)
            Circle()
                .fill(isOn ? Color.black.opacity(0.85) : Color.white.opacity(0.9))
                .frame(width: knob, height: knob)
                .padding(2)
                .shadow(color: .black.opacity(0.35), radius: 1, x: 0, y: 0.5)
        }
        .animation(.easeInOut(duration: 0.16), value: isOn)
        .contentShape(Rectangle())
        // The switch handles its own tap so it works even where the row gesture is busy.
        .onTapGesture { onToggle() }
        .accessibilityLabel("Arm")
        .accessibilityValue(isOn ? "on" : "off")
    }
}

// MARK: - MatrixFlow — the ambient "it's live" indicator on an ARMED lane (build 893)
//
// A horizontal "Matrix rain": ~6 rows of monospace katakana/hex glyphs scrolling LEFT→RIGHT across the FULL
// lane width, monochrome white-on-dark. Each row has a HEAD advancing at `matrixSpeed` pt/s with a trailing
// tail (the lead glyph brightest, each trailing glyph dimmer). Distinct from the per-photo upload glyph,
// which rides on top. Drawn in a single SwiftUI `Canvas` driven by the rack's `TimelineView(.animation)`
// clock — only mounted when the lane is armed, so there is no off-screen drawing (the rack also hides on
// zoom, INV-5). Glyph strings are pre-resolved per row; only the head index advances per frame (cheap).
private struct MatrixFlow: View {
    /// Head advance speed (points per second). Tunable feel.
    private static let matrixSpeed: Double = 64
    /// Rows spaced across the lane height. Tunable density.
    private static let rows = 6
    /// Trailing glyphs behind the head (the comet tail length).
    private static let tail = 9
    /// Horizontal spacing between glyph cells (points).
    private static let cell: CGFloat = 13
    /// The glyph alphabet: katakana + digits/hex.
    private static let alphabet = Array("01ｱｲｳｴｵｶｷｸﾊﾋﾌ7F3A")

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                let now = timeline.date.timeIntervalSinceReferenceDate
                // Pre-resolve each glyph ONCE per frame at full white; per-cell brightness is applied via
                // `ctx.opacity` (cheap) rather than re-resolving Text per cell — keeps 60fps.
                let resolved: [GraphicsContext.ResolvedText] = Self.alphabet.map {
                    ctx.resolve(Text(String($0)).font(.system(size: 11, design: .monospaced)).foregroundColor(.white))
                }
                let rowH = size.height / CGFloat(Self.rows)
                let cols = Int(size.width / Self.cell) + Self.tail + 2

                for r in 0..<Self.rows {
                    // A per-row phase + speed jitter so the rows don't march in lock-step.
                    let speed = Self.matrixSpeed * (0.8 + 0.4 * Double((r * 7) % 5) / 4.0)
                    let phase = Double(r) * 11.3
                    let headPx = ((now * speed) + phase * Self.cell).truncatingRemainder(dividingBy: Double(cols) * Double(Self.cell))
                    let headCol = Int(headPx / Double(Self.cell))
                    let y = rowH * (CGFloat(r) + 0.5)

                    for k in 0...Self.tail {
                        let col = headCol - k
                        if col < 0 { continue }
                        let x = CGFloat(col) * Self.cell + Self.cell / 2
                        if x > size.width { continue }
                        // Brightness: lead brightest, each trailing glyph dimmer, floored at 0.
                        let alpha = max(0, 0.95 - Double(k) * 0.10)
                        if alpha <= 0 { continue }
                        // Occasional mutation: pick the glyph from a slowly-changing index per cell.
                        let mutate = Int(now * 6) + r * 13 + col * 3
                        let sym = resolved[abs(mutate) % resolved.count]
                        ctx.opacity = alpha
                        ctx.draw(sym, at: CGPoint(x: x, y: y), anchor: .center)
                    }
                }
            }
        }
    }
}

// MARK: - CoverageChip — the free-standing "N face" coverage indicator beside the Click name
//
// Build 894: NO box — no container, background, or border. NO brackets. Just a big, bold count immediately
// followed by the app-icon face glyph, standing on their own beside the name. The functional colour rides on
// the NUMBER + GLYPH themselves (there is no box to carry it): RED armed-but-empty (advisory — still
// publishes), GREEN unarmed candidate, else neutral secondary. The bigger coloured count+face is the eye-catch
// next to the normal-size monochrome name.

private struct CoverageChip: View {
    let count: Int
    /// RED (armed-but-empty advisory), GREEN (unarmed candidate), else neutral secondary — applied to BOTH
    /// the count text and the face glyph stroke/fill.
    let colour: Color

    var body: some View {
        HStack(spacing: 3) {
            Text("\(count)")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundStyle(colour)
            IconFaceGlyph()
                .frame(width: 16, height: 16)
                .foregroundStyle(colour)
        }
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

// MARK: - TeleportOverlay — the build-898 publish "teleporter" (the marquee animation)
//
// A downward armed flick CONSUMES the photo into the teleporter. One `p:0→1` (the model's `teleport.p`, eased
// over `teleportDuration`) drives BOTH fronts in LOCK STEP (conservation of matter):
//   - DRAIN: the flicked photo (its real thumbnail) sits at the TOP of a tall channel zone, clipped so only
//     the TOP (1-p) fraction remains — the drain front rises from the photo BOTTOM to TOP as p grows, with a
//     bright scan line at the front.
//   - CHANNEL: a vertical "gravitational" Matrix rain falls DOWN from the drain front toward each target lane,
//     FUNNELLING horizontally toward that lane's MIDDLE as it descends (the photo is wider than the glyph, so
//     it converges to centre). Driven by the TimelineView clock; glyphs pre-resolved per frame for 60fps.
//   - RECONSTITUTE: the destination glyph (same thumbnail, glyph-sized) reconstitutes BOTTOM-UP at each target
//     lane's MIDDLE, revealed from its bottom up to fraction p in LOCK STEP with the drain (same p), with a
//     bright scan line at the fill front + faint forming-glyphs above it.
// MULTI-ARM: every armed lane reconstitutes synced to the SAME p (the channel branches to each). At p==1 the
// model flips the glyphs non-teleporting and they take over their lanes (the 897 phase machine, in place).
private struct TeleportOverlay: View {
    let teleport: LightTableTeleport
    let bands: [LightTablePublishBand]
    let laneHeight: CGFloat
    let laneMiddleX: CGFloat
    let thumbnail: (UUID) -> CGImage?

    // TUNABLE FEEL (Carl tunes on glass).
    /// The tall channel zone rising ABOVE the lanes, where the photo drains + the rain falls.
    private static let channelHeight: CGFloat = 150
    /// The draining photo's on-screen size at the top of the channel.
    private static let drainW: CGFloat = 92
    private static let drainH: CGFloat = 60
    /// The reconstituting destination glyph size (matches the lane glyph).
    private static let glyph: CGFloat = 28
    /// Channel rain density (vertical streams) + fall speed (pt/s) + horizontal funnel strength (0…1: how
    /// strongly each stream converges to the lane middle by the time it lands) + scan-line brightness.
    private static let rainStreams = 7
    private static let rainSpeed: Double = 150
    private static let funnelStrength: Double = 0.9
    private static let scanBright: Double = 0.95
    private static let cell: CGFloat = 13
    private static let alphabet = Array("01ｱｲｳｴｵｶｷｸﾊﾋﾌ7F3A")

    private var lanesHeight: CGFloat {
        CGFloat(bands.count) * laneHeight + CGFloat(max(0, bands.count - 1))   // + 1px dividers
    }

    /// The y-centre of a target lane within THIS overlay (lanes occupy the bottom `lanesHeight`).
    private func laneCenterY(forBand band: UUID) -> CGFloat? {
        guard let idx = bands.firstIndex(where: { $0.id == band }) else { return nil }
        return Self.channelHeight + CGFloat(idx) * (laneHeight + 1) + laneHeight / 2
    }

    var body: some View {
        let p = teleport.p
        let img = thumbnail(teleport.frameID)
        // Target lane middles (x is fixed; y per lane). Skip any lane no longer present.
        let targets: [CGPoint] = teleport.targetBandIDs.compactMap { id in
            laneCenterY(forBand: id).map { CGPoint(x: laneMiddleX, y: $0) }
        }

        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                let now = timeline.date.timeIntervalSinceReferenceDate
                let drainTopY: CGFloat = 6
                // The drain FRONT rises from the photo bottom to its top as p grows: only the TOP (1-p) remains.
                let visibleH = Self.drainH * CGFloat(1 - p)
                let drainCenterX = laneMiddleX
                let drainRect = CGRect(x: drainCenterX - Self.drainW / 2, y: drainTopY,
                                       width: Self.drainW, height: visibleH)
                let drainFrontY = drainTopY + visibleH

                // (1) DRAIN — the remaining top fraction of the photo, with a bright scan line at the front.
                if let img, visibleH > 1 {
                    ctx.drawLayer { layer in
                        layer.clip(to: Path(drainRect))
                        // Draw the FULL photo positioned so its TOP aligns with drainTopY; the clip keeps the top.
                        let full = CGRect(x: drainRect.minX, y: drainTopY, width: Self.drainW, height: Self.drainH)
                        layer.draw(Image(decorative: img, scale: 1, orientation: .up), in: full)
                    }
                    var scan = Path()
                    scan.move(to: CGPoint(x: drainRect.minX, y: drainFrontY))
                    scan.addLine(to: CGPoint(x: drainRect.maxX, y: drainFrontY))
                    ctx.stroke(scan, with: .color(.white.opacity(Self.scanBright)), lineWidth: 1.5)
                }

                // (2) CHANNEL — a vertical converging Matrix rain from the drain front down to each target lane.
                //     Pre-resolve the glyphs once per frame; per-cell brightness via ctx.opacity (60fps).
                let resolved: [GraphicsContext.ResolvedText] = Self.alphabet.map {
                    ctx.resolve(Text(String($0)).font(.system(size: 11, design: .monospaced)).foregroundColor(.white))
                }
                for target in targets {
                    let topY = drainFrontY
                    let botY = target.y - Self.glyph / 2
                    guard botY > topY else { continue }
                    let span = botY - topY
                    for s in 0..<Self.rainStreams {
                        // Each stream starts spread across the photo width at the top and FUNNELS to the lane
                        // middle by the bottom (convergence ∝ funnelStrength).
                        let f = Self.rainStreams > 1 ? Double(s) / Double(Self.rainStreams - 1) : 0.5
                        let startX = drainCenterX + CGFloat(f - 0.5) * Self.drainW
                        // A per-stream phase so heads don't line up; head falls top→bottom on the clock.
                        let phase = Double(s) * 0.37
                        let headFrac = ((now * Self.rainSpeed / Double(span)) + phase).truncatingRemainder(dividingBy: 1)
                        let glyphsDown = 5
                        for k in 0..<glyphsDown {
                            let gf = headFrac - Double(k) * (Double(Self.cell) / Double(span))
                            guard gf >= 0, gf <= 1 else { continue }
                            // Converge x toward the lane middle as it descends.
                            let x = startX + (target.x - startX) * CGFloat(gf * Self.funnelStrength)
                            let y = topY + CGFloat(gf) * span
                            let alpha = max(0, (0.9 - Double(k) * 0.16)) * Double(0.4 + 0.6 * p)
                            if alpha <= 0.02 { continue }
                            let mut = Int(now * 7) + s * 13 + k * 5
                            ctx.opacity = alpha
                            ctx.draw(resolved[abs(mut) % resolved.count], at: CGPoint(x: x, y: y), anchor: .center)
                        }
                    }
                    ctx.opacity = 1

                    // (3) RECONSTITUTE — the destination glyph rebuilds BOTTOM-UP at the lane middle, revealed to
                    //     fraction p (lock-synced to the drain), with a bright scan line + faint forming glyphs above.
                    let gRect = CGRect(x: target.x - Self.glyph / 2, y: target.y - Self.glyph / 2,
                                       width: Self.glyph, height: Self.glyph)
                    let fillH = Self.glyph * CGFloat(p)
                    if let img, fillH > 0.5 {
                        let revealed = CGRect(x: gRect.minX, y: gRect.maxY - fillH, width: Self.glyph, height: fillH)
                        ctx.drawLayer { layer in
                            layer.clip(to: Path(roundedRect: revealed, cornerRadius: 6 * min(1, p)))
                            layer.draw(Image(decorative: img, scale: 1, orientation: .up), in: gRect)
                        }
                        var scan = Path()
                        let fy = gRect.maxY - fillH
                        scan.move(to: CGPoint(x: gRect.minX, y: fy))
                        scan.addLine(to: CGPoint(x: gRect.maxX, y: fy))
                        ctx.stroke(scan, with: .color(.white.opacity(Self.scanBright)), lineWidth: 1.5)
                        // Faint forming-glyphs ABOVE the fill front (the part not yet solid).
                        let aboveTop = gRect.minY
                        var yy = fy - Self.cell
                        var ki = 0
                        while yy > aboveTop {
                            let mut = Int(now * 9) + ki * 7
                            ctx.opacity = 0.28
                            ctx.draw(resolved[abs(mut) % resolved.count],
                                     at: CGPoint(x: gRect.midX, y: yy), anchor: .center)
                            yy -= Self.cell; ki += 1
                        }
                        ctx.opacity = 1
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.channelHeight + lanesHeight)
    }
}
