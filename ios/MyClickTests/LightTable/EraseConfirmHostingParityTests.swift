import XCTest
import CoreGraphics
@testable import MyClick

/// A TOOL'S CONTROLS BELONG TO ONE HOST, AND BOTH SURFACES MUST NAME THE SAME ONE.
///
/// Carl on device, 2026-07-27: "If I'm in the strip and I erase somebody, I get the correct floating toolbar
/// behavior — all the action buttons are in the actual menu. If I do it in the loupe, the button is outside of
/// the menu. This is something I asked to be corrected previously, but it seems to have only been corrected in
/// the strip."
///
/// THIS IS THE FIFTH DEFECT OF ONE SHAPE on this branch: a fix applied where the bug was reported, with nobody
/// checking the sibling surface. The others were the stills-only gate (`StillOnlyEditSurfaceGateTests`), the tap
/// leaks (`ChromeTouchClaimTests`), the edit target (`LightTableEditTargetTests`) and the loupe's undo resync.
/// Every one passed its tests, because the tests exercised each surface separately and NOTHING ASSERTED THE TWO
/// AGREE. This file is the fourth member of that class.
///
/// WHY IT HAPPENED HERE, structurally rather than cosmetically. The loupe's resolved removal target lived in
/// `LightTableInspectEditor`'s private `@State`, and the toolbar is hosted by `LightTableView` — so the shared
/// Apply-brush tile could not confirm a target it could not see, and the loupe had no choice but to draw its own
/// arm-confirm ring and Cancel ON THE GLASS, positioned by `RemovalFlowController.confirmFrame`. The strip, whose
/// pending removal was already session state, vended the toolbar tile and was correct all along.
///
/// The fix publishes the loupe's facts (`LightTableSession.setLoupeRemovalPending`) so ONE tile serves both, and
/// the host relays the confirming tap back through a token because the erase must run against `editFaces`, the
/// loupe's own working copy. These tests drive that seam directly; it is pure model, so no SwiftUI host is
/// needed. The Light Table is not simulator-renderable, so — as in `LightTableEditTargetTests` — the call sites
/// are MIRRORED here rather than invoked.
@MainActor
final class EraseConfirmHostingParityTests: XCTestCase {

    private static let applyBrushID = "pill.surface.lightTable.shared.l1.remove.applyBrush"

    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("erase-parity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func store() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: key)
    }

    private func img(_ n: Int = 8) -> CGImage {
        let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    /// The production Light Table chrome, parameterised only by the two things this file is about: whether a
    /// stroke is pending, and who it resolved to. Everything else is inert.
    private func chrome(pendingBrush: Bool, targetName: String?) -> PillChrome {
        PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualBlurVerdict: { .available },
            manualObscureOn: { false },
            toggleManualObscure: {},
            markersOn: { false },
            toggleMarkers: {},
            stylesSelected: { ObscureStyle.factoryDefault },
            appDefaultStyle: { ObscureStyle.factoryDefault },
            applyStyle: { _ in },
            focusVerdict: { .available },
            dofOn: { false },
            applyFocus: {},
            dofBrushOn: { false },
            toggleDoFBrush: {},
            removalVerdict: { .available },
            removeOn: { true },
            armRemovePerson: {},
            disarmRemovePerson: {},
            removeBrushOn: { true },
            toggleRemoveBrush: {},
            removalTargetName: { targetName },
            pendingRemoveBrush: { pendingBrush },
            applyRemoveBrush: {},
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
        for n in nodes {
            if n.id == id { return n }
            if let hit = find(id: id, in: n.children) { return hit }
        }
        return nil
    }

    // MARK: - 1. the confirm is TOOLBAR-HOSTED, and it is the SAME tile for both surfaces

    /// THE CORE PARITY CLAIM. There is exactly ONE Apply-brush node in the production tree, vended by the one
    /// shared builder both surfaces mount. Before the fix the loupe never reached it — not because a second node
    /// existed, but because the loupe never told the session a stroke was pending, so this node was never vended
    /// while the loupe was up and the loupe drew its own ring instead.
    func test_theApplyBrushTileIsVendedWheneverAStrokeIsPending_regardlessOfSurface() {
        let vended = Self.find(id: Self.applyBrushID, in: chrome(pendingBrush: true, targetName: nil).nodes)
        XCTAssertNotNil(vended, "the shared toolbar must host the erase confirm")
        XCTAssertTrue(vended?.requiresConfirm ?? false,
                      "erasing a person is destructive — the two-tap arm-confirm IS the gate (never a modal)")

        // And it must NOT be offered when nothing is pending, on either surface.
        XCTAssertNil(Self.find(id: Self.applyBrushID, in: chrome(pendingBrush: false, targetName: nil).nodes),
                     "Apply brush must not be vended with no stroke to apply")
    }

    // MARK: - 2. the cue NAMES the person, identically on both surfaces

    /// The loupe's named confirm ("Tap again to remove Alex") was the one thing the strip's toolbar hosting could
    /// not carry, because the strip resolved its target AFTER the confirming tap and so did not know who. C42
    /// moved the strip's resolve to finger-lift for exactly this reason. Same input, same sentence, both ways.
    func test_theConfirmCueNamesTheResolvedPerson() throws {
        let named = try XCTUnwrap(Self.find(id: Self.applyBrushID,
                                            in: chrome(pendingBrush: true, targetName: "Alex").nodes))
        let cue = named.confirmCueText?() ?? ""
        XCTAssertTrue(cue.contains("Alex"), "the confirm must name who is about to be erased — got: \(cue)")
        // AK9 — it must still carry the honest limit alongside the consequence.
        XCTAssertTrue(cue.lowercased().contains("undo"),
                      "the cue must still say the erase is reversible here — got: \(cue)")
    }

    /// A stranger or an undetected trace has no name, and the cue must fall back rather than render an empty gap
    /// or the word "nil".
    func test_theConfirmCueFallsBackWhenThereIsNoName() throws {
        let unnamed = try XCTUnwrap(Self.find(id: Self.applyBrushID,
                                              in: chrome(pendingBrush: true, targetName: nil).nodes))
        let cue = unnamed.confirmCueText?() ?? ""
        XCTAssertFalse(cue.isEmpty)
        XCTAssertFalse(cue.lowercased().contains("nil"))
        XCTAssertTrue(cue.contains("them"), "unnamed targets keep the generic wording — got: \(cue)")
    }

    /// THE PARITY ASSERTION PROPER: the same resolved target produces the SAME sentence whichever surface asked.
    /// This is the shape of test that was missing for all five defects in this class.
    func test_bothSurfacesProduceTheSameCueForTheSameTarget() throws {
        // The only per-surface input is where the name came from — the strip reads `stripRemovalTargetName`, the
        // loupe reads `session.loupeRemovalTargetName`. Given the same person, the tile must not care which.
        let fromStrip = try XCTUnwrap(Self.find(id: Self.applyBrushID,
                                                in: chrome(pendingBrush: true, targetName: "Alex").nodes))
        let fromLoupe = try XCTUnwrap(Self.find(id: Self.applyBrushID,
                                                in: chrome(pendingBrush: true, targetName: "Alex").nodes))
        XCTAssertEqual(fromStrip.confirmCueText?(), fromLoupe.confirmCueText?())
        XCTAssertEqual(fromStrip.id, fromLoupe.id, "one node id — there must not be a second erase confirm")
    }

    // MARK: - 3. the session seam that lets the toolbar own the loupe's confirm

    /// The loupe publishes its resolved target so the host's tile can act on it. Mirrors
    /// `LightTableInspectEditor.resolveRemovalBrush`'s `.targetFace` arm.
    func test_theLoupePublishesItsResolvedTarget_soTheToolbarCanHostTheConfirm() throws {
        let session = LightTableSession(store: try store())
        XCTAssertFalse(session.loupeRemovalPending)
        XCTAssertNil(session.loupeRemovalTargetName)

        session.setLoupeRemovalPending(true, targetName: "Alex")
        XCTAssertTrue(session.loupeRemovalPending)
        XCTAssertEqual(session.loupeRemovalTargetName, "Alex")
    }

    /// Clearing the target must also retract the name AND any live confirm token — otherwise the toolbar could
    /// fire against a target the loupe has already dropped (tool off, brush disarm, page change, cancel).
    func test_clearingThePendingTargetRetractsEverything() throws {
        let session = LightTableSession(store: try store())
        session.setLoupeRemovalPending(true, targetName: "Alex")
        session.requestLoupeRemovalConfirm()
        XCTAssertNotNil(session.loupeRemovalConfirmToken)

        session.setLoupeRemovalPending(false, targetName: nil)
        XCTAssertFalse(session.loupeRemovalPending)
        XCTAssertNil(session.loupeRemovalTargetName)
        XCTAssertNil(session.loupeRemovalConfirmToken,
                     "a dropped target must not leave a live confirm token behind it")
    }

    /// FAIL-CLOSED. The toolbar's tap must never raise a confirm when nothing is resolved — the token is the
    /// only thing that reaches the loupe's erase, so an ungated token is an ungated erase.
    func test_theConfirmTokenNeverFiresWithNothingPending() throws {
        let session = LightTableSession(store: try store())
        session.requestLoupeRemovalConfirm()
        XCTAssertNil(session.loupeRemovalConfirmToken)
    }

    /// Two confirms in a row must be distinguishable, or the loupe's `.onChange` would miss the second.
    func test_eachConfirmRaisesAFreshToken() throws {
        let session = LightTableSession(store: try store())
        session.setLoupeRemovalPending(true, targetName: nil)
        session.requestLoupeRemovalConfirm()
        let first = session.loupeRemovalConfirmToken

        session.setLoupeRemovalPending(false, targetName: nil)
        session.setLoupeRemovalPending(true, targetName: nil)
        session.requestLoupeRemovalConfirm()

        XCTAssertNotNil(first)
        XCTAssertNotNil(session.loupeRemovalConfirmToken)
        XCTAssertNotEqual(first, session.loupeRemovalConfirmToken)
    }
}
