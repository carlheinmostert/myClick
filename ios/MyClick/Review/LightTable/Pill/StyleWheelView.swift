// Radial style wheel — device build for on-glass review (supersedes the flat rack).
import SwiftUI
import CoreGraphics

/// THE RADIAL STYLE WHEEL (Obscure Styles v2) — replaces the flat `StyleRackView`. A SOLID DONUT
/// overlaid on the Light Table photo, anchored off to ONE SIDE so the obscured subject stays visible:
/// a filled center CORE disc + ONE concentric ring of touching WEDGE segments (annular sectors, no
/// gaps). It reproduces `wheel-proto-8.html` natively:
///
///   - Root ring wedges: App default · Mosaic · Painterly · Sticker. Root core = the painter's-palette
///     Styles mark (matching the pill).
///   - Each non-sticker wedge is filled with a LIVE PREVIEW of that look on the SAME synthetic sample
///     face the Settings picker uses (`SyntheticFace.swatch`), so the wheel and Settings are identical
///     and the render is cheap + cached. Sticker wedges are GLYPH-ONLY on a plain grey backing.
///   - DRILL-BY-RECENTER, always two levels, CONSTANT radius: tapping a category wedge slides its
///     preview into the core and re-divides the ring into its variants; the core then steps BACK.
///   - SINGLE tap a leaf = apply the look to the current photo (live re-render), wheel STAYS OPEN.
///     DOUBLE tap a leaf = commit + close the wheel (untoggles the Styles pill). A scrim tap dismisses.
///   - Selected leaf gets the single BLUE accent; the rest is grey chrome. Bloom scale-in on open and
///     on every re-center.
///
/// The navigation lives in the pure `StyleWheelModel`; this view is a thin renderer + gesture surface.
/// It drives the SAME per-photo override + live re-render the flat rack drove (`onSelect`/`onClear`),
/// plus `onCommit` (double-tap) which closes the wheel.
struct StyleWheelView: View {
    /// The current photo's EFFECTIVE style (override or app default) — the applied look on open.
    let selected: ObscureStyle
    /// The app-wide default look — what the App default wedge applies / previews.
    let appDefault: ObscureStyle
    /// Apply a look (single tap): the host pins the per-photo override + live re-renders. Wheel stays open.
    let onSelect: (ObscureStyle) -> Void
    /// Commit a look (double tap): apply if needed, then CLOSE the wheel (untoggle the Styles pill).
    let onCommit: (ObscureStyle) -> Void
    /// A tap on the dimming scrim: dismiss the wheel WITHOUT committing (same as the pill toggle off).
    let onDismiss: () -> Void

    @State private var model: StyleWheelModel
    /// Bumped on every re-center so the ring + core replay their bloom / scale-in (proto's blooming).
    @State private var bloomToken = 0
    /// FIX 2 — the wheel's live positional offset from its resting anchor, driven by dragging the core.
    /// The whole wheel (core + ring + banner) rides this; clamped so its bounding circle stays on-screen.
    @State private var wheelOffset: CGSize = .zero
    /// The offset committed before the current drag began (so a drag accumulates from the last resting spot).
    @State private var dragBaseOffset: CGSize = .zero
    /// FIX 3 — whether a style has been selected/applied this session, so the banner only shows on selection.
    @State private var hasSelection = false

    init(selected: ObscureStyle,
         appDefault: ObscureStyle,
         onSelect: @escaping (ObscureStyle) -> Void,
         onCommit: @escaping (ObscureStyle) -> Void,
         onDismiss: @escaping () -> Void) {
        self.selected = selected
        self.appDefault = appDefault
        self.onSelect = onSelect
        self.onCommit = onCommit
        self.onDismiss = onDismiss
        // Reopen at the applied leaf's level (proto's openWheel), seeded from the effective style.
        var m = StyleWheelModel(appDefault: appDefault, applied: selected)
        if case .category(let cat) = m.reopenLevel { m.drill(into: cat) }
        _model = State(initialValue: m)
        // Show the banner on open when a non-default look is already applied to this photo (it reflects the
        // currently-applied style); the bare app default opens with no banner until the user picks something.
        _hasSelection = State(initialValue: selected != appDefault)
    }

    // MARK: geometry (proto: 560 x 408, donut centred at 430,200 — right-of-centre so the subject shows)

    private static let designW: CGFloat = 560
    private static let designH: CGFloat = 408
    private static let designCX: CGFloat = 430
    private static let designCY: CGFloat = 200
    private static let rCore: CGFloat = 44
    private static let rIn: CGFloat = 47
    private static let rOut: CGFloat = 110

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / Self.designW, geo.size.height / Self.designH)
            // Anchor the donut on the trailing side, vertically centred, so the (left) subject stays clear.
            let restingCenter = CGPoint(x: geo.size.width - (Self.designW - Self.designCX) * scale,
                                        y: geo.size.height / 2)
            // FIX 2 — the live center is the resting anchor plus the (clamped) drag offset.
            let center = CGPoint(x: restingCenter.x + wheelOffset.width,
                                 y: restingCenter.y + wheelOffset.height)
            let rCore = Self.rCore * scale
            let rIn = Self.rIn * scale
            let rOut = Self.rOut * scale

            ZStack {
                // SCRIM — a soft dim behind the wheel so the grey chrome reads over the photo. A tap on the
                // scrim (OUTSIDE the wheel) dismisses WITHOUT commit; the wheel's own footprint swallows taps
                // (FIX 1) so nothing under it fires.
                Rectangle()
                    .fill(Color.black.opacity(0.28))
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }
                    .accessibilityIdentifier("styleWheel.scrim")

                // FIX 1 — SWALLOW LAYER. An invisible disc over the wheel's whole bounding circle consumes
                // every tap in the wheel's footprint (ring, core, AND the transparent gaps between wedges), so
                // a tap that misses a wedge never falls through to a face marker / the photo beneath. It sits
                // ABOVE the scrim and BELOW the interactive ring/core, which still take their own taps first.
                Circle()
                    .fill(Color.clear)
                    .contentShape(Circle())
                    .frame(width: rOut * 2, height: rOut * 2)
                    .position(center)
                    .onTapGesture { /* consume — do nothing, keep the wheel open */ }
                    .accessibilityIdentifier("styleWheel.swallow")

                // RING of touching wedges. A fresh identity per level replays the bloom / scale-in.
                ring(center: center, rIn: rIn, rOut: rOut)
                    .id(ringIdentity)
                    .transition(.scale(scale: 0.82).combined(with: .opacity))

                // CORE disc (center) — palette mark at root; category preview at drill. TAP = back; DRAG = move.
                core(center: center, r: rCore, restingCenter: restingCenter, rOut: rOut, containerSize: geo.size)
                    .id(coreIdentity)
                    .transition(.scale(scale: 1.5).combined(with: .opacity))

                // FIX 3 — the SELECTION BANNER. A compact pill just above the wheel, shown only once a style
                // has been applied this session, reading "Variant · Category" (or "App default"). No text on
                // any tile — this is the only identifying copy in the wheel.
                if hasSelection {
                    selectionBanner
                        .position(x: center.x, y: max(20, center.y - rOut - 22))
                        .accessibilityIdentifier("styleWheel.banner")
                }
            }
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: ringIdentity)
        }
        .accessibilityIdentifier("styleWheel")
    }

    /// FIX 3 — the compact selection banner content (a small dark pill with the current look's name).
    private var selectionBanner: some View {
        Text(model.bannerText)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color(white: 0.97))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.92))
            )
            .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
            .fixedSize()
    }

    /// A fresh identity per level so SwiftUI replays the bloom/scale-in transition on every re-center.
    private var ringIdentity: String {
        switch model.level {
        case .root: return "root.\(bloomToken)"
        case .category(let c): return "cat.\(c.rawValue).\(bloomToken)"
        }
    }
    private var coreIdentity: String { ringIdentity + ".core" }

    // MARK: ring

    @ViewBuilder
    private func ring(center: CGPoint, rIn: CGFloat, rOut: CGFloat) -> some View {
        let wedges = model.ringWedges
        let n = wedges.count
        ZStack {
            ForEach(Array(wedges.enumerated()), id: \.element.id) { idx, wedge in
                let a0 = Double(idx) / Double(n) * 360.0
                let a1 = Double(idx + 1) / Double(n) * 360.0
                let mid = (a0 + a1) / 2
                wedgeView(wedge, center: center, rIn: rIn, rOut: rOut, a0: a0, a1: a1, mid: mid)
            }
        }
    }

    @ViewBuilder
    private func wedgeView(_ wedge: StyleWheelWedge, center: CGPoint,
                           rIn: CGFloat, rOut: CGFloat, a0: Double, a1: Double, mid: Double) -> some View {
        let path = sectorPath(center: center, a0: a0, a1: a1, rIn: rIn, rOut: rOut)

        ZStack {
            // Dark backing so any transparent PNG edge reads as a face, not a hole.
            path.fill(Color(red: 0.23, green: 0.23, blue: 0.235))

            // FILL: live sample-face swatch for image looks; glyph-only for stickers. FIX 3 — the wedge is
            // now PURELY VISUAL: no label text, no "more inside" dot. Style wedges identify by their preview
            // swatch, sticker wedges by their glyph; the selected look is named in the banner, not on the tile.
            wedgeFill(wedge, center: center, rIn: rIn, rOut: rOut, mid: mid)
                .clipShape(path)

            // The single BLUE accent lives on the selected wedge's outline; every other edge is thin grey.
            path.stroke(wedge.selected ? Color.accentColor : Color.white.opacity(0.32),
                        style: StrokeStyle(lineWidth: wedge.selected ? 2.5 : 1.25, lineJoin: .round))
        }
        // The whole sector is the hit target; single tap = intent, double tap = commit (leaf only).
        .contentShape(path)
        .onTapGesture(count: 2) { handleDouble(wedge) }
        .onTapGesture(count: 1) { handleSingle(wedge) }
        .accessibilityIdentifier("styleWheel.wedge.\(wedge.preview.token)")
        .accessibilityLabel("\(wedge.label)\(wedge.selected ? ", selected" : "")")
    }

    @ViewBuilder
    private func wedgeFill(_ wedge: StyleWheelWedge, center: CGPoint,
                           rIn: CGFloat, rOut: CGFloat, mid: Double) -> some View {
        let band = rOut - rIn
        let faceCenter = polar(center: center, r: (rIn + rOut) / 2, deg: mid)
        if let glyph = wedge.stickerGlyph {
            // GLYPH-ONLY sticker preview on a plain neutral backing (no sample face) — proto's rule.
            ZStack {
                Rectangle().fill(Color(red: 0.24, green: 0.24, blue: 0.255))
                StyleWheelGlyph(glyph: glyph)
                    .frame(width: max(26, band * 0.7), height: max(26, band * 0.7))
                    .position(faceCenter)
            }
        } else if let cg = StyleWheelSwatchCache.shared.swatch(for: wedge.preview) {
            // LIVE sample-face swatch, scaled so the face fills the band, centred at the wedge centroid.
            let side = band * 1.55
            Image(decorative: cg, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: side, height: side)
                .position(faceCenter)
        } else {
            Rectangle().fill(Color(red: 0.23, green: 0.23, blue: 0.24))
        }
    }

    // MARK: core

    @ViewBuilder
    private func core(center: CGPoint, r: CGFloat,
                      restingCenter: CGPoint, rOut: CGFloat, containerSize: CGSize) -> some View {
        let plate = Circle().path(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        ZStack {
            // Category preview behind a dim plate; nothing at root (the mark sits on the bare disc).
            if let preview = model.corePreview {
                coreSwatch(preview, center: center, r: r - 3)
                Circle()
                    .fill(Color.black.opacity(0.5))
                    .frame(width: (r - 3) * 2, height: (r - 3) * 2)
                    .position(center)
            }

            // The disc face + ring (blue when the applied look lives under the current center + not root).
            Circle()
                .fill(Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.92))
                .opacity(model.corePreview == nil ? 1 : 0)   // solid only at root; else the swatch shows through
                .frame(width: r * 2, height: r * 2)
                .position(center)
            Circle()
                .stroke((model.coreGoesBack && model.appliedUnderCurrentCenter) ? Color.accentColor
                        : Color.white.opacity(0.4), lineWidth: 1.5)
                .frame(width: r * 2, height: r * 2)
                .position(center)

            // FIX 3 — the core carries NO text. At root it is the palette Styles mark; drilled, the category's
            // live preview swatch (already drawn above) identifies it. No category name, no "Back" label.
            if model.corePreview == nil {
                Image(systemName: "paintpalette")
                    .font(.system(size: r * 0.9, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .position(center)
            }
        }
        .contentShape(plate)
        // FIX 2 — DRAG the core to move the whole wheel; a small TAP still steps BACK. The drag uses a
        // minimum distance so a tap (< that) resolves to back, and a real drag moves the wheel, clamped so
        // the wheel stays on-screen. `.highPriorityGesture` on the drag keeps it from being starved by the
        // ring's wedge taps (the known SwiftUI gesture-starvation issue in this codebase); the tap is a
        // simultaneous gesture so the two coexist on the same disc.
        .highPriorityGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { value in
                    wheelOffset = StyleWheelDrag.clamp(
                        translation: CGSize(width: dragBaseOffset.width + value.translation.width,
                                            height: dragBaseOffset.height + value.translation.height),
                        restingCenter: restingCenter, rOut: rOut, in: containerSize)
                }
                .onEnded { _ in dragBaseOffset = wheelOffset }
        )
        .simultaneousGesture(TapGesture().onEnded { handleCoreTap() })
        .accessibilityIdentifier("styleWheel.core")
        .accessibilityLabel(model.coreGoesBack ? "Back" : "Styles")
    }

    @ViewBuilder
    private func coreSwatch(_ style: ObscureStyle, center: CGPoint, r: CGFloat) -> some View {
        if case .sticker(let g) = style {
            ZStack {
                Circle().fill(Color(red: 0.24, green: 0.24, blue: 0.255))
                StyleWheelGlyph(glyph: g).frame(width: r * 1.3, height: r * 1.3)
            }
            .frame(width: r * 2, height: r * 2)
            .clipShape(Circle())
            .position(center)
        } else if let cg = StyleWheelSwatchCache.shared.swatch(for: style) {
            Image(decorative: cg, scale: 1)
                .resizable()
                .interpolation(.none)
                .scaledToFill()
                .frame(width: r * 2, height: r * 2)
                .clipShape(Circle())
                .position(center)
        } else {
            Circle().fill(Color(red: 0.23, green: 0.23, blue: 0.24))
                .frame(width: r * 2, height: r * 2)
                .position(center)
        }
    }

    // MARK: gesture handling

    private func handleSingle(_ wedge: StyleWheelWedge) {
        switch model.tapIntent(for: wedge) {
        case .drill(let cat):
            withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) {
                model.drill(into: cat)
            }
            bloomToken += 1
        case .apply(let style):
            model.apply(style)
            hasSelection = true
            onSelect(style)
        }
    }

    private func handleDouble(_ wedge: StyleWheelWedge) {
        // Double-tap only commits on a LEAF; on a category it degrades to the drill (its single handler).
        if case .apply(let style) = model.tapIntent(for: wedge) {
            model.apply(style)
            hasSelection = true
            onCommit(style)
        }
    }

    private func handleCoreTap() {
        guard model.coreGoesBack else { return }   // inert at root; never closes
        withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) {
            model.back()
        }
        bloomToken += 1
    }

    // MARK: sector geometry

    /// A point on a circle around `center`, `deg` measured clockwise from 12 o'clock (proto convention).
    private func polar(center: CGPoint, r: CGFloat, deg: Double) -> CGPoint {
        let a = (deg - 90) * .pi / 180
        return CGPoint(x: center.x + r * CGFloat(cos(a)), y: center.y + r * CGFloat(sin(a)))
    }

    /// One annular sector (wedge) spanning [a0,a1] degrees between radii rIn/rOut — a filled donut slice.
    private func sectorPath(center: CGPoint, a0: Double, a1: Double, rIn: CGFloat, rOut: CGFloat) -> Path {
        var p = Path()
        let sa0 = Angle(degrees: a0 - 90)
        let sa1 = Angle(degrees: a1 - 90)
        p.move(to: polar(center: center, r: rIn, deg: a0))
        p.addLine(to: polar(center: center, r: rOut, deg: a0))
        p.addArc(center: center, radius: rOut, startAngle: sa0, endAngle: sa1, clockwise: false)
        p.addLine(to: polar(center: center, r: rIn, deg: a1))
        p.addArc(center: center, radius: rIn, startAngle: sa1, endAngle: sa0, clockwise: true)
        p.closeSubpath()
        return p
    }
}

/// A friendly sticker glyph drawn at wedge scale — the app's bundled vector sticker art if present,
/// falling back to a themed SF Symbol so the wheel is never blank (identifiability is the point).
struct StyleWheelGlyph: View {
    let glyph: ObscureStyle.StickerGlyph

    var body: some View {
        if let ui = UIImage(named: StickerGlyphLoader.assetName(for: glyph)) {
            Image(uiImage: ui).resizable().scaledToFit()
        } else {
            Image(systemName: fallbackSymbol)
                .resizable().scaledToFit()
                .foregroundStyle(fallbackColor)
        }
    }

    private var fallbackSymbol: String {
        switch glyph {
        case .smiley: return "face.smiling.fill"
        case .star:   return "star.fill"
        case .heart:  return "heart.fill"
        }
    }
    private var fallbackColor: Color {
        switch glyph {
        case .smiley: return Color(red: 0.95, green: 0.79, blue: 0.30)
        case .star:   return Color(red: 0.95, green: 0.79, blue: 0.30)
        case .heart:  return Color(red: 0.88, green: 0.32, blue: 0.31)
        }
    }
}

/// A tiny process-wide cache of the Settings sample-face swatches (`SyntheticFace.swatch`) keyed by
/// style token, so the wheel's wedge + core fills are the SAME render Settings shows and are computed
/// once. The renders are cheap (a small CoreImage pass) and deterministic, so a synchronous first-touch
/// build is fine for the handful of styles in the wheel.
final class StyleWheelSwatchCache {
    static let shared = StyleWheelSwatchCache()
    private var cache: [String: CGImage] = [:]
    private static let side = 128

    func swatch(for style: ObscureStyle) -> CGImage? {
        if case .sticker = style { return nil }   // stickers are glyph-only, never a swatch
        if let hit = cache[style.token] { return hit }
        guard let cg = SyntheticFace.swatch(style: style, side: Self.side) else { return nil }
        cache[style.token] = cg
        return cg
    }
}
