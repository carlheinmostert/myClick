import XCTest
@testable import MyClick

final class RemoveToggleTests: XCTestCase {

    func testRemoveSpecShape() {
        let spec = ToggleSpec.remove
        XCTAssertEqual(spec.id, "remove")
        XCTAssertEqual(spec.name, "Remove")
        XCTAssertTrue(spec.accentWhenOn)          // a tool-mode accent, like DoF / Styles
        XCTAssertEqual(spec.onGlyph, "person.slash")
        XCTAssertEqual(spec.glyph(on: true), "person.slash")
        XCTAssertEqual(spec.glyph(on: false), "person.slash")
    }

    /// A toggle built from the spec reads its `isOn` LIVE and flips the backing state on activate — the exact
    /// contract the Light Table pill uses to drive `session.removeMode`.
    func testToggleReadsAndFlipsLiveState() {
        var mode = false
        let tool = PillTool.toggle(spec: .remove, isOn: { mode }, activate: { mode.toggle() })
        XCTAssertFalse(tool.isOn())
        tool.activate()
        XCTAssertTrue(mode)
        XCTAssertTrue(tool.isOn())
    }
}
