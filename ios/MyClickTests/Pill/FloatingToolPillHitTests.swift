import SwiftUI
import UIKit
import XCTest
@testable import MyClick

/// Regression gate: floating toolbar chrome must swallow touches across glass/padding/grip —
/// not only individual L1/L2 chip buttons — so strip face markers never receive passthrough taps.
final class FloatingToolPillHitTests: XCTestCase {

    private static let plateProbeTag = 90_091

    func test_floatingToolbarHitChrome_requiresFullBoundsContentShape() {
        XCTAssertTrue(
            FloatingToolbarHitChrome.appliesFullBoundsContentShape,
            "every chrome cluster must apply floatingToolbarSwallowsTouches()")
    }

    @MainActor
    func test_expandedLightTablePill_glassPaddingHitDoesNotReachPlateProbe() {
        let safe = CGRect(x: 0, y: 0, width: 390, height: 844)
        let chrome = PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false }, toggleManualObscure: {},
            markersOn: { true }, toggleMarkers: {},
            stylesSelected: { .mosaic(.square) },
            appDefaultStyle: { .mosaic(.square) },
            applyStyle: { _ in },
            dofOn: { false }, applyFocus: {},
            dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { false }, armRemovePerson: {}, disarmRemovePerson: {},
            removeBrushOn: { false }, toggleRemoveBrush: {},
            undoAvailable: { false }, undoDepth: { 0 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {},
            shredEnabled: { false }, shredCount: { 0 }, onShred: {},
            onImport: {}
        ))
        let pill = FloatingToolPill(
            surface: .table,
            tools: [],
            safeFrame: safe,
            coordinateSpaceName: "pill.hit.host",
            restFor: { _, _ in PillRest(anchorUnit: CGPoint(x: 0.5, y: 0.42), edge: .top) },
            onRestChanged: { _, _, _ in },
            depth: .table,
            systemControls: PillSystemControls(
                clicksCount: 2,
                clicksIsEmpty: false,
                isOffline: false,
                owedCount: 0,
                owedIsStale: false,
                myClickAccessibilityLabel: "My Clicks",
                onMyClick: {},
                onSettings: {}
            ),
            chrome: chrome,
            composeEnv: PillComposeEnv(surface: .table, context: "strip")
        )

        let root = ZStack(alignment: .topLeading) {
            PlateHitProbe(tag: Self.plateProbeTag)
                .frame(width: safe.width, height: safe.height)
            pill
                .frame(width: safe.width, height: safe.height, alignment: .topLeading)
                .coordinateSpace(name: "pill.hit.host")
        }
        .frame(width: safe.width, height: safe.height)

        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: safe)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = safe
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        // Prefer the live measured chrome (`toolpill.table`) — graduation L1/L2 chrome height
        // changed, so a hardcoded 320×46 resolve can miss the glass and falsely fail X23.
        let glassPoint: CGPoint
        if let chrome = findView(withAccessibilityIdentifier: "toolpill.table", in: host.view) {
            let frame = chrome.convert(chrome.bounds, to: host.view)
            glassPoint = CGPoint(x: frame.midX + 18, y: frame.midY)
            XCTAssertTrue(frame.contains(glassPoint),
                          "probe must land inside measured toolbar chrome \(frame)")
        } else {
            let toolbarCentre = PillFloat.resolve(
                anchorUnit: CGPoint(x: 0.5, y: 0.42),
                in: safe,
                size: CGSize(width: 320, height: 46),
                margin: 4
            )
            glassPoint = CGPoint(x: toolbarCentre.x + 18, y: toolbarCentre.y)
        }

        let hitView = host.view.hitTest(glassPoint, with: nil)
        XCTAssertNotNil(hitView, "toolbar chrome must register a hit target at glass padding")
        XCTAssertFalse(
            viewHierarchyContainsTag(Self.plateProbeTag, startingAt: hitView),
            "tap on toolbar glass must not reach the strip plate probe underneath")
    }
}

// MARK: - Helpers

private struct PlateHitProbe: UIViewRepresentable {
    let tag: Int

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.tag = tag
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

private func viewHierarchyContainsTag(_ tag: Int, startingAt view: UIView?) -> Bool {
    var current = view
    while let v = current {
        if v.tag == tag { return true }
        current = v.superview
    }
    return false
}

private func findView(withAccessibilityIdentifier id: String, in root: UIView) -> UIView? {
    if root.accessibilityIdentifier == id { return root }
    for child in root.subviews {
        if let hit = findView(withAccessibilityIdentifier: id, in: child) { return hit }
    }
    return nil
}
