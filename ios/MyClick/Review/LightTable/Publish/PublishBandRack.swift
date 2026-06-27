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
            // OPEN LANES: zero spacing, a hairline divider between each. Full-bleed, edge to edge.
            // Build 902: the "STREAMS" header moved to the BOTTOM of the panel (below the lanes) — so the first
            // lane starts close to the panel's top edge (the top inset is tightened to match).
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
                        // Build 902: the live teleport (start + duration) so the IN-LANE glyph reconstitutes
                        // bottom-up itself, lock-synced to the drain off the SAME clock — ONE render site, no
                        // overlay clone, no post-teleport pop-in, no vertical snap. nil when not teleporting.
                        teleport: model.teleport,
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
            // BUILD 898/899 — the TELEPORTER is drawn by a ROOT-level overlay (`TeleportRootOverlay` in
            // LightTableView) so its DRAIN sits over the REAL strip photo and the CHANNEL pours from the strip
            // down into these lanes. Each lane reports its MIDDLE point via `TeleportGeometryKey` (above) so the
            // root overlay knows the real landing point. Nothing teleport-specific is drawn inside the rack.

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

            // Build 902: the "STREAMS" header is now the panel's LAST row (below the lanes incl. Apple Photos).
            // BLACK (Carl) — a LOCAL header, not the shared `SectionLabel` (which hardcodes faint grey + is used
            // by the StreamingUI demo, left untouched). Same type/tracking; only the colour + position differ.
            HStack {
                Text("STREAMS").font(StreamingTheme.Fonts.label()).tracking(1)
                    .foregroundStyle(Color.black)
                Spacer()
                Text("toggle to arm · flick photo down to publish")
                    .font(StreamingTheme.Fonts.caption(10)).foregroundStyle(Color.black)
            }
            .padding(.horizontal, 12).padding(.top, 6)
        }
        // Build 902: TIGHTER TOP inset (the header left the top) so the first lane sits close to the panel's
        // top edge; the bottom padding stays clear of the home indicator.
        .padding(.top, 3).padding(.bottom, 8)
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
    /// Build 902: the active teleport (nil when none). A glyph in THIS lane that is still `teleporting` renders
    /// its bottom-up reconstitution HERE (the single render site), lock-synced to the drain off this teleport's
    /// clock. The SAME glyph then renders normally (border/chase) once the teleport completes — no handoff move.
    let teleport: LightTableTeleport?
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

            // (3) The per-photo glyph — THE SINGLE RENDER SITE (build 902). EVERY armed lane draws its own
            //     glyph here at the lane's TRUE center (x = width/2, y = height/2). While `teleporting`, it draws
            //     the BOTTOM-UP RECONSTITUTION itself, reading the live teleport `p` (lock-synced to the drain
            //     off the SAME clock) — so all armed lanes reconstitute SIMULTANEOUSLY, centered, exactly one
            //     each. The SAME glyph then renders normally (border-trace / chase) at the SAME center once the
            //     teleport completes — no handoff move, no clone, no vertical snap. The overlay no longer draws
            //     any reconstitution (that was the second clone).
            GeometryReader { ch in
                let half = PublishMetrics.glyph / 2
                let midX = ch.size.width / 2
                let midY = ch.size.height / 2
                let endX = max(midX, ch.size.width - PublishMetrics.lanePadH - half)
                ForEach(glyphs) { g in
                    if g.teleporting, let teleport {
                        // Bottom-up reconstitution at the lane center, lock-synced to the drain (live `p`).
                        TimelineView(.animation) { timeline in
                            let now = timeline.date.timeIntervalSinceReferenceDate
                            let p = min(max((now - teleport.startedAt) / teleport.duration, 0), 1)
                            ReconstitutingGlyph(image: thumbnail(g.frameID), reveal: CGFloat(p),
                                                side: PublishMetrics.glyph)
                                .position(x: midX, y: midY)
                        }
                    } else {
                        // Build 912 — UNIFIED 3-BEAT render for BOTH lanes: PREP ring → TRAVEL-by-POSITION →
                        // ACK ring. The glyph RIDES DOWN THE CHANNEL during travel (its x = `progress`), instead
                        // of sitting still while a border fills. The Click STREAM and Apple Photos lanes share
                        // this visual language; only the PROGRESS SOURCE + TIMING differ:
                        //   - STREAMS: travel x is driven by the REAL upload `progress` (relay byte %), so the
                        //     ride takes exactly as long as the real upload. PREP (`.sealing`, variable seal) +
                        //     ACK (`.chasing`, variable ack) are INDETERMINATE — a lapping chase ring (the beat
                        //     length is unknown, so it can't be a 0→1 fill).
                        //   - APPLE PHOTOS: travel x is driven by the SIMULATED `progress` (1/3/1 schedule); PREP
                        //     + ACK are DETERMINATE rings that fill 0→1 over their fixed 1s beats. Depart gates on
                        //     the real save (fail-loud) exactly as the model already drives.
                        RidingGlyph(image: thumbnail(g.frameID),
                                    phase: g.phase,
                                    progress: g.progress,
                                    isMyPhotos: band.isMyPhotos,
                                    laneWidth: ch.size.width,
                                    laneHeight: ch.size.height,
                                    side: PublishMetrics.glyph,
                                    onCatch: { onCatch(g) })
                    }
                }
            }
        }
        .frame(height: PublishMetrics.bandHeight)
        .frame(maxWidth: .infinity)
        // An armed lane gets a very faint white tint; un-armed lanes flat. No card, no rounded corners.
        .background(band.armed ? Color.white.opacity(0.025) : Color.clear)
        // Build 900: report this lane's TRUE horizontal CENTER (the lanes are full-bleed edge-to-edge, so the
        // "middle" is the lane's horizontal centre ≈ screen-width/2) as the teleport landing point, in the
        // root `teleportSpace`. The channel funnels here, the glyph reconstitutes + rests here, clear of the
        // name on the left. `f.midX` MUST equal the in-lane glyph's resting x (ch.size.width/2) so the handoff
        // is pixel-continuous and the glyph is never doubled.
        .background {
            GeometryReader { g in
                let f = g.frame(in: .named(LightTableView.teleportSpace))
                let mid = CGPoint(x: f.midX, y: f.midY)
                Color.clear.preference(key: TeleportGeometryKey.self,
                                       value: TeleportGeometry(laneMiddles: [band.id: mid]))
            }
        }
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

// MARK: - ReconstitutingGlyph — the bottom-up teleport reveal of the destination glyph (build 902)
//
// THE SINGLE in-lane render of a glyph WHILE it is teleporting in: the destination thumbnail revealed from its
// BOTTOM up to fraction `reveal` (lock-synced to the photo's drain via the shared teleport `p`), with a bright
// scan line at the fill front + faint forming-glyphs above it. Sits at the lane center exactly where the same
// glyph then renders normally (RidingGlyph, build 912) once the teleport completes — its TRAVEL start is the
// lane middle, so there is NO position jump and NO clone (the overlay no longer draws any reconstitution).
private struct ReconstitutingGlyph: View {
    let image: CGImage?
    /// 0 = nothing rebuilt yet; 1 = fully formed. Drives the bottom-up clip.
    let reveal: CGFloat
    let side: CGFloat
    private static let corner: CGFloat = 6
    private static let cell: CGFloat = 12
    private static let alphabet = Array("01ｱｲｳｴｵｶｷｸﾊﾋﾌ7F3A")

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                let r = max(0, min(1, reveal))
                let rect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
                let fillH = size.height * r
                let frontY = size.height - fillH
                // The revealed (solid) bottom fraction of the real thumbnail, clipped bottom-up.
                if let image, fillH > 0.5 {
                    let revealed = CGRect(x: 0, y: frontY, width: size.width, height: fillH)
                    ctx.drawLayer { layer in
                        layer.clip(to: Path(roundedRect: revealed, cornerRadius: Self.corner * min(1, r)))
                        layer.draw(Image(decorative: image, scale: 1, orientation: .up), in: rect)
                    }
                    // Bright scan line at the fill front.
                    var scan = Path()
                    scan.move(to: CGPoint(x: 0, y: frontY))
                    scan.addLine(to: CGPoint(x: size.width, y: frontY))
                    ctx.stroke(scan, with: .color(.white.opacity(0.95)), lineWidth: 1.5)
                }
                // Faint forming-glyphs ABOVE the fill front (the part not yet solid).
                let now = timeline.date.timeIntervalSinceReferenceDate
                let resolved: [GraphicsContext.ResolvedText] = Self.alphabet.map {
                    ctx.resolve(Text(String($0)).font(.system(size: 10, design: .monospaced)).foregroundColor(.white))
                }
                var yy = frontY - Self.cell / 2
                var k = 0
                while yy > 0 {
                    let mut = Int(now * 9) + k * 7
                    ctx.opacity = 0.3
                    ctx.draw(resolved[abs(mut) % resolved.count], at: CGPoint(x: size.width / 2, y: yy), anchor: .center)
                    yy -= Self.cell; k += 1
                }
                ctx.opacity = 1
            }
        }
        .frame(width: side, height: side)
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

// MARK: - RidingGlyph — the UNIFIED 3-beat publish glyph for BOTH lanes: PREP ring → TRAVEL-by-POSITION → ACK ring
//
// Build 912. BOTH the Click stream lanes AND the Apple Photos lane now share ONE visual language: the published
// copy RIDES DOWN THE CHANNEL — its x-POSITION moves along the lane as a function of `progress` — bracketed by a
// prep ring (entering) and an ack ring (confirming). This replaces the old static-centre + border-fills-with-
// progress render (Carl: "the clickstream animation does not seem to be using the progress upload API to
// progress down the line. It stays still and fills up its glyph border from it rather than update its POSITION").
//
// THE BEATS (mapped onto the model's existing phases):
//   1. PREP   (`.sealing`)  — the glyph SITS at the travel START with a prep ring. The ack/seal length differs
//      per lane (see INDICATOR below).
//   2. TRAVEL (`.uploading`) — the glyph TRAVELS from `travelStartX` → `travelEndX`, its x interpolated by
//      `progress` (0 = start of the channel, 1 = end). The border is FULL the whole ride ("data riding down the
//      line"); POSITION is the progress indicator now, NOT the border fill.
//   3. ACK    (`.chasing`)  — the glyph RESTS at the travel END with an ack ring, then DEPARTS (`.delivered`
//      glide-off, continuing in the travel direction off the lane) or FREEZES + error badge on failure.
//
// WHAT DIFFERS PER LANE — only the PROGRESS SOURCE and the PREP/ACK INDICATOR (`isMyPhotos`):
//   - CLICK STREAMS (`isMyPhotos == false`): travel `progress` is the REAL relay byte % (so the ride takes
//     exactly as long as the real upload). PREP (seal, variable) + ACK (awaiting server ack, variable) are
//     INDETERMINATE — a full ring with a lapping CHASE COMET, because the beat length is unknown and can't be a
//     0→1 fill.
//   - APPLE PHOTOS (`isMyPhotos == true`): travel `progress` is the SIMULATED 1/3/1 ramp; PREP + ACK are
//     DETERMINATE rings that TRACE 0→1 over their fixed 1s beats. Depart still gates on the REAL save (fail-loud)
//     exactly as the model drives.
//
// An upward grab cancels the in-flight publish/save (the model decides cancel vs durable Retract).
private struct RidingGlyph: View {
    let image: CGImage?
    let phase: LightTableFlowingGlyph.Phase
    /// 0→1 along the channel. Source: the REAL relay byte % for streams, the SIMULATED ramp for Apple Photos.
    let progress: Double
    /// Selects the PREP/ACK indicator (determinate ring for Apple Photos, indeterminate chase for streams) and
    /// the determinate ring beat windows. The TRAVEL-by-position visual is identical either way.
    let isMyPhotos: Bool
    let laneWidth: CGFloat
    let laneHeight: CGFloat
    let side: CGFloat
    let onCatch: () -> Void

    @State private var grab: CGSize = .zero
    /// Wall-clock time the CURRENT phase was entered — drives the DETERMINATE (Apple Photos) PREP / ACK ring
    /// fills (the model doesn't update `progress` during `.sealing` / `.chasing`, so the ring is paced here).
    @State private var phaseEnteredAt: TimeInterval = CFAbsoluteTimeGetCurrent()

    // MARK: Tunable travel path (Carl tunes on glass) — build 912. SHARED by both lanes.
    /// The glyph's x at TRAVEL START. Default = the lane MIDDLE (where the teleport lands, so travel continues
    /// seamlessly from the reconstitution). Tunable.
    private var travelStartX: CGFloat { laneWidth / 2 }
    /// The glyph's x at TRAVEL END. Default = the RIGHT end of the lane (travel RIGHTWARD down the channel,
    /// off the right edge — the "sent" direction, matching the WhatsApp two-ticks-off-the-right metaphor).
    /// Tune this (and `travelStartX`) to retarget the path; e.g. `Self.travelEdgeInset + side/2` for leftward.
    private var travelEndX: CGFloat { laneWidth - Self.travelEdgeInset - side / 2 }
    /// Inset of the travel-end (right) edge from the lane's right border (points). Tunable.
    private static let travelEdgeInset: CGFloat = 6
    /// How far PAST the travel end the delivered glyph glides as it departs (continuing in the travel direction).
    private static let departGlide: CGFloat = 64

    // MARK: Tunable DETERMINATE ring beats (seconds, Apple Photos only) — mirrors of the model's PREP/ACK beats.
    /// Mirrors `LightTablePublishModel.myPhotosPrepDuration` (1s × publishSlowmo) — the PREP ring fill window.
    private static let prepRingDuration: Double = 1.0 * LightTablePublishModel.publishSlowmo
    /// Mirrors `LightTablePublishModel.myPhotosAckDuration` (1s × publishSlowmo) — the ACK ring re-trace window.
    private static let ackRingDuration: Double = 1.0 * LightTablePublishModel.publishSlowmo

    // MARK: Indeterminate chase comet (streams only) — the lapping "still working" cue for the seal / ack beats.
    private static let corner: CGFloat = 6
    private static let cometLength: Double = 0.22
    private static let cometLapsPerSecond: Double = 0.85 / LightTablePublishModel.publishSlowmo

    private var failed: Bool { phase == .failed }
    /// The stream lanes show the lapping chase comet during the INDETERMINATE seal (`.sealing`) and ack
    /// (`.chasing`) beats. Apple Photos never chases (its rings are determinate fills).
    private var chasing: Bool { !isMyPhotos && (phase == .sealing || phase == .chasing) }

    var body: some View {
        TimelineView(.animation) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            let elapsed = max(0, now - phaseEnteredAt)
            let x = glyphX()
            let ring = ringFraction(elapsed: elapsed)
            glyph(ring: ring)
                .position(x: x, y: laneHeight / 2)
                .animation(failed ? nil : .easeInOut(duration: 0.18), value: x)
        }
        .frame(width: laneWidth, height: laneHeight)
        // Re-stamp the phase-entry clock whenever the model advances the beat, so the determinate PREP / ACK
        // ring fills restart from 0 at the start of each beat (Apple Photos).
        .onChange(of: phase) { _, _ in phaseEnteredAt = CFAbsoluteTimeGetCurrent() }
        .onAppear { phaseEnteredAt = CFAbsoluteTimeGetCurrent() }
    }

    /// The glyph's x for the current beat: PREP sits at the start, TRAVEL interpolates start→end by `progress`,
    /// ACK rests at the end, DELIVERED glides past the end (off the lane), FAILED freezes where it stopped.
    private func glyphX() -> CGFloat {
        let startX = travelStartX
        let endXTravel = travelEndX
        switch phase {
        case .sealing:
            return startX
        case .uploading:
            return startX + (endXTravel - startX) * CGFloat(min(max(progress, 0), 1))
        case .chasing, .failed:
            return endXTravel
        case .delivered:
            // Continue in the travel direction, off the lane (leftward by default).
            let dir: CGFloat = endXTravel <= startX ? -1 : 1
            return endXTravel + dir * Self.departGlide
        }
    }

    /// The progress-RING fill 0→1 for the current beat (the glyph's own rounded-rect outline, traced clockwise):
    ///   - TRAVEL (`.uploading`) / DELIVERED: FULL (1) — border complete during + after the ride.
    ///   - PREP (`.sealing`) / ACK (`.chasing`):
    ///       · APPLE PHOTOS: DETERMINATE — traces 0→1 over the fixed prep/ack beat (time-driven here).
    ///       · STREAMS: held FULL — the indeterminate seal/ack length can't be a fill, so the lapping chase
    ///         comet over a full ring carries the "still working" cue instead.
    ///   - FAILED: held FULL in the alert colour, frozen.
    private func ringFraction(elapsed: Double) -> Double {
        switch phase {
        case .uploading, .delivered, .failed:
            return 1
        case .sealing:
            return isMyPhotos ? min(max(elapsed / Self.prepRingDuration, 0.001), 1) : 1
        case .chasing:
            return isMyPhotos ? min(max(elapsed / Self.ackRingDuration, 0.001), 1) : 1
        }
    }

    @ViewBuilder private func glyph(ring: Double) -> some View {
        glyphImage
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                .strokeBorder(StreamingTheme.Palette.hairline, lineWidth: 1))
            // The progress RING — the glyph's OWN rounded-rect outline. Apple Photos TRACES it 0→1 in the prep/
            // ack beats; both lanes hold it FULL during travel. Failure tints it the alert colour and freezes it.
            .overlay(
                RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                    .trim(from: 0, to: max(0.001, ring))
                    .stroke(failed ? StreamingTheme.Palette.alert : StreamingTheme.Palette.lit,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            )
            // The CHASE comet — streams only, during the indeterminate seal / ack beats: a brighter short
            // segment laps the full ring (the "still working" cue for a beat whose length is unknown).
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

    /// The looping chase comet (streams only): a brighter short arc of the SAME rounded-rect path that runs
    /// around the perimeter, position = (now * laps) mod 1, off the rack's `TimelineView(.animation)` clock.
    /// `trim` can't wrap past 1, so a comet straddling the seam is drawn as two arcs (tail before 1, head from 0).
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

// (Build 899: the teleporter is now drawn by `TeleportRootOverlay` in LightTableView, at root level, so its
//  DRAIN operates on the REAL strip photo's captured rect and the CHANNEL pours from the strip into the lanes.
//  The old rack-local `TeleportOverlay` — which recreated a separate small photo in lane space — is removed.)
