import XCTest
@testable import MyClick

/// The STYLE ADAPTER (`StylePickerTree`) — the only place `ObscureStyle` meets the generic
/// `MultiLevelSelectModel`. These tests prove the catalog maps into the generic tree the way
/// `toolbar-proto-3.html` specifies (level-1 families, the drill rows, App-default leaf identity) and
/// that an applied look reopens at the right leaf. The GENERIC model tests stay style-free; this file
/// owns everything style-specific.
final class StylePickerTreeTests: XCTestCase {
    private let appDefault: ObscureStyle = .mosaic(.square)

    private func model(applied: ObscureStyle) -> MultiLevelSelectModel<ObscureStyle> {
        MultiLevelSelectModel(
            root: StylePickerTree.root(appDefault: appDefault),
            appliedLeafID: StylePickerTree.appliedLeafID(for: applied, appDefault: appDefault))
    }

    // MARK: level-1 families (proto order: App default, Mosaic, Painterly, Sticker)

    func test_levelOneRow_isTheFourFamilies_inProtoOrder() {
        let chips = model(applied: appDefault).rows[0].chips
        XCTAssertEqual(chips.map(\.id),
                       [StylePickerTree.appDefaultID, "mosaic", "painterly", "sticker"])
    }

    func test_appDefaultIsLeaf_familiesDrill() {
        let chips = model(applied: appDefault).rows[0].chips
        XCTAssertTrue(chips[0].isLeaf, "App default is a leaf")
        XCTAssertFalse(chips[1].isLeaf, "Mosaic drills")
        XCTAssertFalse(chips[2].isLeaf, "Painterly drills")
        XCTAssertFalse(chips[3].isLeaf, "Sticker drills")
    }

    func test_appDefaultLeaf_carriesTheAppDefaultLook() {
        let chips = model(applied: appDefault).rows[0].chips
        XCTAssertEqual(chips[0].value, appDefault)
    }

    // MARK: drilling a family appends its variants below

    func test_drillMosaic_appendsSquareHexCrystalBelow() {
        var m = model(applied: appDefault)
        m.drill(nodeID: "mosaic", atLevel: 0)
        XCTAssertEqual(m.rows.count, 2)
        XCTAssertEqual(m.rows[1].chips.map(\.value),
                       [.mosaic(.square), .mosaic(.hex), .mosaic(.crystal)])
    }

    func test_drillSticker_appendsSmileyStarHeartBelow() {
        var m = model(applied: appDefault)
        m.drill(nodeID: "sticker", atLevel: 0)
        XCTAssertEqual(m.rows[1].chips.map(\.value),
                       [.sticker(.smiley), .sticker(.star), .sticker(.heart)])
    }

    func test_drillPainterly_appendsWatercolorDotsBelow() {
        var m = model(applied: appDefault)
        m.drill(nodeID: "painterly", atLevel: 0)
        XCTAssertEqual(m.rows[1].chips.map(\.value),
                       [.painterly(.watercolor), .painterly(.dots)])
    }

    // MARK: applied-leaf identity + reopen

    func test_appliedLeafID_appDefaultLook_isTheAppDefaultLeaf_notTheConcreteToken() {
        // The applied look equals the app default, so it reopens on the App-default leaf, not "mosaic.square".
        XCTAssertEqual(StylePickerTree.appliedLeafID(for: .mosaic(.square), appDefault: appDefault),
                       StylePickerTree.appDefaultID)
    }

    func test_appliedLeafID_nonDefaultLook_isItsToken() {
        XCTAssertEqual(StylePickerTree.appliedLeafID(for: .painterly(.dots), appDefault: appDefault),
                       "painterly.dots")
    }

    func test_reopen_onNonDefaultLeaf_restoresDrillChain_andMarksSelected() {
        let m = model(applied: .painterly(.dots))
        XCTAssertEqual(m.rows.count, 2, "reopens on the Painterly variant row")
        XCTAssertTrue(m.rows[0].chips.first { $0.id == "painterly" }!.isActivePath)
        XCTAssertTrue(m.rows[1].chips.first { $0.id == "painterly.dots" }!.isSelected)
    }

    func test_reopen_onAppDefault_isSingleRow_withAppDefaultSelected() {
        let m = model(applied: appDefault)
        XCTAssertEqual(m.rows.count, 1)
        XCTAssertTrue(m.rows[0].chips.first { $0.id == StylePickerTree.appDefaultID }!.isSelected)
    }

    // MARK: transient label ("Variant · Category")

    func test_transientLabel_variant_isVariantDotCategory() {
        let m = model(applied: appDefault)
        XCTAssertEqual(m.transientLabel(forLeaf: "mosaic.crystal"), "Crystal · Mosaic")
        XCTAssertEqual(m.transientLabel(forLeaf: "sticker.star"), "Star · Sticker")
    }

    func test_transientLabel_appDefaultLeaf_isBareLabel() {
        XCTAssertEqual(model(applied: appDefault).transientLabel(forLeaf: StylePickerTree.appDefaultID),
                       "App default")
    }

    // MARK: chip preview resolution (parent chips preview a representative look)

    func test_parentPreview_resolvesRepresentativeLooks() {
        XCTAssertEqual(StyleChipDisc.previewStyle(forParent: "mosaic"), .mosaic(.square))
        XCTAssertEqual(StyleChipDisc.previewStyle(forParent: "painterly"), .painterly(.watercolor))
        XCTAssertEqual(StyleChipDisc.previewStyle(forParent: "sticker"), .sticker(.smiley))
        XCTAssertNil(StyleChipDisc.previewStyle(forParent: "style.root"))
    }
}
