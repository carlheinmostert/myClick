import XCTest
import CoreGraphics
@testable import MyClick

/// The RADIAL STYLE WHEEL navigation state machine (Obscure Styles v2). Mirrors the wheel-proto-8.html
/// tree + drill / back / apply / reopen semantics, so the SwiftUI view can be a thin renderer.
final class StyleWheelModelTests: XCTestCase {
    private let appDefault: ObscureStyle = .mosaic(.square)

    private func model(applied: ObscureStyle? = nil) -> StyleWheelModel {
        StyleWheelModel(appDefault: appDefault, applied: applied ?? appDefault)
    }

    // MARK: root ring

    func test_rootRing_isFourFamilies_appDefaultFirst() {
        let m = model()
        let labels = m.ringWedges.map(\.label)
        XCTAssertEqual(labels, ["App default", "Mosaic", "Painterly", "Sticker"])
    }

    func test_rootRing_appDefaultIsLeaf_othersAreCategories() {
        let w = model().ringWedges
        XCTAssertFalse(w[0].isCategory)   // App default is a leaf (no drill)
        XCTAssertTrue(w[1].isCategory)    // Mosaic drills
        XCTAssertTrue(w[2].isCategory)    // Painterly drills
        XCTAssertTrue(w[3].isCategory)    // Sticker drills
    }

    func test_rootCore_hasNoPreview_showsMark_andIsInert() {
        let m = model()
        XCTAssertNil(m.corePreview, "root core shows the palette mark, not a preview")
        XCTAssertFalse(m.coreGoesBack, "the root core is inert — it never steps back / closes")
    }

    func test_appDefaultWedge_previewsTheAppDefaultLook() {
        let m = StyleWheelModel(appDefault: .painterly(.dots), applied: .painterly(.dots))
        XCTAssertEqual(m.ringWedges.first?.preview, .painterly(.dots))
    }

    // MARK: drill / back

    func test_drillIntoMosaic_ringBecomesSquareHexCrystal_coreShowsMosaicPreview() {
        var m = model()
        m.drill(into: .mosaic)
        XCTAssertEqual(m.ringWedges.map(\.label), ["Square", "Hex", "Crystal"])
        XCTAssertEqual(m.corePreview, .mosaic(.square))
        XCTAssertTrue(m.coreGoesBack, "a drilled category's core steps back")
    }

    func test_drillIntoPainterly_ringIsWatercolorDots() {
        var m = model()
        m.drill(into: .painterly)
        XCTAssertEqual(m.ringWedges.map(\.preview), [.painterly(.watercolor), .painterly(.dots)])
    }

    func test_drillIntoSticker_ringIsSmileyStarHeart_allSticker() {
        var m = model()
        m.drill(into: .sticker)
        XCTAssertEqual(m.ringWedges.map(\.label), ["Smiley", "Star", "Heart"])
        XCTAssertTrue(m.ringWedges.allSatisfy(\.isSticker))
    }

    func test_drillIntoAppDefault_isNoOp_leafHasNoVariants() {
        var m = model()
        m.drill(into: .appDefault)
        XCTAssertEqual(m.level, .root, "App default is a leaf — drilling it does nothing")
    }

    func test_back_fromCategory_returnsToRoot() {
        var m = model()
        m.drill(into: .mosaic)
        m.back()
        XCTAssertEqual(m.level, .root)
    }

    func test_back_atRoot_isInert() {
        var m = model()
        m.back()
        XCTAssertEqual(m.level, .root, "back at root never closes the wheel")
    }

    // MARK: tap intent (single vs double gating happens in the view; intent is pure)

    func test_tapIntent_categoryWedge_drills() {
        let mosaicWedge = model().ringWedges[1]
        XCTAssertEqual(model().tapIntent(for: mosaicWedge), .drill(.mosaic))
    }

    func test_tapIntent_leafWedge_applies() {
        var m = model()
        m.drill(into: .mosaic)
        let hexWedge = m.ringWedges[1]
        XCTAssertEqual(m.tapIntent(for: hexWedge), .apply(.mosaic(.hex)))
    }

    func test_tapIntent_appDefaultLeaf_appliesAppDefault() {
        let appDefaultWedge = model().ringWedges[0]
        XCTAssertEqual(model().tapIntent(for: appDefaultWedge), .apply(appDefault))
    }

    // MARK: apply tracking

    func test_apply_updatesApplied_keepsLevel() {
        var m = model()
        m.drill(into: .mosaic)
        m.apply(.mosaic(.crystal))
        XCTAssertEqual(m.applied, .mosaic(.crystal))
        XCTAssertEqual(m.level, .category(.mosaic), "apply keeps the wheel on the same ring")
    }

    func test_appliedUnder_marksTheWholeFamily() {
        var m = model(applied: .mosaic(.hex))
        XCTAssertTrue(m.appliedUnder(.mosaic))
        XCTAssertFalse(m.appliedUnder(.painterly))
        // Root ring marks the Mosaic wedge selected.
        XCTAssertTrue(m.ringWedges[1].selected)
        XCTAssertFalse(m.ringWedges[2].selected)
        // Drilled, only the exact hex leaf is selected.
        m.drill(into: .mosaic)
        XCTAssertTrue(m.ringWedges.first { $0.label == "Hex" }!.selected)
        XCTAssertFalse(m.ringWedges.first { $0.label == "Square" }!.selected)
    }

    func test_appliedUnderCurrentCenter_rootAlwaysTrue_categoryScoped() {
        var m = model(applied: .sticker(.star))
        XCTAssertTrue(m.appliedUnderCurrentCenter, "every look lives under root")
        m.drill(into: .mosaic)
        XCTAssertFalse(m.appliedUnderCurrentCenter, "star does not live under Mosaic")
        m.back(); m.drill(into: .sticker)
        XCTAssertTrue(m.appliedUnderCurrentCenter)
    }

    // MARK: reopen level (proto's openWheel lands on the applied leaf's parent)

    func test_reopenLevel_atAppDefault_isRoot() {
        XCTAssertEqual(model(applied: appDefault).reopenLevel, .root)
    }

    func test_reopenLevel_atVariant_isThatCategory() {
        XCTAssertEqual(model(applied: .painterly(.watercolor)).reopenLevel, .category(.painterly))
        XCTAssertEqual(model(applied: .sticker(.heart)).reopenLevel, .category(.sticker))
        XCTAssertEqual(model(applied: .mosaic(.crystal)).reopenLevel, .category(.mosaic))
    }

    // MARK: sticker glyph exposure (view draws glyph-only, no sample face)

    func test_stickerWedge_exposesItsGlyph() {
        var m = model()
        m.drill(into: .sticker)
        let star = m.ringWedges.first { $0.label == "Star" }!
        XCTAssertEqual(star.stickerGlyph, .star)
        XCTAssertTrue(star.isSticker)
    }

    func test_nonStickerWedge_isNotSticker_noGlyph() {
        var m = model()
        m.drill(into: .mosaic)
        let hex = m.ringWedges.first { $0.label == "Hex" }!
        XCTAssertFalse(hex.isSticker)
        XCTAssertNil(hex.stickerGlyph)
    }

    // MARK: FIX 3 — selection banner ("Variant · Category", or bare "App default")

    func test_bannerText_appDefault_isBareLabel() {
        XCTAssertEqual(StyleWheelModel.bannerText(for: appDefault, appDefault: appDefault), "App default")
    }

    func test_bannerText_variant_isVariantDotCategory() {
        XCTAssertEqual(StyleWheelModel.bannerText(for: .painterly(.watercolor), appDefault: appDefault),
                       "Watercolor · Painterly")
        XCTAssertEqual(StyleWheelModel.bannerText(for: .mosaic(.crystal), appDefault: appDefault),
                       "Crystal · Mosaic")
        XCTAssertEqual(StyleWheelModel.bannerText(for: .sticker(.star), appDefault: appDefault),
                       "Star · Sticker")
    }

    func test_bannerText_whenAppDefaultIsItselfAVariant() {
        let def = ObscureStyle.painterly(.dots)
        XCTAssertEqual(StyleWheelModel.bannerText(for: def, appDefault: def), "App default")
        XCTAssertEqual(StyleWheelModel.bannerText(for: .mosaic(.square), appDefault: def), "Square · Mosaic")
    }

    func test_variantLabel_coversEveryStyle() {
        let all = ObscureStyle.allSelectable
            + ObscureStyle.StickerGlyph.allCases.map { ObscureStyle.sticker($0) }
        for style in all {
            XCTAssertFalse(StyleWheelModel.variantLabel(for: style).isEmpty,
                           "every style needs a non-empty variant label: \(style.token)")
        }
    }

    func test_model_bannerText_reflectsApplied() {
        var m = model()
        XCTAssertEqual(m.bannerText, "App default")
        m.apply(.painterly(.watercolor))
        XCTAssertEqual(m.bannerText, "Watercolor · Painterly")
    }

    // MARK: FIX 2 — drag clamp keeps the wheel's bounding circle inside the container

    func test_clamp_withinBounds_passesThrough() {
        let center = CGPoint(x: 300, y: 200)
        let out = StyleWheelDrag.clamp(translation: CGSize(width: -20, height: 10),
                                       restingCenter: center, rOut: 60,
                                       in: CGSize(width: 400, height: 400))
        XCTAssertEqual(out.width, -20, accuracy: 0.001)
        XCTAssertEqual(out.height, 10, accuracy: 0.001)
    }

    func test_clamp_offTrailingEdge_pinsToEdge() {
        let center = CGPoint(x: 300, y: 200)   // rOut 60, container 400 → center can reach 340
        let out = StyleWheelDrag.clamp(translation: CGSize(width: 500, height: 0),
                                       restingCenter: center, rOut: 60,
                                       in: CGSize(width: 400, height: 400))
        XCTAssertEqual(center.x + out.width, 340, accuracy: 0.001)
    }

    func test_clamp_offLeadingAndTopEdges_pinsToRadius() {
        let center = CGPoint(x: 300, y: 200)
        let out = StyleWheelDrag.clamp(translation: CGSize(width: -1000, height: -1000),
                                       restingCenter: center, rOut: 60,
                                       in: CGSize(width: 400, height: 400))
        XCTAssertEqual(center.x + out.width, 60, accuracy: 0.001)
        XCTAssertEqual(center.y + out.height, 60, accuracy: 0.001)
    }

    func test_clamp_wheelWiderThanContainer_centersAxis() {
        let center = CGPoint(x: 100, y: 100)
        let out = StyleWheelDrag.clamp(translation: CGSize(width: 50, height: 0),
                                       restingCenter: center, rOut: 300,
                                       in: CGSize(width: 200, height: 400))
        XCTAssertEqual(center.x + out.width, 100, accuracy: 0.001)
    }
}
