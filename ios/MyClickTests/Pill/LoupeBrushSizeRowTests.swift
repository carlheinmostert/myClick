import XCTest
import SwiftUI
import UIKit
@testable import MyClick

/// THE BRUSH-SIZE SLIDER BELONGS TO THE TOOLBAR, AND TO ONE SURFACE ONLY.
///
/// Carl, 2026-07-28, after the numbers were measured: the loupe's brush-size slider comes OFF the photo and goes
/// into the floating toolbar's Remove L2 panel, on ONE row. Loupe only — the filmstrip has no brush-size control
/// today and its toolbar has no row budget to grow one.
///
/// Two things are asserted here, because two different mistakes are available.
///
/// 1. THE GATE. One chrome tree serves BOTH Light Table surfaces (`LightTableView.lightTablePillChrome` builds
///    it once for the strip and the loupe alike), so "loupe only" is not a property of where the code lives —
///    it is a predicate that has to be asked, and can be forgotten. This is the same class of defect as the five
///    catalogued in `EraseConfirmHostingParityTests`: a change made on one surface with nobody checking the
///    sibling. So these drive the REAL production tree from `PillChromeBuilders.lightTable` and assert the strip
///    never carries the row, not merely that the loupe does.
///
/// 2. THE BUDGET. The row is one line inside 288pt that also holds the back chevron and the brush chips, and
///    captions GROW with Dynamic Type — "Erase brush" is ~71pt at the default text size and ~110pt at AX1. A
///    slider with a hardcoded width would fit at default and wrap the row one notch up. `LoupeBrushRowLayout` is
///    the arithmetic that makes that impossible, and it is asserted across the whole Dynamic Type ladder,
///    including with the Apply-brush chip alongside (which appears the moment a stroke resolves, while the brush
///    stays armed underneath it).
@MainActor
final class LoupeBrushSizeRowTests: XCTestCase {

    private static let removeID = "pill.surface.lightTable.shared.l1.remove"
    private static let eraseBrushID = "pill.surface.lightTable.shared.l1.remove.eraseBrush"
    private static let applyBrushID = "pill.surface.lightTable.shared.l1.remove.applyBrush"
    private static let refineID = "pill.surface.lightTable.shared.l1.depthOfField"

    /// The loupe's real L2 content width: the 308pt L1 capsule less the panel's 10pt padding each side.
    private static let loupeContentWidth: CGFloat = 288

    /// The production Light Table chrome, parameterised only by what this file is about.
    private func chrome(
        loupe: Bool,
        brushArmed: Bool,
        pendingBrush: Bool = false,
        radius: @escaping () -> Double = { 0.03 },
        setRadius: @escaping (Double) -> Void = { _ in }
    ) -> PillChrome {
        PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualBlurVerdict: { .available },
            manualObscureOn: { false },
            toggleManualObscure: {},
            markersOn: { false },
            toggleMarkers: {},
            stylesSelected: { ObscureStyle.factoryDefault },
            appDefaultStyle: { ObscureStyle.factoryDefault },
            applyStyle: { _ in },
            focusVerdict: { .available },
            dofOn: { false },
            applyFocus: {},
            dofBrushOn: { false },
            toggleDoFBrush: {},
            removalVerdict: { .available },
            removeOn: { true },
            armRemovePerson: {},
            disarmRemovePerson: {},
            removeBrushOn: { brushArmed },
            toggleRemoveBrush: {},
            loupeActive: { loupe },
            brushRadiusFraction: radius,
            setBrushRadiusFraction: setRadius,
            brushRadiusBounds: PersonBrushOverlay.radiusFractionBounds,
            removalTargetName: { nil },
            pendingRemoveBrush: { pendingBrush },
            applyRemoveBrush: {},
            undoAvailable: { false },
            undoDepth: { 0 },
            onUndo: {},
            micEnabled: { false },
            onMicToggle: {},
            shredEnabled: { false },
            shredCount: { 0 },
            onShred: {},
            onImport: {}
        ))
    }

    private static func find(id: String, in nodes: [PillNode]) -> PillNode? {
        for n in nodes {
            if n.id == id { return n }
            if let hit = find(id: id, in: n.children) { return hit }
        }
        return nil
    }

    private static func everyNode(in nodes: [PillNode]) -> [PillNode] {
        nodes.flatMap { [$0] + everyNode(in: $0.children) }
    }

    private func removeBranch(loupe: Bool, brushArmed: Bool, pendingBrush: Bool = false) throws -> PillNode {
        try XCTUnwrap(Self.find(id: Self.removeID,
                                in: chrome(loupe: loupe, brushArmed: brushArmed,
                                           pendingBrush: pendingBrush).nodes))
    }

    // MARK: - 1. the gate: loupe only, armed only

    /// The whole point of the move. Drilling Edit → Remove in the loupe with the brush armed must put the
    /// slider in the panel — that is the state the on-glass control used to occupy.
    func test_theLoupeVendsTheBrushSizeRowWhileTheEraseBrushIsArmed() throws {
        let remove = try removeBranch(loupe: true, brushArmed: true)
        XCTAssertEqual(remove.accessory, .brushSize,
                       "the loupe's armed erase brush must put its size control in the toolbar panel")
    }

    /// THE SURFACE GATE. Same tree, same armed brush, strip instead of loupe. The filmstrip has no brush-size
    /// control today and must not grow one — its toolbar cannot seat this row.
    func test_theStripNeverCarriesTheBrushSizeRow() throws {
        let remove = try removeBranch(loupe: false, brushArmed: true)
        XCTAssertNil(remove.accessory,
                     "the strip's chrome must never carry the brush-size row, armed or not")
        XCTAssertNil(remove.accessoryValue, "and it must not carry the value seam either")
        XCTAssertNil(remove.onAccessoryValue)
    }

    /// THE STATE GATE. With the brush off there is no brush to size, so the panel goes back to its ordinary
    /// tile grid rather than showing a slider for a tool that is not armed.
    func test_theRowIsNotVendedWhenTheEraseBrushIsOff() throws {
        let remove = try removeBranch(loupe: true, brushArmed: false)
        XCTAssertNil(remove.accessory)
        XCTAssertNil(remove.accessoryValue)
        XCTAssertNil(remove.onAccessoryValue)
    }

    /// THE ROW SURVIVES A RESOLVED STROKE. X64 keeps this L2 open once a stroke lands so Apply brush stays
    /// reachable, and C-T33 keeps the brush live underneath it. A size control that vanished on resolve was
    /// half of the old dead-brush trap; it must still be there, with BOTH chips beside it.
    func test_theRowSurvivesAResolvedStroke_alongsideTheApplyBrushChip() throws {
        let remove = try removeBranch(loupe: true, brushArmed: true, pendingBrush: true)
        XCTAssertEqual(remove.accessory, .brushSize)
        let childIDs = remove.children.map(\.id)
        XCTAssertEqual(childIDs, [Self.eraseBrushID, Self.applyBrushID],
                       "the row carries both brush chips once a stroke has resolved")
    }

    /// NOTHING ELSE IN THE TREE ASKS FOR A BESPOKE ROW. Stated as a census rather than a spot check, because
    /// the failure mode of a new accessory tag is a branch quietly losing its tile grid. Refine (the DoF brush,
    /// which keeps its slider ON the glass) is named explicitly — it is the one that looks like it should have
    /// one and deliberately does not.
    func test_theBrushSizeRowIsTheOnlyAccessoryInTheWholeTree() {
        let all = Self.everyNode(in: chrome(loupe: true, brushArmed: true, pendingBrush: true).nodes)
        let withAccessory = all.filter { $0.accessory != nil }.map(\.id)
        XCTAssertEqual(withAccessory, [Self.removeID],
                       "exactly one branch may replace its tile grid — got \(withAccessory)")

        let refine = Self.find(id: Self.refineID, in: chrome(loupe: true, brushArmed: true).nodes)
        XCTAssertNil(refine?.accessory,
                     "the DoF / Refine brush keeps its size control on the glass — it must not sprout a row")
    }

    // MARK: - 2. the value seam

    /// The slider reads and writes the SHARED radius both brush surfaces paint with, through plain closures.
    /// The model carries no `Binding`; the view builds one from these.
    func test_theRowReadsAndWritesTheSharedBrushRadius() throws {
        var stored = 0.03
        let remove = try XCTUnwrap(Self.find(
            id: Self.removeID,
            in: chrome(loupe: true, brushArmed: true,
                       radius: { stored }, setRadius: { stored = $0 }).nodes))

        let read = try XCTUnwrap(remove.accessoryValue)
        let write = try XCTUnwrap(remove.onAccessoryValue)
        XCTAssertEqual(read(), 0.03, accuracy: 0.0001)
        write(0.07)
        XCTAssertEqual(stored, 0.07, accuracy: 0.0001)
        XCTAssertEqual(read(), 0.07, accuracy: 0.0001,
                       "the seam must read live session truth, not a snapshot taken at build time")
    }

    /// The range offered is the brush's real range, so the slider cannot set a radius the session would clamp
    /// away underneath it (which would read on device as a slider that stops responding near its ends).
    func test_theRowOffersExactlyTheBrushesOwnRadiusRange() throws {
        let remove = try removeBranch(loupe: true, brushArmed: true)
        XCTAssertEqual(remove.accessoryBounds.lowerBound,
                       Double(PersonBrushOverlay.minRadiusFraction), accuracy: 0.0001)
        XCTAssertEqual(remove.accessoryBounds.upperBound,
                       Double(PersonBrushOverlay.maxRadiusFraction), accuracy: 0.0001)
    }

    // MARK: - 3. the one-row budget, across the whole Dynamic Type ladder

    private static let ladder: [(name: String, category: UIContentSizeCategory)] = [
        ("xSmall", .extraSmall), ("small", .small), ("medium", .medium),
        ("large (DEFAULT)", .large), ("xLarge", .extraLarge), ("xxLarge", .extraExtraLarge),
        ("xxxLarge", .extraExtraExtraLarge),
        ("AX1", .accessibilityMedium), ("AX2", .accessibilityLarge), ("AX3", .accessibilityExtraLarge),
        ("AX4", .accessibilityExtraExtraLarge), ("AX5", .accessibilityExtraExtraExtraLarge),
    ]

    private static let oneChip = [LoupeBrushRowLayout.Chip(label: "Erase brush", status: "On")]
    private static let twoChips = [
        LoupeBrushRowLayout.Chip(label: "Erase brush", status: "On"),
        LoupeBrushRowLayout.Chip(label: "Apply brush", status: "Tap again"),
    ]

    /// THE CLAIM THE WHOLE MOVE RESTS ON: at every text size iOS offers, with one chip or two, the row still
    /// has a usable slider on ONE line. If this ever fails the row must not ship — that is a decision for Carl,
    /// not a thing to paper over with a stub slider or a wrapped second row.
    func test_theRowKeepsAUsableSliderAtEveryTextSize() {
        for (name, category) in Self.ladder {
            for (label, chips) in [("armed", Self.oneChip), ("armed + resolved", Self.twoChips)] {
                let plan = LoupeBrushRowLayout.plan(
                    contentWidth: Self.loupeContentWidth, chips: chips,
                    showsBack: true, sizeCategory: category)
                XCTAssertTrue(plan.fits, "\(name) / \(label): the row cannot seat a usable slider")
                XCTAssertGreaterThanOrEqual(
                    plan.sliderWidth, LoupeBrushRowLayout.minimumSliderWidth,
                    "\(name) / \(label): slider fell to \(plan.sliderWidth)pt")
            }
        }
    }

    /// THE ROW SPENDS ITS BUDGET EXACTLY — never a point more. Overspending is what a wrapped row looks like
    /// before it wraps, and it is invisible until somebody turns their text size up.
    func test_theRowNeverOverspendsTheContentWidth() {
        for (name, category) in Self.ladder {
            for chips in [Self.oneChip, Self.twoChips] {
                let plan = LoupeBrushRowLayout.plan(
                    contentWidth: Self.loupeContentWidth, chips: chips,
                    showsBack: true, sizeCategory: category)
                let spent = LoupeBrushRowLayout.backChevronWidth
                    + plan.chipWidths.reduce(0, +)
                    + CGFloat(plan.chipWidths.count + 1) * LoupeBrushRowLayout.spacing
                    + plan.smallGlyphWidth + plan.largeGlyphWidth
                    + LoupeBrushRowLayout.sliderGlyphSpacing * 2
                    + plan.sliderWidth
                XCTAssertEqual(spent, Self.loupeContentWidth, accuracy: 0.01,
                               "\(name): the row spent \(spent)pt of a \(Self.loupeContentWidth)pt line")
            }
        }
    }

    /// THE SLIDER IS FLEXIBLE, NOT A SECOND HARDCODED WIDTH. Narrow the panel and the slider — and only the
    /// slider — gives up exactly that much. This is the property a fixed 128pt track would not have.
    func test_theSliderAbsorbsTheRemainder_ratherThanCarryingAFixedWidth() {
        let wide = LoupeBrushRowLayout.plan(contentWidth: 288, chips: Self.oneChip,
                                            showsBack: true, sizeCategory: .large)
        let narrow = LoupeBrushRowLayout.plan(contentWidth: 248, chips: Self.oneChip,
                                              showsBack: true, sizeCategory: .large)
        XCTAssertEqual(wide.chipWidths, narrow.chipWidths, "the chips do not move")
        XCTAssertEqual(wide.sliderWidth - narrow.sliderWidth, 40, accuracy: 0.01,
                       "the slider takes the whole difference")
    }

    /// WHAT GIVES WAY WHEN IT HAS TO. At the default size with one chip the chip names itself, exactly as it
    /// does in the grid. Add the Apply-brush chip, or turn the text up to AX1, and the captions go rather than
    /// the row wrapping or the slider becoming a stub. The discs, their state fill, their arm ring and their
    /// VoiceOver labels are untouched either way.
    func test_captionsGiveWayBeforeTheRowDoes() {
        let comfortable = LoupeBrushRowLayout.plan(contentWidth: Self.loupeContentWidth, chips: Self.oneChip,
                                                   showsBack: true, sizeCategory: .large)
        XCTAssertTrue(comfortable.showsCaptions,
                      "at the default size a single chip must still show 'Erase brush'")

        let crowded = LoupeBrushRowLayout.plan(contentWidth: Self.loupeContentWidth, chips: Self.twoChips,
                                               showsBack: true, sizeCategory: .large)
        XCTAssertFalse(crowded.showsCaptions, "two captioned chips cannot share the line with a slider")

        let accessible = LoupeBrushRowLayout.plan(contentWidth: Self.loupeContentWidth, chips: Self.oneChip,
                                                  showsBack: true, sizeCategory: .accessibilityMedium)
        XCTAssertFalse(accessible.showsCaptions, "at AX1 the caption yields so the slider stays usable")
    }

    /// The flanking size dots stop growing at AX1 (`glyphScalingCeiling`). They are magnitude cues, not text;
    /// unbounded they reach ~35pt each at AX3 and eat the track they are labelling — which would make the
    /// control worse for precisely the users the scaling exists for.
    func test_theSizeDotsStopGrowingSoTheyCannotEatTheTrack() {
        let ax1 = LoupeBrushRowLayout.glyphPointSizes(for: .accessibilityMedium)
        let ax5 = LoupeBrushRowLayout.glyphPointSizes(for: .accessibilityExtraExtraExtraLarge)
        XCTAssertEqual(ax1.small, ax5.small, accuracy: 0.01)
        XCTAssertEqual(ax1.large, ax5.large, accuracy: 0.01)

        let plain = LoupeBrushRowLayout.glyphPointSizes(for: .large)
        XCTAssertGreaterThan(ax1.large, plain.large, "they must still scale up to the ceiling")
    }

    /// THE MEASURED ROW, printed as a table. Not a pass/fail on its own — the assertions above own that — but
    /// the numbers a human is asked to sign off on should be produced by the same code that draws the row,
    /// not typed into a report by hand.
    func test_recordTheMeasuredRowWidths() {
        var lines = ["", "loupe L2 brush row — content width \(Self.loupeContentWidth)pt, back chevron present",
                     "size            chips  captions  chipW           dots     slider"]
        for (name, category) in Self.ladder {
            for (which, chips) in [("1", Self.oneChip), ("2", Self.twoChips)] {
                let p = LoupeBrushRowLayout.plan(contentWidth: Self.loupeContentWidth, chips: chips,
                                                 showsBack: true, sizeCategory: category)
                let widths = p.chipWidths.map { String(format: "%.1f", Double($0)) }.joined(separator: "+")
                lines.append(String(format: "%-15@ %5@  %8@  %-14@  %5.1f  %7.1f",
                                    name as NSString, which as NSString,
                                    (p.showsCaptions ? "yes" : "no") as NSString, widths as NSString,
                                    Double(p.smallGlyphWidth + p.largeGlyphWidth), Double(p.sliderWidth)))
            }
        }
        print(lines.joined(separator: "\n"))
        XCTAssertFalse(lines.isEmpty)
    }

    // MARK: - 4. the rendered row really is one line

    /// THE ARITHMETIC ABOVE IS ONLY A PROMISE UNTIL SWIFTUI KEEPS IT. This mounts the REAL `PillL2Row` twice
    /// over the same nodes — once with the accessory, once as the ordinary caption grid — and asserts the
    /// accessory version is NEVER TALLER.
    ///
    /// Stated as a COMPARISON rather than against a number, because a number would only ever be the number this
    /// row happens to lay out at today. The grid is the thing Carl rejected a second row against: with the
    /// chevron and one or two chips it resolves to exactly one line of tiles, so "no taller than the grid" IS
    /// "one row". A row that wrapped, or a slider that pushed the chips onto a second line, would show up here
    /// as a panel that grew — which is the failure the whole layout exists to prevent.
    func test_theAccessoryRowIsNeverTallerThanTheGridItReplaces() {
        for size in [DynamicTypeSize.large, .xLarge, .accessibility1, .accessibility5] {
            for (which, chips) in [("armed", 1), ("armed + resolved", 2)] {
                let row = renderedRowSize(chipCount: chips, dynamicTypeSize: size, withAccessory: true)
                let grid = renderedRowSize(chipCount: chips, dynamicTypeSize: size, withAccessory: false)
                XCTAssertLessThanOrEqual(
                    row.height, grid.height + 0.5,
                    "\(size) / \(which): the brush row laid out \(row.height)pt against the grid's \(grid.height)pt")
                XCTAssertGreaterThan(row.height, 40, "\(size) / \(which): the row did not lay out at all")
                XCTAssertEqual(row.width, 308, accuracy: 0.5,
                               "\(size) / \(which): the row must fill the L1 width and never exceed it")
            }
        }
    }

    /// Lay out a real `PillL2Row` over the brush nodes and return its size.
    private func renderedRowSize(chipCount: Int,
                                 dynamicTypeSize: DynamicTypeSize,
                                 withAccessory: Bool) -> CGSize {
        let nodes = Array(Self.brushRowNodes.prefix(chipCount))
        let spec = PillL2AccessorySpec(kind: .brushSize,
                                       value: { 0.03 },
                                       bounds: PersonBrushOverlay.radiusFractionBounds,
                                       onValue: { _ in })
        let row = PillL2Row(
            nodes: nodes,
            canGoBack: true,
            chrome: .captionStatus,
            maxWidth: 308,
            armedActionID: nil,
            armProgress: 0,
            onBack: {},
            onTap: { _ in },
            accessory: withAccessory ? spec : nil
        )
        .environment(\.dynamicTypeSize, dynamicTypeSize)
        .fixedSize()

        let host = UIHostingController(rootView: row)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let size = host.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                height: CGFloat.greatestFiniteMagnitude))
        print("row size — \(dynamicTypeSize) / \(chipCount) chip(s) / "
              + "\(withAccessory ? "accessory" : "grid"): \(size)")
        return size
    }

    /// The two chips the Remove branch actually vends, mirrored as plain nodes so the render test needs no
    /// session. Ids and labels match `PillChromeBuilders`.
    private static let brushRowNodes: [PillNode] = [
        PillNode(id: eraseBrushID, kind: .toggle, label: "Erase brush",
                 glyph: .sfSymbol(on: "hand.draw.fill", off: "hand.draw"),
                 statusKind: .onOff, isOn: { true }),
        PillNode(id: applyBrushID, kind: .action, label: "Apply brush",
                 glyph: .sfSymbol(on: "checkmark.circle.fill", off: nil),
                 statusKind: .action, requiresConfirm: true),
    ]
}
