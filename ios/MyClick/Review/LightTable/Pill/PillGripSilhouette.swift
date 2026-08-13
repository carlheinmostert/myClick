import CoreGraphics

/// THE DRAG HANDLE'S PATH — an OFFSET OUTLINE OF THE TOOLBAR'S OWN RIGHT-HAND SILHOUETTE.
///
/// The handle used to be two arcs hard-coded concentric with the bar's rounded right CAP, drawn in a frame
/// pinned to one bar row's height. That is only ever right for one of the three shapes the toolbar actually
/// takes. Collapsed, the Tools Capsule reserved no width for a handle at all, so none could be drawn. With an
/// L2/L3 card open, the cap-hug curved back INWARD at the bar's bottom edge and read as a stray arc cutting
/// across the square card below it.
///
/// So the handle stopped being a fixed pair of arcs and became a TRACE. Whatever silhouette the toolbar
/// presents on its trailing side — a lone capsule, a capsule with a card butted below it, a card butted above
/// it — the handle is that outline pushed out by a fixed clearance. A capsule alone reproduces the old cap-hug
/// exactly (an offset arc about the cap's centre IS the cap-hug). A capsule plus a card below gives the curve
/// over the cap, then straight down the shared trailing edge, then round the card's bottom-right corner. A card
/// ABOVE gives the mirror of that. Nothing is special-cased per state; the three readings fall out of one trace.
///
/// PURE GEOMETRY, no SwiftUI: the toolbar view resolves the live numbers (which way the panel hangs, how tall it
/// measured, how wide it is) and hands them here, and the tests pin the resulting outline per state.
///
/// COORDINATE SPACE — origin at the BAR row's TRAILING-TOP corner, +x pointing AWAY from the toolbar, +y down
/// (screen convention). So the toolbar itself occupies x <= 0, and every outline point has x >= 0. A card hung
/// north sits at NEGATIVE y; a card hung south sits below `barHeight`.
struct PillGripSilhouette: Equatable {

    /// One traced element of the outline, in the silhouette's own space.
    enum Element: Equatable {
        case line(from: CGPoint, to: CGPoint)
        /// Angles in radians, measured `atan2(dy, dx)` in this y-DOWN space (0 = straight out to the right,
        /// -pi/2 = straight up, +pi/2 = straight down) and swept from `start` to `end` by increasing angle.
        case arc(centre: CGPoint, radius: CGFloat, start: CGFloat, end: CGFloat)
    }

    /// The hung L2/L3 panel, when one is open. Its own trailing edge need not line up with the bar's — the
    /// toolbar pins the panel to the L1 width today (`l2-no-widen`), but the trace reads the real number so a
    /// panel that ever differed would simply be traced as it is, with a jog at the seam.
    struct Card: Equatable {
        /// Measured (or estimated, pre-layout) panel height.
        let height: CGFloat
        /// Radius on the panel's two OUTER corners — the ones away from the seam with the bar.
        let cornerRadius: CGFloat
        /// How far the panel's trailing edge sits PAST the bar's. Negative = the panel is narrower. Zero today.
        let trailingOverhang: CGFloat
        /// Which side of the bar the panel hangs on (`l2ExpandsNorth`).
        let hangsNorth: Bool
    }

    /// The bar row's full height — one L1 row, or a taller wrapped bar.
    let barHeight: CGFloat
    /// The bar's corner radius on the corners it still rounds. The seam corner against an open card is squared
    /// by the toolbar (`chromeL1Shape` / `chromeL2HangLayer`), and this trace squares it to match.
    let barCornerRadius: CGFloat
    /// The open L2/L3 card, or nil when the bar stands alone (expanded-with-no-branch, or collapsed).
    let card: Card?

    init(barHeight: CGFloat, barCornerRadius: CGFloat, card: Card? = nil) {
        self.barHeight = max(0, barHeight)
        // A radius can never exceed half the side it rounds, or the two corner arcs would overlap.
        self.barCornerRadius = max(0, min(barCornerRadius, self.barHeight / 2))
        self.card = card
    }

    // MARK: the silhouette's own extremes

    /// Topmost y of the whole silhouette — the card's top when one hangs north, else the bar's top.
    var topY: CGFloat {
        guard let card, card.hangsNorth else { return 0 }
        return -card.height
    }

    /// Bottommost y of the whole silhouette — the card's bottom when one hangs south, else the bar's bottom.
    var bottomY: CGFloat {
        guard let card, !card.hangsNorth else { return barHeight }
        return barHeight + card.height
    }

    var height: CGFloat { bottomY - topY }

    /// How far past the BAR's trailing edge the silhouette itself reaches (a wider card, else 0). The handle's
    /// layer adds its own clearance on top of this.
    var trailingOverhang: CGFloat { max(0, card?.trailingOverhang ?? 0) }

    /// The bar's TOP trailing radius — squared when a card butts against the bar's top edge (north hang).
    private var barTopRadius: CGFloat { (card?.hangsNorth == true) ? 0 : barCornerRadius }

    /// The bar's BOTTOM trailing radius — squared when a card butts against the bar's bottom edge (south hang).
    private var barBottomRadius: CGFloat {
        guard let card else { return barCornerRadius }
        return card.hangsNorth ? barCornerRadius : 0
    }

    // MARK: the trace

    /// The outline pushed `offset` out from the silhouette, traced TOP TO BOTTOM.
    ///
    /// `endInset` pulls both ends of the trace back inside the silhouette's own top / bottom extremes, so the
    /// stroke's round line caps never poke past the toolbar's flat horizontal edges — the same clamp the
    /// original two arcs made against one bar row, now made against whatever the full silhouette turned out to
    /// be. Returns an empty outline when the offset circle cannot reach that far in (nothing legible to draw).
    ///
    /// Zero-length segments are dropped, so a plain capsule traces as exactly two arcs and a capsule-plus-card
    /// as arc / edge / edge / arc.
    func outline(offset: CGFloat, endInset: CGFloat) -> [Element] {
        guard barHeight > 0, offset >= 0 else { return [] }
        let dx = offset
        let ov = card?.trailingOverhang ?? 0

        var elements: [Element] = []

        if let card, card.hangsNorth {
            // NORTH: round the card's top-right corner, down the card's trailing edge, jog onto the bar's
            // trailing edge at the squared seam, down that, then round the bar's bottom-right corner.
            let cr = card.cornerRadius
            let cardTop = -card.height
            elements.append(.arc(centre: CGPoint(x: ov - cr, y: cardTop + cr),
                                 radius: cr + dx, start: -.pi / 2, end: 0))
            elements.append(.line(from: CGPoint(x: ov + dx, y: cardTop + cr),
                                  to: CGPoint(x: ov + dx, y: 0)))
            elements.append(.line(from: CGPoint(x: ov + dx, y: 0), to: CGPoint(x: dx, y: 0)))
            elements.append(.line(from: CGPoint(x: dx, y: 0),
                                  to: CGPoint(x: dx, y: barHeight - barBottomRadius)))
            elements.append(.arc(centre: CGPoint(x: -barBottomRadius, y: barHeight - barBottomRadius),
                                 radius: barBottomRadius + dx, start: 0, end: .pi / 2))
        } else {
            // Round the bar's top-right corner, then down its trailing edge.
            elements.append(.arc(centre: CGPoint(x: -barTopRadius, y: barTopRadius),
                                 radius: barTopRadius + dx, start: -.pi / 2, end: 0))
            elements.append(.line(from: CGPoint(x: dx, y: barTopRadius),
                                  to: CGPoint(x: dx, y: barHeight - barBottomRadius)))
            if let card {
                // SOUTH: jog onto the card's trailing edge at the squared seam, down that, then round the
                // card's bottom-right corner.
                let cr = card.cornerRadius
                elements.append(.line(from: CGPoint(x: dx, y: barHeight),
                                      to: CGPoint(x: ov + dx, y: barHeight)))
                elements.append(.line(from: CGPoint(x: ov + dx, y: barHeight),
                                      to: CGPoint(x: ov + dx, y: barHeight + card.height - cr)))
                elements.append(.arc(centre: CGPoint(x: ov - cr, y: barHeight + card.height - cr),
                                     radius: cr + dx, start: 0, end: .pi / 2))
            } else {
                // BAR ALONE: round the bar's bottom-right corner. On a capsule this shares the top corner's
                // centre, so the two arcs read as the single cap-hug the handle has always drawn.
                elements.append(.arc(centre: CGPoint(x: -barBottomRadius, y: barHeight - barBottomRadius),
                                     radius: barBottomRadius + dx, start: 0, end: .pi / 2))
            }
        }

        elements = elements.filter { !$0.isDegenerate }
        guard !elements.isEmpty else { return [] }

        // Pull both ends back inside the silhouette's flat top / bottom edges. Both terminal elements are
        // always corner arcs (the only near-horizontal parts of the trace), so the clamp is a start / end
        // angle solved on their own circle. Applied in sequence, so an outline that collapsed to a single arc
        // still gets BOTH ends clamped.
        guard let trimmedFirst = Self.trim(elements[0], toY: topY + endInset, isStart: true) else { return [] }
        elements[0] = trimmedFirst
        let lastIndex = elements.index(before: elements.endIndex)
        guard let trimmedLast = Self.trim(elements[lastIndex], toY: bottomY - endInset, isStart: false) else {
            return []
        }
        elements[lastIndex] = trimmedLast
        return elements
    }

    /// Re-solve one terminal arc's start (or end) angle so it meets the given y on the trailing side of its own
    /// circle. Returns nil when the circle never reaches that y — the offset outline has nothing to draw there.
    private static func trim(_ element: Element, toY y: CGFloat, isStart: Bool) -> Element? {
        guard case let .arc(centre, radius, start, end) = element else { return element }
        let dy = y - centre.y
        guard radius > abs(dy) else { return nil }
        let dx = (radius * radius - dy * dy).squareRoot()
        let angle = atan2(dy, dx)
        let trimmed: Element = isStart
            ? .arc(centre: centre, radius: radius, start: angle, end: end)
            : .arc(centre: centre, radius: radius, start: start, end: angle)
        guard case let .arc(_, _, s, e) = trimmed, e > s else { return nil }
        return trimmed
    }
}

/// THE HANDLE'S RESERVED BAND. Every toolbar state that shows a drag handle must widen its own footprint by the
/// band the handle is drawn into — the handle sits OUTSIDE the toolbar's capsule, so a state that reserves
/// nothing has nowhere to draw one. That is exactly how the collapsed Tools Capsule lost its handle: its footprint
/// was the capsule alone while every other state added the band, so no width existed and nothing appeared. Routed
/// through one named function so a new state cannot quietly forget it.
enum PillGripBand {
    static func footprintWidth(capsuleWidth: CGFloat, bandWidth: CGFloat) -> CGFloat {
        max(0, capsuleWidth) + max(0, bandWidth)
    }
}

private extension PillGripSilhouette.Element {
    /// A zero-length edge (the seam jog when the bar and card share a trailing edge; the straight run on a
    /// capsule whose two corner arcs meet) carries no ink and is dropped so each state traces one canonical
    /// element list.
    var isDegenerate: Bool {
        switch self {
        case let .line(from, to):
            return abs(from.x - to.x) < 0.001 && abs(from.y - to.y) < 0.001
        case let .arc(_, radius, start, end):
            return radius <= 0 || abs(end - start) < 0.0001
        }
    }
}
