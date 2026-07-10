import XCTest
@testable import MyClick

/// Pure composition helpers for the redesigned Floating Tool Pill (model v11+).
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

    func test_viewfinderCompose_micOnL1OnlyWhenPromoted() {
        var mode = CaptureMode.photo
        let chrome = PillChromeBuilders.viewfinder(
            captureMode: mode,
            micEnabled: { true },
            onMicToggle: {},
            onSelectMode: { mode = $0 }
        )
        let photoEnv = PillComposeEnv(surface: .viewfinder, mode: "photo")
        let photoL1 = PillComposition.composeL1(chrome: chrome, env: photoEnv).map(\.id)
        XCTAssertTrue(photoL1.contains("pill.surface.viewfinder.l1.captureMode"))
        XCTAssertTrue(photoL1.contains("pill.surface.viewfinder.l1.misc"))
        XCTAssertFalse(photoL1.contains("pill.surface.viewfinder.l1.misc.mic"))

        let videoEnv = PillComposeEnv(surface: .viewfinder, mode: "video")
        let videoL1 = PillComposition.composeL1(chrome: chrome, env: videoEnv).map(\.id)
        XCTAssertTrue(videoL1.contains("pill.surface.viewfinder.l1.misc.mic"))
    }

    func test_lightTable_miscDoesNotDuplicateFacesOrStyles() {
        let chrome = PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false }, toggleManualObscure: {},
            markersOn: { true }, toggleMarkers: {},
            stylesSelected: { .mosaic(.square) },
            appDefaultStyle: { .mosaic(.square) },
            applyStyle: { _ in },
            dofOn: { false }, toggleDoF: {},
            dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { false }, toggleRemove: {},
            removeBrushOn: { false }, toggleRemoveBrush: {},
            undoAvailable: { false }, undoDepth: { 0 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {},
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))
        XCTAssertTrue(PillComposition.miscDuplicatesL1(chrome: chrome).isEmpty)
        let ids = chrome.nodes.map(\.id)
        // Misc is slot 0 (far left); myClick + Settings live under Misc (not L1 durable).
        XCTAssertEqual(ids.first, "pill.surface.lightTable.shared.l1.misc")
        XCTAssertTrue(ids.contains("pill.surface.lightTable.shared.l1.faces"))
        XCTAssertTrue(ids.contains("pill.surface.lightTable.shared.l1.styles"))
        XCTAssertTrue(ids.contains("pill.surface.lightTable.shared.l1.depthOfField"))
        XCTAssertTrue(ids.contains("pill.surface.lightTable.shared.l1.remove"))
    }

    func test_miscContainsMyClickAndSettings_onEverySurface() {
        var myClickTaps = 0
        var settingsTaps = 0
        let nav = PillChromeBuilders.NavInputs(
            isOffline: { false },
            owedCount: { 2 },
            onMyClick: { myClickTaps += 1 },
            onSettings: { settingsTaps += 1 }
        )

        var mode = CaptureMode.photo
        let vf = PillChromeBuilders.viewfinder(
            captureMode: mode, micEnabled: { true }, onMicToggle: {}, onSelectMode: { mode = $0 }, nav: nav)
        let vfMisc = vf.nodes.first { $0.id.hasSuffix(".misc") }
        let vfChildIDs = vfMisc?.children.map(\.id) ?? []
        XCTAssertTrue(vfChildIDs.contains("pill.surface.viewfinder.l1.misc.myClick"))
        XCTAssertTrue(vfChildIDs.contains("pill.surface.viewfinder.l1.misc.settings"))
        XCTAssertEqual(vfMisc?.children.first?.kind, .navigate)

        let lt = PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false }, toggleManualObscure: {},
            markersOn: { true }, toggleMarkers: {},
            stylesSelected: { .mosaic(.square) },
            appDefaultStyle: { .mosaic(.square) },
            applyStyle: { _ in },
            dofOn: { false }, toggleDoF: {},
            dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { false }, toggleRemove: {},
            removeBrushOn: { false }, toggleRemoveBrush: {},
            undoAvailable: { false }, undoDepth: { 0 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {},
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {},
            nav: nav
        ))
        let ltMiscKids = lt.nodes.first { $0.id.hasSuffix(".misc") }?.children.map(\.id) ?? []
        XCTAssertTrue(ltMiscKids.contains("pill.surface.lightTable.shared.l1.misc.myClick"))
        XCTAssertTrue(ltMiscKids.contains("pill.surface.lightTable.shared.l1.misc.settings"))

        let stream = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { "Both" },
            setDirection: { _ in }, currentDirection: { "both" },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, setHeart: { _ in },
            showHiddenOn: { false }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { [] },
            toggleClick: { _ in },
            selectionCount: { 0 },
            canDownload: { false }, onDownload: {},
            canRetract: { false }, onRetract: {},
            nav: nav
        ))
        let streamMiscKids = stream.nodes.first { $0.id.hasSuffix(".misc") }?.children.map(\.id) ?? []
        XCTAssertTrue(streamMiscKids.contains("pill.surface.stream.l1.misc.myClick"))
        XCTAssertTrue(streamMiscKids.contains("pill.surface.stream.l1.misc.settings"))

        vfMisc?.children.first { $0.id.hasSuffix(".myClick") }?.activate()
        vfMisc?.children.first { $0.id.hasSuffix(".settings") }?.activate()
        XCTAssertEqual(myClickTaps, 1)
        XCTAssertEqual(settingsTaps, 1)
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
        let vf = PillChromeBuilders.viewfinder(
            captureMode: mode, micEnabled: { true }, onMicToggle: {}, onSelectMode: { mode = $0 })
        XCTAssertEqual(vf.nodes.first?.id, "pill.surface.viewfinder.l1.misc")

        let stream = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { "Both" },
            setDirection: { _ in }, currentDirection: { "both" },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, setHeart: { _ in },
            showHiddenOn: { false }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { [("a", "Alpha", true), ("b", "Beta", false)] },
            toggleClick: { _ in },
            selectionCount: { 0 },
            canDownload: { false }, onDownload: {},
            canRetract: { false }, onRetract: {}
        ))
        XCTAssertEqual(stream.nodes.first?.id, "pill.surface.stream.l1.misc")
    }

    func test_streamClicks_multiSelectCloud_allChipSlot0() {
        var chips: [(id: String, name: String, on: Bool)] = [
            ("a", "Alpha", true), ("b", "Beta", true)
        ]
        let chrome = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" }, directionWord: { "Both" },
            setDirection: { _ in }, currentDirection: { "both" },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, setHeart: { _ in },
            showHiddenOn: { false }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { chips },
            toggleClick: { id in
                if let i = chips.firstIndex(where: { $0.id == id }) {
                    chips[i].on.toggle()
                }
            },
            selectionCount: { 0 },
            canDownload: { false }, onDownload: {},
            canRetract: { false }, onRetract: {}
        ))
        let clicks = chrome.nodes.first { $0.id.hasSuffix(".clicks") }
        XCTAssertEqual(clicks?.l2Chrome, .multiSelectCloud)
        let children = clicks?.children ?? []
        XCTAssertEqual(children.first?.id, "pill.surface.stream.l1.clicks.all")
        XCTAssertEqual(children.first?.statusKind, .contrastOnly)
        XCTAssertTrue(children.first?.isOn() == true) // all on
        children.first?.activate() // deselect all
        XCTAssertTrue(chips.allSatisfy { !$0.on })
        children.first?.activate() // select all
        XCTAssertTrue(chips.allSatisfy(\.on))
    }

    func test_stylesUseEffectPreviews_notEllipsis() {
        let chrome = PillChromeBuilders.lightTable(PillChromeBuilders.LightTableInputs(
            manualObscureOn: { false }, toggleManualObscure: {},
            markersOn: { true }, toggleMarkers: {},
            stylesSelected: { .mosaic(.square) },
            appDefaultStyle: { .painterly(.watercolor) },
            applyStyle: { _ in },
            dofOn: { false }, toggleDoF: {},
            dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { false }, toggleRemove: {},
            removeBrushOn: { false }, toggleRemoveBrush: {},
            undoAvailable: { false }, undoDepth: { 0 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {},
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))
        let styles = chrome.nodes.first { $0.id.hasSuffix(".styles") }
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
            dofOn: { false }, toggleDoF: {},
            dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { false }, toggleRemove: {},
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
            dofOn: { false }, toggleDoF: {},
            dofBrushOn: { false }, toggleDoFBrush: {},
            removeOn: { false }, toggleRemove: {},
            removeBrushOn: { false }, toggleRemoveBrush: {},
            undoAvailable: { false }, undoDepth: { 0 }, onUndo: {},
            micEnabled: { true }, onMicToggle: {},
            shredEnabled: { true }, shredCount: { 1 }, onShred: {},
            onImport: {}
        ))
        let env = PillComposeEnv(surface: .table, context: "strip")
        let stylesID = "pill.surface.lightTable.shared.l1.styles"
        let mosaicID = "pill.surface.lightTable.shared.l1.styles.mosaic"
        let top = PillComposition.drilledChildren(
            chrome: chrome, openBranchID: stylesID, drillPath: [], env: env)
        XCTAssertEqual(top?.nodes.map(\.label), ["Mosaic", "Painterly", "Sticker", "App default"])
        XCTAssertEqual(top?.canGoBack, false)

        let drilled = PillComposition.drilledChildren(
            chrome: chrome, openBranchID: stylesID, drillPath: [mosaicID], env: env)
        XCTAssertEqual(drilled?.nodes.map(\.label), ["Square", "Hex", "Crystal"])
        XCTAssertEqual(drilled?.canGoBack, true)

        let path = PillComposition.drill(path: [], into: mosaicID, kind: .branch)
        XCTAssertEqual(PillComposition.drillBack(path), [])
    }

    func test_stream_singleDownload_gatedBySelection() {
        let chrome = PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { "arrow.up.arrow.down" },
            directionWord: { "Both" },
            setDirection: { _ in },
            currentDirection: { "both" },
            selectOn: { false }, setSelect: { _ in },
            heartOn: { false }, setHeart: { _ in },
            showHiddenOn: { false }, setShowHidden: { _ in },
            unseenOn: { false }, unseenCount: { 0 }, setUnseen: { _ in },
            clickChips: { [] },
            toggleClick: { _ in },
            selectionCount: { 0 },
            canDownload: { false }, onDownload: {},
            canRetract: { false }, onRetract: {}
        ))
        let none = PillComposeEnv(surface: .stream, selectionCount: 0)
        let some = PillComposeEnv(surface: .stream, selectionCount: 2)
        let miscOpen = "pill.surface.stream.l1.misc"
        let noneL2 = PillComposition.l2Children(chrome: chrome, openBranchID: miscOpen, env: none)?
            .map(\.id) ?? []
        let someL2 = PillComposition.l2Children(chrome: chrome, openBranchID: miscOpen, env: some)?
            .map(\.id) ?? []
        XCTAssertFalse(noneL2.contains { $0.contains("download") })
        XCTAssertTrue(someL2.contains { $0.contains("download") })
        XCTAssertTrue(someL2.contains { $0.contains("retract") })
    }

    func test_captureModeSelection_collapses() {
        let a = CaptureModeSelection.resolveTap(current: .photo, tapped: .video)
        XCTAssertEqual(a.mode, .video)
        XCTAssertFalse(a.keepExpanded)
        let b = CaptureModeSelection.resolveTap(current: .live, tapped: .live)
        XCTAssertEqual(b.mode, .live)
        XCTAssertFalse(b.keepExpanded)
    }
}
