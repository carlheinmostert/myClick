import XCTest
@testable import MyClick

/// Regression gate: floating toolbar chrome must swallow touches across glass/padding/grip —
/// not only individual L1/L2 chip buttons — so strip face markers never receive passthrough taps.
///
/// C24 — THE REAL GATE MOVED. This suite's one surviving assertion is a constant, and a constant asserting
/// `true` is why the "regression anchor" it names did not hold: four separate toolbar-tap leaks shipped in one
/// day with it green. `ChromeTouchClaimTests` is the gate now — it mounts each real surface in a
/// `UIHostingController` and walks the rendered UIView tree for the live touch claim that
/// `floatingToolbarSwallowsTouches()` (and the shared glass modifier) plant. This file stays as the pointer.
final class FloatingToolPillHitTests: XCTestCase {

    func test_floatingToolbarHitChrome_requiresFullBoundsContentShape() {
        XCTAssertTrue(
            FloatingToolbarHitChrome.appliesFullBoundsContentShape,
            "every chrome cluster must apply floatingToolbarSwallowsTouches() — proven for real in "
            + "ChromeTouchClaimTests, which walks the mounted view tree rather than asserting this constant")
    }

    // REMOVED: test_expandedLightTablePill_glassPaddingHitDoesNotReachPlateProbe (and its
    // PlateHitProbe / findView / viewHierarchyContainsTag helpers). It layered a UIViewRepresentable
    // plate under a pure-SwiftUI FloatingToolPill and asserted via UIKit `host.view.hitTest(...)`.
    // In that rig the representable's real UIView ALWAYS wins UIKit hit-testing over pure-SwiftUI
    // content above it, regardless of z-order or contentShape — a control (a plain SwiftUI layer on
    // top) resolves to the plate too. So the test could never validly pass and gated nothing. The
    // product swallow (.floatingToolbarSwallowsTouches() = contentShape + near-transparent background
    // on every chrome cluster) is intact and is guarded structurally by the test above. A genuine
    // glass-passthrough assertion needs an XCUITest that taps the running app.
}
