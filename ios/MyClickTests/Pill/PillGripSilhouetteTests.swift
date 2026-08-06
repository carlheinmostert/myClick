import XCTest
import CoreGraphics
@testable import MyClick

/// C8 — the drag handle traces the TOOLBAR'S OWN SILHOUETTE, not a hard-coded pair of arcs about a bar row's
/// right cap. These pin the traced outline for each shape the toolbar actually takes, so a regression shows up
/// as a changed trace rather than as something Carl has to spot on a device.
///
/// All geometry is in the silhouette's own space: origin at the BAR row's trailing-top corner, +x away from the
/// toolbar, +y down. Every point on a valid trace therefore has x >= 0 (the handle never draws over the toolbar).
final class PillGripSilhouetteTests: XCTestCase {

    private let offset: CGFloat = 3.5      // the inner of the two outlines the pill draws
    private let endInset: CGFloat = 2      // matches FloatingToolPill.gripEndInset

    // MARK: helpers

    private func arcs(_ elements: [PillGripSilhouette.Element])
        -> [(centre: CGPoint, radius: CGFloat, start: CGFloat, end: CGFloat)] {
        elements.compactMap {
            guard case let .arc(c, r, s, e) = $0 else { return nil }
            return (c, r, s, e)
        }
    }

    private func lines(_ elements: [PillGripSilhouette.Element]) -> [(from: CGPoint, to: CGPoint)] {
        elements.compactMap {
            guard case let .line(f, t) = $0 else { return nil }
            return (f, t)
        }
    }

    /// Where an arc element actually starts / ends on screen.
    private func point(on arc: (centre: CGPoint, radius: CGFloat, start: CGFloat, end: CGFloat),
                       atAngle angle: CGFloat) -> CGPoint {
        CGPoint(x: arc.centre.x + arc.radius * cos(angle), y: arc.centre.y + arc.radius * sin(angle))
    }

    // MARK: (a) bar only — the state that was already correct, and must stay correct

    func test_barOnly_tracesTheCapHug_twoArcsAboutTheOneCapCentre() {
        // The expanded L1 bar with no branch open: a 46pt capsule, so its trailing side is one semicircular cap.
        let s = PillGripSilhouette(barHeight: 46, barCornerRadius: 23)
        let outline = s.outline(offset: offset, endInset: endInset)

        // Two corner arcs, no straight run — a capsule has no flat trailing edge between its caps.
        XCTAssertEqual(outline.count, 2)
        XCTAssertTrue(lines(outline).isEmpty)
        let a = arcs(outline)
        XCTAssertEqual(a.count, 2)

        // Both share the cap's centre, one cap-radius INSIDE the toolbar, and both are pushed out by `offset` —
        // which is what "concentric with the cap" has always meant.
        for arc in a {
            XCTAssertEqual(arc.centre.x, -23, accuracy: 0.001)
            XCTAssertEqual(arc.centre.y, 23, accuracy: 0.001)
            XCTAssertEqual(arc.radius, 23 + offset, accuracy: 0.001)
        }
        // They meet at the cap's widest point (angle 0, straight out to the right) and read as one arc.
        XCTAssertEqual(a[0].end, 0, accuracy: 0.001)
        XCTAssertEqual(a[1].start, 0, accuracy: 0.001)

        // Both ends stop `endInset` inside the capsule's flat top / bottom, so the round line caps never poke past.
        XCTAssertEqual(point(on: a[0], atAngle: a[0].start).y, endInset, accuracy: 0.001)
        XCTAssertEqual(point(on: a[1], atAngle: a[1].end).y, 46 - endInset, accuracy: 0.001)

        // The trace is symmetric about the bar's midline, as a cap-hug must be.
        XCTAssertEqual(a[0].start, -a[1].end, accuracy: 0.001)
        XCTAssertEqual(s.topY, 0, accuracy: 0.001)
        XCTAssertEqual(s.bottomY, 46, accuracy: 0.001)
    }

    // MARK: (b) collapsed — the state that had NO handle at all

    func test_collapsed_toolsCapsule_tracesItsOwnCapHug() {
        // The collapsed Tools Capsule is 40pt tall — a shorter capsule, so a shorter cap-hug, at ITS radius.
        let s = PillGripSilhouette(barHeight: 40, barCornerRadius: 20)
        let outline = s.outline(offset: offset, endInset: endInset)

        XCTAssertEqual(outline.count, 2)
        let a = arcs(outline)
        XCTAssertEqual(a.count, 2)
        for arc in a {
            XCTAssertEqual(arc.centre.x, -20, accuracy: 0.001)
            XCTAssertEqual(arc.centre.y, 20, accuracy: 0.001)
            XCTAssertEqual(arc.radius, 20 + offset, accuracy: 0.001)
        }
        XCTAssertEqual(point(on: a[0], atAngle: a[0].start).y, endInset, accuracy: 0.001)
        XCTAssertEqual(point(on: a[1], atAngle: a[1].end).y, 40 - endInset, accuracy: 0.001)
    }

    func test_collapsedFootprint_reservesTheHandlesBand() {
        // The collapsed state used to return a footprint of the capsule ALONE — no band, so nowhere to draw a
        // handle. Every state now goes through one function, so the reservation cannot be forgotten again.
        let band: CGFloat = 14     // gripGap 1 + gripReach 13
        XCTAssertEqual(PillGripBand.footprintWidth(capsuleWidth: 108, bandWidth: band), 122, accuracy: 0.001)
        // The Stream's grow-to-fit collapsed capsule (X20 Filtered) reserves it too.
        XCTAssertEqual(PillGripBand.footprintWidth(capsuleWidth: 168, bandWidth: band), 182, accuracy: 0.001)
        // ~14pt wider than the capsule, on every width.
        for capsule in [108.0, 168.0, 240.0] as [CGFloat] {
            XCTAssertEqual(PillGripBand.footprintWidth(capsuleWidth: capsule, bandWidth: band) - capsule,
                           band, accuracy: 0.001)
        }
    }

    // MARK: (c) card SOUTH — the state that curved back inward across the card

    func test_cardSouth_curvesOverTheCap_thenRunsStraightDown_thenRoundsTheCardsBottom() {
        let card = PillGripSilhouette.Card(height: 120, cornerRadius: 23,
                                           trailingOverhang: 0, hangsNorth: false)
        let s = PillGripSilhouette(barHeight: 46, barCornerRadius: 23, card: card)
        let outline = s.outline(offset: offset, endInset: endInset)

        // Curve over the cap · straight down the bar's edge · straight down the card's edge · round the card's
        // bottom-right corner.
        XCTAssertEqual(outline.count, 4)
        let a = arcs(outline)
        let l = lines(outline)
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(l.count, 2)

        // THE DEFECT: the old handle rounded the bar's BOTTOM cap, curving back inward at y = 46 and reading as
        // an arc slicing across the square card. Nothing may curve there now — the bar's bottom is squared
        // against the card, so the ONLY two arcs are the bar's TOP corner and the card's BOTTOM corner, and the
        // bar's bottom edge (y = 46) is passed straight through (asserted on the lines below).
        XCTAssertEqual(a[0].centre.y, 23, accuracy: 0.001)                    // bar's top cap
        XCTAssertEqual(a[1].centre.y, 46 + 120 - 23, accuracy: 0.001)         // card's bottom corner

        // The straight run is one continuous vertical line at the offset, from the cap's widest point all the
        // way to the card's bottom corner — the bar and the card share one trailing edge.
        XCTAssertEqual(l[0].from, CGPoint(x: offset, y: 23))
        XCTAssertEqual(l[0].to, CGPoint(x: offset, y: 46))
        XCTAssertEqual(l[1].from, CGPoint(x: offset, y: 46))
        XCTAssertEqual(l[1].to, CGPoint(x: offset, y: 46 + 120 - 23))

        // Ends clamped to the silhouette's own extremes — the bar's top and the CARD's bottom, not the bar's.
        XCTAssertEqual(point(on: a[0], atAngle: a[0].start).y, endInset, accuracy: 0.001)
        XCTAssertEqual(point(on: a[1], atAngle: a[1].end).y, 46 + 120 - endInset, accuracy: 0.001)
        XCTAssertEqual(s.topY, 0, accuracy: 0.001)
        XCTAssertEqual(s.bottomY, 166, accuracy: 0.001)
        XCTAssertEqual(s.height, 166, accuracy: 0.001)
    }

    // MARK: (d) card NORTH — the mirror

    func test_cardNorth_roundsTheCardsTop_thenRunsStraightDown_thenCurvesUnderTheCap() {
        let card = PillGripSilhouette.Card(height: 120, cornerRadius: 23,
                                           trailingOverhang: 0, hangsNorth: true)
        let s = PillGripSilhouette(barHeight: 46, barCornerRadius: 23, card: card)
        let outline = s.outline(offset: offset, endInset: endInset)

        XCTAssertEqual(outline.count, 4)
        let a = arcs(outline)
        let l = lines(outline)
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(l.count, 2)

        // The card hangs at NEGATIVE y, so the trace starts up there and the only arcs are the card's TOP corner
        // and the bar's BOTTOM cap. The bar's top is squared against the card — nothing curves at y = 0.
        XCTAssertEqual(a[0].centre.y, -120 + 23, accuracy: 0.001)      // card's top corner
        XCTAssertEqual(a[1].centre.y, 46 - 23, accuracy: 0.001)        // bar's bottom cap
        XCTAssertEqual(l[0].from, CGPoint(x: offset, y: -120 + 23))
        XCTAssertEqual(l[0].to, CGPoint(x: offset, y: 0))
        XCTAssertEqual(l[1].from, CGPoint(x: offset, y: 0))
        XCTAssertEqual(l[1].to, CGPoint(x: offset, y: 23))

        XCTAssertEqual(point(on: a[0], atAngle: a[0].start).y, -120 + endInset, accuracy: 0.001)
        XCTAssertEqual(point(on: a[1], atAngle: a[1].end).y, 46 - endInset, accuracy: 0.001)
        XCTAssertEqual(s.topY, -120, accuracy: 0.001)
        XCTAssertEqual(s.bottomY, 46, accuracy: 0.001)
        XCTAssertEqual(s.height, 166, accuracy: 0.001)
    }

    // MARK: the trace never draws over the toolbar, in any state

    func test_everyState_tracesOutsideTheToolbar_onBothOutlines() {
        let states: [PillGripSilhouette] = [
            PillGripSilhouette(barHeight: 46, barCornerRadius: 23),
            PillGripSilhouette(barHeight: 40, barCornerRadius: 20),
            PillGripSilhouette(barHeight: 46, barCornerRadius: 23,
                               card: .init(height: 120, cornerRadius: 23,
                                           trailingOverhang: 0, hangsNorth: false)),
            PillGripSilhouette(barHeight: 46, barCornerRadius: 23,
                               card: .init(height: 120, cornerRadius: 23,
                                           trailingOverhang: 0, hangsNorth: true)),
        ]
        for s in states {
            for dr in [3.5, 7.0] as [CGFloat] {
                let outline = s.outline(offset: dr, endInset: endInset)
                XCTAssertFalse(outline.isEmpty)
                for element in outline {
                    switch element {
                    case let .line(from, to):
                        XCTAssertGreaterThanOrEqual(from.x, -0.001)
                        XCTAssertGreaterThanOrEqual(to.x, -0.001)
                    case let .arc(centre, radius, start, end):
                        // The arc's own reach; its widest point is `centre.x + radius`, which must clear the
                        // toolbar's trailing edge by exactly the offset for a corner of that radius.
                        XCTAssertEqual(centre.x + radius, dr, accuracy: 0.001)
                        XCTAssertLessThan(start, end)
                    }
                }
                // Both ends land on the silhouette's own extremes, inset.
                let a = arcs(outline)
                XCTAssertEqual(point(on: a[0], atAngle: a[0].start).y, s.topY + endInset, accuracy: 0.001)
                XCTAssertEqual(point(on: a[a.count - 1], atAngle: a[a.count - 1].end).y,
                               s.bottomY - endInset, accuracy: 0.001)
            }
        }
    }

    // MARK: a card that is not the bar's width

    func test_widerCard_jogsAtTheSeamAndTracesTheCardsOwnEdge() {
        // `l2-no-widen` pins the panel to the L1 width today, so the overhang is 0 in production. The trace reads
        // the real number rather than assuming, so a panel that ever differed is drawn as it is.
        let card = PillGripSilhouette.Card(height: 100, cornerRadius: 23,
                                           trailingOverhang: 18, hangsNorth: false)
        let s = PillGripSilhouette(barHeight: 46, barCornerRadius: 23, card: card)
        let outline = s.outline(offset: offset, endInset: endInset)
        let l = lines(outline)

        // Down the bar's edge, out across the seam, then down the card's own (further out) edge.
        XCTAssertEqual(l.count, 3)
        XCTAssertEqual(l[0].to, CGPoint(x: offset, y: 46))
        XCTAssertEqual(l[1].from, CGPoint(x: offset, y: 46))
        XCTAssertEqual(l[1].to, CGPoint(x: 18 + offset, y: 46))
        XCTAssertEqual(l[2].to, CGPoint(x: 18 + offset, y: 46 + 100 - 23))
        XCTAssertEqual(s.trailingOverhang, 18, accuracy: 0.001)
    }

    // MARK: the OPEN QUESTION — a wrapped two-row bar

    func test_twoRowBar_tracesTheWholeTallerBar_notJustTheTopRow() {
        // A wrapped L1 row makes the bar double-height while keeping the pill radius, so its trailing side is
        // cap · flat edge · cap rather than one semicircle. The trace follows it honestly, which turns the
        // handle into a long bracket. Wrapping does NOT occur at any supported portrait width with today's L1
        // compositions (see PillCompositionTests' rowCount == 1 assertions) — this pins what WOULD be drawn if
        // it ever did, so the question is visible in code rather than discovered on a device.
        let s = PillGripSilhouette(barHeight: 86, barCornerRadius: 23)
        let outline = s.outline(offset: offset, endInset: endInset)

        XCTAssertEqual(outline.count, 3)
        let l = lines(outline)
        XCTAssertEqual(l.count, 1)
        XCTAssertEqual(l[0].from, CGPoint(x: offset, y: 23))
        XCTAssertEqual(l[0].to, CGPoint(x: offset, y: 86 - 23))
        XCTAssertEqual(l[0].to.y - l[0].from.y, 40, accuracy: 0.001)
    }

    // MARK: degenerate inputs fail quiet rather than drawing nonsense

    func test_zeroHeightBar_tracesNothing() {
        XCTAssertTrue(PillGripSilhouette(barHeight: 0, barCornerRadius: 0)
            .outline(offset: offset, endInset: endInset).isEmpty)
    }

    func test_radiusIsClampedToHalfTheBar_soCornerArcsCannotOverlap() {
        let s = PillGripSilhouette(barHeight: 46, barCornerRadius: 999)
        XCTAssertEqual(s.barCornerRadius, 23, accuracy: 0.001)
    }
}
