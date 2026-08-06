import XCTest
import CoreGraphics
@testable import MyClick

/// The Light Table notice width, pinned. Carl's device screenshot showed a `lastError` sentence cut off at BOTH
/// horizontal edges and unreadable — the banner laid out on one long line and overhung both sides of the screen
/// it was centred on.
///
/// Every Light Table notice is a full sentence, so this affected all of them: the session's dozen-plus
/// `lastError` strings, the Publish status line, the Mode B import note, and the loupe's own removal refusal. A
/// fail-loud message nobody can read is indistinguishable from a silent failure, which is the rule this defends.
///
/// ONLY THE LOUPE'S CAPSULE IS DECIDED HERE. The table's own banners (`LightTableView.errorBanner` /
/// `importBannerView`) take an EXACT `glassWidth` from `pillLayoutSize` rather than a maximum from this file —
/// one width decision per surface, no competing bound. There is nothing pure left to test on that path.
final class LightTableBannerLayoutTests: XCTestCase {

    // MARK: - the loupe's own refusal capsule

    /// The loupe capsule is inset clear of BOTH edges: 28pt each side, the inset the old
    /// `.padding(.horizontal, 28)` was reaching for but could not deliver (it sat outside an already-too-wide
    /// view, so it padded nothing into place).
    func test_loupeRefusalMaxWidth_leavesBothEdgesClear() {
        XCTAssertEqual(LightTableBannerLayout.loupeRefusalMaxWidth(screenWidth: 402), 402 - 56)
        XCTAssertLessThan(LightTableBannerLayout.loupeRefusalMaxWidth(screenWidth: 402), 402)
    }

    /// A degenerate screen must not produce a NEGATIVE width and collapse the notice to nothing — the floor is
    /// what keeps a fail-loud message visible in the one case where the geometry is nonsense.
    func test_loupeRefusalMaxWidth_floorsRatherThanGoingNegative() {
        XCTAssertEqual(LightTableBannerLayout.loupeRefusalMaxWidth(screenWidth: 0), 160)
        XCTAssertEqual(LightTableBannerLayout.loupeRefusalMaxWidth(screenWidth: 40), 160)
        XCTAssertGreaterThan(LightTableBannerLayout.loupeRefusalMaxWidth(screenWidth: -100), 0)
    }

    /// Across every supported width the capsule bound stays strictly inside the glass and strictly positive.
    func test_loupeRefusalMaxWidth_staysInsideTheGlassAtEverySupportedWidth() {
        for width in [320.0, 375.0, 390.0, 402.0, 430.0, 440.0] {
            let bound = LightTableBannerLayout.loupeRefusalMaxWidth(screenWidth: width)
            XCTAssertLessThan(bound, width, "width=\(width)")
            XCTAssertGreaterThan(bound, 0, "width=\(width)")
        }
    }
}
