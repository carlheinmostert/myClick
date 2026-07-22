// MyClickTests/ThemePaletteTests.swift
import XCTest
import SwiftUI
@testable import MyClick

/// DUPC-8: the delete/shred red exists as exactly ONE colour-constructor definition site —
/// `Color.chinagraph` (Theme.swift, #E11D2A). `StreamingTheme.Palette.shred` and `.alert` are forwards
/// to it, never independent re-typings of the hex. This pin holds all three to the sRGB components of
/// the single source, so re-introducing an independent literal that then drifts fails here.
final class ThemePaletteTests: XCTestCase {

    /// The single source's components: sRGB 225/255, 29/255, 42/255 (#E11D2A), opaque.
    private let expected: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) =
        (225.0 / 255.0, 29.0 / 255.0, 42.0 / 255.0, 1.0)

    private func assertLaserRed(_ color: Color, _ name: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a),
                      "\(name) must be convertible to RGBA", file: file, line: line)
        XCTAssertEqual(r, expected.r, accuracy: 1e-6, "\(name) red", file: file, line: line)
        XCTAssertEqual(g, expected.g, accuracy: 1e-6, "\(name) green", file: file, line: line)
        XCTAssertEqual(b, expected.b, accuracy: 1e-6, "\(name) blue", file: file, line: line)
        XCTAssertEqual(a, expected.a, accuracy: 1e-6, "\(name) alpha", file: file, line: line)
    }

    func test_laserRed_singleSource_pinsChinagraphShredAndAlert() {
        assertLaserRed(Color.chinagraph, "Color.chinagraph (the single source, Theme.swift)")
        assertLaserRed(StreamingTheme.Palette.shred, "StreamingTheme.Palette.shred")
        assertLaserRed(StreamingTheme.Palette.alert, "StreamingTheme.Palette.alert")
    }
}
