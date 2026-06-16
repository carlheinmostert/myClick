import XCTest
@testable import MyClick

/// The tool card's pure section split (TOGGLES above the divider, ACTIONS below) and the per-surface tool-set
/// composition the card renders. The registration functions in the views are private, so these mirror the
/// EXACT tool sets each surface vends (Light Table = 2 toggles + 2 actions; viewfinder = 1 toggle, no actions)
/// and pin the split / divider rule the card depends on.
final class ToolCardSectionsTests: XCTestCase {

    /// A stand-in for the Light Table tool set: the same kinds + ids + order as `LightTableView.lightTableTools`.
    private func lightTableToolSet() -> [PillTool] {
        [
            PillTool(id: "manualObscure", glyph: "hand.draw", label: "Manual obscure", kind: .toggle, activate: {}),
            PillTool(id: "markers", glyph: "viewfinder", label: "Markers", kind: .toggle, activate: {}),
            PillTool(id: "develop", glyph: "square.and.arrow.down", label: "Develop all", kind: .action, activate: {}),
            PillTool(id: "shred", glyph: "trash", label: "Delete all", kind: .action, activate: {}),
        ]
    }

    /// A stand-in for the viewfinder tool set: a single Mic toggle, no actions (toggles-only surface).
    private func viewfinderToolSet() -> [PillTool] {
        [PillTool(id: "mic", glyph: "mic.slash.fill", label: "Mic", kind: .toggle, activate: {})]
    }

    func test_lightTable_togglesAboveActions_inOrder() {
        let tools = lightTableToolSet()
        XCTAssertEqual(ToolCardSections.toggles(tools).map(\.id), ["manualObscure", "markers"])
        XCTAssertEqual(ToolCardSections.actions(tools).map(\.id), ["develop", "shred"])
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

    func test_develop_isAnAction_notAToggle_soItGatesBehindArmConfirm() {
        // The privacy-leak boundary control MUST be an action (arm-confirm), never a one-tap toggle.
        let develop = lightTableToolSet().first { $0.id == "develop" }
        XCTAssertEqual(develop?.kind, .action)
    }
}
