import XCTest
@testable import MyClick

/// THE ERASE "APPLY BRUSH" ARM-CONFIRM GATE. Painting a person out (Remove -> Erase brush) surfaces an
/// "Apply brush" action in the L2 pill row. It USED to fire on a single tap into a centre confirm CARD
/// (Cancel / Remove) — a modal. That modal is gone: the applyBrush node now ships `requiresConfirm: true`,
/// so it is gated by the SAME two-tap arm-confirm law (`ActionGate`) the develop-all / delete-all card
/// actions and the Stream Download / Retract nodes use — first tap ARMS (the L2 tile's ring races a ~3s
/// window), a confirming second tap FIRES the erase directly. Window expiry auto-DISARMS; it never self-fires.
///
/// These tests drive the REAL production node built by `PillChromeBuilders.lightTable`, mirroring the pill's
/// `handleChromeAction` decision (a `requiresConfirm` action routes to `ActionGate.tap`, and `activate` runs
/// ONLY on `.fire`). Light Table is not simulator-renderable, so the arm/fire/expiry law is proven here.
@MainActor
final class EraseApplyArmConfirmTests: XCTestCase {

    /// Build the production Light Table pill chrome with a pending erase brush, so the "Apply brush" node is
    /// present, and a counting `applyRemoveBrush` so we can prove it fires only on the confirming tap.
    private func makeChrome(fired: @escaping () -> Void) -> PillChrome {
        let inputs = PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false },
            toggleManualObscure: {},
            markersOn: { false },
            toggleMarkers: {},
            stylesSelected: { ObscureStyle.factoryDefault },
            appDefaultStyle: { ObscureStyle.factoryDefault },
            applyStyle: { _ in },
            dofOn: { false },
            applyFocus: {},
            dofBrushOn: { false },
            toggleDoFBrush: {},
            removeOn: { true },
            armRemovePerson: {},
            disarmRemovePerson: {},
            removeBrushOn: { true },
            toggleRemoveBrush: {},
            pendingRemoveBrush: { true },       // paint present -> the "Apply brush" node is vended
            applyRemoveBrush: { fired() },      // the erase action; must run ONLY on the confirming tap
            undoAvailable: { false },
            undoDepth: { 0 },
            onUndo: {},
            micEnabled: { false },
            onMicToggle: {},
            shredEnabled: { false },
            shredCount: { 0 },
            onShred: {},
            onImport: {}
        )
        return PillChromeBuilders.lightTable(inputs)
    }

    private func applyBrushNode(fired: @escaping () -> Void) -> PillNode {
        let chrome = makeChrome(fired: fired)
        guard let node = Self.find(id: "pill.surface.lightTable.shared.l1.remove.applyBrush", in: chrome.nodes) else {
            XCTFail("Apply brush node not vended when a brush is pending")
            fatalError("missing applyBrush node")
        }
        return node
    }

    private static func find(id: String, in nodes: [PillNode]) -> PillNode? {
        for node in nodes {
            if node.id == id { return node }
            if let hit = find(id: id, in: node.children) { return hit }
        }
        return nil
    }

    /// Mirror of `FloatingToolPill.handleChromeAction` for a chrome ACTION node: a `requiresConfirm` action
    /// routes to `ActionGate.tap`, and `activate` runs ONLY on `.fire`. A one-tap (non-confirm) action would
    /// fire immediately — the branch the erase Apply must NOT take.
    @discardableResult
    private func tap(_ node: PillNode, isArmed: Bool) -> ActionGate.TapResult {
        if !node.requiresConfirm {
            node.activate()
            return .fire
        }
        let result = ActionGate.tap(isArmed: isArmed, isEnabled: node.isEnabled())
        if result == .fire { node.activate() }
        return result
    }

    // MARK: the node contract (no modal — arm-confirm gated)

    func test_applyBrushNode_isGatedAction_notOneTapModal() {
        // The production "Apply brush" node is a gated `.action`: `requiresConfirm == true`. That is exactly
        // what routes its taps through `ActionGate` (arm -> fire) instead of firing on a single tap into the
        // (now-deleted) centre confirm card. A gated action can NEVER fire on the first tap, so no modal-style
        // one-tap commit exists for Apply brush.
        let node = applyBrushNode(fired: {})
        XCTAssertEqual(node.kind, .action)
        XCTAssertTrue(node.requiresConfirm, "Apply brush must be arm-confirm gated (mirrors Download/Retract)")
        // First tap on the idle, enabled tile ARMS — it does not fire (so it cannot pop a confirm modal).
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: node.isEnabled()), .arm)
    }

    // MARK: (a) single tap ARMS, does NOT fire

    func test_singleTap_arms_doesNotFire() {
        var fired = 0
        let node = applyBrushNode(fired: { fired += 1 })
        let result = tap(node, isArmed: false)
        XCTAssertEqual(result, .arm)
        XCTAssertEqual(fired, 0, "a single tap must only arm — the erase must not run yet")
    }

    // MARK: (b) second tap within the window FIRES

    func test_secondTapWithinWindow_fires_once() {
        var fired = 0
        let node = applyBrushNode(fired: { fired += 1 })
        XCTAssertEqual(tap(node, isArmed: false), .arm)   // first tap arms
        XCTAssertEqual(tap(node, isArmed: true), .fire)   // confirming second tap fires
        XCTAssertEqual(fired, 1, "the confirming tap runs the erase exactly once")
    }

    // MARK: (c) expiry auto-disarms WITHOUT firing

    func test_windowExpiry_autoDisarms_withoutFiring() {
        var fired = 0
        let node = applyBrushNode(fired: { fired += 1 })
        XCTAssertEqual(tap(node, isArmed: false), .arm)   // armed
        XCTAssertEqual(fired, 0, "arming alone must never run the erase")
        // The pill's ~3s timer elapses and disarms (armedActionID -> nil): the NEXT tap sees isArmed == false,
        // so it ARMS again rather than firing. Expiry itself fires nothing.
        XCTAssertEqual(tap(node, isArmed: false), .arm)
        XCTAssertEqual(fired, 0, "an expired arm window must never fire on its own")
    }

    // MARK: (d) the arm window duration is the shared ~3s law (the ring's race)

    func test_armWindow_matchesSharedActionGateLaw() {
        XCTAssertEqual(ActionGate.armWindowSeconds, 3.0, accuracy: 0.0001)
    }
}
