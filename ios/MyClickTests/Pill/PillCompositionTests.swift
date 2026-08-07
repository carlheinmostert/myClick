import XCTest
import SwiftUI
import UIKit
@testable import MyClick

/// Pure composition helpers for the redesigned Floating Tool Pill (model v11+),
/// plus a rendered host seam for shared floating-tools glass chrome (X18/X19).
final class PillCompositionTests: XCTestCase {

    func test_exclusiveToggle_opensAndCloses() {
        XCTAssertEqual(PillComposition.exclusiveToggle(openID: nil, tappedID: "faces"), "faces")
        XCTAssertNil(PillComposition.exclusiveToggle(openID: "faces", tappedID: "faces"))
        XCTAssertEqual(PillComposition.exclusiveToggle(openID: "faces", tappedID: "styles"), "styles")
    }

    func test_micPromotesOnlyForVideoAndLive() {
        let placement = PillPlacement(
            parent: "pill.surface.viewfinder.l1.misc",
            promoteToL1When: [PillEnvPredicate(surface: .viewfinder, mode: ["video", "live"])]
        )
        let photo = PillComposeEnv(surface: .viewfinder, mode: "photo")
        let video = PillComposeEnv(surface: .viewfinder, mode: "video")
        let live = PillComposeEnv(surface: .viewfinder, mode: "live")
        XCTAssertFalse(PillComposition.shouldPromote(placement: placement, env: photo))
        XCTAssertTrue(PillComposition.shouldPromote(placement: placement, env: video))
        XCTAssertTrue(PillComposition.shouldPromote(placement: placement, env: live))
    }

    /// AS6 — the microphone is no longer a Misc child promoted to L1 in video/live. It now lives SOLELY under
    /// Format (its Audio section), so it must NEVER appear on L1 in ANY mode — only the Format L1 chip does.
    func test_viewfinderCompose_micNeverOnL1_livesUnderFormatOnly() {
        var mode = CaptureMode.photo
        let format = CaptureFormatSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let chrome = PillChromeBuilders.viewfinder(
            captureMode: mode,
            formatSettings: format,
            micEnabled: { true },
            onMicToggle: {},
            onSelectMode: { mode = $0 }
        )
        let photoEnv = PillComposeEnv(surface: .viewfinder, mode: "photo")
        let photoL1 = PillComposition.composeL1(chrome: chrome, env: photoEnv).map(\.id)
        XCTAssertTrue(photoL1.contains("pill.surface.viewfinder.l1.captureMode"))
        XCTAssertTrue(photoL1.contains("pill.surface.viewfinder.l1.format"))
        XCTAssertTrue(photoL1.contains("pill.surface.viewfinder.l1.misc"))
        XCTAssertTrue(photoL1.contains("pill.surface.viewfinder.l1.selfTimer"))
        // Mic is absent from L1 in photo, under both the old Misc id and the new Format id.
        XCTAssertFalse(photoL1.contains("pill.surface.viewfinder.l1.misc.mic"))
        XCTAssertFalse(photoL1.contains("pill.surface.viewfinder.l1.format.audio.mic"))

        // AS6 — and it stays off L1 in video / live too (no promotion any more); only Format is on L1.
        for m in ["video", "live"] {
            let env = PillComposeEnv(surface: .viewfinder, mode: m)
            let l1 = PillComposition.composeL1(chrome: chrome, env: env).map(\.id)
            XCTAssertTrue(l1.contains("pill.surface.viewfinder.l1.format"), "Format on L1 in \(m)")
            XCTAssertFalse(l1.contains("pill.surface.viewfinder.l1.misc.mic"),
                           "mic must not promote to L1 in \(m)")
            XCTAssertFalse(l1.contains("pill.surface.viewfinder.l1.format.audio.mic"),
                           "the Format Audio mic is an L2 sheet entry, never an L1 chip, in \(m)")
        }
    }

    /// #72 Format — L1 icon-only sliders glyph, formatClouds sheet, Live shares photo keys,
    /// Better/Best disable when unavailable, recording lock freezes chips.
    func test_viewfinderFormat_cloudsLiveSharesPhotoKeysAndLocksWhileRecording() {
        let format = CaptureFormatSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        format.videoBetterAvailable = false
        format.videoBestAvailable = true

        var mode = CaptureMode.photo
        let photoChrome = PillChromeBuilders.viewfinder(
            captureMode: mode,
            formatSettings: format,
            micEnabled: { true },
            onMicToggle: {},
            onSelectMode: { mode = $0 }
        )
        let formatNode = photoChrome.nodes.first { $0.id == "pill.surface.viewfinder.l1.format" }
        XCTAssertEqual(formatNode?.label, "Format")
        XCTAssertEqual(formatNode?.l2Chrome, .formatClouds)
        if case .sfSymbol(let on, let off)? = formatNode?.glyph {
            XCTAssertEqual(on, "slider.horizontal.3")
            XCTAssertNil(off)
        } else {
            XCTFail("Format L1 must be icon-only slider.horizontal.3")
        }
        // A40 LAYER 1 — PHOTO-MODE FORMAT NOW SHOWS AUDIO TOO. AS6 gated this section to video / live with a
        // visibility predicate, and since it is the ONLY microphone control on the camera surface, Photo mode
        // had no way to see or change the mic at all. The gate is gone; the section renders in every mode.
        let photoFormatEnv = PillComposeEnv(surface: .viewfinder, mode: "photo")
        let photoFormatKids = formatNode
            .flatMap { PillComposition.visible($0, in: photoFormatEnv) }?
            .children.map(\.id)
        XCTAssertEqual(photoFormatKids, [
            "pill.surface.viewfinder.l1.format.aspect",
            "pill.surface.viewfinder.l1.format.quality",
            "pill.surface.viewfinder.l1.format.audio",
        ])
        // The mic is reachable and operable from Photo, not merely present.
        let photoAudio = formatNode?.children.first { $0.id.hasSuffix(".audio") }
        XCTAssertNil(photoAudio?.visibility,
                     "A40 — a visibility predicate here is what hid the mic in Photo mode")
        let photoMic = photoAudio?.children.first
        XCTAssertEqual(photoMic?.id, "pill.surface.viewfinder.l1.format.audio.mic")
        XCTAssertEqual(photoMic?.kind, .toggle)
        XCTAssertEqual(photoMic?.isEnabled(), true)
        let aspectChips = formatNode?.children.first { $0.id.hasSuffix(".aspect") }?.children ?? []
        XCTAssertEqual(aspectChips.map(\.label), ["4:3", "16:9", "1:1"])
        let photoQuality = formatNode?.children.first { $0.id.hasSuffix(".quality") }?.children ?? []
        XCTAssertTrue(photoQuality.allSatisfy { $0.id.contains(".quality.photo.") })
        XCTAssertEqual(photoQuality.count, 2)

        let liveChrome = PillChromeBuilders.viewfinder(
            captureMode: .live,
            formatSettings: format,
            micEnabled: { true },
            onMicToggle: {},
            onSelectMode: { mode = $0 }
        )
        let liveQuality = liveChrome.nodes
            .first { $0.id.hasSuffix(".format") }?
            .children.first { $0.id.hasSuffix(".quality") }?
            .children ?? []
        XCTAssertFalse(liveQuality.isEmpty)
        XCTAssertTrue(liveQuality.allSatisfy { $0.id.contains(".quality.photo.") },
                      "Live must use photo still-quality keys; no Live movie quality row")
        XCTAssertFalse(liveQuality.contains { $0.id.contains(".quality.video.") })

        let videoChrome = PillChromeBuilders.viewfinder(
            captureMode: .video,
            formatSettings: format,
            micEnabled: { true },
            onMicToggle: {},
            onSelectMode: { mode = $0 }
        )
        let videoQuality = videoChrome.nodes
            .first { $0.id.hasSuffix(".format") }?
            .children.first { $0.id.hasSuffix(".quality") }?
            .children ?? []
        XCTAssertEqual(videoQuality.map(\.label), [
            "Good (1080p30)", "Better (1080p60)", "Best (4K30)",
        ])
        let better = videoQuality.first { $0.id.hasSuffix(".better") }
        let best = videoQuality.first { $0.id.hasSuffix(".best") }
        XCTAssertEqual(better?.isEnabled(), false, "Better must disable when unavailable")
        XCTAssertEqual(best?.isEnabled(), true)

        // AS6 — video-mode Format ALSO surfaces the Audio (mic) section, after Aspect + Quality; the mic is
        // a `.toggle` (rendered as glyph + On/Muted), not a label-only radio chip.
        let videoFormatNode = videoChrome.nodes.first { $0.id.hasSuffix(".format") }
        let videoFormatEnv = PillComposeEnv(surface: .viewfinder, mode: "video")
        let videoFormatKids = videoFormatNode
            .flatMap { PillComposition.visible($0, in: videoFormatEnv) }?
            .children.map(\.id)
        XCTAssertEqual(videoFormatKids, [
            "pill.surface.viewfinder.l1.format.aspect",
            "pill.surface.viewfinder.l1.format.quality",
            "pill.surface.viewfinder.l1.format.audio",
        ])
        let audioMic = videoFormatNode?.children.first { $0.id.hasSuffix(".audio") }?.children.first
        XCTAssertEqual(audioMic?.id, "pill.surface.viewfinder.l1.format.audio.mic")
        XCTAssertEqual(audioMic?.kind, .toggle)

        let lockedChrome = PillChromeBuilders.viewfinder(
            captureMode: .video,
            isRecording: true,
            formatSettings: format,
            micEnabled: { true },
            onMicToggle: {},
            onSelectMode: { mode = $0 }
        )
        let lockedFormat = lockedChrome.nodes.first { $0.id.hasSuffix(".format") }
        XCTAssertEqual(lockedFormat?.statusExample, "Video · locked")
        let lockedAspect = lockedFormat?.children.first?.children.first
        XCTAssertEqual(lockedAspect?.isEnabled(), false)
        lockedAspect?.activate()
        XCTAssertEqual(format.videoAspect, .sixteenByNine, "recording lock must ignore Format changes")

        XCTAssertEqual(
            PillFloat.estimateL2PanelHeight(nodeCount: 2, chrome: .formatClouds, canGoBack: false),
            220
        )
    }

    func test_viewfinderCompose_timerImmediatelyLeftOfCaptureMode() {
        var delay = SelfTimerDelay.off
        let format = CaptureFormatSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let chrome = PillChromeBuilders.viewfinder(
            captureMode: .photo,
            formatSettings: format,
            selfTimerDelay: delay,
            onSelectSelfTimer: { delay = $0 },
            micEnabled: { false },
            onMicToggle: {},
            onSelectMode: { _ in }
        )
        // Misc · Format · Timer · Capture — Timer sits immediately left of Capture mode (its point here).
        XCTAssertEqual(chrome.nodes.map(\.id), [
            "pill.surface.viewfinder.l1.misc",
            "pill.surface.viewfinder.l1.format",
            "pill.surface.viewfinder.l1.selfTimer",
            "pill.surface.viewfinder.l1.captureMode",
        ])
        let timer = chrome.nodes.first { $0.id.hasSuffix(".selfTimer") }
        XCTAssertEqual(timer?.children.map(\.id), [
            "pill.surface.viewfinder.l1.selfTimer.0",
            "pill.surface.viewfinder.l1.selfTimer.3",
            "pill.surface.viewfinder.l1.selfTimer.5",
            "pill.surface.viewfinder.l1.selfTimer.10",
        ])
        XCTAssertFalse(timer?.isOn() ?? true)
        delay = .five
        let armed = PillChromeBuilders.viewfinder(
            captureMode: .photo,
            formatSettings: format,
            selfTimerDelay: delay,
            onSelectSelfTimer: { delay = $0 },
            micEnabled: { false },
            onMicToggle: {},
            onSelectMode: { _ in }
        )
        let armedTimer = armed.nodes.first { $0.id.hasSuffix(".selfTimer") }
        XCTAssertTrue(armedTimer?.isOn() ?? false)
        XCTAssertEqual(armedTimer?.glyph, .selfTimer(.five))
    }

    func test_lightTable_miscDoesNotDuplicateFacesOrStyles() {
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
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))
        XCTAssertTrue(PillComposition.miscDuplicatesL1(chrome: chrome).isEmpty)
        let ids = chrome.nodes.map(\.id)
        // AF27 — the L1 scopes are Misc · Faces · Edit · Undo. Misc is the first surface tool; Hub is a direct
        // trailing L1 anchor and Settings remains under Misc.
        XCTAssertEqual(ids, [
            "pill.surface.lightTable.shared.l1.misc",
            "pill.surface.lightTable.shared.l1.faces",
            "pill.surface.lightTable.shared.l1.edit",
            "pill.surface.lightTable.shared.l1.undo",
        ])
        // AF27 MOVE 1 — Styles folded UNDER Faces; it is no longer a top-level L1 node.
        XCTAssertFalse(ids.contains("pill.surface.lightTable.shared.l1.styles"))
        let faces = chrome.nodes.first { $0.id.hasSuffix(".faces") }
        XCTAssertEqual(faces?.children.map(\.id), [
            "pill.surface.lightTable.shared.l1.faces.faceBlur",
            "pill.surface.lightTable.shared.l1.faces.faceMarkers",
            "pill.surface.lightTable.shared.l1.styles",
        ])
        // AF27 MOVE 2 — Remove + Focus grouped UNDER the new Edit branch; neither is a top-level L1 node.
        XCTAssertFalse(ids.contains("pill.surface.lightTable.shared.l1.depthOfField"))
        XCTAssertFalse(ids.contains("pill.surface.lightTable.shared.l1.remove"))
        let edit = chrome.nodes.first { $0.id == "pill.surface.lightTable.shared.l1.edit" }
        XCTAssertEqual(edit?.children.map(\.id), [
            "pill.surface.lightTable.shared.l1.remove",
            "pill.surface.lightTable.shared.l1.depthOfField",
        ])
    }

    /// AF27 MOVE 2 — Remove + Focus consolidate under a new "Edit" branch (pencil glyph). The Edit L1 chip keeps
    /// a COMPOSITE active-edit cue, and both child branches keep their own ids (incl. `.remove.eraseBrush`) plus
    /// their teardown `onBranchClose` — the shared pill fires those on drill-back / ancestor-close (option b).
    func test_lightTable_editBranchGroupsRemoveAndFocus_withCompositeCue() {
        var dof = false
        var removeArmed = false
        var applied = false
        let chrome = PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false }, toggleManualObscure: {},
            markersOn: { true }, toggleMarkers: {},
            stylesSelected: { .mosaic(.square) },
            appDefaultStyle: { .mosaic(.square) },
            applyStyle: { _ in },
            dofOn: { dof }, applyFocus: {},
            dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { removeArmed }, armRemovePerson: {}, disarmRemovePerson: {},
            removeBrushOn: { false }, toggleRemoveBrush: {},
            hasAppliedRemovals: { applied },
            undoAvailable: { false }, undoDepth: { 0 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {},
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))
        let edit = chrome.nodes.first { $0.id == "pill.surface.lightTable.shared.l1.edit" }
        XCTAssertEqual(edit?.kind, .branch)
        XCTAssertEqual(edit?.label, "Edit")
        // Pencil glyph, specified inline (there is no ToggleSpec.pencil).
        if case .sfSymbol(let on, let off) = edit?.glyph {
            XCTAssertEqual(on, "pencil")
            XCTAssertNil(off)
        } else {
            XCTFail("Edit branch should use the pencil SF Symbol, got \(String(describing: edit?.glyph))")
        }
        // Children are Remove then Focus, each still a branch with its own (un-reprefixed) id.
        XCTAssertEqual(edit?.children.map(\.id), [
            "pill.surface.lightTable.shared.l1.remove",
            "pill.surface.lightTable.shared.l1.depthOfField",
        ])
        let remove = edit?.children.first { $0.id == "pill.surface.lightTable.shared.l1.remove" }
        let focus = edit?.children.first { $0.id == "pill.surface.lightTable.shared.l1.depthOfField" }
        XCTAssertEqual(remove?.kind, .branch)
        XCTAssertEqual(focus?.kind, .branch)
        // Both keep their teardown side-effect (the shared pill fires these on drill-back / ancestor-close so a
        // Focus / Remove plate brush cannot survive leaving the Edit group).
        XCTAssertNotNil(remove?.onBranchClose, "Remove must keep its brush teardown when nested under Edit")
        XCTAssertNotNil(focus?.onBranchClose, "Focus must keep its refinement teardown when nested under Edit")
        // The `.remove.eraseBrush` id fragment is preserved (the keep-menu-open policy keys off it).
        XCTAssertNotNil(
            PillComposition.find(id: "pill.surface.lightTable.shared.l1.remove.eraseBrush", in: chrome.nodes),
            "Nesting under Edit must not rename the eraseBrush child")
        // Composite Edit L1 cue: off by default; on when Focus is applied OR Remove is armed OR a removal exists.
        XCTAssertFalse(edit?.isOn() ?? true)
        dof = true
        XCTAssertTrue(edit?.isOn() ?? false, "Edit is lit while a Focus is applied")
        dof = false; removeArmed = true
        XCTAssertTrue(edit?.isOn() ?? false, "Edit is lit while Remove is armed")
        removeArmed = false; applied = true
        XCTAssertTrue(edit?.isOn() ?? false, "Edit stays lit once a removal has been applied")
    }

    func test_miscKeepsSettingsButMovesMyClickToDirectL1_onEverySurface() {
        var settingsTaps = 0
        let nav = PillChromeBuilders.NavInputs(onSettings: { settingsTaps += 1 })

        var mode = CaptureMode.photo
        let format = CaptureFormatSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let vf = PillChromeBuilders.viewfinder(
            captureMode: mode, formatSettings: format,
            micEnabled: { true }, onMicToggle: {}, onSelectMode: { mode = $0 }, nav: nav)
        let vfMisc = vf.nodes.first { $0.id.hasSuffix(".misc") }
        let vfChildIDs = vfMisc?.children.map(\.id) ?? []
        XCTAssertTrue(vfChildIDs.contains("pill.surface.viewfinder.l1.misc.settings"))
        XCTAssertFalse(vfChildIDs.contains { $0.hasSuffix(".myClick") })
        XCTAssertEqual(vfMisc?.children.first?.id, "pill.surface.viewfinder.l1.misc.settings")
        XCTAssertFalse(vf.nodes.map(\.id).contains { $0.hasSuffix(".myClick") })

        let lt = PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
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
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {},
            nav: nav
        ))
        let ltMiscKids = lt.nodes.first { $0.id.hasSuffix(".misc") }?.children.map(\.id) ?? []
        XCTAssertTrue(ltMiscKids.contains("pill.surface.lightTable.shared.l1.misc.settings"))
        XCTAssertTrue(ltMiscKids.contains("pill.surface.lightTable.shared.l1.misc.provenance"))
        XCTAssertFalse(ltMiscKids.contains { $0.hasSuffix(".myClick") })

        let stream = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { "Both" },
            setDirection: { _ in }, currentDirection: { "both" },
            directionCount: { _ in 0 },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, heartCount: { 0 }, setHeart: { _ in },
            showHiddenOn: { false }, showHiddenCount: { 0 }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { [] }, clickCount: { _ in 0 },
            toggleClick: { _ in },
            selectionCount: { 0 },
            canDownload: { false }, onDownload: {},
            canRetract: { false }, onRetract: {},
            nav: nav
        ))
        let streamMiscKids = stream.nodes.first { $0.id.hasSuffix(".misc") }?.children.map(\.id) ?? []
        XCTAssertTrue(streamMiscKids.contains("pill.surface.stream.l1.misc.settings"))
        XCTAssertFalse(streamMiscKids.contains { $0.hasSuffix(".myClick") })

        vfMisc?.children.first { $0.id.hasSuffix(".settings") }?.activate()
        XCTAssertEqual(settingsTaps, 1)
    }

    func test_loupeWithUndo_reflowsAndFitsSupportedPortraitWidths() {
        let chrome = PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false }, toggleManualObscure: {},
            markersOn: { true }, toggleMarkers: {},
            stylesSelected: { .mosaic(.square) }, appDefaultStyle: { .mosaic(.square) }, applyStyle: { _ in },
            dofOn: { false }, applyFocus: {}, dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { false }, armRemovePerson: {}, disarmRemovePerson: {}, removeBrushOn: { false }, toggleRemoveBrush: {},
            undoAvailable: { true }, undoDepth: { 2 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {}, shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))
        let toolIDs = PillComposition.composeL1(
            chrome: chrome,
            env: PillComposeEnv(surface: .loupeAtFit, context: "loupeAtFit", undoStackNonEmpty: true)
        ).map(\.id)
        // AF27 — Misc · Faces · Edit · Undo (was six: Misc · Faces · Styles · DoF · Remove · Undo).
        XCTAssertEqual(toolIDs, [
            "pill.surface.lightTable.shared.l1.misc",
            "pill.surface.lightTable.shared.l1.faces",
            "pill.surface.lightTable.shared.l1.edit",
            "pill.surface.lightTable.shared.l1.undo",
        ])
        let loupeNavigationWidth = PillChromeL1Layout.navigationWidth(
            showsOutHandle: true,
            showsDepthBreadcrumb: true
        )

        for width in [375.0, 390.0, 402.0] {
            let layout = PillChromeL1Layout.resolve(
                toolIDs: toolIDs,
                availableWidth: width,
                navigationWidth: loupeNavigationWidth,
                showsHub: true,
                showsCollapse: true
            )
            XCTAssertTrue(layout.fitsAvailableWidth, "Expected \(width)pt portrait width to fit")
            XCTAssertLessThanOrEqual(layout.totalWidth, width - 8)
            // AF27 — consolidating six L1 tools to four (Misc · Faces · Edit · Undo) now fits every supported
            // portrait width in a SINGLE row without clipping (the six-tool row previously had to reflow).
            XCTAssertEqual(layout.rowCount, 1, "Four consolidated tools fit one row at \(width)pt")
            XCTAssertEqual(layout.anchors.suffix(2), [.myClicksHub, .collapse])
        }
    }

    func test_hubIsDirectL1AnchorImmediatelyBeforeCollapse_andRoutesActivation() {
        var hubTaps = 0
        let controls = PillSystemControls(
            clicksCount: 3,
            clicksIsEmpty: false,
            isOffline: false,
            owedCount: 2,
            owedIsStale: false,
            myClickAccessibilityLabel: "My Clicks, 3 contributing, 2 waiting",
            onMyClick: { hubTaps += 1 },
            onSettings: {}
        )
        let layout = PillChromeL1Layout.resolve(
            toolIDs: ["misc", "captureMode"],
            availableWidth: 375,
            navigationWidth: 0,
            showsHub: true,
            showsCollapse: true
        )

        XCTAssertEqual(layout.anchors, [.myClicksHub, .collapse])
        PillChromeL1Routing.openMyClicks(using: controls)
        XCTAssertEqual(hubTaps, 1)
    }

    func test_sharedGlassHelper_selectsOpaqueReadableFallbackForEveryCallerRole() {
        let expected: [FloatingToolsGlassSurface: FloatingToolsGlassRole] = [
            .expandedToolbar: .panel,
            .toolsCapsule: .panel,
            .collapseChevron: .compactControl,
            .ringBean: .compactControl,
        ]
        XCTAssertEqual(Set(FloatingToolsGlassSurface.allCases), Set(expected.keys))

        for surface in FloatingToolsGlassSurface.allCases {
            XCTAssertEqual(FloatingToolsGlassWiring.role(for: surface), expected[surface])
            let normal = FloatingToolsGlassAppearance.resolve(surface: surface, reduceTransparency: false)
            let reduced = FloatingToolsGlassAppearance.resolve(surface: surface, reduceTransparency: true)
            XCTAssertEqual(normal.style, .frosted, "\(surface) must use the shared material recipe")
            XCTAssertEqual(reduced.style, .opaque, "\(surface) must honor Reduce Transparency")
            XCTAssertTrue(reduced.hasOpaqueBase)
            XCTAssertGreaterThan(reduced.strokeOpacity, normal.strokeOpacity)
            XCTAssertGreaterThan(reduced.shadowRadius, 0)
        }
    }

    /// Host/integration seam: mounts the real production views that own glass call sites
    /// (`FloatingToolPill` collapsed + expanded, `PeanutHandle`) with a recording applicator.
    /// Removing `.floatingToolsGlassChrome` at those sites leaves this test red.
    @MainActor
    func test_productionGlassCallSites_applySharedChromeThroughInjectableApplicator() {
        final class Recorder: @unchecked Sendable {
            private(set) var surfaces: Set<FloatingToolsGlassSurface> = []
            func record(_ surface: FloatingToolsGlassSurface) { surfaces.insert(surface) }
        }
        let recorder = Recorder()
        let applicator = FloatingToolsGlassChromeApplicator.recording(recorder.record)

        // Collapsed Tools capsule → `.toolsCapsule`
        layoutGlassHost(
            makeChromePill(collapsed: true)
                .environment(\.floatingToolsGlassChromeApplicator, applicator)
        )
        // Expanded chrome bar → `.expandedToolbar` + `.collapseChevron`
        layoutGlassHost(
            makeChromePill(collapsed: false)
                .environment(\.floatingToolsGlassChromeApplicator, applicator)
        )
        // Ring bean handle → `.ringBean`
        layoutGlassHost(
            PeanutHandle(
                edge: .trailing,
                destination: .lightTable,
                count: 0,
                label: "Light Table",
                identifier: "test.glass.peanut",
                onTap: {}
            )
            .environment(\.floatingToolsGlassChromeApplicator, applicator)
        )

        XCTAssertEqual(
            recorder.surfaces,
            Set(FloatingToolsGlassSurface.allCases),
            "Production glass call sites must each apply shared chrome via the injectable applicator. Missing: \(Set(FloatingToolsGlassSurface.allCases).subtracting(recorder.surfaces))"
        )
    }

    func test_collapseGroup_mapsSurfacesToThreeFamilies() {
        XCTAssertEqual(PillSurface.viewfinder.collapseGroup, .viewfinder)
        XCTAssertEqual(PillSurface.table.collapseGroup, .lightTable)
        XCTAssertEqual(PillSurface.loupeAtFit.collapseGroup, .lightTable)
        XCTAssertEqual(PillSurface.loupeZoomed.collapseGroup, .lightTable)
        XCTAssertEqual(PillSurface.stream.collapseGroup, .stream)
    }

    func test_miscIsFarLeft_onEverySurface() {
        var mode = CaptureMode.photo
        let format = CaptureFormatSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let vf = PillChromeBuilders.viewfinder(
            captureMode: mode, formatSettings: format,
            micEnabled: { true }, onMicToggle: {}, onSelectMode: { mode = $0 })
        XCTAssertEqual(vf.nodes.first?.id, "pill.surface.viewfinder.l1.misc")
        XCTAssertEqual(vf.nodes.map(\.id), [
            "pill.surface.viewfinder.l1.misc",
            "pill.surface.viewfinder.l1.format",
            "pill.surface.viewfinder.l1.selfTimer",
            "pill.surface.viewfinder.l1.captureMode",
        ])

        let stream = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { "Both" },
            setDirection: { _ in }, currentDirection: { "both" },
            directionCount: { _ in 0 },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, heartCount: { 0 }, setHeart: { _ in },
            showHiddenOn: { false }, showHiddenCount: { 0 }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { [("a", "Alpha", true), ("b", "Beta", false)] },
            clickCount: { _ in 0 },
            toggleClick: { _ in },
            selectionCount: { 0 },
            canDownload: { false }, onDownload: {},
            canRetract: { false }, onRetract: {}
        ))
        XCTAssertEqual(stream.nodes.first?.id, "pill.surface.stream.l1.misc")
    }

    func test_streamClicks_captionGrid_allChipSlot0() {
        var chips: [(id: String, name: String, on: Bool)] = [
            ("a", "Alpha", true), ("b", "Beta", true)
        ]
        let chrome = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { "Both" },
            setDirection: { _ in }, currentDirection: { "both" },
            directionCount: { _ in 0 },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, heartCount: { 0 }, setHeart: { _ in },
            showHiddenOn: { false }, showHiddenCount: { 0 }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { chips },
            clickCount: { _ in 0 },
            toggleClick: { id in
                if let i = chips.firstIndex(where: { $0.id == id }) {
                    chips[i].on.toggle()
                }
            },
            selectionCount: { 0 },
            canDownload: { false }, onDownload: {},
            canRetract: { false }, onRetract: {}
        ))
        // AF18 — Clicks is no longer a top-level L1 branch; it lives under Filters and drills open.
        XCTAssertFalse(chrome.nodes.contains { $0.id.hasSuffix(".clicks") },
                       "Clicks should not be a top-level L1 node any more")
        let filters = chrome.nodes.first { $0.id.hasSuffix(".filters") }
        let clicks = filters?.children.first { $0.id.hasSuffix(".clicks") }
        // AF40 — Clicks now drills to the shared caption-tile GRID (like Filter / Styles), not the chip cloud.
        XCTAssertEqual(clicks?.l2Chrome, .captionStatus)
        let children = clicks?.children ?? []
        XCTAssertEqual(children.first?.id, "pill.surface.stream.l1.clicks.all")
        XCTAssertEqual(children.first?.statusKind, .contrastOnly)
        XCTAssertTrue(children.first?.isOn() == true) // all on
        children.first?.activate() // deselect all
        XCTAssertTrue(chips.allSatisfy { !$0.on })
        children.first?.activate() // select all
        XCTAssertTrue(chips.allSatisfy(\.on))
        // AF18/AF40 — drilling Filters → Clicks resolves the caption-grid nodes (All + per-Click tiles).
        let env = PillComposeEnv(surface: .stream)
        let drilled = PillComposition.drilledChildren(
            chrome: chrome,
            openBranchID: "pill.surface.stream.l1.filters",
            drillPath: ["pill.surface.stream.l1.clicks"],
            env: env)
        XCTAssertEqual(drilled?.nodes.first?.id, "pill.surface.stream.l1.clicks.all")
        XCTAssertEqual(drilled?.canGoBack, true)
    }

    /// AF49 — every per-Click tile in the Clicks grid carries a count badge: how many Stream photos are
    /// attributed to that Click, so the split reads at a glance before toggling one off. Mirrors the sibling
    /// Heart / Hidden / Unseen chips' badges (and Direction's parameterised one); a 0 count hides the badge.
    func test_streamClicks_perClickTiles_carryPhotoCountBadges() {
        let chips: [(id: String, name: String, on: Bool)] = [
            ("a", "Alpha", true), ("b", "Beta", false), ("c", "Gamma", true)
        ]
        let chrome = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { "Both" },
            setDirection: { _ in }, currentDirection: { "both" },
            directionCount: { _ in 0 },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, heartCount: { 0 }, setHeart: { _ in },
            showHiddenOn: { false }, showHiddenCount: { 0 }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { chips },
            // Distinct per-Click counts so the badge assertions below are unambiguous; Gamma is empty.
            clickCount: { ["a": 46, "b": 14][$0] ?? 0 },
            toggleClick: { _ in },
            selectionCount: { 0 },
            canDownload: { false }, onDownload: {},
            canRetract: { false }, onRetract: {}
        ))
        let filters = chrome.nodes.first { $0.id.hasSuffix(".filters") }
        let clicks = filters?.children.first { $0.id.hasSuffix(".clicks") }
        let tiles = clicks?.children ?? []
        let alpha = tiles.first { $0.id == "pill.surface.stream.l1.clicks.a" }
        let beta = tiles.first { $0.id == "pill.surface.stream.l1.clicks.b" }
        let gamma = tiles.first { $0.id == "pill.surface.stream.l1.clicks.c" }
        XCTAssertEqual(alpha?.badge?(), 46, "a Click tile badges its own attributed photo count")
        XCTAssertEqual(beta?.badge?(), 14,
                       "a Click toggled OFF still badges what switching it back on would surface")
        XCTAssertEqual(gamma?.badge?(), 0, "an empty Click counts 0 — the renderer hides a 0 badge")
        // The All master tile is slot 0 and carries no count of its own (it is a select-all, not a filter).
        XCTAssertEqual(tiles.first?.id, "pill.surface.stream.l1.clicks.all")
        XCTAssertNil(tiles.first?.badge)
        // The badge must not disturb the tile's fill — that still tracks the Click's own on/off state alone
        // (a badge only ever constrains a BRANCH chip, and these tiles are toggles).
        XCTAssertEqual(alpha?.isOn(), true)
        XCTAssertEqual(beta?.isOn(), false)
    }

    /// AF6 — Direction is no longer a standalone L1 branch; it lives under Filters and drills to an L3
    /// In / Out / Both picker (Filters L1 → Direction L2 → options L3), reusing the nested-branch drill.
    func test_stream_directionDrillsUnderFilters_toThreeOptions() {
        var picked = "both"
        let chrome = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { picked.capitalized },
            setDirection: { picked = $0 }, currentDirection: { picked },
            // Distinct per-direction counts so the badge assertion below is unambiguous.
            directionCount: { ["both": 5, "inbound": 3, "outbound": 2][$0] ?? 0 },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, heartCount: { 0 }, setHeart: { _ in },
            showHiddenOn: { false }, showHiddenCount: { 0 }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { [] }, clickCount: { _ in 0 }, toggleClick: { _ in },
            selectionCount: { 0 },
            canDownload: { false }, onDownload: {},
            canRetract: { false }, onRetract: {}
        ))
        // No standalone Direction control at L1 any more.
        XCTAssertFalse(chrome.nodes.contains { $0.id == "pill.surface.stream.l1.direction" })
        XCTAssertFalse(chrome.nodes.contains { $0.id == "pill.surface.stream.l1.filters.direction" })
        // It sits under Filters as a drillable branch.
        let filters = chrome.nodes.first { $0.id.hasSuffix(".filters") }
        let dir = filters?.children.first { $0.id == "pill.surface.stream.l1.filters.direction" }
        XCTAssertEqual(dir?.kind, .branch)
        XCTAssertEqual(filters?.children.first?.id, "pill.surface.stream.l1.filters.direction",
                       "Direction should lead the Filters scope")
        // Drilling Filters → Direction yields the three options at L3.
        let env = PillComposeEnv(surface: .stream)
        let l3 = PillComposition.drilledChildren(
            chrome: chrome,
            openBranchID: "pill.surface.stream.l1.filters",
            drillPath: ["pill.surface.stream.l1.filters.direction"],
            env: env)
        XCTAssertEqual(l3?.nodes.map(\.label), ["Both", "In", "Out"])
        XCTAssertEqual(l3?.canGoBack, true)
        // AF6 — each option carries a count badge = how many photos that direction represents
        // (Both = whole feed, In = inbound, Out = outbound), in the same [Both, In, Out] order.
        XCTAssertEqual(l3?.nodes.compactMap { $0.badge?() }, [5, 3, 2],
                       "Direction options show their total/inbound/outbound counts as badges")
        // Picking an option drives setDirection (same operation as the old standalone control).
        l3?.nodes.first { $0.label == "Out" }?.activate()
        XCTAssertEqual(picked, "outbound")
    }

    func test_stylesUseEffectPreviews_notEllipsis() {
        let chrome = PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false }, toggleManualObscure: {},
            markersOn: { true }, toggleMarkers: {},
            stylesSelected: { .mosaic(.square) },
            appDefaultStyle: { .painterly(.watercolor) },
            applyStyle: { _ in },
            dofOn: { false }, applyFocus: {},
            dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { false }, armRemovePerson: {}, disarmRemovePerson: {},
            removeBrushOn: { false }, toggleRemoveBrush: {},
            undoAvailable: { false }, undoDepth: { 0 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {},
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))
        // AF27 — Styles now lives under Faces, not at L1.
        let faces = chrome.nodes.first { $0.id.hasSuffix(".faces") }
        let styles = faces?.children.first { $0.id.hasSuffix(".styles") }
        let mosaic = styles?.children.first { $0.label == "Mosaic" }
        let sticker = styles?.children.first { $0.label == "Sticker" }
        let appDefault = styles?.children.first { $0.label == "App default" }
        if case .effectSwatch(let s) = mosaic?.glyph {
            XCTAssertEqual(s, .mosaic(.square))
        } else {
            XCTFail("Mosaic family should use effectSwatch, got \(String(describing: mosaic?.glyph))")
        }
        if case .stickerGlyph(let g) = sticker?.glyph {
            XCTAssertEqual(g, .smiley)
        } else {
            XCTFail("Sticker family should use stickerGlyph")
        }
        if case .effectSwatch = appDefault?.glyph {
            // ok — factory default swatch
        } else {
            XCTFail("App default should use effectSwatch")
        }
        let square = mosaic?.children.first { $0.label == "Square" }
        if case .effectSwatch(let s) = square?.glyph {
            XCTAssertEqual(s, .mosaic(.square))
        } else {
            XCTFail("Mosaic variant should use effectSwatch")
        }
        let smiley = sticker?.children.first { $0.label == "Smiley" }
        if case .stickerGlyph(let g) = smiley?.glyph {
            XCTAssertEqual(g, .smiley)
        } else {
            XCTFail("Sticker leaf should use stickerGlyph")
        }
    }

    func test_undoVisibleOnlyWhenStackNonEmpty() {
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
            undoAvailable: { true }, undoDepth: { 2 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {},
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))
        let empty = PillComposeEnv(surface: .table, context: "strip", undoStackNonEmpty: false)
        let full = PillComposeEnv(surface: .table, context: "strip", undoStackNonEmpty: true)
        XCTAssertFalse(PillComposition.composeL1(chrome: chrome, env: empty)
            .contains { $0.id.contains(".undo") })
        XCTAssertTrue(PillComposition.composeL1(chrome: chrome, env: full)
            .contains { $0.id.contains(".undo") })
    }

    func test_drillInPlace_andBack() {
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
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))
        let env = PillComposeEnv(surface: .table, context: "strip")
        // AF27 — the real drill path is Faces (L1) -> Styles (L2) -> family (L3) -> variant (L4).
        let facesID = "pill.surface.lightTable.shared.l1.faces"
        let stylesID = "pill.surface.lightTable.shared.l1.styles"
        let mosaicID = "pill.surface.lightTable.shared.l1.styles.mosaic"

        // Faces L2 = Blur · Markers · Styles.
        let facesL2 = PillComposition.drilledChildren(
            chrome: chrome, openBranchID: facesID, drillPath: [], env: env)
        XCTAssertEqual(facesL2?.nodes.map(\.label), ["Face blur", "Face markers", "Styles"])
        XCTAssertEqual(facesL2?.canGoBack, false)

        // Drill Faces -> Styles: the three families + App default (family grouping KEPT, not flattened).
        let families = PillComposition.drilledChildren(
            chrome: chrome, openBranchID: facesID, drillPath: [stylesID], env: env)
        XCTAssertEqual(families?.nodes.map(\.label), ["Mosaic", "Painterly", "Sticker", "App default"])
        XCTAssertEqual(families?.canGoBack, true)

        // Drill Faces -> Styles -> Mosaic: variants are reachable one level deeper (drillPath depth 2).
        let variants = PillComposition.drilledChildren(
            chrome: chrome, openBranchID: facesID, drillPath: [stylesID, mosaicID], env: env)
        XCTAssertEqual(variants?.nodes.map(\.label), ["Square", "Hex", "Crystal"])
        XCTAssertEqual(variants?.canGoBack, true)

        // Back out one level: depth 2 -> depth 1 (families), then depth 1 -> depth 0.
        let backToFamilies = PillComposition.drillBack([stylesID, mosaicID])
        XCTAssertEqual(backToFamilies, [stylesID])
        XCTAssertEqual(PillComposition.drillBack(backToFamilies), [])
    }

    /// AF25 — Download is ALWAYS rendered under the Select menu (no selection-visibility gate); its ENABLED
    /// state tracks `canDownload`, so it shows dim + disabled with an empty selection and enables once a pick
    /// exists. Retract is likewise always present. (Supersedes the old visibility-gated behaviour.)
    func test_stream_singleDownload_alwaysShown_disabledWhenEmpty() {
        var canDL = false
        let chrome = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" },
            directionWord: { "Both" },
            setDirection: { _ in },
            currentDirection: { "both" },
            directionCount: { _ in 0 },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, heartCount: { 0 }, setHeart: { _ in },
            showHiddenOn: { false }, showHiddenCount: { 0 }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { [] }, clickCount: { _ in 0 },
            toggleClick: { _ in },
            selectionCount: { canDL ? 2 : 0 },
            canDownload: { canDL }, onDownload: {},
            canRetract: { false }, onRetract: {}
        ))
        // AF2 — Download / Retract live under the Select menu, not Misc.
        let selectOpen = "pill.surface.stream.l1.select"
        let none = PillComposeEnv(surface: .stream, selectionCount: 0)
        // Present with an EMPTY selection (no visibility gate any more), alongside Retract.
        let l2 = PillComposition.l2Children(chrome: chrome, openBranchID: selectOpen, env: none)?
            .map(\.id) ?? []
        XCTAssertTrue(l2.contains { $0.contains("download") }, "Download is always shown under Select")
        XCTAssertTrue(l2.contains { $0.contains("retract") })
        // ENABLED state tracks canDownload: disabled when nothing is selected, enabled once a pick exists.
        let download = PillComposition.l2Children(chrome: chrome, openBranchID: selectOpen, env: none)?
            .first { $0.id.contains("download") }
        canDL = false
        XCTAssertFalse(download?.isEnabled() ?? true, "Download disabled when nothing is selected")
        canDL = true
        XCTAssertTrue(download?.isEnabled() ?? false, "Download enables once a selection exists")
    }

    /// AF2 — Select is a menu (branch), not a direct toggle. It holds the actual on/off toggle plus every
    /// selection-sensitive action (Download + Retract); none of those live under Misc any more.
    func test_stream_selectIsMenu_holdingToggleAndSelectionActions() {
        var selectOn = false
        let chrome = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { "Both" },
            setDirection: { _ in }, currentDirection: { "both" },
            directionCount: { _ in 0 },
            selectOn: { selectOn }, setSelect: { selectOn = $0 },
            heartOn: { false }, heartCount: { 0 }, setHeart: { _ in },
            showHiddenOn: { false }, showHiddenCount: { 0 }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { [] }, clickCount: { _ in 0 }, toggleClick: { _ in },
            selectionCount: { 0 },
            canDownload: { true }, onDownload: {},
            canRetract: { true }, onRetract: {}
        ))
        // Select is a branch (an L2 menu opener), not a top-level toggle.
        let select = chrome.nodes.first { $0.id == "pill.surface.stream.l1.select" }
        XCTAssertEqual(select?.kind, .branch)
        // Its L1 fill still tracks select mode (the retired toggle's on-state cue is preserved).
        XCTAssertFalse(select?.isOn() ?? true)
        // The ACTUAL on/off toggle lives inside as a child and flips select mode.
        let toggle = select?.children.first { $0.id == "pill.surface.stream.l1.select.toggle" }
        XCTAssertEqual(toggle?.kind, .toggle)
        toggle?.activate()
        XCTAssertTrue(selectOn)
        XCTAssertTrue(select?.isOn() ?? false)
        // Every selection-sensitive action lives under Select.
        let childIDs = select?.children.map(\.id) ?? []
        XCTAssertTrue(childIDs.contains("pill.surface.stream.l1.select.download"))
        XCTAssertTrue(childIDs.contains("pill.surface.stream.l1.select.retract"))
        // …and none remain under Misc (Settings-only now).
        let misc = chrome.nodes.first { $0.id.hasSuffix(".misc") }
        let miscIDs = misc?.children.map(\.id) ?? []
        XCTAssertFalse(miscIDs.contains { $0.contains("download") })
        XCTAssertFalse(miscIDs.contains { $0.contains("retract") })
    }

    func test_captureModeSelection_collapses() {
        let a = CaptureModeSelection.resolveTap(current: .photo, tapped: .video)
        XCTAssertEqual(a.mode, .video)
        XCTAssertFalse(a.keepExpanded)
        let b = CaptureModeSelection.resolveTap(current: .live, tapped: .live)
        XCTAssertEqual(b.mode, .live)
        XCTAssertFalse(b.keepExpanded)
    }

    // MARK: - Glass chrome host helpers (X18/X19)

    @MainActor
    private func makeChromePill(collapsed: Bool) -> FloatingToolPill {
        var mode = CaptureMode.photo
        let format = CaptureFormatSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let chrome = PillChromeBuilders.viewfinder(
            captureMode: mode,
            formatSettings: format,
            micEnabled: { true },
            onMicToggle: {},
            onSelectMode: { mode = $0 }
        )
        return FloatingToolPill(
            surface: .viewfinder,
            tools: [],
            safeFrame: CGRect(x: 0, y: 0, width: 390, height: 844),
            coordinateSpaceName: "pill.glass.host",
            restFor: { _, _ in PillRest(anchorUnit: CGPoint(x: 0.5, y: 0.82), edge: .top) },
            onRestChanged: { _, _, _ in },
            systemControls: PillSystemControls(
                clicksCount: 0,
                clicksIsEmpty: true,
                isOffline: false,
                owedCount: 0,
                owedIsStale: false,
                myClickAccessibilityLabel: "My Clicks",
                onMyClick: {},
                onSettings: {}
            ),
            collapsedFor: { _ in collapsed },
            onCollapsedChanged: { _, _ in },
            chrome: chrome,
            composeEnv: PillComposeEnv(surface: .viewfinder, mode: "photo")
        )
    }

    @MainActor
    private func layoutGlassHost<V: View>(_ root: V) {
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        // Keep the window alive through body evaluation of glass modifiers.
        XCTAssertNotNil(window.rootViewController)
        _ = window
    }
}
