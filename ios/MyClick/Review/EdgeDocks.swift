// MyClick/Review/EdgeDocks.swift
import SwiftUI

/// The sorting-table edge docks (issue #38, redesigned as an OVERHEAD TABLETOP in issue #153). The
/// review screen IS a sorting table seen from directly above and the photo is a DOCUMENT lying on it:
/// the TOP edge is Discard (the shredder) and the BOTTOM edge is Save (the filing cabinet). Up =
/// discard, down = save, left/right = browse.
///
/// **Overhead-tabletop model (issue #153).** The mental model is an overhead view of a tabletop. The
/// photo IS the tabletop surface; the top and bottom bands are the FLOOR/GROUND seen below the table.
/// A real table has a HARD, DISCRETE edge — not a translucent fade — so everything here follows from
/// that one metaphor:
///   - **Hard discrete edge.** The photo stays fully opaque up to a single crisp line. There is NO
///     gradient, NO translucency, NO fade into the bands anywhere. (This replaces the old build-68
///     white->transparent dissolve, which made the photo look like it melted into the dock.)
///   - **Floor bands.** An OPAQUE light "foam" tone, 44pt tall, SYMMETRIC top and bottom (replaces the
///     old asymmetric 35/42 white->transparent gradient bands).
///   - **Edge detail = a flat drop shadow** (workshop option "C"): a clean, soft shadow right at the
///     table-edge line — like a print resting on the floor. Localized shading ONLY at the edge line: no
///     bevel, no thickness band, no fade.
///   - **Dark dock labels.** Trash + "Discard" (top) and folder + "Save" (bottom) in a dark neutral
///     grey — white text no longer reads on the now-light bands. No coral anywhere (issue #135): the
///     dark grey label is the only ink; the band carries no accent colour.
enum DockShading {
    /// The opaque "foam" floor-band tone (issue #153). A light, near-white neutral that reads as the
    /// ground seen below the tabletop. Opaque — no gradient, no translucency. Reconciled with #135
    /// ("invert colours and drop coral"): the band is light, the ink on it is dark, and there is no
    /// coral anywhere.
    static let floorBand = Color(red: 0xF2 / 255.0, green: 0xF1 / 255.0, blue: 0xEE / 255.0)

    /// The dark neutral ink the dock label + glyph are drawn in (~#5A5A5A). Legible on the light floor
    /// band; carries no accent (the no-colour-coding rule, issue #135).
    static let labelInk = Color(red: 0x5A / 255.0, green: 0x5A / 255.0, blue: 0x5A / 255.0)

    // The flat drop-shadow edge detail (workshop option "C", issue #153). A clean, soft shadow cast
    // right at the table-edge line — the document resting on the floor. It is localized to the edge
    // line only (no bevel, no thickness band, no fade) and DEEPENS while the photo is going over the
    // edge (`armed`), which is what reads as the drop-off.
    /// Rest edge shadow: blur 6 / offset 3 / black alpha 0.22 — a soft contact shadow at the edge line.
    static var restBlur: CGFloat { 6 }
    static var restOffset: CGFloat { 3 }
    static var restAlpha: Double { 0.22 }
    /// Armed edge shadow (photo over the edge): blur 10 / offset 5 / black alpha 0.34 — deepens the
    /// drop-off as the document goes over.
    static var armedBlur: CGFloat { 10 }
    static var armedOffset: CGFloat { 5 }
    static var armedAlpha: Double { 0.34 }
}

/// One full-width edge dock. `edge` is `.top` (Discard) or `.bottom` (Save). The band is an OPAQUE light
/// floor tone with a HARD edge line facing the photo and a flat drop shadow cast at that line (issue
/// #153). `armed` deepens the edge shadow while the photo is going over this edge.
struct EdgeDock: View {
    let edge: VerticalEdge
    let symbol: String
    let label: String
    let armed: Bool
    /// Visible band height. Both docks pass the same height now (issue #153) so the floor bands read
    /// SYMMETRIC top vs bottom — replacing the old asymmetric 35/42.
    var height: CGFloat = EdgeDock.bandHeight
    let action: () -> Void

    /// The floor-band height, SYMMETRIC top and bottom (issue #153, 44pt — replaces the old 35/42
    /// split). The top safe-area inset (Dynamic Island / status bar) is handled by an OUTER pad in
    /// ReviewView, so the visible band here is exactly this tall and does not bloat by band+inset.
    static let bandHeight: CGFloat = 44

    /// Retained names so existing call sites that reference the old per-edge heights still resolve to
    /// the symmetric band height (issue #153). Both now equal `bandHeight`.
    static let topHeight: CGFloat = bandHeight
    static let bottomHeight: CGFloat = bandHeight

    /// The flat drop shadow is cast toward the PHOTO at the inner (hard-edge) line: down (+y) for the
    /// top dock, up (-y) for the bottom dock. It deepens while `armed`.
    private var shadowOffsetY: CGFloat {
        let mag = armed ? DockShading.armedOffset : DockShading.restOffset
        return edge == .top ? mag : -mag
    }
    private var shadowRadius: CGFloat { armed ? DockShading.armedBlur : DockShading.restBlur }
    private var shadowAlpha: Double { armed ? DockShading.armedAlpha : DockShading.restAlpha }

    /// The icon + label are anchored to the INNER (photo-facing) edge of the band, drawn in dark ink so
    /// they read on the light floor tone.
    private var contentAlignment: Alignment { edge == .top ? .bottom : .top }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                Text(label)
            }
            .font(.system(size: 14, weight: .semibold))
            // Dark ink on the light floor band (issue #153 / #135) — no white text, no coral.
            .foregroundStyle(DockShading.labelInk)
            // Anchor the label to the INNER (photo-facing) edge of the band, just inside the hard line.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: contentAlignment)
            .padding(edge == .top ? .bottom : .top, 6)
            // OPAQUE light floor band — no gradient, no fade. The hard edge line is the band's inner
            // edge; the photo stays fully opaque right up to it.
            .background(DockShading.floorBand)
        }
        .buttonStyle(.plain)
        .frame(height: height)
        .frame(maxWidth: .infinity)
        // The flat drop-shadow edge detail (option "C"): a soft contact shadow cast at the hard edge
        // line onto the photo (down for top, up for bottom). It deepens (armed) the moment the photo
        // goes over the edge, then relaxes back, animated with the motion. Localized to the edge line
        // — no bevel, no thickness band, no fade.
        .shadow(color: .black.opacity(shadowAlpha), radius: shadowRadius, y: shadowOffsetY)
        .animation(.easeOut(duration: 0.22), value: armed)
    }
}
