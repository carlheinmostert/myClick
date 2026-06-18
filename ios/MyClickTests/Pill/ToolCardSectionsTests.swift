import XCTest
@testable import MyClick

/// The tool card's pure section split (TOGGLES above the divider, ACTIONS below) and the per-surface tool-set
/// composition the card renders. The registration functions in the views are private, so these mirror the
/// EXACT tool sets each surface vends (Light Table = 3 toggles + 3 actions; viewfinder = 1 toggle, no actions)
/// and pin the split / divider rule the card depends on, plus the bar-chip filter (`barToggles`).
final class ToolCardSectionsTests: XCTestCase {

    /// A stand-in for the Light Table tool set: the same kinds + ids + order as `LightTableView.lightTableTools`.
    /// The mic is CARD-ONLY (`showsBarChip: false`, this wave); the other two toggles keep their bar chips. The
    /// actions are Keep all / Shred all / Undo.
    private func lightTableToolSet() -> [PillTool] {
        [
            PillTool(id: "mic", glyph: "mic.slash.fill", label: "Microphone", kind: .toggle,
                     showsBarChip: false, activate: {}),
            PillTool(id: "manualObscure", glyph: "hand.draw", label: "Blur", kind: .toggle, activate: {}),
            PillTool(id: "markers", glyph: "rectangle.dashed", label: "Face Markers", kind: .toggle, activate: {}),
            PillTool(id: "keep", glyph: "tray.and.arrow.down", label: "Keep all", kind: .action,
                     requiresConfirm: false, activate: {}),
            PillTool(id: "shred", glyph: "trash", label: "Shred all", kind: .action, activate: {}),
            PillTool(id: "undo", glyph: "arrow.uturn.backward", label: "Undo", kind: .action,
                     requiresConfirm: false, activate: {}),
        ]
    }

    /// A stand-in for the viewfinder tool set: a single Mic toggle, no actions (toggles-only surface). The mic is
    /// card-only here too (`showsBarChip: false`) — the bar's leading slot hosts the drill-IN handle, not the mic.
    private func viewfinderToolSet() -> [PillTool] {
        [PillTool(id: "mic", glyph: "mic.slash.fill", label: "Mic", kind: .toggle, showsBarChip: false, activate: {})]
    }

    func test_lightTable_togglesAboveActions_inOrder() {
        let tools = lightTableToolSet()
        XCTAssertEqual(ToolCardSections.toggles(tools).map(\.id), ["mic", "manualObscure", "markers"])
        XCTAssertEqual(ToolCardSections.actions(tools).map(\.id), ["keep", "shred", "undo"])
    }

    func test_lightTable_drawsDivider_bothSectionsPresent() {
        XCTAssertTrue(ToolCardSections.showsDivider(lightTableToolSet()))
    }

    func test_viewfinder_isTogglesOnly_noActions_noDivider() {
        let tools = viewfinderToolSet()
        XCTAssertEqual(ToolCardSections.toggles(tools).map(\.id), ["mic"])
        XCTAssertTrue(ToolCardSections.actions(tools).isEmpty)        // viewfinder card has NO actions today
        XCTAssertFalse(ToolCardSections.showsDivider(tools))          // toggles-only -> no divider
    }

    func test_shred_isAnAction_notAToggle_soItGatesBehindArmConfirm() {
        // The destructive bulk-cut MUST be an action (arm-confirm), never a one-tap toggle.
        let shred = lightTableToolSet().first { $0.id == "shred" }
        XCTAssertEqual(shred?.kind, .action)
    }

    // MARK: the bar-chip filter (this wave)

    func test_barToggles_dropsTheMic_keepsTheOtherToggles() {
        // The mic is card-only (`showsBarChip == false`); the card still renders it (it's in `toggles`), but the
        // BAR does not (`barToggles`). The other two toggles keep their bar chips — out of scope to drop them.
        let tools = lightTableToolSet()
        XCTAssertEqual(ToolCardSections.barToggles(tools).map(\.id), ["manualObscure", "markers"])
        XCTAssertTrue(ToolCardSections.toggles(tools).contains { $0.id == "mic" })  // card still has it
    }

    func test_viewfinder_barToggles_isEmpty_micIsCardOnly() {
        // The viewfinder's only tool is the card-only mic, so the bar shows NO toggle chips (its leading slot is
        // the drill-IN handle instead).
        XCTAssertTrue(ToolCardSections.barToggles(viewfinderToolSet()).isEmpty)
    }
}
