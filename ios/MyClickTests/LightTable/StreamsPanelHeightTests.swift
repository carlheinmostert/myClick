import XCTest
import CoreGraphics
@testable import MyClick

/// The Light Table STREAMS panel's fit-to-content height model
/// (spec: docs/design/light-table-streams-panel-fit-to-content-spec.md).
///
/// The most important test in this file is `test_lanesSqueezeChips_butNeverBelowTheArmedRows`. Everything else
/// pins layout behaviour; that one pins a LEAK-BOUNDARY rule. Flick-to-publish sends the photo into the ARMED
/// streams, and Develop is the point of no return — so no state of this panel, including the state it is in
/// DURING a publish, may hide an armed destination. If that test ever goes red, a photographer can flick a photo
/// into a Click they cannot see.
final class StreamsPanelHeightTests: XCTestCase {

    // A representative portrait geometry: ~288pt of Streams band on an 874pt glass, which is what the panel
    // occupied at its single fixed height before this change.
    private let ceiling: CGFloat = 288
    private let handle = StreamsPanelMetrics.handleHeight   // 24
    private let header = StreamsPanelMetrics.headerHeight   // 46

    /// Everything the chips do not get, for a given note + lane block + home-indicator inset.
    private func chrome(note: CGFloat = 0, lanes: CGFloat = 0, bottomInset: CGFloat = 0) -> CGFloat {
        handle + header + note + lanes + bottomInset
    }

    private func input(chipContent: CGFloat,
                       armedChipExtent: CGFloat = 0,
                       note: CGFloat = 0,
                       lanes: CGFloat = 0,
                       bottomInset: CGFloat = 0,
                       expanded: Bool = false,
                       frozen: CGFloat? = nil) -> StreamsPanelHeight.Input {
        StreamsPanelHeight.Input(ceiling: ceiling,
                                 note: note,
                                 lanes: lanes,
                                 chipContent: chipContent,
                                 armedChipExtent: armedChipExtent,
                                 bottomInset: bottomInset,
                                 expanded: expanded,
                                 frozenPanelHeight: frozen)
    }

    // MARK: - two stops, and nothing between them

    /// THE SMALL STOP fits its content: one chip row of 44 plus the wrap's 6pt padding top and bottom, under the
    /// handle and the header. On today's geometry that is ~126pt against the old fixed 288 — the whole point of
    /// the change.
    func test_smallStop_fitsItsContent() {
        let oneRow: CGFloat = 44 + 6 + 6
        let resolved = StreamsPanelHeight.resolve(input(chipContent: oneRow))
        XCTAssertEqual(resolved.panel, chrome() + oneRow, accuracy: 0.001)
        XCTAssertEqual(resolved.chipArea, oneRow, accuracy: 0.001)
        XCTAssertLessThan(resolved.panel, ceiling)
    }

    /// THE EXPANDED STOP is today's height verbatim — the full roster at the full band. It ignores the measured
    /// content entirely: a short roster expanded still fills the band, because "expanded" means the ceiling.
    func test_expandedStop_isTheCeiling() {
        let resolved = StreamsPanelHeight.resolve(input(chipContent: 56, expanded: true))
        XCTAssertEqual(resolved.panel, ceiling, accuracy: 0.001)
        XCTAssertEqual(resolved.chipArea, ceiling - chrome(), accuracy: 0.001)
    }

    /// THE CEILING. A school group photo can produce a candidate set taller than the band, and fit-to-content
    /// with no cap would make the panel BIGGER than it is today in exactly the case where the photo most deserves
    /// the glass. Past the ceiling it clamps and the chip area scrolls — the behaviour the panel already had.
    func test_smallStop_neverExceedsTheCeiling() {
        let hugeRoster: CGFloat = 40 * 50
        let resolved = StreamsPanelHeight.resolve(input(chipContent: hugeRoster))
        XCTAssertEqual(resolved.panel, ceiling, accuracy: 0.001)
        XCTAssertEqual(resolved.chipArea, ceiling - chrome(), accuracy: 0.001)
        XCTAssertLessThan(resolved.chipArea, hugeRoster, "the overflow case must still scroll internally")
    }

    /// NO FLOOR. Nothing to show means nothing but chrome — the shortness IS the message that this photo has no
    /// options to offer. A minimum height was considered as jitter suppression and rejected because it suppresses
    /// precisely the change that carries information.
    func test_smallStop_hasNoFloorBeyondItsChrome() {
        let resolved = StreamsPanelHeight.resolve(input(chipContent: 0))
        XCTAssertEqual(resolved.panel, chrome(), accuracy: 0.001)
        XCTAssertEqual(resolved.chipArea, 0, accuracy: 0.001)
    }

    /// HOME-INDICATOR CLEARANCE. The clearance comes out of the CHIPS, never out of the panel — the band's ground
    /// still reaches the glass edge, and the last chip row stops short of it.
    ///
    /// This term did not exist before fit-to-content and is not cosmetic. The old panel was ~290pt with its chips
    /// packed at the top, so a 34pt inset was absorbed by empty band; a content-sized panel pinned to the glass
    /// bottom drops the last chip row straight into the home indicator, which is what the first sim run of this
    /// change did (measured: chip bottom 6pt off the glass edge on an iPhone 17 Pro).
    func test_bottomInset_isTakenOutOfTheChips_notOutOfThePanel() {
        let inset: CGFloat = 34
        let rows: CGFloat = 56
        let resolved = StreamsPanelHeight.resolve(input(chipContent: rows, bottomInset: inset))
        XCTAssertEqual(resolved.chipArea, rows, accuracy: 0.001)
        XCTAssertEqual(resolved.panel, chrome(bottomInset: inset) + rows, accuracy: 0.001)

        // And at the expanded stop it still comes off the chips — the panel is the ceiling either way.
        let full = StreamsPanelHeight.resolve(input(chipContent: rows, bottomInset: inset, expanded: true))
        XCTAssertEqual(full.panel, ceiling, accuracy: 0.001)
        XCTAssertEqual(full.chipArea, ceiling - chrome(bottomInset: inset), accuracy: 0.001)
    }

    /// The armed floor is measured against the SAME chrome, so the home-indicator clearance is inside the
    /// guarantee rather than eating into it.
    func test_bottomInset_isInsideTheArmedFloorToo() {
        let inset: CGFloat = 34
        let lanes = StreamsPanelHeight.laneBlockHeight(laneCount: 2, laneHeight: 38, laneSpacing: 4,
                                                       padTop: 6, padBottom: 4)
        let armedExtent: CGFloat = 56
        let resolved = StreamsPanelHeight.resolve(input(chipContent: 300, armedChipExtent: armedExtent,
                                                        lanes: lanes, bottomInset: inset, frozen: 150))
        XCTAssertGreaterThanOrEqual(resolved.chipArea, armedExtent)
        XCTAssertEqual(resolved.panel, chrome(lanes: lanes, bottomInset: inset) + armedExtent, accuracy: 0.001)
    }

    /// THE ONE CASE THE CEILING CANNOT SAVE, pinned so it is a known quantity rather than a surprise.
    ///
    /// On today's ~290pt band, THREE publish lanes (132pt) plus the handle, the header and a 34pt home-indicator
    /// clearance leave 52pt of chip area, and a chip ROW measures 56pt including the wrap's 6pt padding above and
    /// below. The ceiling wins — the panel cannot grow past the glass — so the row's padding is what gets
    /// clipped. The armed CHIP itself (6pt of top padding plus its 44pt body = 50pt) is still fully on screen,
    /// which is what the leak-boundary rule is actually about; and past that the chip area scrolls with the armed
    /// rows sorted first.
    ///
    /// If this ever goes red because the margin turned negative, the panel is one row of chrome too heavy and
    /// something above the chips has to give — not the guard.
    func test_theTightestCase_threeLanesPlusHomeIndicator_stillShowsTheArmedChipItself() {
        let inset: CGFloat = 34
        let lanes = StreamsPanelHeight.laneBlockHeight(laneCount: 3, laneHeight: 38, laneSpacing: 4,
                                                       padTop: 6, padBottom: 4)
        let chipPadV: CGFloat = 6, chipBody: CGFloat = 44
        let resolved = StreamsPanelHeight.resolve(input(chipContent: 300,
                                                        armedChipExtent: chipPadV + chipBody + chipPadV,
                                                        lanes: lanes, bottomInset: inset, frozen: 150))
        XCTAssertEqual(resolved.panel, ceiling, accuracy: 0.001, "the ceiling is the hard stop")
        XCTAssertGreaterThanOrEqual(resolved.chipArea, chipPadV + chipBody,
                                    "the armed chip's own body must still be on screen")
    }

    /// The empty-state note is a row in the same sum, not a thing that overlays the chips.
    func test_note_isATermInTheSameSum() {
        let note = StreamsPanelMetrics.noteHeight
        let resolved = StreamsPanelHeight.resolve(input(chipContent: 56, note: note))
        XCTAssertEqual(resolved.panel, chrome(note: note) + 56, accuracy: 0.001)
        XCTAssertEqual(resolved.chipArea, 56, accuracy: 0.001)
    }

    // MARK: - the handle: tap and drag reach the same two stops, and the edge never rests between

    func test_snap_goesToWhicheverStopIsNearer() {
        let small: CGFloat = 126
        XCTAssertFalse(StreamsPanelHeight.snapsToExpanded(liveHeight: 140, smallStop: small, expandedStop: ceiling))
        XCTAssertTrue(StreamsPanelHeight.snapsToExpanded(liveHeight: 270, smallStop: small, expandedStop: ceiling))
    }

    /// An exact-midpoint release resolves toward SMALL. The whole change is a distraction-reduction change, so
    /// an ambiguous release spends less glass, not more.
    func test_snap_tieGoesToTheSmallStop() {
        let small: CGFloat = 100, expanded: CGFloat = 300
        XCTAssertFalse(StreamsPanelHeight.snapsToExpanded(liveHeight: 200,
                                                          smallStop: small, expandedStop: expanded))
    }

    /// Degenerate geometry (a ceiling at or below the small stop) can never report "expanded" — there is nowhere
    /// to expand to, and a handle that toggled into a state identical to the one it left would be a dead control.
    func test_snap_refusesWhenThereIsNoRoomToExpand() {
        XCTAssertFalse(StreamsPanelHeight.snapsToExpanded(liveHeight: 200, smallStop: 288, expandedStop: 288))
        XCTAssertFalse(StreamsPanelHeight.snapsToExpanded(liveHeight: 400, smallStop: 300, expandedStop: 288))
    }

    /// The handle rides the panel's TOP edge, so dragging UP (a negative translation) makes the panel taller —
    /// and the edge refuses to go past either stop, so it can never be dragged into a size that is not on offer.
    func test_drag_followsTheFingerAndClampsToTheTwoStops() {
        let small: CGFloat = 126
        XCTAssertEqual(StreamsPanelHeight.draggedHeight(base: small, translation: -60,
                                                        smallStop: small, expandedStop: ceiling),
                       small + 60, accuracy: 0.001)
        XCTAssertEqual(StreamsPanelHeight.draggedHeight(base: small, translation: -9_999,
                                                        smallStop: small, expandedStop: ceiling),
                       ceiling, accuracy: 0.001)
        XCTAssertEqual(StreamsPanelHeight.draggedHeight(base: ceiling, translation: 9_999,
                                                        smallStop: small, expandedStop: ceiling),
                       small, accuracy: 0.001)
    }

    // MARK: - the resize freeze

    /// While frozen the model HOLDS its last resolved height and does not follow the content — and on release it
    /// resolves ONCE to the current content rather than replaying what it missed.
    func test_freeze_holdsTheHeightThenResolvesOnceOnRelease() {
        let before: CGFloat = 126
        let frozen = StreamsPanelHeight.resolve(input(chipContent: 300, frozen: before))
        XCTAssertEqual(frozen.panel, before, accuracy: 0.001)

        let released = StreamsPanelHeight.resolve(input(chipContent: 300))
        XCTAssertEqual(released.panel, min(ceiling, chrome() + 300), accuracy: 0.001)
    }

    /// LANES SQUEEZE, THEY DO NOT GROW (founder decision, overriding the spec's own recommendation). The panel
    /// holds the height it had before the publish started and the arriving lane block takes its room out of the
    /// chip area.
    func test_lanes_squeezeTheChipArea_ratherThanGrowingThePanel() {
        let held: CGFloat = 220
        let lanes = StreamsPanelHeight.laneBlockHeight(laneCount: 2, laneHeight: 38, laneSpacing: 4,
                                                       padTop: 6, padBottom: 4)
        let resolved = StreamsPanelHeight.resolve(input(chipContent: 150, armedChipExtent: 56,
                                                        lanes: lanes, frozen: held))
        XCTAssertEqual(resolved.panel, held, accuracy: 0.001, "the panel must not grow for lanes")
        XCTAssertEqual(resolved.chipArea, held - chrome(lanes: lanes), accuracy: 0.001)
    }

    /// THE LEAK-BOUNDARY GUARD, and the reason this file exists.
    ///
    /// The chip area compresses under an arriving lane block, but NEVER below the armed rows —
    /// `validBands` sorts armed destinations first, so keeping the armed extent on screen keeps every armed chip
    /// visible. Where "hold the height" and "keep the armed rows visible" disagree, the correctness rule wins and
    /// the panel takes the minimum extra height that keeps them on screen.
    ///
    /// The numbers are the spec's own worst case: a small stop of roughly 150pt with three publish lanes
    /// (~132pt) arriving. Held alone, the chip area would collapse to nothing and the armed chips would vanish
    /// for the duration of the publish — during the exact operation the constraint exists to protect.
    func test_lanesSqueezeChips_butNeverBelowTheArmedRows() {
        let held: CGFloat = 150
        let lanes = StreamsPanelHeight.laneBlockHeight(laneCount: 3, laneHeight: 38, laneSpacing: 4,
                                                       padTop: 6, padBottom: 4)
        let armedExtent: CGFloat = 44 + 6 + 6            // one armed chip row plus the wrap's padding

        // Without the guard this would be `held - chrome(lanes:)`, which is negative here.
        XCTAssertLessThan(held - chrome(lanes: lanes), armedExtent,
                          "precondition: holding alone would clip the armed rows")

        let resolved = StreamsPanelHeight.resolve(input(chipContent: 300, armedChipExtent: armedExtent,
                                                        lanes: lanes, frozen: held))
        XCTAssertGreaterThanOrEqual(resolved.chipArea, armedExtent,
                                    "an armed destination was hidden while a publish was in flight")
        XCTAssertEqual(resolved.panel, chrome(lanes: lanes) + armedExtent, accuracy: 0.001,
                       "the panel grows by the MINIMUM that keeps the armed rows on screen, and no more")
    }

    /// The guard is a floor, not a licence to ignore the ceiling: a pathological armed set still clamps and
    /// scrolls, because the alternative is a panel taller than the glass it sits on.
    func test_armedFloor_stillObeysTheCeiling() {
        let resolved = StreamsPanelHeight.resolve(input(chipContent: 900, armedChipExtent: 900, frozen: 150))
        XCTAssertEqual(resolved.panel, ceiling, accuracy: 0.001)
    }

    /// The expanded stop is above every one of these terms — a freeze cannot shrink it and lanes cannot grow it.
    func test_expandedStop_isUnaffectedByTheFreezeOrTheLanes() {
        let resolved = StreamsPanelHeight.resolve(input(chipContent: 20, armedChipExtent: 20,
                                                        lanes: 132, expanded: true, frozen: 100))
        XCTAssertEqual(resolved.panel, ceiling, accuracy: 0.001)
    }

    // MARK: - the small stop a drag is measured against

    /// `smallStop` answers "where does a released drag snap back to", so it must ignore both the current
    /// expansion and any freeze — a drag is the user resizing on purpose, and neither may bias where it can go.
    func test_smallStop_ignoresExpansionAndFreeze() {
        let content: CGFloat = 56
        let expected = chrome() + content
        XCTAssertEqual(StreamsPanelHeight.smallStop(input(chipContent: content, expanded: true, frozen: 250)),
                       expected, accuracy: 0.001)
    }

    // MARK: - the lane block's own arithmetic

    /// The lane block is `n` rows, the gaps between them, AND its own top/bottom padding. The padding is the part
    /// the old code got wrong: it subtracted the rows plus a bare 6 while rendering 6 above and 4 below, so the
    /// chip scroll view overflowed its parent by 4pt and survived only on a `.clipped()`.
    func test_laneBlockHeight_includesItsOwnPadding() {
        XCTAssertEqual(StreamsPanelHeight.laneBlockHeight(laneCount: 0, laneHeight: 38, laneSpacing: 4,
                                                          padTop: 6, padBottom: 4), 0)
        XCTAssertEqual(StreamsPanelHeight.laneBlockHeight(laneCount: 1, laneHeight: 38, laneSpacing: 4,
                                                          padTop: 6, padBottom: 4), 48)
        XCTAssertEqual(StreamsPanelHeight.laneBlockHeight(laneCount: 3, laneHeight: 38, laneSpacing: 4,
                                                          padTop: 6, padBottom: 4), 132)
    }
}
