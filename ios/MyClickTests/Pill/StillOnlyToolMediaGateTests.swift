import XCTest
@testable import MyClick

/// THE STILL-ONLY TOOLS ARE DISABLED — NOT HIDDEN — ON MOTION MEDIA. Person removal (founder decision
/// 2026-07-26) and manual blur (2026-07-27).
///
/// The Edit → Remove → Erase brush branch shipped with no media test at all, so the toolbar happily armed an
/// erase on a Live Photo, where the erase rewrites the still half while develop pairs it with the untreated
/// render movie (gone at rest, present on play). Faces → Face blur had the same hole and a worse consequence:
/// manual blur is the fallback for a person the DETECTOR MISSED, so that person has no track on the movie
/// either and stays FULLY VISIBLE there, while the provenance stamp counts the mask.
///
/// Both are gated now, and gated as DISABLED controls on purpose: the chip still renders, still names itself,
/// and a tap floats the plain-English reason, so the user learns the limit instead of hunting for a tool that
/// vanished. Each tool asks the shared verdict for ITS OWN sentence.
///
/// These tests drive the REAL production tree from `PillChromeBuilders.lightTable` and mirror the pill's own tap
/// routing (`FloatingToolPill.handleChromeL1Tap` / `handleChromeL2Tap` refuse a disabled branch or toggle;
/// `handleChromeAction` routes a `requiresConfirm` action through `ActionGate`). The Light Table is not
/// simulator-renderable, so the law is proven here.
@MainActor
final class StillOnlyToolMediaGateTests: XCTestCase {

    private static let removeID = "pill.surface.lightTable.shared.l1.remove"
    private static let eraseBrushID = "pill.surface.lightTable.shared.l1.remove.eraseBrush"
    private static let applyBrushID = "pill.surface.lightTable.shared.l1.remove.applyBrush"
    private static let facesID = "pill.surface.lightTable.shared.l1.faces"
    private static let faceBlurID = "pill.surface.lightTable.shared.l1.faces.faceBlur"
    private static let faceMarkersID = "pill.surface.lightTable.shared.l1.faces.faceMarkers"

    /// The production Light Table chrome for a given media verdict, with a pending brush so `Apply brush` is
    /// vended too, and counting closures so we can prove nothing fires behind the gate. ONE verdict feeds BOTH
    /// tools — the media answer is shared; only the refusal sentence differs.
    private func makeChrome(verdict: StillOnlyEditAvailability.Verdict,
                            armed: @escaping () -> Void = {},
                            applied: @escaping () -> Void = {},
                            blurToggled: @escaping () -> Void = {}) -> PillChrome {
        PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualBlurVerdict: { verdict },
            manualObscureOn: { false },
            toggleManualObscure: { blurToggled() },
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

    private func node(_ id: String, verdict: StillOnlyEditAvailability.Verdict) -> PillNode {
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

    // MARK: - Remove: present but disabled on every gated media kind

    func test_removeBranchDisabledOnLivePhotoVideoAndRendering() {
        for verdict in [StillOnlyEditAvailability.Verdict.livePhoto, .video, .rendering] {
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

    // MARK: - Face blur: present but disabled on every gated media kind

    func test_faceBlurToggleDisabledOnLivePhotoVideoAndRendering() {
        for verdict in [StillOnlyEditAvailability.Verdict.livePhoto, .video, .rendering] {
            let blur = node(Self.faceBlurID, verdict: verdict)
            XCTAssertFalse(blur.isEnabled(), "Face blur must be disabled for \(verdict)")
            XCTAssertNil(blur.visibility, "Face blur must stay visible — the user should learn the limit")
            XCTAssertEqual(blur.label, "Face blur")
        }
    }

    func test_faceBlurToggleEnabledOnAPlainStill_withItsPlainOnOffLine() {
        let blur = node(Self.faceBlurID, verdict: .available)
        XCTAssertTrue(blur.isEnabled())
        XCTAssertNil(blur.disabledHint)
        XCTAssertEqual(blur.statusLine(), "Off")   // the untouched stills wording (the toggle is off in this rig)
    }

    func test_faceBlurToggleDisabledWithNoPhoto_butSaysNothing() {
        let blur = node(Self.faceBlurID, verdict: .noPhoto)
        XCTAssertFalse(blur.isEnabled())
        XCTAssertNil(blur.disabledHint)
        XCTAssertEqual(blur.statusLine(), "Off")
    }

    func test_faceBlurToggleCannotFlipBehindTheGate() {
        // The stale-menu case: the Faces menu is opened on a still, then the photo under it becomes a Live
        // Photo (a strip scroll / loupe page). The toggle must refuse rather than arming Blur mode.
        var flips = 0
        let chrome = makeChrome(verdict: .livePhoto, blurToggled: { flips += 1 })
        guard let blur = Self.find(id: Self.faceBlurID, in: chrome.nodes) else {
            return XCTFail("Face blur node not vended")
        }
        XCTAssertFalse(blur.isEnabled())
        if blur.isEnabled() { blur.activate() }   // mirror the pill's toggle arm
        XCTAssertEqual(flips, 0, "Blur mode armed on a Live Photo")
    }

    // MARK: - the copy each refused tap carries — one verdict, two sentences

    func test_refusedRemoveTapFloatsTheRemovalReason() {
        let expected = "Photos only for now — we can't remove someone from a video, or from a Live Photo's motion."
        XCTAssertEqual(tapRefusal(node(Self.removeID, verdict: .livePhoto)), expected)
        XCTAssertEqual(tapRefusal(node(Self.removeID, verdict: .video)), expected)
        XCTAssertEqual(tapRefusal(node(Self.removeID, verdict: .rendering)),
                       StillOnlyEditAvailability.Tool.personRemoval.renderingRefusalHint)
    }

    func test_refusedFaceBlurTapFloatsTheBlurReason_notTheRemovalOne() {
        // Sharing one predicate must NOT mean sharing one sentence: telling a user we "can't remove someone"
        // when they tapped Face blur would be a lie about the tool they touched.
        let expected = "Photos only for now — a blur you add here wouldn't reach a video, or a Live Photo's motion."
        XCTAssertEqual(tapRefusal(node(Self.faceBlurID, verdict: .livePhoto)), expected)
        XCTAssertEqual(tapRefusal(node(Self.faceBlurID, verdict: .video)), expected)
        XCTAssertEqual(tapRefusal(node(Self.faceBlurID, verdict: .rendering)),
                       StillOnlyEditAvailability.Tool.manualBlur.renderingRefusalHint)
        XCTAssertNotEqual(tapRefusal(node(Self.faceBlurID, verdict: .livePhoto)),
                          tapRefusal(node(Self.removeID, verdict: .livePhoto)))
    }

    func test_tileStatusLineCarriesTheCompactReason_forBothTools() {
        // The L2 tile's status line is `lineLimit(1)`, so it shows the SHORT reason while the sentence rides
        // the floating hint. Both are derived from the one verdict, so they cannot contradict each other.
        XCTAssertEqual(node(Self.removeID, verdict: .livePhoto).statusLine(), "Photos only")
        XCTAssertEqual(node(Self.removeID, verdict: .video).statusLine(), "Photos only")
        XCTAssertEqual(node(Self.removeID, verdict: .rendering).statusLine(), "Still finishing")
        XCTAssertEqual(node(Self.faceBlurID, verdict: .livePhoto).statusLine(), "Photos only")
        XCTAssertEqual(node(Self.faceBlurID, verdict: .video).statusLine(), "Photos only")
        XCTAssertEqual(node(Self.faceBlurID, verdict: .rendering).statusLine(), "Still finishing")
    }

    // MARK: - nothing behind the refused Remove branch stays live

    func test_eraseBrushChildCannotArmBehindTheGate() {
        // Belt-and-braces for the stale-menu case: the Remove menu is opened on a still, then the photo under
        // it becomes a Live Photo (a strip scroll / loupe page). The child toggle must refuse too.
        var arms = 0
        let chrome = makeChrome(verdict: .livePhoto, armed: { arms += 1 })
        guard let brush = Self.find(id: Self.eraseBrushID, in: chrome.nodes) else {
            return XCTFail("Erase brush node not vended")
        }
        XCTAssertFalse(brush.isEnabled())
        XCTAssertEqual(brush.disabledHint, StillOnlyEditAvailability.Tool.personRemoval.motionRefusalHint)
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
        XCTAssertEqual(apply.disabledHint, StillOnlyEditAvailability.Tool.personRemoval.motionRefusalHint)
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

    // MARK: - the surrounding tools are deliberately NOT gated

    func test_focusBranchIsUntouchedByTheStillOnlyGate() {
        // The founder scoped this to REMOVAL and MANUAL BLUR. Focus/DoF and Style diverge across the
        // still/movie pair too, but they only ever ADD obscuring — the movie ends up MORE covered than the
        // still, never less — so they leak nothing and stay open pending a separate decision.
        let focus = node("pill.surface.lightTable.shared.l1.depthOfField", verdict: .livePhoto)
        XCTAssertTrue(focus.isEnabled())
        let edit = node("pill.surface.lightTable.shared.l1.edit", verdict: .livePhoto)
        XCTAssertTrue(edit.isEnabled(), "the Edit group itself must stay open — only Remove inside it is gated")
    }

    func test_facesGroupAndMarkersSurviveTheBlurGate() {
        // Only the Face blur CHILD is gated. Face markers is a pure visibility toggle (it reveals nothing) and
        // Styles only changes HOW an already-obscured face is covered, so the Faces branch must stay open —
        // otherwise gating blur would silently take markers and styles away on every Live Photo.
        let faces = node(Self.facesID, verdict: .livePhoto)
        XCTAssertTrue(faces.isEnabled(), "the Faces group must stay open — only Face blur inside it is gated")
        let markers = node(Self.faceMarkersID, verdict: .livePhoto)
        XCTAssertTrue(markers.isEnabled())
        XCTAssertNil(markers.disabledHint)
    }
}
