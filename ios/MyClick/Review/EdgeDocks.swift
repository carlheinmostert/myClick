// MyClick/Review/EdgeDocks.swift
import SwiftUI

/// The sorting-table edge docks (issue #38). The review screen IS a sorting table and the photo is a
/// document: the TOP edge is Discard (the shredder) and the BOTTOM edge is Save (the filing cabinet).
/// Up = discard, down = save, left/right = browse. This replaces the old centred/floating Save+Discard
/// capsule controls.
///
/// Each dock is a single FULL-WIDTH bar pinned flush to its screen edge. The WHOLE bar is the tap
/// target and triggers its action. It is a clean icon + label button — no slot, no drawer, no
/// skeuomorphism.
///
/// **Greyscale rolled-lip shading** (build-65 feedback, #38): the coral/orange fill is GONE. Each dock
/// is a vertical greyscale gradient — DARK at the INNER (photo-facing) edge -> WHITE at the OUTER
/// (screen) edge, i.e. white at the edge the photo falls TOWARD. Top dock: white at the top (screen)
/// edge, dark at the bottom (photo) edge. Bottom dock: white at the bottom (screen) edge, dark at the
/// top (photo) edge. A soft cast-shadow "precipice" still falls onto the photo at the inner edge (it is
/// a shadow, not coral) and DEEPENS as the photo goes over (`armed`). The icon + label sit on the dark
/// inner half, so they are white with a subtle shadow for legibility against the dark->white sweep.
enum DockShading {
    /// The dark inner-edge tone (photo-facing). NOT pure black — a soft charcoal so the inner edge eases
    /// in gently with no discrete black band (build-66 fix). The cast shadow (below) supplies the
    /// "precipice" depth; the gradient itself need not bottom out at black.
    static let inner = Color(white: 0.16)
    /// The white outer-edge tone (screen edge — the edge the photo falls toward).
    static let outer = Color(white: 0.98)

    /// Number of interior stops used to build the EASE-IN luminance ramp (build-66 fix). The previous
    /// 3-stop linear gradient left a discrete black line at the dark (inner) end. We now place many stops
    /// whose POSITIONS follow a gamma curve so the change is gentle near the dark inner edge and
    /// accelerates "faster and faster" toward white at the outer edge — no hard black band, the rate of
    /// lightening increasing toward white.
    static let rampStops = 10
    /// Ease-in exponent (gamma). > 1 biases the lightening toward the WHITE (outer) end: near the dark
    /// inner edge successive stops are luminance-close (subtle), then they pull apart toward white.
    static let rampGamma: Double = 2.4

    /// The non-linear (ease-in) luminance ramp from the OUTER (white, screen) edge to the INNER (dark,
    /// photo) edge. Stop `k` of `rampStops` sits at parametric position `t = k/(rampStops-1)` measured
    /// from the white end; its luminance follows a gamma curve so the dark end ramps in gently (no
    /// discrete black edge) and lightening accelerates toward white. Built once and reused by both docks.
    static var rampGradientStops: [Gradient.Stop] {
        let innerL = 0.16   // matches `inner`
        let outerL = 0.98   // matches `outer`
        return (0..<rampStops).map { k in
            let t = Double(k) / Double(rampStops - 1)          // 0 at white (outer) -> 1 at dark (inner)
            // We want the luminance to change SLOWLY near the dark (inner) edge — so successive dark-end
            // stops are luminance-close and there is no discrete black band — and FASTER toward the white
            // (outer) edge. `eased = (1 - t)^gamma` (gamma > 1) is flat as t -> 1 (gentle near dark) and
            // steep as t -> 0 (accelerating toward white). It runs 1 at white -> 0 at dark.
            let eased = pow(1.0 - t, rampGamma)
            let lum = innerL + (outerL - innerL) * eased
            return Gradient.Stop(color: Color(white: lum), location: t)
        }
    }

    // Cast-shadow geometry — the soft "precipice" the dock throws onto the photo at its inner edge.
    // Ported from the prototype's applyShade() at t = 0.70 (these are about the SHADOW depth, not the
    // colour, so they survive the de-coraling).
    /// Rest cast shadow: offset 15 / blur 29 / black alpha 0.64.
    static var restOffset: CGFloat { 15 }
    static var restBlur: CGFloat { 29 }
    static var restAlpha: Double { 0.64 }
    /// Armed cast shadow (photo over the edge): offset 26 / blur 44 / black alpha 0.76.
    static var armedOffset: CGFloat { 26 }
    static var armedBlur: CGFloat { 44 }
    static var armedAlpha: Double { 0.76 }
}

/// One full-width edge dock. `edge` is `.top` (Discard) or `.bottom` (Save). `armed` deepens the cast
/// shadow while the photo is going over this edge. The gradient runs DARK inner-edge -> WHITE
/// outer-edge so the white sits at the screen edge (the edge the photo falls toward) and the dark sits
/// at the photo-facing edge, with the cast shadow thrown toward the photo (down for top, up for bottom).
struct EdgeDock: View {
    let edge: VerticalEdge
    let symbol: String
    let label: String
    let armed: Bool
    /// Visible bar height. The two docks pass different heights so they read as balanced top vs bottom
    /// (build-65 feedback): the top dock is kept tight (the safe-area inset is NOT allowed to inflate
    /// the visible bar) and the bottom dock is ~20% taller.
    var height: CGFloat = EdgeDock.topHeight
    let action: () -> Void

    /// The top (Discard) dock's visible bar height. Kept at ~35pt of ACTUAL bar — the top safe-area
    /// inset (Dynamic Island / status bar) is handled by an OUTER pad in ReviewView, so the visible bar
    /// here is exactly this tall and does not bloat by bar+inset.
    static let topHeight: CGFloat = 35
    /// The bottom (Save) dock's visible bar height — ~20% bigger than the top so the two read balanced
    /// once the top's safe-area context is accounted for.
    static let bottomHeight: CGFloat = 42

    /// The gradient runs from the inner (photo-facing) edge to the outer (screen) edge: DARK at the
    /// inner edge, WHITE at the outer edge. For the top dock the inner edge is the BOTTOM (toward the
    /// photo) and the outer edge is the TOP (screen); for the bottom dock it is reversed.
    private var gradient: LinearGradient {
        // EASE-IN luminance ramp (build-66 fix): many stops on a gamma curve, gentle near the dark inner
        // edge (no discrete black band) and accelerating toward white at the outer (screen) edge. Stop
        // locations run from the outer edge (0.0, white) to the inner edge (1.0, dark).
        let stops = DockShading.rampGradientStops
        // outer edge -> inner edge
        let (start, end): (UnitPoint, UnitPoint) = edge == .top
            ? (.top, .bottom)   // top dock: outer = top (screen), inner = bottom (photo)
            : (.bottom, .top)   // bottom dock: outer = bottom (screen), inner = top (photo)
        return LinearGradient(gradient: Gradient(stops: stops), startPoint: start, endPoint: end)
    }

    /// The cast shadow is thrown toward the PHOTO at the inner edge: down (+y) for the top dock, up
    /// (-y) for the bottom dock. It deepens while `armed`.
    private var shadowOffsetY: CGFloat {
        let mag = armed ? DockShading.armedOffset : DockShading.restOffset
        return edge == .top ? mag : -mag
    }
    private var shadowRadius: CGFloat { armed ? DockShading.armedBlur : DockShading.restBlur }
    private var shadowAlpha: Double { armed ? DockShading.armedAlpha : DockShading.restAlpha }

    /// The icon + label sit on the DARK inner half of the gradient, so they stay white with a subtle
    /// dark drop-shadow for legibility where the gradient lightens toward white near them is minimal
    /// (they are anchored to the inner, dark side via the edge alignment below).
    private var contentAlignment: Alignment { edge == .top ? .bottom : .top }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                Text(label)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            // Subtle dark shadow so the white label/icon stay legible across the dark->white sweep.
            .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
            // Anchor the label to the INNER (dark) edge of the bar, where white text reads cleanly.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: contentAlignment)
            .padding(edge == .top ? .bottom : .top, 6)
            .background(gradient)
        }
        .buttonStyle(.plain)
        .frame(height: height)
        .frame(maxWidth: .infinity)
        // The precipice: a soft shadow cast onto the photo at the inner edge. It deepens (armed) the
        // moment the photo goes over the edge, then relaxes back, animated with the motion.
        .shadow(color: .black.opacity(shadowAlpha), radius: shadowRadius / 2, y: shadowOffsetY)
        .animation(.easeOut(duration: 0.22), value: armed)
    }
}
