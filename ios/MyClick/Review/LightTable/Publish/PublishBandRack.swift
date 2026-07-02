import SwiftUI

// MARK: - PublishBandRack — ADR-0028 Light Table publish: ONE streaming line + a scrollable stream selection
//
// REBUILT for ADR-0028 (feedback #18 + the publish model). The old surface was a stack of per-stream LANES —
// one animated Matrix-rain lane per contributing Click + an Apple Photos lane, each carrying its own upload
// glyph. The ADR replaces that with two pieces docked along the bottom of the REAL Light Table:
//
//   1. ONE consolidated, always-live STREAMING LINE (`StreamingLine`). A single full-width line carries the
//      upload animation for EVERY in-flight publish. When a photo publishes to N armed streams, N uploads
//      sweep across that ONE line, each on its OWN (staggered) timer — because real cloud uploads finish at
//      different moments, the motion tells that truth rather than pretending they finish together. The line is
//      always live (it is the surface where in-flight uploads are visible), not a thing that appears only on a
//      publish. It is also the teleport LANDING — the publish drain pours from the strip photo down into this
//      one line, where each destination glyph reconstitutes, spread along the line so N arrivals don't overlap.
//
//   2. A compact, horizontally-scrollable STREAM SELECTION (`StreamSelection`). One chip per the current
//      photo's valid destination streams (its contributing Clicks + Apple Photos). Two ORTHOGONAL controls per
//      chip: PIN (position/visibility — a pinned chip holds its slot; unpinned chips reorder by faces-in-this-
//      photo and overflow off the scroll) and ARM (the separate publish toggle — the monochrome switch). Apple
//      Photos is pinned by default through the SAME pin mechanism, and is unpinnable.
//
// FUNCTIONAL COLOUR (INV-2, approved). The two sanctioned functional colours ride ONLY on the per-chip coverage
// count: GREEN when this photo has faces for that Click, RED when a chip is armed but this photo has zero faces
// (advisory — it still publishes). Everything else is the grey-on-frosted-Material standard. Instructive, never
// decorative.
//
// NO BULK PUBLISH (ADR-0028 §2.6, already enforced by #20). There is no "Develop all" / "Publish all" control.
// The per-photo South flick (down into the armed streams) is the only publish path — the deliberate per-photo
// review gate. This surface offers no batch affordance, by design.
//
// FEEL IS DEVICE-ONLY-TRUTH: line height, sweep stagger, chip width, scroll feel are first-cut constants — Carl
// tunes them on real glass.

struct PublishBandRack: View {
    @ObservedObject var model: LightTablePublishModel
    /// The frame the rack is armed for (the centred negative / loupe photo). nil → nothing on the table.
    let frame: LightTableFrame?
    /// Resolves a frame id when retrying a failed delivery (the photo may not be centred).
    let frameLookup: (UUID) -> LightTableFrame?
    /// The height of the STREAMS UI band this rack fills (spec: light-table-layout-spec.md — ~38% of the glass).
    /// The rack splits it into a top HEADER (`headerShare`) plus two EQUAL halves below (streams animation / Click
    /// polls). The host gives it explicitly so the rack sizes to its band, not to its content.
    let bandHeight: CGFloat
    /// Resolves a frame id to a small thumbnail for the sweeping glyph (the real obscured pixels). The host
    /// passes the session's thumbnail for the frame; a nil return falls back to a neutral placeholder.
    let thumbnail: (UUID) -> CGImage?

    /// The header's share of the band — the STREAMS label + caption, pinned to the TOP. The remaining
    /// `1 - headerShare` splits into two equal halves (animation / polls).
    private static let headerShare: CGFloat = 0.16

    init(model: LightTablePublishModel,
         frame: LightTableFrame?,
         bandHeight: CGFloat,
         frameLookup: @escaping (UUID) -> LightTableFrame? = { _ in nil },
         thumbnail: @escaping (UUID) -> CGImage?) {
        self.model = model
        self.frame = frame
        self.bandHeight = bandHeight
        self.frameLookup = frameLookup
        self.thumbnail = thumbnail
    }

    var body: some View {
        // The band splits into a top header + two equal halves. Guard against a pathologically short band
        // (a zero/negative half just collapses that region rather than inverting the layout — fail visibly-empty).
        let headerH = max(0, bandHeight * Self.headerShare)
        let halfH = max(0, (bandHeight - headerH) / 2)
        VStack(alignment: .leading, spacing: 0) {
            // (0) THE HEADER — now the panel's FIRST row, pinned to the TOP of the band (spec: it used to sit at
            // the bottom). F18: DARK-FROST rack, so the header + helper are palette ink (`ink` / `inkDim`) — on the
            // dark ground black would vanish. A LOCAL header, not the shared `SectionLabel` (which hardcodes faint
            // grey + is used by the StreamingUI demo, left untouched).
            HStack {
                Text("STREAMS").font(StreamingTheme.Fonts.label()).tracking(1)
                    .foregroundStyle(StreamingTheme.Palette.ink)
                Spacer()
                Text("toggle to arm · pin to hold · flick photo down to publish")
                    .font(StreamingTheme.Fonts.caption(10))
                    .foregroundStyle(StreamingTheme.Palette.inkDim)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 12)
            .frame(height: headerH, alignment: .center)
            .accessibilityIdentifier("lt-publish-band-header")

            // (1) THE STREAMS ANIMATION — its own equal half. The ONE always-live streaming line (Matrix
            // waterfall + any in-flight upload sweeps). SPEC: it must be PRESENT even when idle (the ambient rain
            // now runs quietly with nothing armed, brighter when a stream is armed), so this half is never blank.
            // Stays OUTSIDE any scroll so its teleport-landing geometry (`TeleportGeometryKey`) is measured against
            // a stable, unscrolled position — the drain must always pour into the same point.
            StreamingLine(model: model, frameLookup: frameLookup, thumbnail: thumbnail)
                .frame(height: halfH)
                .clipped()
                .accessibilityIdentifier("lt-publish-animation-half")

            // (2) THE CLICK POLLS — the other equal half: pinned Click / Apple Photos destination toggles (spec:
            // light-table-layout-spec.md — 50% of the space below the header). Chips wrap ROW-MAJOR: they fill
            // left-to-right, then wrap to a new row; additional rows scroll VERTICALLY within this half (the
            // band-height contract is preserved — the rack still pins to `bandHeight`, the half stays `halfH`).
            // Two or three destinations should fit on a single row without scrolling on a normal phone width.
            let noClickNoteH: CGFloat = model.isZeroClick(frame) ? 30 : 0
            VStack(alignment: .leading, spacing: 0) {
                // Fail-closed: a solo / Normal-Mode shot is un-publishable to a Click by construction. Apple
                // Photos still stands as the one pinned destination, so the selection is not entirely empty —
                // but we surface the honest note that no Click can receive this photo.
                if model.isZeroClick(frame) {
                    HStack(spacing: 8) {
                        Text("No Click to publish into")
                            .font(StreamingTheme.Fonts.caption(12)).italic()
                            .foregroundStyle(StreamingTheme.Palette.inkDim)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).frame(height: noClickNoteH)
                    .accessibilityIdentifier("lt-publish-band-noclick")
                }

                StreamSelection(model: model, frame: frame, availableHeight: halfH - noClickNoteH)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(height: halfH, alignment: .top)
            .accessibilityIdentifier("lt-publish-polls-half")
        }
        // Pin the rack to EXACTLY `bandHeight` — header + two equal halves sum to that value; anything else lets
        // the animation half grow at the polls' expense (the unequal-halves bug Carl saw on build 1104).
        .frame(maxWidth: .infinity, minHeight: bandHeight, maxHeight: bandHeight, alignment: .top)
        // F18: the streaming section is DARK FROST — a near-opaque near-black ground (`Palette.bg`) with only
        // the TOP corners rounded (the threshold edge into the room) and the top hairline kept as that edge —
        // so the WHITE streaming animation (Matrix rain + sweeping glyphs) pops off it instead of washing out
        // over the light `.ultraThinMaterial` it used to sit on. The dark ground FORCES the F8 grey-on-frost
        // treatment here: the header/helper/no-Click text and the chip labels are all pushed to palette INK so
        // nothing disappears in light mode. The functional green/red coverage colours already read fine on dark.
        .background(
            StreamingTheme.Palette.bg.opacity(0.92),
            in: UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 0,
                                       bottomTrailingRadius: 0, topTrailingRadius: 16, style: .continuous)
        )
        .overlay(Rectangle().fill(StreamingTheme.Palette.hairline).frame(height: 1), alignment: .top)
        // The whole rack renders as if in dark mode, so any residual system-styled text (`.secondary`,
        // `Color.primary` on the chips) resolves to its LIGHT-on-dark variant regardless of the device's
        // light/dark setting — belt-and-suspenders for F18 so nothing washes out in light mode.
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - PublishMetrics — the ADR-0028 line + selection layout

private enum PublishMetrics {
    // The streaming line no longer has a fixed height — it FILLS the animation half of the Streams band (spec:
    // light-table-layout-spec.md), sizing to the parent-provided `halfH` via its GeometryReader. The glyph track
    // + Matrix rain adapt to the actual height, so there is no `lineHeight` constant any more.
    /// The sweeping glyph side (matches the teleport reconstitution glyph, 28).
    static let glyph: CGFloat = 28
    /// A selection chip's height + corner.
    static let chipHeight: CGFloat = 40
    static let chipCorner: CGFloat = 12
    /// Horizontal inset for the line content + the scroll row.
    static let padH: CGFloat = 12
}

// MARK: - StreamingLine — the ONE always-live consolidated streaming line (ADR-0028 §2.2)
//
// A single full-width line that carries EVERY in-flight publish sweep. It flattens `model.flowing` across all
// bands and draws each glyph riding the SAME line, each paced by its OWN real progress / timer — so N uploads
// to N armed streams sweep across this one line on staggered clocks (real uploads finish at different moments).
// An ambient Matrix rain runs whenever any stream is armed (the "it's live" cue). The line is also the teleport
// LANDING: it reports its centre — spread along the line per armed target id — via `TeleportGeometryKey`, so
// the publish drain pours from the strip down into THIS line and the destination glyph reconstitutes here.
private struct StreamingLine: View {
    @ObservedObject var model: LightTablePublishModel
    let frameLookup: (UUID) -> LightTableFrame?
    let thumbnail: (UUID) -> CGImage?

    @State private var dragOffset: CGFloat = 0

    /// The ambient Matrix rain's opacity when NO stream is armed (idle). Kept low so the always-on animation
    /// reads as a quiet "the surface is live" texture, not a loud armed state; it lifts to full when armed.
    private static let idleRainOpacity: Double = 0.28

    /// All in-flight glyphs across every band, tagged with their band id (for retract routing) — the single
    /// pool the one line draws. Order is deterministic-enough (dictionary iteration) for a first cut; the
    /// horizontal spread keeps simultaneous arrivals from stacking.
    private var allGlyphs: [(band: UUID, glyph: LightTableFlowingGlyph)] {
        model.flowing.flatMap { band, glyphs in glyphs.map { (band, $0) } }
    }

    /// Is ANY stream armed? Drives the ambient "it's live" Matrix rain on the one line.
    private var anyArmed: Bool { !model.armedClicks.isEmpty }

    var body: some View {
        // ONE SHARED ANIMATION CLOCK (MED-2). Every animated piece on this line — the ambient Matrix rain, each
        // in-flight RidingGlyph's beat timing + chase comet, and each ReconstitutingGlyph's teleport reveal —
        // used to host its OWN `TimelineView(.animation)`. On a multi-arm publish that meant N independent
        // per-frame drivers (N glyphs × their own clocks, plus the nested comet clocks), each waking the render
        // loop every frame — the redraw cost multiplied by the number of armed streams. Now a SINGLE
        // `TimelineView(.animation)` here owns the clock and pushes one `now` value down to all of them as a
        // plain parameter, so the whole line redraws ONCE per frame regardless of how many uploads are in
        // flight. The pieces are pure functions of `now` + their own model state, so the visuals are unchanged.
        TimelineView(.animation) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            ZStack(alignment: .leading) {
                // (1) The ambient Matrix rain edge to edge, BEHIND everything. SPEC: the streams animation must be
                //     PRESENT even when idle, so this runs ALWAYS — quietly when nothing is armed, and brighter
                //     (the "the streams are live" cue) once any stream is armed. Its own opacity carries the idle
                //     vs armed difference; the animation half is therefore never blank.
                MatrixFlowView(now: now)
                    .opacity(anyArmed ? 1 : Self.idleRainOpacity)
                    .animation(.easeInOut(duration: 0.3), value: anyArmed)
                    .allowsHitTesting(false)

                // (2) The sweeping glyphs — THE SINGLE RENDER SITE for every in-flight upload. Each glyph rides
                //     the ONE line, spread along it by a stable per-glyph lane offset so N simultaneous uploads
                //     sweep on parallel tracks (not stacked), each paced by its own real `progress` / phase.
                //     While a glyph is still `teleporting`, it draws the bottom-up reconstitution at its spread
                //     landing point, lock-synced to the drain off the SAME shared clock; it then rides normally
                //     once the teleport ends.
                GeometryReader { ch in
                    let glyphs = allGlyphs
                    ForEach(glyphs, id: \.glyph.id) { item in
                        // The landing/start point is keyed by the glyph's BAND id (its stable slot among the
                        // armed targets), NOT the array index — so the channel that pours to a band and the glyph
                        // that reconstitutes there always agree on the same point on the one line.
                        let land = landingPoint(for: item.band, size: ch.size)
                        if item.glyph.teleporting, let teleport = model.teleport {
                            let p = min(max((now - teleport.startedAt) / teleport.duration, 0), 1)
                            ReconstitutingGlyph(image: thumbnail(item.glyph.frameID), reveal: CGFloat(p),
                                                side: PublishMetrics.glyph, now: now)
                                .position(x: land.x, y: land.y)
                        } else {
                            let laneName = item.glyph.failureDetail?.destinationName
                                ?? model.name(for: item.band)
                            RidingGlyph(image: thumbnail(item.glyph.frameID),
                                        glyphID: item.glyph.id,
                                        phase: item.glyph.phase,
                                        progress: item.glyph.progress,
                                        isMyPhotos: item.band == model.myPhotosID,
                                        laneName: laneName,
                                        failureDetail: item.glyph.failureDetail,
                                        startX: land.x,
                                        laneWidth: ch.size.width,
                                        laneY: land.y,
                                        lineHeight: ch.size.height,
                                        side: PublishMetrics.glyph,
                                        now: now,
                                        onCatch: { withAnimation { model.retractFlowing(item.glyph, from: item.band) } },
                                        onFailureTap: { model.presentFailure(glyphID: item.glyph.id, in: item.band) })
                        }
                    }
                }
            }
        }
        // SPEC: the streaming line FILLS its half of the Streams band (`.frame(height: halfH)` on the parent) so
        // the animation half is never a thin strip in dead space. It was formerly pinned to a fixed 46pt line —
        // now the Matrix rain + glyph track size to the actual half via the GeometryReader above (glyph `laneY`
        // + the passed `lineHeight` derive from `ch.size`, so sweeps ride the taller line correctly).
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // An armed line gets a very faint white tint (the "live" wash); idle line flat.
        .background(anyArmed ? Color.white.opacity(0.025) : Color.clear)
        // Report the teleport LANDING geometry: every armed target id maps to a point ON THIS LINE, spread
        // along it per target so N arrivals reconstitute at distinct points rather than on top of one another.
        // ADR-0028: the channel pours from the strip down into the ONE line; the drain no longer fans out to
        // per-stream lane middles (there are none).
        .background {
            GeometryReader { g in
                let f = g.frame(in: .named(LightTableView.teleportSpace))
                var middles: [UUID: CGPoint] = [:]
                for id in orderedArmedTargets {
                    let p = landingPoint(for: id, size: f.size)
                    middles[id] = CGPoint(x: f.minX + p.x, y: f.minY + p.y)
                }
                return Color.clear.preference(key: TeleportGeometryKey.self,
                                              value: TeleportGeometry(laneMiddles: middles))
            }
        }
        .clipped()
        .overlay(Rectangle().fill(StreamingTheme.Palette.hairline2).frame(height: 1), alignment: .bottom)
        .accessibilityIdentifier("lt-streaming-line")
        .overlay {
            if let failure = model.presentedFailure {
                PublishFailureSheet(detail: failure,
                                    dragOffset: $dragOffset,
                                    onRetry: {
                                        if let frame = frameLookup(failure.frameID) {
                                            model.retryPresentedFailure(frame: frame)
                                        } else {
                                            model.dismissFailure()
                                            model.flash("That photo isn't on the Light Table anymore.")
                                        }
                                    },
                                    onDismiss: { model.dismissFailure() })
            }
        }
    }

    /// The armed destination ids in a stable order — the teleport targets the drain converges onto, spread along
    /// the line (My Photos first if armed, then the armed Clicks in id order). The teleport reads
    /// `laneMiddles[targetID]`, so reporting a point for every armed id covers whatever `flickPublish` targets.
    /// This SAME order assigns each band its slot index in `landingPoint`, so the channel target and the glyph
    /// reconstitution land on the same point.
    private var orderedArmedTargets: [UUID] {
        let myPhotos = model.armedClicks.contains(model.myPhotosID) ? [model.myPhotosID] : []
        let clicks = model.armedClicks.filter { $0 != model.myPhotosID }.sorted { $0.uuidString < $1.uuidString }
        return myPhotos + clicks
    }

    /// The landing/start point on the ONE line for a glyph belonging to `band`, keyed by the band's STABLE slot
    /// among `orderedArmedTargets` (NOT an array index, so the channel and the glyph agree). Slots spread across
    /// the left portion of the line (so each sweep still has rightward travel room) with a small vertical jitter
    /// so simultaneous sweeps don't perfectly stack. A glyph whose band isn't armed (a still-departing one) falls
    /// back to slot 0.
    private func landingPoint(for band: UUID, size: CGSize) -> CGPoint {
        let targets = orderedArmedTargets
        let slot = targets.firstIndex(of: band) ?? 0
        let count = max(1, targets.count)
        let frac = count > 1 ? CGFloat(slot) / CGFloat(count - 1) : 0   // 0…1 across the armed slots
        let usable = max(0, size.width - PublishMetrics.padH * 2 - PublishMetrics.glyph)
        let x = PublishMetrics.padH + PublishMetrics.glyph / 2 + frac * (usable * 0.35)
        let mid = size.height / 2
        let spread: CGFloat = min(10, size.height * 0.18)
        let y = mid + (frac - 0.5) * spread * 2
        return CGPoint(x: x, y: y)
    }
}

// MARK: - StreamSelection — the compact, row-major-wrapping pin + arm chip grid (ADR-0028 §2.3)
//
// One chip per the current photo's valid destination streams, in `validBands` order: pinned streams hold their
// slots (stable), unpinned streams reorder by faces-in-this-photo. Each chip pairs a PIN affordance
// (position/visibility — a tap pins/un-pins; Apple Photos shows pinned with no toggle) with the ARM switch (the
// separate publish toggle). The coverage count carries the red/green functional signal.
//
// LAYOUT (LT-2b): chips wrap ROW-MAJOR — left-to-right across the row, then onto a new row when the next chip
// won't fit. The grid lives inside a VERTICAL ScrollView, so a large number of destinations adds rows that scroll
// within the fixed polls half (the band-height contract is preserved: the rack still pins to `bandHeight` and the
// half stays `halfH`). This replaces the earlier column-major packing (three rows per column, horizontal scroll
// for more columns).
private struct StreamSelection: View {
    @ObservedObject var model: LightTablePublishModel
    let frame: LightTableFrame?
    /// The click-polls half height minus any no-Click note — chips wrap row-major and scroll vertically within it.
    let availableHeight: CGFloat

    /// Minimum chip width for the adaptive grid — as many chips as fit (each >= this) pack per row, then wrap.
    /// Two-to-three chips fit a normal phone width; further destinations wrap to new rows that scroll vertically.
    private static let minChipWidth: CGFloat = 150
    private static let rowSpacing: CGFloat = 6
    private static let padV: CGFloat = 6

    private var bands: [LightTablePublishBand] { model.validBands(for: frame) }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: Self.minChipWidth), spacing: Self.rowSpacing)],
                alignment: .leading,
                spacing: Self.rowSpacing
            ) {
                ForEach(bands) { band in
                    StreamChip(
                        band: band,
                        coverage: coverageCount(band),
                        chipColour: chipColour(band),
                        chipHeight: PublishMetrics.chipHeight,
                        pinUnchangeable: model.isPinUnchangeable(band.id),
                        armDisabled: !band.isMyPhotos && !band.streamingEnabled,
                        pulseTick: model.rejectionPulse,
                        onArmToggle: {
                            withAnimation(.easeInOut(duration: 0.12)) { model.toggleArm(band.id, for: frame) }
                        },
                        onPinToggle: {
                            withAnimation(.easeInOut(duration: 0.18)) { model.togglePin(band.id, for: frame) }
                        }
                    )
                }
            }
            .padding(.horizontal, PublishMetrics.padH)
            .padding(.vertical, Self.padV)
            .animation(.easeInOut(duration: 0.22), value: bands.map(\.id))
        }
        .frame(height: availableHeight, alignment: .top)
        .accessibilityIdentifier("lt-stream-selection")
    }

    /// The chip's per-photo recognised-face count (the number inside the coverage chip). 0 for Apple Photos.
    private func coverageCount(_ band: LightTablePublishBand) -> Int {
        if band.isMyPhotos { return 0 }
        guard let frame else { return 0 }
        return model.coverage(of: frame, in: band.id)
    }

    /// The coverage count carries the ENTIRE red/green signal (Apple Photos has no count, so it's never coloured):
    ///   - coverage > 0            → GREEN (faces present, regardless of armed state)
    ///   - coverage == 0 + armed   → RED (advisory: armed but no recognised faces — it still publishes)
    ///   - coverage == 0 + unarmed → grey (neutral)
    private func chipColour(_ band: LightTablePublishBand) -> Color {
        if coverageCount(band) > 0 { return StreamingTheme.Palette.go }
        if band.armed { return StreamingTheme.Palette.alert }
        return Color.secondary
    }
}

// MARK: - StreamChip — one selection chip: a name + coverage, a PIN affordance, and an ARM switch
//
// Compact, fixed-height. The PIN affordance (a small pin glyph, leading) toggles position/visibility; Apple
// Photos shows it filled + inert (unpinnable). The ARM switch (trailing) is the separate publish toggle. An
// armed chip gets a faint white wash; a pinned chip carries a brighter pin glyph.
private struct StreamChip: View {
    let band: LightTablePublishBand
    let coverage: Int
    let chipColour: Color
    /// Fixed chip height — row-major wrap uses the standard `PublishMetrics.chipHeight`; extra rows scroll
    /// vertically inside the polls half rather than each chip stretching to fill it.
    var chipHeight: CGFloat = PublishMetrics.chipHeight
    /// True for Apple Photos — the pin glyph shows filled and does not toggle (pinned + unpinnable).
    let pinUnchangeable: Bool
    /// True when streaming is off for this Click — the chip stays visible but the arm toggle is inert.
    let armDisabled: Bool
    let pulseTick: Int
    let onArmToggle: () -> Void
    let onPinToggle: () -> Void

    @State private var pulse: CGFloat = 1

    private var laneName: String { band.isMyPhotos ? "Apple Photos" : band.name }

    /// The name is ALWAYS monochrome (the red/green signal lives on the coverage count). Armed → primary, idle
    /// → secondary.
    private var labelColour: Color { band.armed ? Color.primary : Color.secondary }

    var body: some View {
        HStack(spacing: 8) {
            // PIN affordance (leading) — position/visibility. Apple Photos shows it filled + inert.
            Button(action: { if !pinUnchangeable { onPinToggle() } }) {
                Image(systemName: band.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(band.pinned ? Color.primary : Color.secondary)
                    .rotationEffect(.degrees(band.pinned ? 0 : 32))   // an un-pinned pin tilts; pinned sits upright
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(pinUnchangeable)
            .accessibilityLabel(pinUnchangeable ? "Pinned" : (band.pinned ? "Unpin" : "Pin"))
            .accessibilityIdentifier("lt-stream-pin-\(laneName)")

            HStack(spacing: 5) {
                Text(laneName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(labelColour)
                    .lineLimit(1)
                if !band.isMyPhotos {
                    CoverageChip(count: coverage, colour: chipColour)
                }
            }

            // ARM switch (trailing) — the separate publish toggle.
            MonochromeToggle(isOn: band.armed, disabled: armDisabled, onToggle: onArmToggle)
                .accessibilityIdentifier("lt-publish-arm-\(laneName)")
        }
        .padding(.horizontal, 11)
        .frame(height: chipHeight)
        .opacity(armDisabled ? 0.55 : 1)
        .background(
            RoundedRectangle(cornerRadius: PublishMetrics.chipCorner, style: .continuous)
                .fill(band.armed ? Color.white.opacity(0.05) : Color.white.opacity(0.015))
        )
        .overlay(
            RoundedRectangle(cornerRadius: PublishMetrics.chipCorner, style: .continuous)
                .stroke(band.pinned ? StreamingTheme.Palette.hairline : StreamingTheme.Palette.hairline2,
                        lineWidth: 1)
        )
        .scaleEffect(pulse)
        .contentShape(Rectangle())
        // A whole-chip tap arms/disarms (the switch is the explicit affordance; the chip body is a convenience).
        // The pin button consumes its own taps (a plain Button), so this never fires for a pin tap.
        .onTapGesture { if !armDisabled { onArmToggle() } }
        // The nothing-armed rejection pulses the chips once. Device-only feel — first pass.
        .onChange(of: pulseTick) { _, _ in
            withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1.04 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                withAnimation(.interpolatingSpring(stiffness: 600, damping: 10)) { pulse = 1 }
            }
        }
        .accessibilityIdentifier("lt-stream-chip-\(laneName)")
    }
}

// MARK: - MonochromeToggle — the arm switch, rendered MONOCHROME (never iOS-green)
//
// A standard iPhone switch shape (rounded track + sliding knob), but the ON track is near-white (the app's
// `lit`), the OFF track is grey — keeping the surface monochrome. Bound to the chip's armed state.
private struct MonochromeToggle: View {
    let isOn: Bool
    var disabled: Bool = false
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
        .onTapGesture { if !disabled { onToggle() } }
        .opacity(disabled ? 0.45 : 1)
        .accessibilityLabel("Arm")
        .accessibilityValue(isOn ? "on" : "off")
    }
}

// MARK: - ReconstitutingGlyph — the bottom-up teleport reveal of a sweeping glyph (lands on the ONE line)
//
// The in-line render of a glyph WHILE it is teleporting in: the destination thumbnail revealed from its BOTTOM
// up to fraction `reveal` (lock-synced to the photo's drain via the shared teleport `p`), with a bright scan
// line at the fill front + faint forming-glyphs above it. Sits at the glyph's spread landing point on the ONE
// streaming line, exactly where the same glyph then sweeps normally (RidingGlyph) once the teleport completes.
private struct ReconstitutingGlyph: View {
    let image: CGImage?
    /// 0 = nothing rebuilt yet; 1 = fully formed. Drives the bottom-up clip.
    let reveal: CGFloat
    let side: CGFloat
    /// The SHARED animation clock from `StreamingLine`'s single `TimelineView` (MED-2) — no per-glyph timeline.
    let now: TimeInterval
    private static let corner: CGFloat = 6
    private static let cell: CGFloat = 12
    private static let alphabet = Array("01ｱｲｳｴｵｶｷｸﾊﾋﾌ7F3A")

    var body: some View {
        Canvas { ctx, size in
            let r = max(0, min(1, reveal))
            let rect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            let fillH = size.height * r
            let frontY = size.height - fillH
            if let image, fillH > 0.5 {
                let revealed = CGRect(x: 0, y: frontY, width: size.width, height: fillH)
                ctx.drawLayer { layer in
                    layer.clip(to: Path(roundedRect: revealed, cornerRadius: Self.corner * min(1, r)))
                    layer.draw(Image(decorative: image, scale: 1, orientation: .up), in: rect)
                }
                var scan = Path()
                scan.move(to: CGPoint(x: 0, y: frontY))
                scan.addLine(to: CGPoint(x: size.width, y: frontY))
                ctx.stroke(scan, with: .color(.white.opacity(0.95)), lineWidth: 1.5)
            }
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
        .frame(width: side, height: side)
    }
}

// MARK: - CoverageChip — the free-standing "N face" coverage indicator beside the Click name
//
// NO box, NO brackets — just a bold count immediately followed by the app-icon face glyph, beside the name. The
// functional colour rides on the NUMBER + GLYPH themselves: GREEN faces-present, RED armed-but-empty (advisory),
// else neutral secondary.
private struct CoverageChip: View {
    let count: Int
    let colour: Color

    var body: some View {
        HStack(spacing: 3) {
            Text("\(count)")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(colour)
            IconFaceGlyph()
                .frame(width: 14, height: 14)
                .foregroundStyle(colour)
        }
        .accessibilityLabel("\(count) recognised")
    }
}

// MARK: - IconFaceGlyph — the fingerprint-face-in-shutter mark, lifted from the app icon
//
// A small reusable SwiftUI shape recreating the app-icon's face (ios/scripts/generate-app-icon.py): a round
// opening with two eyes, a straight vertical nose, and a gentle smile arc, drawn in the current foreground
// colour so it inherits the coverage colour.
struct IconFaceGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            let r = s / 2
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ZStack {
                Circle().stroke(lineWidth: max(0.8, s * 0.07))
                Circle().frame(width: s * 0.14, height: s * 0.14)
                    .position(x: c.x - 0.30 * r, y: c.y - 0.20 * r)
                Circle().frame(width: s * 0.14, height: s * 0.14)
                    .position(x: c.x + 0.30 * r, y: c.y - 0.20 * r)
                Capsule()
                    .frame(width: max(0.8, s * 0.06), height: s * 0.22)
                    .position(x: c.x, y: c.y + 0.04 * r)
                SmileArc()
                    .stroke(lineWidth: max(0.8, s * 0.06))
                    .frame(width: s * 0.40, height: s * 0.22)
                    .position(x: c.x, y: c.y + 0.34 * r)
            }
        }
    }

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

// MARK: - PublishFailureSheet — ToolCard-style popup for a frozen failed delivery glyph

private struct PublishFailureSheet: View {
    let detail: LightTablePublishFailureDetail
    @Binding var dragOffset: CGFloat
    let onRetry: () -> Void
    let onDismiss: () -> Void

    private var scrimFade: Double { Double(max(0, 1 - max(0, dragOffset) / 280)) }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.42 * scrimFade)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }

            card
                .offset(y: dragOffset)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .accessibilityIdentifier("lt-publish-failure-sheet")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 16) {
            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 40, height: 5)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { value in dragOffset = max(0, value.translation.height) }
                        .onEnded { value in
                            if value.translation.height > 80 || value.predictedEndTranslation.height > 180 {
                                onDismiss()
                            } else {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dragOffset = 0 }
                            }
                        }
                )

            Text(detail.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)

            Text("To \(detail.destinationName)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .textCase(.uppercase)
                .tracking(0.4)

            Text(detail.message)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)

            if let technical = detail.technicalDetail, !technical.isEmpty {
                Text(technical)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.35))
                    .lineLimit(2)
            }

            HStack(spacing: 12) {
                Button(action: onDismiss) {
                    Text("Not now")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lt-publish-failure-dismiss")

                Button(action: onRetry) {
                    Text("Retry")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(Color.black.opacity(0.88))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lt-publish-failure-retry")
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            StreamingTheme.Palette.bg.opacity(0.96),
            in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 0,
                                       bottomTrailingRadius: 0, topTrailingRadius: 18, style: .continuous)
        )
        .ignoresSafeArea(edges: .bottom)
    }
}

// MARK: - RidingGlyph — the UNIFIED 3-beat publish glyph that SWEEPS the ONE line: PREP → TRAVEL → ACK
//
// ADR-0028: the published copy RIDES ALONG the one streaming line — its x-POSITION sweeps from its spread start
// (`startX`, where it reconstituted) toward the right edge, bracketed by a prep ring (entering) and an ack ring
// (confirming). Every in-flight upload draws one of these on the SAME line, each on its own clock.
//
// THE BEATS (mapped onto the model's existing phases):
//   1. PREP   (`.sealing`)  — the glyph SITS at `startX` with a prep ring.
//   2. TRAVEL (`.uploading`) — the glyph SWEEPS from `startX` → the line's right edge, x interpolated by
//      `progress` (0 = start, 1 = edge). The border is FULL the whole ride; POSITION is the progress indicator.
//   3. ACK    (`.chasing`)  — the glyph RESTS at the right edge with an ack ring, then DEPARTS (`.delivered`
//      glide-off) or FREEZES + error badge on failure.
//
// WHAT DIFFERS PER STREAM — only the PROGRESS SOURCE + the PREP/ACK INDICATOR (`isMyPhotos`):
//   - CLICK STREAMS: travel `progress` is the REAL relay byte % (the ride takes exactly as long as the upload).
//     PREP + ACK are INDETERMINATE — a lapping chase comet (beat length unknown).
//   - APPLE PHOTOS: travel `progress` is the SIMULATED 1/3/1 ramp; PREP + ACK are DETERMINATE rings that fill
//     0→1. Depart still gates on the REAL save (fail-loud).
//
// An upward grab cancels the in-flight publish/save (the model decides cancel vs durable Retract).
private struct RidingGlyph: View {
    let image: CGImage?
    let glyphID: UUID
    let phase: LightTableFlowingGlyph.Phase
    /// 0→1 along the line. Source: the REAL relay byte % for streams, the SIMULATED ramp for Apple Photos.
    let progress: Double
    let isMyPhotos: Bool
    let laneName: String
    let failureDetail: LightTablePublishFailureDetail?
    /// The glyph's x at TRAVEL START — its spread landing point on the one line (where it reconstituted).
    let startX: CGFloat
    let laneWidth: CGFloat
    /// The glyph's y track on the line (a small per-glyph spread so simultaneous sweeps don't stack).
    let laneY: CGFloat
    /// The ACTUAL streaming-line height (the animation half of the Streams band). The glyph frames itself to this
    /// so its `.position(y: laneY)` lands correctly now that the line fills its half rather than a fixed 46pt.
    let lineHeight: CGFloat
    let side: CGFloat
    /// The SHARED animation clock from `StreamingLine`'s single `TimelineView` (MED-2). All N glyphs read this
    /// ONE clock instead of each hosting its own `TimelineView(.animation)`, so the line redraws once per frame
    /// no matter how many uploads are in flight. `timeIntervalSinceReferenceDate`, matching the old per-glyph
    /// `timeline.date.timeIntervalSinceReferenceDate`.
    let now: TimeInterval
    let onCatch: () -> Void
    let onFailureTap: () -> Void

    @State private var grab: CGSize = .zero
    @State private var phaseEnteredAt: TimeInterval = CFAbsoluteTimeGetCurrent()

    /// The glyph's x at TRAVEL END — the RIGHT end of the line (sweep rightward, off the right edge — the "sent"
    /// direction, matching the WhatsApp two-ticks-off-the-right metaphor).
    private var travelEndX: CGFloat { laneWidth - Self.travelEdgeInset - side / 2 }
    private static let travelEdgeInset: CGFloat = 6
    private static let departGlide: CGFloat = 64
    /// Matches `RingNavShell.edgeStripWidth` (F14) — failed glyphs inset left of the trailing cross-drag strip so
    /// the red badge tap target isn't swallowed by the ring's full-height edge hit zone.
    private static let ringEdgeStripWidth: CGFloat = 32
    private static let failedEdgeClearance: CGFloat = 8

    private static let prepRingDuration: Double = 1.0 * LightTablePublishModel.publishSlowmo
    private static let ackRingDuration: Double = 1.0 * LightTablePublishModel.publishSlowmo

    private static let corner: CGFloat = 6
    private static let cometLength: Double = 0.22
    private static let cometLapsPerSecond: Double = 0.85 / LightTablePublishModel.publishSlowmo

    private var failed: Bool { phase == .failed }
    private var chasing: Bool { !isMyPhotos && (phase == .sealing || phase == .chasing) }

    var body: some View {
        // Reads the SHARED `now` (MED-2) — no own `TimelineView`. The piece is a pure function of `now`, the
        // model phase/progress, and `phaseEnteredAt`, so the visuals are identical to the per-glyph clock.
        let elapsed = max(0, now - phaseEnteredAt)
        let x = glyphX()
        let ring = ringFraction(elapsed: elapsed)
        glyphCore(ring: ring)
            .overlay(alignment: .topTrailing) { glyphBadge }
            .position(x: x, y: laneY)
            .animation(failed ? nil : .easeInOut(duration: 0.18), value: x)
            .onChange(of: phase) { _, _ in phaseEnteredAt = CFAbsoluteTimeGetCurrent() }
            .onAppear { phaseEnteredAt = CFAbsoluteTimeGetCurrent() }
    }

    /// The glyph's x for the current beat: PREP sits at `startX`, TRAVEL sweeps start→end by `progress`, ACK
    /// rests at the end, DELIVERED glides past the end (off the line), FAILED freezes inset from the right edge
    /// so the red badge clears F14's trailing cross-drag strip.
    private func glyphX() -> CGFloat {
        let endX = max(startX, travelEndX)
        switch phase {
        case .sealing:
            return startX
        case .uploading:
            return startX + (endX - startX) * CGFloat(min(max(progress, 0), 1))
        case .chasing:
            return endX
        case .failed:
            let safeEnd = laneWidth - Self.ringEdgeStripWidth - Self.failedEdgeClearance - side / 2
            return min(endX, max(startX, safeEnd))
        case .delivered:
            return endX + Self.departGlide
        }
    }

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

    @ViewBuilder private func glyphCore(ring: Double) -> some View {
        glyphImage
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                .strokeBorder(StreamingTheme.Palette.hairline, lineWidth: 1))
            .overlay(
                RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                    .trim(from: 0, to: max(0.001, ring))
                    .stroke(failed ? StreamingTheme.Palette.alert : StreamingTheme.Palette.lit,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            )
            .overlay { if chasing { chaseComet } }
            .offset(grab)
            .gesture(catchDragGesture)
            .accessibilityIdentifier("lt-publish-glyph")
    }

    /// The top-trailing badge — mounted OUTSIDE `glyphCore`'s drag gesture so a failed-state tap isn't starved.
    @ViewBuilder private var glyphBadge: some View {
        if failed {
            Button(action: onFailureTap) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(StreamingTheme.Palette.alert)
                    .padding(3)
                    .background(Circle().fill(Color.black.opacity(0.6)))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delivery to \(laneName) failed — tap for details")
            .accessibilityIdentifier("lt-publish-failure-badge")
        } else {
            Image(systemName: "arrow.uturn.up")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(Color.white)
                .padding(2).background(Circle().fill(Color.black.opacity(0.5)))
                .padding(1)
        }
    }

    /// Upward grab to catch/retract. Lives on `glyphCore` only — the failure badge overlay sits above it.
    private var catchDragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in grab = v.translation }
            .onEnded { v in
                if v.translation.height < -22 { onCatch() }
                grab = .zero
            }
    }

    @ViewBuilder private var glyphImage: some View {
        if let image {
            Image(decorative: image, scale: 1, orientation: .up)
                .resizable().scaledToFill()
        } else {
            StreamingTheme.Palette.panel2
        }
    }

    @ViewBuilder private var chaseComet: some View {
        // Driven by the SHARED `now` (MED-2) — no nested per-glyph `TimelineView` (the comet was the second
        // per-frame clock each chasing glyph used to host).
        let head = (now * Self.cometLapsPerSecond).truncatingRemainder(dividingBy: 1)
        let tailEnd = head + Self.cometLength
        ZStack {
            cometArc(from: head, to: min(tailEnd, 1))
            if tailEnd > 1 { cometArc(from: 0, to: tailEnd - 1) }
        }
    }

    private func cometArc(from: Double, to: Double) -> some View {
        RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
            .trim(from: from, to: to)
            .stroke(StreamingTheme.Palette.litBright,
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
    }
}

#if DEBUG
// MARK: - Previews — exercise the failed-glyph popup in isolation (build 1115)
//
// A real publish failure needs a live relay error; these previews stand up the `RidingGlyph` in its `.failed`
// phase directly so the tap-on-red-icon → alert popup can be verified in the canvas without driving a real
// upload. The two variants cover a Click-stream failure (a relay error reason) and a My Photos save failure.
private struct RidingGlyphPreviewHarness: View {
    let isMyPhotos: Bool
    let laneName: String
    let failureDetail: LightTablePublishFailureDetail

    @State private var dragOffset: CGFloat = 0
    @State private var presented: LightTablePublishFailureDetail?

    var body: some View {
        ZStack {
            StreamingTheme.Palette.bg.opacity(0.92).ignoresSafeArea()
            RidingGlyph(image: nil,
                        glyphID: failureDetail.glyphID,
                        phase: .failed,
                        progress: 0.62,
                        isMyPhotos: isMyPhotos,
                        laneName: laneName,
                        failureDetail: failureDetail,
                        startX: 40,
                        laneWidth: 360,
                        laneY: 60,
                        lineHeight: 120,
                        side: PublishMetrics.glyph,
                        now: 0,
                        onCatch: {},
                        onFailureTap: { presented = failureDetail })
        }
        .frame(width: 360, height: 120)
        .environment(\.colorScheme, .dark)
        .overlay {
            if let detail = presented {
                PublishFailureSheet(detail: detail,
                                    dragOffset: $dragOffset,
                                    onRetry: { presented = nil },
                                    onDismiss: { presented = nil })
            }
        }
    }
}

#Preview("Failed glyph — Click stream") {
    RidingGlyphPreviewHarness(isMyPhotos: false,
                              laneName: "New school Click",
                              failureDetail: LightTablePublishFailureDetail(
                                glyphID: UUID(), frameID: UUID(), bandID: UUID(),
                                destinationName: "New school Click", isMyPhotos: false,
                                title: "Click key out of date",
                                message: "This Click's encryption key changed while you were publishing.",
                                technicalDetail: nil, shortSummary: "group key out of date"))
}

#Preview("Failed glyph — My Photos") {
    RidingGlyphPreviewHarness(isMyPhotos: true,
                              laneName: "My Photos",
                              failureDetail: LightTablePublishFailureDetail(
                                glyphID: UUID(), frameID: UUID(), bandID: UUID(),
                                destinationName: "My Photos", isMyPhotos: true,
                                title: "Couldn't save to My Photos",
                                message: "myClick couldn't write this photo to Apple Photos.",
                                technicalDetail: nil, shortSummary: "nothing was written"))
}
#endif
