import XCTest
@testable import MyClick

/// The GENERIC cascading multi-level select state machine (`MultiLevelSelectModel`) — the pure logic
/// behind `MultiLevelSelectBar`. These tests deliberately use a synthetic, domain-free tree of `String`
/// values so the model is proven WITHOUT SwiftUI and WITHOUT any style type: tree navigation (drill,
/// replace-siblings-below, path tracking), single-vs-double-tap intent, and transient-label text.
final class MultiLevelSelectModelTests: XCTestCase {
    typealias Node = MultiLevelSelectNode<String>
    typealias Model = MultiLevelSelectModel<String>

    /// A two- and three-deep synthetic tree:
    ///   root
    ///     alpha  (leaf, value "A")
    ///     beta   (parent) → b1(leaf "B1"), b2(leaf "B2")
    ///     gamma  (parent) → g1(leaf "G1"), gsub(parent) → deep(leaf "D1")
    private func tree() -> Node {
        Node(id: "root", label: "Root", children: [
            Node(id: "alpha", label: "Alpha", value: "A"),
            Node(id: "beta", label: "Beta", children: [
                Node(id: "b1", label: "B1", value: "B1"),
                Node(id: "b2", label: "B2", value: "B2"),
            ]),
            Node(id: "gamma", label: "Gamma", children: [
                Node(id: "g1", label: "G1", value: "G1"),
                Node(id: "gsub", label: "GSub", children: [
                    Node(id: "deep", label: "Deep", value: "D1"),
                ]),
            ]),
        ])
    }

    private func model(applied: String? = nil) -> Model {
        Model(root: tree(), appliedLeafID: applied)
    }

    // MARK: initial row

    func test_open_showsLevelOneRow_withRootChildren() {
        let m = model()
        XCTAssertEqual(m.rows.count, 1)
        XCTAssertEqual(m.rows[0].level, 0)
        XCTAssertEqual(m.rows[0].chips.map(\.id), ["alpha", "beta", "gamma"])
    }

    func test_leafAndParentChips_areFlaggedCorrectly() {
        let chips = model().rows[0].chips
        XCTAssertTrue(chips[0].isLeaf)    // alpha is a leaf
        XCTAssertFalse(chips[1].isLeaf)   // beta drills
        XCTAssertFalse(chips[2].isLeaf)   // gamma drills
    }

    // MARK: tap intent (single vs double gating is in the view; intent is pure)

    func test_tapIntent_leaf_selectsItsValue() {
        XCTAssertEqual(model().tapIntent(nodeID: "alpha", atLevel: 0), .select("A"))
    }

    func test_tapIntent_parent_drills() {
        XCTAssertEqual(model().tapIntent(nodeID: "beta", atLevel: 0), .drill(nodeID: "beta"))
    }

    // MARK: drill appends a NEW row BELOW (never inserted between)

    func test_drill_appendsChildrenAsNewBottomRow() {
        var m = model()
        m.drill(nodeID: "beta", atLevel: 0)
        XCTAssertEqual(m.rows.count, 2)
        XCTAssertEqual(m.rows[0].chips.map(\.id), ["alpha", "beta", "gamma"], "level-1 row is preserved on top")
        XCTAssertEqual(m.rows[1].chips.map(\.id), ["b1", "b2"], "beta's children append below")
    }

    func test_drill_marksTheDrilledParentActivePath() {
        var m = model()
        m.drill(nodeID: "beta", atLevel: 0)
        let betaChip = m.rows[0].chips.first { $0.id == "beta" }!
        XCTAssertTrue(betaChip.isActivePath, "the drilled parent carries the blue active-path mark")
        XCTAssertFalse(m.rows[0].chips.first { $0.id == "gamma" }!.isActivePath)
    }

    func test_drill_multiLevel_appendsInTopToBottomOrder() {
        var m = model()
        m.drill(nodeID: "gamma", atLevel: 0)   // row 1 = g1, gsub
        m.drill(nodeID: "gsub", atLevel: 1)    // row 2 = deep
        XCTAssertEqual(m.rows.map { $0.chips.map(\.id) },
                       [["alpha", "beta", "gamma"], ["g1", "gsub"], ["deep"]])
    }

    // MARK: selecting a DIFFERENT parent replaces every row below it

    func test_drillSibling_replacesRowsBelow_neverInsertsBetween() {
        var m = model()
        m.drill(nodeID: "gamma", atLevel: 0)   // rows: [root.children], [g1, gsub]
        m.drill(nodeID: "gsub", atLevel: 1)    // rows: …, [g1, gsub], [deep]
        XCTAssertEqual(m.rows.count, 3)
        // Now drill a DIFFERENT level-1 parent — every row below level 0 is replaced.
        m.drill(nodeID: "beta", atLevel: 0)
        XCTAssertEqual(m.rows.count, 2, "the deep gamma rows are truncated, replaced by beta's row")
        XCTAssertEqual(m.rows[1].chips.map(\.id), ["b1", "b2"])
        XCTAssertTrue(m.rows[0].chips.first { $0.id == "beta" }!.isActivePath)
        XCTAssertFalse(m.rows[0].chips.first { $0.id == "gamma" }!.isActivePath)
    }

    func test_drill_onLeaf_isNoOp() {
        var m = model()
        m.drill(nodeID: "alpha", atLevel: 0)
        XCTAssertEqual(m.rows.count, 1, "drilling a leaf does nothing")
    }

    // MARK: select tracks the applied leaf

    func test_select_marksLeafSelected_keepsRows() {
        var m = model()
        m.drill(nodeID: "beta", atLevel: 0)
        m.select(nodeID: "b2", atLevel: 1)
        XCTAssertEqual(m.rows.count, 2, "select keeps the cascade open")
        XCTAssertTrue(m.rows[1].chips.first { $0.id == "b2" }!.isSelected)
        XCTAssertFalse(m.rows[1].chips.first { $0.id == "b1" }!.isSelected)
    }

    func test_value_forLeaf_returnsPayload_nilForParent() {
        var m = model()
        m.drill(nodeID: "beta", atLevel: 0)
        XCTAssertEqual(m.value(forLeaf: "b1", atLevel: 1), "B1")
        XCTAssertNil(m.value(forLeaf: "beta", atLevel: 0), "a parent has no value")
    }

    // MARK: reopen level — restores the drill chain down to the applied leaf's parent

    func test_reopen_atTopLevelLeaf_isSingleRow() {
        let m = model(applied: "alpha")
        XCTAssertEqual(m.rows.count, 1, "a top-level leaf reopens at just the level-1 row")
    }

    func test_reopen_atNestedLeaf_restoresDrillChain() {
        let m = model(applied: "b2")
        XCTAssertEqual(m.rows.count, 2, "reopening lands on the row the applied leaf lives in")
        XCTAssertEqual(m.rows[1].chips.map(\.id), ["b1", "b2"])
        XCTAssertTrue(m.rows[0].chips.first { $0.id == "beta" }!.isActivePath)
        XCTAssertTrue(m.rows[1].chips.first { $0.id == "b2" }!.isSelected)
    }

    func test_reopen_atDeeplyNestedLeaf_restoresFullChain() {
        let m = model(applied: "deep")
        XCTAssertEqual(m.rows.map { $0.chips.map(\.id) },
                       [["alpha", "beta", "gamma"], ["g1", "gsub"], ["deep"]])
        XCTAssertTrue(m.rows[2].chips.first { $0.id == "deep" }!.isSelected)
    }

    // MARK: transient label ("Variant · Category" / bare for a top-level leaf)

    func test_transientLabel_nestedLeaf_isLeafDotParent() {
        let m = model()
        XCTAssertEqual(m.transientLabel(forLeaf: "b1"), "B1 · Beta")
        XCTAssertEqual(m.transientLabel(forLeaf: "deep"), "Deep · GSub")
    }

    func test_transientLabel_topLevelLeaf_isBareLabel() {
        XCTAssertEqual(model().transientLabel(forLeaf: "alpha"), "Alpha")
    }

    func test_transientLabel_unknownLeaf_isNil() {
        XCTAssertNil(model().transientLabel(forLeaf: "nope"))
    }
}
