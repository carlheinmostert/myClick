import XCTest
import CoreGraphics
@testable import MyClick

/// The Light Table notice width, pinned. Carl's device screenshot showed a `lastError` sentence cut off at BOTH
/// horizontal edges and unreadable — the banner laid out against the phantom-inflated container width (~583.5)
/// while the real glass is ~402, so a one-line sentence overhung both sides of the screen it was centred on.
///
/// Every Light Table notice is a full sentence, so this affects all of them: the session's dozen-plus `lastError`
/// strings, the Publish status line, the Mode B import note, and the loupe's own removal refusal. A fail-loud
/// message nobody can read is indistinguishable from a silent failure, which is the rule this defends.
final class LightTableBannerLayoutTests: XCTestCase {

    // MARK: - the host banners (errorBanner / importBannerView)

    /// THE DEFECT ITSELF: given the device-true width, the bound is that width — NOT the phantom container's.
    /// 402 is the real iPhone glass the screenshot was taken on; 583.5 is what the nested reader claimed.
    func test_hostMaxWidth_isTheDeviceTrueWidth_notThePhantomContainer() {
        XCTAssertEqual(LightTableBannerLayout.hostMaxWidth(deviceScreenWidth: 402), 402)
        XCTAssertNotEqual(LightTableBannerLayout.hostMaxWidth(deviceScreenWidth: 402), 583.5)
    }

    /// A non-host caller (preview / repro rig) captures no device size. Inventing a bound from nothing would be
    /// worse than none — those callers fall back to their nested reader, where the inflation does not arise.
    func test_hostMaxWidth_isUnboundedWhenNoDeviceSizeWasCaptured() {
        XCTAssertEqual(LightTableBannerLayout.hostMaxWidth(deviceScreenWidth: 0), .infinity)
    }

    /// The `> 1` floor rejects a zero / degenerate width without an exact float compare, so a stray sub-pixel
    /// value can never become a 0.5pt-wide banner.
    func test_hostMaxWidth_rejectsDegenerateWidths() {
        XCTAssertEqual(LightTableBannerLayout.hostMaxWidth(deviceScreenWidth: 0.5), .infinity)
        XCTAssertEqual(LightTableBannerLayout.hostMaxWidth(deviceScreenWidth: 1), .infinity)
        XCTAssertEqual(LightTableBannerLayout.hostMaxWidth(deviceScreenWidth: 1.5), 1.5)
    }

    /// Every real iPhone width the app supports stays bounded BY that width — the bound never exceeds the glass,
    /// which is the property that keeps a banner on screen.
    func test_hostMaxWidth_neverExceedsTheGlass() {
        for width in [320.0, 375.0, 390.0, 402.0, 430.0, 440.0] {
            XCTAssertLessThanOrEqual(LightTableBannerLayout.hostMaxWidth(deviceScreenWidth: width), width,
                                     "width=\(width)")
        }
    }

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
