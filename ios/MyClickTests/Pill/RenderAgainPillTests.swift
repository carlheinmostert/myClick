import XCTest
@testable import MyClick

/// A-T91 — "RENDER AGAIN" in the Light Table toolbar cascade: an Edit-branch action that re-develops the
/// CURRENT clip from its sealed original with the verdicts it already has.
///
/// TWO GATES, TWO PRESENTATIONS, ON PURPOSE — and they are different from the stills-only tools' one:
///   * NO PATH → HIDDEN. A still is corrected in place through the CGImage pipeline; there is no worker pass
///     over it to run again, ever. Unlike Remove / Face blur — which exist for the medium and are refused
///     with a reason the user can learn — a permanently disabled "Render again" on every photo would be a
///     mystery that never resolves. Founder call: hidden, not disabled.
///   * RENDER OUTSTANDING → DISABLED with its reason. This limit resolves on its own, which is exactly the
///     case the house disable-with-reason idiom exists for — and the disabled tile is what makes the
///     no-double-enqueue law visible rather than silent.
///
/// Drives the REAL production tree from `PillChromeBuilders.lightTable`, exactly as
/// `StillOnlyToolMediaGateTests` does — the Light Table is not simulator-renderable, so the law is proven here.
@MainActor
final class RenderAgainPillTests: XCTestCase {

    private static let editID = "pill.surface.lightTable.shared.l1.edit"
    private static let renderAgainID = "pill.surface.lightTable.shared.l1.edit.renderAgain"

    private func makeChrome(available: Bool, busy: @escaping () -> Bool = { false },
                            fired: @escaping () -> Void = {}) -> PillChrome {
        PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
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
            removeOn: { false },
            armRemovePerson: {},
            disarmRemovePerson: {},
            removeBrushOn: { false },
            toggleRemoveBrush: {},
            renderAgainAvailable: { available },
            renderAgainBusy: busy,
            onRenderAgain: fired,
            undoAvailable: { false },
            undoDepth: { 0 },
            onUndo: {},
            micEnabled: { false },
            onMicToggle: {},
            shredEnabled: { false },
            shredCount: { 0 },
            onShred: {},
            onImport: {}
        ))
    }

    private static func find(id: String, in nodes: [PillNode]) -> PillNode? {
        for node in nodes {
            if node.id == id { return node }
            if let hit = find(id: id, in: node.children) { return hit }
        }
        return nil
    }

    // MARK: - hidden versus vended

    func test_renderAgain_isNotVendedAtAll_whenTheFrameHasNoReRenderPath() {
        // A still, an item whose sealed original is gone, an empty table — the availability closure answers
        // for all of them, and the answer is ABSENCE: no tile, not a dimmed one.
        let chrome = makeChrome(available: false)
        XCTAssertNil(Self.find(id: Self.renderAgainID, in: chrome.nodes),
                     "no re-render path means no tile — a permanently disabled control is a mystery")
        XCTAssertNotNil(Self.find(id: Self.editID, in: chrome.nodes),
                        "the Edit branch itself must survive without it")
    }

    func test_renderAgain_isVendedUnderEdit_forADevelopedClip() {
        let chrome = makeChrome(available: true)
        let edit = Self.find(id: Self.editID, in: chrome.nodes)
        XCTAssertNotNil(Self.find(id: Self.renderAgainID, in: edit?.children ?? []),
                        "the action lives in the Edit cascade — a per-clip act among the per-photo tools")
        let node = Self.find(id: Self.renderAgainID, in: chrome.nodes)
        XCTAssertEqual(node?.label, "Render again")
        XCTAssertEqual(node?.requiresConfirm, false,
                       "re-applying the current rules to the sealed record destroys nothing — no arm-confirm")
    }

    // MARK: - the busy gate

    /// The disabled-tap law lives in TWO production seams, both pinned here without driving the View (the
    /// `StillOnlyToolMediaGateTests` idiom — the Light Table is not simulator-renderable):
    ///   * `ActionGate.tap` returns `.ignore` for a disabled action, so neither `handleChromeAction` arm can
    ///     reach `activate` — the no-fire half;
    ///   * `PillComposition.disabledActionStaysInert` must answer FALSE for this node, because the tile's
    ///     refusal float is only reachable if the button stays live (`PillChromeViews` applies SwiftUI
    ///     `.disabled` exactly when it answers true) — the reason-reaches-the-user half.
    /// An earlier revision "pinned" no-fire by guarding `activate()` behind the test's own `isEnabled()`
    /// check, which asserted the test's if-statement rather than any production gate.
    func test_renderAgain_isDisabledWhileARenderOfTheClipIsOutstanding_withItsReason() {
        let chrome = makeChrome(available: true, busy: { true })
        guard let node = Self.find(id: Self.renderAgainID, in: chrome.nodes) else {
            return XCTFail("Render again node not vended")
        }
        XCTAssertFalse(node.isEnabled(), "a second ask during a render must have nothing to press")
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: node.isEnabled()), .ignore,
                       "the pill's action gate must refuse the disabled tile — this is the no-fire law")
        XCTAssertEqual(node.disabledHint,
                       "This clip is already developing. Render again opens when it finishes.")
        XCTAssertFalse(PillComposition.disabledActionStaysInert(node),
                       "the tile must keep its button live so the pill can float that reason on the refused tap")
        XCTAssertEqual(node.statusLine(), "Rendering", "the tile names the reason it is waiting")
    }

    /// The pre-existing silent kind is UNCHANGED: a disabled action with no reason stays SwiftUI-inert at the
    /// tile. Only hint-carrying actions gained the refusal float — nothing about the repair un-disabled the
    /// rest of the pill's actions.
    func test_aDisabledActionWithNoReason_staysInertAtTheTile() {
        let bare = PillNode(id: "test.bare", kind: .action, label: "Bare", glyph: .unset,
                            statusKind: .action, isEnabled: { false })
        XCTAssertTrue(PillComposition.disabledActionStaysInert(bare),
                      "no reason to float means the button stays dead, exactly as before")
    }

    func test_renderAgain_firesTheSessionSeam_whenIdle() {
        var fired = 0
        let chrome = makeChrome(available: true, busy: { false }, fired: { fired += 1 })
        guard let node = Self.find(id: Self.renderAgainID, in: chrome.nodes) else {
            return XCTFail("Render again node not vended")
        }
        XCTAssertTrue(node.isEnabled())
        XCTAssertNil(node.disabledHint, "an enabled tool has nothing to excuse")
        node.activate()
        XCTAssertEqual(fired, 1)
    }
}
