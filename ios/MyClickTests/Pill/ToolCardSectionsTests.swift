import XCTest
@testable import MyClick

/// The tool card's pure section split (TOGGLES above the divider, ACTIONS below). Legacy card path —
/// the redesigned pill no longer opens a card; these helpers remain for ActionGate / mid-migration tests.
final class ToolCardSectionsTests: XCTestCase {

    private func lightTableToolSet() -> [PillTool] {
        [
            PillTool(id: "mic", glyph: "mic.slash.fill", label: "Microphone", kind: .toggle,
                     showsBarChip: false, activate: {}),
            PillTool(id: "manualObscure", glyph: "hand.draw", label: "Blur", kind: .toggle, activate: {}),
            PillTool(id: "markers", glyph: "rectangle.dashed", label: "Face Markers", kind: .toggle, activate: {}),
            PillTool(id: "shred", glyph: "trash", label: "Shred all", kind: .action, activate: {}),
            PillTool(id: "undo", glyph: "arrow.uturn.backward", label: "Undo", kind: .action,
                     requiresConfirm: false, activate: {}),
            PillTool(id: "import", glyph: "tray.and.arrow.down", label: "Import", kind: .action,
                     requiresConfirm: false, activate: {}),
        ]
    }

    private func viewfinderToolSet() -> [PillTool] {
        [PillTool(id: "mic", glyph: "mic.slash.fill", label: "Mic", kind: .toggle, showsBarChip: false, activate: {})]
    }

    func test_lightTable_togglesAboveActions_inOrder() {
        let tools = lightTableToolSet()
        XCTAssertEqual(ToolCardSections.toggles(tools).map(\.id), ["mic", "manualObscure", "markers"])
        XCTAssertEqual(ToolCardSections.actions(tools).map(\.id), ["shred", "undo", "import"])
    }

    func test_lightTable_drawsDivider_bothSectionsPresent() {
        XCTAssertTrue(ToolCardSections.showsDivider(lightTableToolSet()))
    }

    func test_viewfinder_isTogglesOnly_noActions_noDivider() {
        let tools = viewfinderToolSet()
        XCTAssertEqual(ToolCardSections.toggles(tools).map(\.id), ["mic"])
        XCTAssertTrue(ToolCardSections.actions(tools).isEmpty)
        XCTAssertFalse(ToolCardSections.showsDivider(tools))
    }

    func test_shred_isAnAction_notAToggle_soItGatesBehindArmConfirm() {
        let shred = lightTableToolSet().first { $0.id == "shred" }
        XCTAssertEqual(shred?.kind, .action)
    }

    func test_barToggles_dropsTheMic_keepsTheOtherToggles() {
        let tools = lightTableToolSet()
        XCTAssertEqual(ToolCardSections.barToggles(tools).map(\.id), ["manualObscure", "markers"])
        XCTAssertTrue(ToolCardSections.toggles(tools).contains { $0.id == "mic" })
    }

    func test_viewfinder_barToggles_isEmpty_micIsCardOnly() {
        XCTAssertTrue(ToolCardSections.barToggles(viewfinderToolSet()).isEmpty)
    }
}
