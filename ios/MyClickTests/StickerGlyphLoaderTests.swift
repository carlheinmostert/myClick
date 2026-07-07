import XCTest
@testable import MyClick

final class StickerGlyphLoaderTests: XCTestCase {
    /// All three bundled vector glyphs rasterise at the requested size. (The tests run hosted in the
    /// app, so `UIImage(named:)` resolves against the app bundle's asset catalog.)
    func test_allGlyphs_rasterise() throws {
        for glyph in ObscureStyle.StickerGlyph.allCases {
            let img = try XCTUnwrap(StickerGlyphLoader.cgImage(for: glyph, side: 256),
                                    "asset \(StickerGlyphLoader.assetName(for: glyph)) missing")
            XCTAssertEqual(img.width, 256)
            XCTAssertEqual(img.height, 256)
        }
    }

    func test_assetNames() {
        XCTAssertEqual(StickerGlyphLoader.assetName(for: .smiley), "StickerSmiley")
        XCTAssertEqual(StickerGlyphLoader.assetName(for: .star), "StickerStar")
        XCTAssertEqual(StickerGlyphLoader.assetName(for: .heart), "StickerHeart")
    }
}
