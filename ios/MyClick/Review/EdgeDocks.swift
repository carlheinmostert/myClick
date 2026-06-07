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
/// **White-to-transparent dissolve fill** (build-68, #38 "Option B"): the coral/orange fill is GONE and
/// the old opaque dark->white greyscale ramp is GONE too. Each dock fill is now OPAQUE WHITE at the OUTER
/// (screen) edge fading to FULLY TRANSPARENT at the INNER (photo-facing) edge, so the bar dissolves into
/// whatever is behind it (the black band OR the photo) with NO seam anywhere — the old dark inner end sat
/// over black and left a visible hard line. Top dock: white at the top (screen) edge, transparent at the
/// bottom (photo) edge. Bottom dock: white at the bottom (screen) edge, transparent at the top (photo)
/// edge. A soft cast-shadow "precipice" still falls onto the photo at the inner edge (it is a shadow, not
/// coral) and DEEPENS as the photo goes over (`armed`) — that shadow is what reads as the drop-off. The
/// icon + label are anchored to the inner (now-transparent) edge and stay white with a drop-shadow for
/// legibility over the photo or black.
enum DockShading {
    /// Number of interior stops used to build the EASE alpha ramp. Many stops on a gamma curve so the
    /// fade is gentle near the transparent inner edge and accelerates toward opaque white at the outer
    /// (screen) edge — no hard band, the fill dissolving smoothly into whatever sits behind it.
    static let rampStops = 10
    /// Ease exponent (gamma). > 1 biases the opacity toward the WHITE (outer) end: near the transparent
    /// inner edge successive stops are alpha-close (subtle), then they pull apart toward opaque white.
    static let rampGamma: Double = 2.4

    /// The non-linear (ease) ALPHA ramp from the OUTER (opaque white, screen) edge to the INNER
    /// (fully transparent, photo) edge. Stop `k` of `rampStops` sits at parametric position
    /// `t = k/(rampStops-1)` measured from the white end; its alpha follows a gamma curve so the fill is
    /// opaque white at the outer edge (t = 0) and dissolves to fully transparent at the inner edge
    /// (t = 1). Built once and reused by both docks.
    static var rampGradientStops: [Gradient.Stop] {
        return (0..<rampStops).map { k in
            let t = Double(k) / Double(rampStops - 1)          // 0 at white (outer) -> 1 at transparent (inner)
            // `eased = (1 - t)^gamma` (gamma > 1) runs 1 at the white outer edge -> 0 at the transparent
            // inner edge, flat as t -> 1 (gentle near the transparent end) and steep as t -> 0
            // (accelerating toward opaque white). Reuse it directly as the alpha so the fill is white with
            // an opacity ramp: opaque at the screen edge, transparent at the photo edge.
            let eased = pow(1.0 - t, rampGamma)
            return Gradient.Stop(color: Color.white.opacity(eased), location: t)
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
/// shadow while the photo is going over this edge. The fill runs OPAQUE WHITE at the outer (screen) edge
/// -> FULLY TRANSPARENT at the inner (photo-facing) edge, so it dissolves into whatever is behind it (the
/// black band or the photo) with no seam, with the cast shadow thrown toward the photo (down for top, up
/// for bottom) supplying the "precipice" depth.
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

    /// The fill runs from the outer (screen) edge to the inner (photo-facing) edge: OPAQUE WHITE at the
    /// outer edge, FULLY TRANSPARENT at the inner edge. For the top dock the outer edge is the TOP
    /// (screen) and the inner edge is the BOTTOM (toward the photo); for the bottom dock it is reversed.
    private var gradient: LinearGradient {
        // EASE alpha ramp: many stops on a gamma curve, gentle near the transparent inner edge and
        // accelerating toward opaque white at the outer (screen) edge, so the fill dissolves into whatever
        // sits behind it. Stop locations run from the outer edge (0.0, opaque white) to the inner edge
        // (1.0, fully transparent).
        let stops = DockShading.rampGradientStops
        // outer (opaque white) edge -> inner (transparent) edge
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

    /// The icon + label are anchored to the INNER edge, which is now FULLY TRANSPARENT (over the photo or
    /// the black band), so they stay white with a dark drop-shadow for legibility against either backdrop.
    private var contentAlignment: Alignment { edge == .top ? .bottom : .top }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                Text(label)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            // Two stacked dark shadows so the white label/icon stay legible over the now-transparent inner
            // edge — whether that is a bright photo or the black band. No opaque background, no hard edge.
            .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
            .shadow(color: .black.opacity(0.35), radius: 5, y: 1)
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
