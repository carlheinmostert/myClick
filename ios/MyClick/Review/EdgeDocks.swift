// MyClick/Review/EdgeDocks.swift
import SwiftUI

/// The sorting-table edge docks (issue #38). The review screen IS a sorting table and the photo is a
/// document: the TOP edge is Discard (the shredder) and the BOTTOM edge is Save (the filing cabinet).
/// Up = discard, down = save, left/right = browse. This replaces the old centred/floating Save+Discard
/// capsule controls.
///
/// Each dock is a single FULL-WIDTH bar pinned flush to its screen edge, `Self.height` tall (35pt —
/// Carl's pick in the prototype). The WHOLE bar is the tap target and triggers its action. It is a clean
/// icon + label button — no slot, no drawer, no skeuomorphism.
///
/// **Rolled-lip shading** (shade intensity locked at `Self.shade` = 0.70 in the prototype): a vertical
/// gradient lighter at the OUTER (screen) edge and darker at the INNER (photo-facing) edge, plus a soft
/// shadow cast onto the photo at the inner edge — the "precipice". The top dock casts its shadow DOWN
/// onto the photo; the bottom dock casts it UP. When the photo goes over the edge (the shred starts /
/// the fold starts) the lip's cast shadow DEEPENS briefly (`armed`), then relaxes back on reset.
///
/// The gradient stops and the rest/armed shadow geometry are ported directly from the prototype's
/// `applyShade()` at t = 0.70, so the feel matches what Carl locked.
enum DockShading {
    /// The locked shade intensity (0...1) from the prototype. One knob drives both the rolled-lip
    /// gradient and the cast-shadow depth.
    static let shade: CGFloat = 0.70

    /// The dock accent the gradient is computed around (#F48C37, Carl's prototype pick).
    static let accent = Color.dockAccent

    /// Lighten (`amt` > 0) or darken (`amt` < 0) a colour toward white / black — the prototype's
    /// `adjust(hex, amt)` ported to SwiftUI. `amt` is -1...1.
    static func adjust(_ color: Color, _ amt: CGFloat) -> Color {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        func f(_ c: CGFloat) -> CGFloat { amt >= 0 ? c + (1 - c) * amt : c * (1 + amt) }
        return Color(red: Double(min(1, max(0, f(r)))),
                     green: Double(min(1, max(0, f(g)))),
                     blue: Double(min(1, max(0, f(b)))))
    }

    /// Outer-edge highlight: `adjust(accent, 0.10 + t*0.55)` -> ~accent lightened 48.5% at t = 0.70.
    static var highlight: Color { adjust(accent, 0.10 + shade * 0.55) }
    /// Inner-edge low: `adjust(accent, -(0.10 + t*0.60))` -> ~accent darkened 52% at t = 0.70.
    static var low: Color { adjust(accent, -(0.10 + shade * 0.60)) }

    // Cast-shadow geometry — ported from the prototype's applyShade() at t = 0.70.
    /// Rest cast shadow: offset 15 / blur 29 / black alpha 0.64.
    static var restOffset: CGFloat { (5 + shade * 14).rounded() }       // 15
    static var restBlur: CGFloat { (8 + shade * 30).rounded() }          // 29
    static var restAlpha: Double { Double(0.22 + shade * 0.60) }         // 0.64
    /// Armed cast shadow (photo over the edge): offset 26 / blur 44 / black alpha 0.76.
    static var armedOffset: CGFloat { (restOffset * 1.7).rounded() }     // 26
    static var armedBlur: CGFloat { (restBlur * 1.5).rounded() }         // 44
    static var armedAlpha: Double { min(0.95, Double(0.34 + shade * 0.6)) } // 0.76
}

/// One full-width edge dock. `edge` is `.top` (Discard) or `.bottom` (Save). `armed` deepens the cast
/// shadow while the photo is going over this edge. The gradient runs outer-edge -> inner-edge so the
/// lighter highlight sits at the screen edge and the darker low sits at the photo-facing edge, with the
/// cast shadow thrown toward the photo (down for top, up for bottom).
struct EdgeDock: View {
    let edge: VerticalEdge
    let symbol: String
    let label: String
    let armed: Bool
    let action: () -> Void

    /// The dock bar height (35pt — Carl's prototype pick).
    static let height: CGFloat = 35

    /// The gradient runs from the outer (screen) edge to the inner (photo-facing) edge. For the top
    /// dock the screen edge is the TOP, so highlight is at `.top`; for the bottom dock it is `.bottom`.
    private var gradient: LinearGradient {
        let stops: [Gradient.Stop] = [
            .init(color: DockShading.highlight, location: 0.0),
            .init(color: DockShading.accent, location: 0.52),
            .init(color: DockShading.low, location: 1.0),
        ]
        // outer edge -> inner edge
        let (start, end): (UnitPoint, UnitPoint) = edge == .top
            ? (.top, .bottom)   // top dock: outer = top
            : (.bottom, .top)   // bottom dock: outer = bottom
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

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                Text(label)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(gradient)
        }
        .buttonStyle(.plain)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        // The precipice: a soft shadow cast onto the photo at the inner edge. It deepens (armed) the
        // moment the photo goes over the edge, then relaxes back, animated with the motion.
        .shadow(color: .black.opacity(shadowAlpha), radius: shadowRadius / 2, y: shadowOffsetY)
        .animation(.easeOut(duration: 0.22), value: armed)
    }
}
