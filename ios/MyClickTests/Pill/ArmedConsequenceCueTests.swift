import XCTest
@testable import MyClick

/// AK9 — THE ARMED CONSEQUENCE CUE. A `requiresConfirm` pill action arms for ~3 seconds and its tile's status
/// row reads "Tap again". That row is `lineLimit(1)` inside a grid cell, so it can only ever carry the
/// INSTRUCTION — never the CONSEQUENCE. For Retract that left the entire confirmation for a CRYPTO-SHRED at
/// three words: the wrapped key is destroyed, the photo can never be decrypted again by anyone including the
/// publisher, and nothing on screen said so.
///
/// The fix is in the COMPONENT, not one call site: `PillNode` regained the consequence-hint capability that
/// `PillTool.confirmCue` still carries for the tool-card `ActionTile`, so Retract, Apply brush and Shred all
/// are covered by one change. These tests drive the REAL production trees `PillChromeBuilders` vends.
final class ArmedConsequenceCueTests: XCTestCase {

    // MARK: production chrome fixtures

    /// The Stream tree. `canRetract` / `canDownload` are parameterised because a DISABLED action must vend no
    /// cue at all (it cannot arm either — `ActionGate.tap` returns `.ignore` for it).
    private func streamChrome(canRetract: Bool = true, canDownload: Bool = true) -> PillChrome {
        PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { "Both" },
            setDirection: { _ in }, currentDirection: { "both" },
            directionCount: { _ in 0 },
            selectOn: { true }, setSelect: { _ in },
            heartOn: { false }, heartCount: { 0 }, setHeart: { _ in },
            showHiddenOn: { false }, showHiddenCount: { 0 }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { [] }, clickCount: { _ in 0 },
            toggleClick: { _ in },
            selectionCount: { 1 },
            canDownload: { canDownload }, onDownload: {},
            canRetract: { canRetract }, onRetract: {}
        ))
    }

    /// The Light Table tree. A pending brush is what vends the "Apply brush" node at all; `shredEnabled`
    /// gates "Shred all" the same way `canRetract` gates Retract.
    private func lightTableChrome(pendingBrush: Bool = true, shredEnabled: Bool = true) -> PillChrome {
        PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false }, toggleManualObscure: {},
            markersOn: { false }, toggleMarkers: {},
            stylesSelected: { ObscureStyle.factoryDefault },
            appDefaultStyle: { ObscureStyle.factoryDefault },
            applyStyle: { _ in },
            dofOn: { false }, applyFocus: {}, dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { true }, armRemovePerson: {}, disarmRemovePerson: {},
            removeBrushOn: { true }, toggleRemoveBrush: {},
            pendingRemoveBrush: { pendingBrush },
            applyRemoveBrush: {},
            undoAvailable: { false }, undoDepth: { 0 }, onUndo: {},
            micEnabled: { false }, onMicToggle: {},
            shredEnabled: { shredEnabled }, shredCount: { 12 }, onShred: {},
            onImport: {}
        ))
    }

    private func node(_ id: String, in chrome: PillChrome) -> PillNode {
        guard let hit = PillComposition.find(id: id, in: chrome.nodes) else {
            XCTFail("production chrome does not vend \(id)")
            fatalError("missing node \(id)")
        }
        return hit
    }

    private static let retractID = "pill.surface.stream.l1.select.retract"
    private static let downloadID = "pill.surface.stream.l1.select.download"
    private static let applyBrushID = "pill.surface.lightTable.shared.l1.remove.applyBrush"
    private static let shredID = "pill.surface.lightTable.shared.l1.misc.shred"

    // MARK: (a) every consequential arm-confirm action carries a consequence cue

    /// The point of fixing the COMPONENT rather than the Retract call site: one capability, every arm-confirm
    /// action covered. Retract / Apply brush / Shred all DESTROY; Download crosses the leak boundary (AN11) — all
    /// four now carry copy. If any loses it, the user is back to confirming a consequential act with "Tap again".
    func test_everyConsequentialAction_carriesAConsequenceCue() {
        let stream = streamChrome()
        let table = lightTableChrome()
        for (id, cue) in [
            (Self.retractID, node(Self.retractID, in: stream).confirmCue),
            (Self.downloadID, node(Self.downloadID, in: stream).confirmCue),
            (Self.applyBrushID, node(Self.applyBrushID, in: table).confirmCue),
            (Self.shredID, node(Self.shredID, in: table).confirmCue),
        ] {
            XCTAssertNotNil(cue, "\(id) arms a consequential action with no consequence copy")
            XCTAssertGreaterThan(cue?.count ?? 0, 40,
                                 "\(id) needs a real sentence, not a label-length stub")
        }
    }

    // MARK: (b) Retract — the founder-set wording, verbatim

    /// Retract crypto-shreds the wrapped key: nobody can decrypt that photo again, publisher included. The
    /// second sentence is the honest limit, matching the already-shipped Help line "A publisher cannot retract
    /// a copy after a receiver exports it" — revocation is forward-only and the copy must not imply otherwise.
    /// Locked verbatim: this is founder-set wording, so a drift here should fail rather than pass quietly.
    func test_retract_consequenceCue_isTheFounderCopyVerbatim() {
        let cue = node(Self.retractID, in: streamChrome()).confirmCue
        XCTAssertEqual(
            cue,
            "It's destroyed for everyone, including you. It can't reach a copy someone already saved."
        )
    }

    // MARK: (b2) Download — the leak-boundary cue, verbatim

    /// AN11 — Download writes the developed shared copy out to Apple Photos, where it can sync to iCloud. It does
    /// not DESTROY anything; it crosses the leak boundary, so the honest limit is forward-only in the other
    /// direction: once you've saved a copy, the sender can no longer retract it. The second sentence mirrors the
    /// sibling Retract copy ("a copy someone already saved") and the shipped Help line "A publisher cannot retract
    /// a copy after a receiver exports it". Locked verbatim so a drift fails rather than passes quietly.
    func test_download_consequenceCue_isTheLeakBoundaryCopyVerbatim() {
        let cue = node(Self.downloadID, in: streamChrome()).confirmCue
        XCTAssertEqual(
            cue,
            "This saves the photo to your Photos, outside the Stream. The sender can't retract a copy you've already saved."
        )
    }

    /// A DISABLED Download (nothing selected) cannot arm, so it must vend no cue — same rule as Retract.
    func test_download_disabled_vendsNoCue() {
        let download = node(Self.downloadID, in: streamChrome(canDownload: false))
        XCTAssertFalse(download.isEnabled())
        XCTAssertNil(download.confirmCue, "a disabled Download cannot arm, so it must not vend a cue")
    }

    // MARK: (c) Apply brush + Shred all — honest about the limit, not just the loss

    /// Erasing a person IS reversible here (it lands on the photo's edit stack as an `EditOp.removal`, so Undo
    /// takes it back) — what Undo cannot reach is a copy already developed to Photos. The copy must state both,
    /// or it is either scaremongering or a false promise.
    func test_applyBrush_consequenceCue_namesUndoAndTheDevelopedCopyLimit() {
        let cue = node(Self.applyBrushID, in: lightTableChrome()).confirmCue
        XCTAssertEqual(
            cue,
            "This paints them out of the photo. Undo puts them back here, but not in a copy you already developed."
        )
    }

    /// Shred all is on-device data loss, not a leak: an undecided negative lives nowhere but this device's
    /// encrypted pocket, and the bulk shred holds a short undo window before committing. Say both.
    func test_shredAll_consequenceCue_namesTheLossAndTheUndoWindow() {
        let cue = node(Self.shredID, in: lightTableChrome()).confirmCue
        XCTAssertEqual(
            cue,
            "Nothing here is saved anywhere else. Undo has a few seconds to catch it, then it's gone for good."
        )
    }

    // MARK: (d) the consequence rides the CAPSULE, never the truncating status row

    /// The regression this whole change exists to prevent: someone "fixing" it by stuffing the sentence into
    /// the tile's status line, which is `lineLimit(1)` in a grid cell and would silently truncate it. The
    /// armed status row stays the short INSTRUCTION; the sentence lives only in `confirmCue`.
    func test_armedStatusRow_staysTheShortInstruction_notTheConsequence() {
        let retract = node(Self.retractID, in: streamChrome())
        XCTAssertEqual(retract.statusLine(armed: true), "Tap again")
        XCTAssertEqual(retract.statusLine(armed: false), "Tap")
        XCTAssertNotEqual(retract.statusLine(armed: true), retract.confirmCue)

        let shred = node(Self.shredID, in: lightTableChrome())
        XCTAssertEqual(shred.statusLine(armed: true), "Tap again")
        XCTAssertNotEqual(shred.statusLine(armed: true), shred.confirmCue)
    }

    // MARK: (e) a DISABLED action vends no cue — it cannot arm either

    /// Mirrors `PillTool.confirmCue`: an inert tile (nothing selected to retract, no negatives to shred) can
    /// never reach the armed state, so a hint would describe something that cannot happen.
    func test_disabledAction_vendsNoCue() {
        let retract = node(Self.retractID, in: streamChrome(canRetract: false))
        XCTAssertFalse(retract.isEnabled())
        XCTAssertNil(retract.confirmCue, "a disabled Retract cannot arm, so it must not vend a cue")
        XCTAssertEqual(ActionGate.tap(isArmed: false, isEnabled: retract.isEnabled()), .ignore)

        let shred = node(Self.shredID, in: lightTableChrome(shredEnabled: false))
        XCTAssertFalse(shred.isEnabled())
        XCTAssertNil(shred.confirmCue)
    }

    // MARK: (f) blank copy reads as NO cue, never an empty capsule

    func test_blankOrWhitespaceCue_readsAsNoCue() {
        let blank = PillNode(id: "t.blank", kind: .action, label: "Blank",
                             glyph: .unset, statusKind: .action,
                             requiresConfirm: true, confirmCueText: { "   \n " })
        XCTAssertNil(blank.confirmCue)

        let trimmed = PillNode(id: "t.pad", kind: .action, label: "Padded",
                               glyph: .unset, statusKind: .action,
                               requiresConfirm: true, confirmCueText: { "  Gone for good.  " })
        XCTAssertEqual(trimmed.confirmCue, "Gone for good.")
    }

    // MARK: (g) the cue is LIVE, not frozen at build time

    /// `confirmCueText` is a closure for the same reason `isOn` / `isEnabled` / `badge` are: a cue that wants
    /// to name a live count or a person must read session truth at ARM time, not at tree-build time.
    func test_consequenceCue_readsLiveTruthAtArmTime() {
        var doomed = 2
        let node = PillNode(id: "t.live", kind: .action, label: "Cut",
                            glyph: .unset, statusKind: .action,
                            requiresConfirm: true,
                            confirmCueText: { "This cuts \(doomed) shots that exist nowhere else." })
        XCTAssertEqual(node.confirmCue, "This cuts 2 shots that exist nowhere else.")
        doomed = 9
        XCTAssertEqual(node.confirmCue, "This cuts 9 shots that exist nowhere else.")
    }

    // MARK: (h) every arm-confirm action in production is accounted for

    /// The net that catches the NEXT one. Any node in either production tree that arms behind the two-tap gate
    /// is enumerated here, so adding a new arm-confirm action forces a deliberate decision about its
    /// consequence copy instead of shipping another bare "Tap again".
    ///
    /// AN11 — Download now carries its own leak-boundary cue too, so every arm-confirm action in production is
    /// covered; there is no longer a gated-but-uncovered action.
    func test_everyArmConfirmAction_isAccountedFor() {
        func gatedActionIDs(_ chrome: PillChrome) -> Set<String> {
            var found: Set<String> = []
            func walk(_ nodes: [PillNode]) {
                for node in nodes {
                    if node.kind == .action, node.requiresConfirm { found.insert(node.id) }
                    walk(node.children)
                }
            }
            walk(chrome.nodes)
            return found
        }

        let gated = gatedActionIDs(streamChrome()).union(gatedActionIDs(lightTableChrome()))
        XCTAssertEqual(gated, [
            Self.retractID,       // covered below
            Self.downloadID,      // covered below (AN11)
            Self.applyBrushID,    // covered below
            Self.shredID,         // covered below
        ], "a new arm-confirm action appeared — decide on its consequence copy before shipping it")

        let stream = streamChrome()
        let table = lightTableChrome()
        XCTAssertNotNil(node(Self.retractID, in: stream).confirmCue)
        XCTAssertNotNil(node(Self.downloadID, in: stream).confirmCue)
        XCTAssertNotNil(node(Self.applyBrushID, in: table).confirmCue)
        XCTAssertNotNil(node(Self.shredID, in: table).confirmCue)
    }
}
