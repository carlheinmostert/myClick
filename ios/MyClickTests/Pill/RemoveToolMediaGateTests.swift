import XCTest
@testable import MyClick

/// THE REMOVE TOOL IS DISABLED — NOT HIDDEN — ON MOTION MEDIA (founder decision 2026-07-26, stills-only removal).
///
/// The Edit → Remove → Erase brush branch shipped with no media test at all, so the toolbar happily armed an
/// erase on a Live Photo, where the erase rewrites the still half while develop pairs it with the untreated
/// render movie (gone at rest, present on play). It is gated now, and gated as a DISABLED control on purpose:
/// the chip still renders, still names itself, and a tap floats the plain-English reason, so the user learns the
/// limit instead of hunting for a tool that vanished.
///
/// These tests drive the REAL production tree from `PillChromeBuilders.lightTable` and mirror the pill's own tap
/// routing (`FloatingToolPill.handleChromeL1Tap` / `handleChromeL2Tap` refuse a disabled branch or toggle;
/// `handleChromeAction` routes a `requiresConfirm` action through `ActionGate`). The Light Table is not
/// simulator-renderable, so the law is proven here.
@MainActor
final class RemoveToolMediaGateTests: XCTestCase {

    private static let removeID = "pill.surface.lightTable.shared.l1.remove"
    private static let eraseBrushID = "pill.surface.lightTable.shared.l1.remove.eraseBrush"
    private static let applyBrushID = "pill.surface.lightTable.shared.l1.remove.applyBrush"

    /// The production Light Table chrome for a given media verdict, with a pending brush so `Apply brush` is
    /// vended too, and counting closures so we can prove nothing fires behind the gate.
    private func makeChrome(verdict: PersonRemovalAvailability.Verdict,
                            armed: @escaping () -> Void = {},
                            applied: @escaping () -> Void = {}) -> PillChrome {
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
            removalVerdict: { verdict },
            removeOn: { false },
            armRemovePerson: {},
            disarmRemovePerson: {},
            removeBrushOn: { false },
            toggleRemoveBrush: { armed() },
            pendingRemoveBrush: { true },
            applyRemoveBrush: { applied() },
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

    private func node(_ id: String, verdict: PersonRemovalAvailability.Verdict) -> PillNode {
        guard let hit = Self.find(id: id, in: makeChrome(verdict: verdict).nodes) else {
            XCTFail("node \(id) was not vended for verdict \(verdict)")
            fatalError("missing node \(id)")
        }
        return hit
    }

    private static func find(id: String, in nodes: [PillNode]) -> PillNode? {
        for node in nodes {
            if node.id == id { return node }
            if let hit = find(id: id, in: node.children) { return hit }
        }
        return nil
    }

    /// Mirror of `FloatingToolPill.handleChromeL2Tap`'s branch / toggle arms: a disabled node never opens and
    /// never activates — it returns its `disabledHint` for the transient capsule instead.
    private func tapRefusal(_ node: PillNode) -> String? {
        guard !node.isEnabled() else {
            XCTFail("\(node.id) was expected to be disabled")
            return nil
        }
        return node.disabledHint
    }

    // MARK: - the tool is present but disabled on every gated media kind

    func test_removeBranchDisabledOnLivePhotoVideoAndRendering() {
        for verdict in [PersonRemovalAvailability.Verdict.livePhoto, .video, .rendering] {
            let remove = node(Self.removeID, verdict: verdict)
            XCTAssertFalse(remove.isEnabled(), "Remove must be disabled for \(verdict)")
            // NOT HIDDEN: no visibility rule was attached, so the chip still renders (dimmed) and can be read.
            XCTAssertNil(remove.visibility, "Remove must stay visible — the user should learn the limit")
            XCTAssertEqual(remove.label, "Remove")
        }
    }

    func test_removeBranchEnabledOnAPlainStill() {
        let remove = node(Self.removeID, verdict: .available)
        XCTAssertTrue(remove.isEnabled())
        XCTAssertNil(remove.disabledHint)                 // an enabled tool has nothing to excuse
        XCTAssertEqual(remove.statusLine(), "Erase")      // the untouched stills wording
    }

    func test_removeBranchDisabledWithNoPhoto_butSaysNothing() {
        // An empty table refuses too (fail closed), but its limit is "there is nothing here" — not a media
        // rule — so it carries no copy rather than blaming the media kind.
        let remove = node(Self.removeID, verdict: .noPhoto)
        XCTAssertFalse(remove.isEnabled())
        XCTAssertNil(remove.disabledHint)
        XCTAssertEqual(remove.statusLine(), "Erase")
    }

    // MARK: - the copy a refused tap carries

    func test_refusedTapFloatsTheFounderVoiceReason() {
        let expected = "Photos only for now — we can't remove someone from a video, or from a Live Photo's motion."
        XCTAssertEqual(tapRefusal(node(Self.removeID, verdict: .livePhoto)), expected)
        XCTAssertEqual(tapRefusal(node(Self.removeID, verdict: .video)), expected)
        XCTAssertEqual(tapRefusal(node(Self.removeID, verdict: .rendering)),
                       PersonRemovalAvailability.renderingRefusalHint)
    }

    func test_tileStatusLineCarriesTheCompactReason() {
        // The L2 tile's status line is `lineLimit(1)`, so it shows the SHORT reason while the sentence rides
        // the floating hint. Both are derived from the one verdict, so they cannot contradict each other.
        XCTAssertEqual(node(Self.removeID, verdict: .livePhoto).statusLine(), "Photos only")
        XCTAssertEqual(node(Self.removeID, verdict: .video).statusLine(), "Photos only")
        XCTAssertEqual(node(Self.removeID, verdict: .rendering).statusLine(), "Still finishing")
    }

    // MARK: - nothing behind the refused branch stays live

    func test_eraseBrushChildCannotArmBehindTheGate() {
        // Belt-and-braces for the stale-menu case: the Remove menu is opened on a still, then the photo under
        // it becomes a Live Photo (a strip scroll / loupe page). The child toggle must refuse too.
        var arms = 0
        let chrome = makeChrome(verdict: .livePhoto, armed: { arms += 1 })
        guard let brush = Self.find(id: Self.eraseBrushID, in: chrome.nodes) else {
            return XCTFail("Erase brush node not vended")
        }
        XCTAssertFalse(brush.isEnabled())
        XCTAssertEqual(brush.disabledHint, PersonRemovalAvailability.motionRefusalHint)
        // The pill's toggle arm refuses before `activate` — mirror it and prove nothing armed.
        if brush.isEnabled() { brush.activate() }
        XCTAssertEqual(arms, 0, "the erase brush armed on a Live Photo")
    }

    func test_applyBrushActionCannotFireBehindTheGate() {
        var fires = 0
        let chrome = makeChrome(verdict: .video, applied: { fires += 1 })
        guard let apply = Self.find(id: Self.applyBrushID, in: chrome.nodes) else {
            return XCTFail("Apply brush node not vended")
        }
        XCTAssertFalse(apply.isEnabled())
        // `ActionGate` ignores a disabled action at BOTH taps — it can never arm, so it can never fire.
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: apply.isEnabled()), .ignore)
        XCTAssertEqual(ActionGate.tap(isArmed: true, isEnabled: apply.isEnabled()), .ignore)
        XCTAssertEqual(fires, 0)
        // A disabled action vends no ARMED consequence cue either (it cannot arm), but it does vend the
        // disabled reason — the two are exact inverses and never both speak.
        XCTAssertNil(apply.confirmCue)
        XCTAssertEqual(apply.disabledHint, PersonRemovalAvailability.motionRefusalHint)
    }

    func test_stillsPathIsUnchanged_applyBrushStillArmsAndFires() {
        // The regression guard: gating motion media must not have touched the working stills flow.
        var fires = 0
        let chrome = makeChrome(verdict: .available, applied: { fires += 1 })
        guard let apply = Self.find(id: Self.applyBrushID, in: chrome.nodes) else {
            return XCTFail("Apply brush node not vended")
        }
        XCTAssertTrue(apply.isEnabled())
        XCTAssertTrue(apply.requiresConfirm)
        XCTAssertNil(apply.disabledHint)
        XCTAssertNotNil(apply.confirmCue)
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: apply.isEnabled()), .arm)
        XCTAssertEqual(ActionGate.tap(isArmed: true, isEnabled: apply.isEnabled()), .fire)
        apply.activate()
        XCTAssertEqual(fires, 1)
    }

    // MARK: - the other Edit tools are deliberately NOT gated

    func test_focusBranchIsUntouchedByTheRemovalGate() {
        // The founder scoped this to REMOVAL only; whether blur / focus / style / lens have the same hole is a
        // separate decision. Prove Focus keeps its own (DoF-based) enablement on a Live Photo.
        let focus = node("pill.surface.lightTable.shared.l1.depthOfField", verdict: .livePhoto)
        XCTAssertTrue(focus.isEnabled())
        let edit = node("pill.surface.lightTable.shared.l1.edit", verdict: .livePhoto)
        XCTAssertTrue(edit.isEnabled(), "the Edit group itself must stay open — only Remove inside it is gated")
    }
}
