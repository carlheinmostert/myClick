import XCTest
@testable import MyClick

final class ObscureStyleTests: XCTestCase {
    /// The factory default a fresh install ships with is painterly watercolor — Gaussian is retired.
    func test_factoryDefault_isPainterlyWatercolor() {
        XCTAssertEqual(ObscureStyle.factoryDefault, .painterly(.watercolor))
    }

    /// Every selectable style round-trips through its vocabulary token.
    func test_token_roundTrips_everySelectableStyle() {
        for style in ObscureStyle.allSelectable {
            XCTAssertEqual(ObscureStyle(token: style.token), style, "token \(style.token) must round-trip")
        }
        // Glyph variants round-trip too (allSelectable shows one sticker; the glyphs are style-scoped).
        for glyph in ObscureStyle.StickerGlyph.allCases {
            let s = ObscureStyle.sticker(glyph)
            XCTAssertEqual(ObscureStyle(token: s.token), s)
        }
    }

    /// The exact wire vocabulary (persisted in UserDefaults, the pocket sidecar, and provenance).
    func test_token_vocabulary_exactStrings() {
        XCTAssertEqual(ObscureStyle.mosaic(.square).token, "mosaic.square")
        XCTAssertEqual(ObscureStyle.mosaic(.hex).token, "mosaic.hex")
        XCTAssertEqual(ObscureStyle.mosaic(.crystal).token, "mosaic.crystal")
        XCTAssertEqual(ObscureStyle.painterly(.watercolor).token, "painterly.watercolor")
        XCTAssertEqual(ObscureStyle.painterly(.dots).token, "painterly.dots")
        XCTAssertEqual(ObscureStyle.sticker(.smiley).token, "sticker.smiley")
    }

    /// Gaussian is RETIRED: it is not constructible from its legacy token, and no selectable style is it.
    func test_legacyGaussianToken_isNotConstructible() {
        XCTAssertNil(ObscureStyle(token: ObscureStyle.legacyToken))
        XCTAssertNil(ObscureStyle(token: "gaussian"))
        XCTAssertNil(ObscureStyle(token: "nonsense"))
        XCTAssertNil(ObscureStyle(token: "mosaic.round"))
    }

    /// Legacy + unknown tokens still resolve to a display name (graceful, never "tampered").
    func test_displayNameForToken_resolvesLegacyAndUnknown() {
        XCTAssertEqual(ObscureStyle.displayName(forToken: "gaussian"), "Blur (legacy)")
        XCTAssertEqual(ObscureStyle.displayName(forToken: "mosaic.square"), "Mosaic")
        XCTAssertEqual(ObscureStyle.displayName(forToken: "future.style"), "future.style")
    }

    /// Codable rides the token string (a single value), so persisted shapes stay tiny and stable.
    func test_codable_roundTrip_viaTokenString() throws {
        let style = ObscureStyle.sticker(.heart)
        let data = try JSONEncoder().encode(style)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "\"sticker.heart\"")
        XCTAssertEqual(try JSONDecoder().decode(ObscureStyle.self, from: data), style)
    }

    /// The flat picker order: three mosaics, two painterlies, one sticker entry (glyphs are a sub-strip).
    func test_allSelectable_flatPickerOrder() {
        XCTAssertEqual(ObscureStyle.allSelectable, [
            .mosaic(.square), .mosaic(.hex), .mosaic(.crystal),
            .painterly(.watercolor), .painterly(.dots),
            .sticker(.smiley),
        ])
    }

    /// The rack's chip-selection rule: a family chip is "selected" when the effective style is any
    /// member of its family (the variant strip refines it), so Mosaic lights up for hex and crystal.
    func test_rackSelection_familyChips() {
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .mosaic(.square), selected: .mosaic(.hex)))
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .sticker(.smiley), selected: .sticker(.heart)))
        XCTAssertTrue(StyleRackSelection.isSelected(chip: .painterly(.watercolor), selected: .painterly(.watercolor)))
        XCTAssertFalse(StyleRackSelection.isSelected(chip: .painterly(.watercolor), selected: .painterly(.dots)))
        XCTAssertFalse(StyleRackSelection.isSelected(chip: .mosaic(.square), selected: .sticker(.star)))
    }
}
