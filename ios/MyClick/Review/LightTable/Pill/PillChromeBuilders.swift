// MyClick/Review/LightTable/Pill/PillChromeBuilders.swift
//
// Host-facing builders that mirror floating-toolbar-model.json trees into `PillChrome`.
// Closures capture live session / settings truth — the pill stays stateless about behaviour.

import Foundation

enum PillChromeBuilders {

    // MARK: - Viewfinder (#67 Capture mode · #8 Misc · #9 Mic promote)

    static func viewfinder(
        captureMode: CaptureMode,
        isRecording: Bool = false,
        micEnabled: @escaping () -> Bool,
        onMicToggle: @escaping () -> Void,
        onSelectMode: @escaping (CaptureMode) -> Void
    ) -> PillChrome {
        let captureChildren: [PillNode] = CaptureMode.allCases.map { mode in
            PillNode(
                id: "pill.surface.viewfinder.l1.captureMode.\(mode.rawValue)",
                kind: .action,
                label: mode.shortLabel,
                glyph: .shutter(mode),
                statusKind: .action,
                requiresConfirm: false,
                isOn: { captureMode == mode },
                activate: { onSelectMode(mode) }
            )
        }
        let mic = PillNode(
            id: "pill.surface.viewfinder.l1.misc.mic",
            kind: .toggle,
            label: "Microphone",
            glyph: .sfSymbol(on: ToggleSpec.mic.onGlyph, off: ToggleSpec.mic.offGlyph),
            statusKind: .onOff,
            placement: PillPlacement(
                parent: "pill.surface.viewfinder.l1.misc",
                promoteToL1When: [
                    PillEnvPredicate(surface: .viewfinder, mode: ["video", "live"])
                ]
            ),
            isOn: micEnabled,
            activate: onMicToggle
        )
        let misc = PillNode(
            id: "pill.surface.viewfinder.l1.misc",
            kind: .branch,
            label: "Misc",
            glyph: .unset,
            statusKind: .branch,
            statusExample: "Tap to open",
            children: [mic]
        )
        let capture = PillNode(
            id: "pill.surface.viewfinder.l1.captureMode",
            kind: .branch,
            label: "Capture mode",
            glyph: .shutter(captureMode),
            statusKind: .branch,
            statusExample: "Photo · Video · Live",
            children: captureChildren
        )
        _ = isRecording // reserved for L1 shutter recording cue via host env
        return PillChrome(nodes: [capture, misc])
    }

    // MARK: - Light Table shared L1

    struct LightTableInputs {
        var manualObscureOn: () -> Bool
        var toggleManualObscure: () -> Void
        var markersOn: () -> Bool
        var toggleMarkers: () -> Void
        var stylesSelected: () -> ObscureStyle
        var appDefaultStyle: () -> ObscureStyle
        var applyStyle: (ObscureStyle) -> Void
        var dofOn: () -> Bool
        var toggleDoF: () -> Void
        var dofBrushOn: () -> Bool
        var toggleDoFBrush: () -> Void
        var removeOn: () -> Bool
        var toggleRemove: () -> Void
        var removeBrushOn: () -> Bool
        var toggleRemoveBrush: () -> Void
        var undoAvailable: () -> Bool
        var undoDepth: () -> Int
        var onUndo: () -> Void
        var micEnabled: () -> Bool
        var onMicToggle: () -> Void
        var shredEnabled: () -> Bool
        var shredCount: () -> Int
        var onShred: () -> Void
        var onImport: () -> Void
    }

    static func lightTable(_ i: LightTableInputs) -> PillChrome {
        let faces = PillNode(
            id: "pill.surface.lightTable.shared.l1.faces",
            kind: .branch,
            label: "Faces",
            glyph: .custom(.faces),
            statusKind: .branch,
            statusExample: "Blur · Markers",
            children: [
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.faces.faceBlur",
                    kind: .toggle,
                    label: "Face blur",
                    glyph: .custom(.manualObscure),
                    statusKind: .onOff,
                    isOn: i.manualObscureOn,
                    activate: i.toggleManualObscure
                ),
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.faces.faceMarkers",
                    kind: .toggle,
                    label: "Face markers",
                    glyph: .custom(.faceMarkers),
                    statusKind: .onOff,
                    isOn: i.markersOn,
                    activate: i.toggleMarkers
                ),
            ]
        )

        let styles = styleBranch(i)

        let dof = PillNode(
            id: "pill.surface.lightTable.shared.l1.depthOfField",
            kind: .branch,
            label: "Depth of field",
            glyph: .sfSymbol(on: ToggleSpec.depthOfField.onGlyph, off: ToggleSpec.depthOfField.offGlyph),
            statusKind: .branch,
            statusExample: "Refine focus",
            children: [
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.depthOfField.refineFocus",
                    kind: .toggle,
                    label: "Refine focus",
                    glyph: .sfSymbol(on: "hand.draw.fill", off: "hand.draw"),
                    statusKind: .onOff,
                    isOn: i.dofBrushOn,
                    activate: i.toggleDoFBrush
                )
            ],
            isOn: i.dofOn,
            onBranchOpen: { if !i.dofOn() { i.toggleDoF() } },
            onBranchClose: { if i.dofOn() { i.toggleDoF() } }
        )

        let remove = PillNode(
            id: "pill.surface.lightTable.shared.l1.remove",
            kind: .branch,
            label: "Remove",
            glyph: .sfSymbol(on: ToggleSpec.remove.onGlyph, off: ToggleSpec.remove.offGlyph),
            statusKind: .branch,
            statusExample: "Erase brush",
            children: [
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.remove.eraseBrush",
                    kind: .toggle,
                    label: "Erase brush",
                    glyph: .sfSymbol(on: "hand.draw.fill", off: "hand.draw"),
                    statusKind: .onOff,
                    isOn: i.removeBrushOn,
                    activate: i.toggleRemoveBrush
                )
            ],
            isOn: i.removeOn,
            onBranchOpen: { if !i.removeOn() { i.toggleRemove() } },
            onBranchClose: { if i.removeOn() { i.toggleRemove() } }
        )

        let undo = PillNode(
            id: "pill.surface.lightTable.shared.l1.undo",
            kind: .action,
            label: "Undo",
            glyph: .sfSymbol(on: "arrow.uturn.backward", off: nil),
            statusKind: .action,
            badge: { i.undoDepth() },
            requiresConfirm: false,
            visibility: PillVisibility(
                default: .hidden,
                when: [PillEnvPredicate(undoStackNonEmpty: true)]
            ),
            isEnabled: i.undoAvailable,
            activate: i.onUndo
        )

        let misc = PillNode(
            id: "pill.surface.lightTable.shared.l1.misc",
            kind: .branch,
            label: "Misc",
            glyph: .unset,
            statusKind: .branch,
            statusExample: "Tap to open",
            children: [
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.misc.mic",
                    kind: .toggle,
                    label: "Microphone",
                    glyph: .sfSymbol(on: ToggleSpec.mic.onGlyph, off: ToggleSpec.mic.offGlyph),
                    statusKind: .onOff,
                    isOn: i.micEnabled,
                    activate: i.onMicToggle
                ),
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.misc.shred",
                    kind: .action,
                    label: "Shred all",
                    glyph: .custom(.shredAll),
                    statusKind: .action,
                    requiresConfirm: true,
                    isEnabled: i.shredEnabled,
                    activate: i.onShred
                ),
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.misc.import",
                    kind: .action,
                    label: "Import",
                    glyph: .sfSymbol(on: "tray.and.arrow.down", off: nil),
                    statusKind: .action,
                    requiresConfirm: false,
                    activate: i.onImport
                ),
            ]
        )

        return PillChrome(nodes: [faces, styles, dof, remove, undo, misc])
    }

    private static func styleBranch(_ i: LightTableInputs) -> PillNode {
        func leaf(_ style: ObscureStyle, id: String, label: String) -> PillNode {
            PillNode(
                id: id,
                kind: .action,
                label: label,
                glyph: .unset,
                statusKind: .action,
                statusExample: i.stylesSelected() == style ? "Selected" : "Tap",
                isOn: { i.stylesSelected() == style },
                activate: { i.applyStyle(style) }
            )
        }
        let mosaic = PillNode(
            id: "pill.surface.lightTable.shared.l1.styles.mosaic",
            kind: .branch,
            label: "Mosaic",
            glyph: .unset,
            statusKind: .branch,
            statusExample: "3 variants",
            children: [
                leaf(.mosaic(.square), id: "pill.surface.lightTable.shared.l1.styles.mosaic.square", label: "Square"),
                leaf(.mosaic(.hex), id: "pill.surface.lightTable.shared.l1.styles.mosaic.hex", label: "Hex"),
                leaf(.mosaic(.crystal), id: "pill.surface.lightTable.shared.l1.styles.mosaic.crystal", label: "Crystal"),
            ]
        )
        let painterly = PillNode(
            id: "pill.surface.lightTable.shared.l1.styles.painterly",
            kind: .branch,
            label: "Painterly",
            glyph: .unset,
            statusKind: .branch,
            statusExample: "Watercolor · Dots",
            children: [
                leaf(.painterly(.watercolor), id: "pill.surface.lightTable.shared.l1.styles.painterly.watercolor", label: "Watercolor"),
                leaf(.painterly(.dots), id: "pill.surface.lightTable.shared.l1.styles.painterly.dots", label: "Dots"),
            ]
        )
        let sticker = PillNode(
            id: "pill.surface.lightTable.shared.l1.styles.sticker",
            kind: .branch,
            label: "Sticker",
            glyph: .unset,
            statusKind: .branch,
            statusExample: "3 glyphs",
            children: [
                leaf(.sticker(.smiley), id: "pill.surface.lightTable.shared.l1.styles.sticker.smiley", label: "Smiley"),
                leaf(.sticker(.star), id: "pill.surface.lightTable.shared.l1.styles.sticker.star", label: "Star"),
                leaf(.sticker(.heart), id: "pill.surface.lightTable.shared.l1.styles.sticker.heart", label: "Heart"),
            ]
        )
        let appDefault = PillNode(
            id: "pill.surface.lightTable.shared.l1.styles.appDefault",
            kind: .action,
            label: "App default",
            glyph: .unset,
            statusKind: .action,
            isOn: { i.stylesSelected() == i.appDefaultStyle() },
            activate: { i.applyStyle(i.appDefaultStyle()) }
        )
        return PillNode(
            id: "pill.surface.lightTable.shared.l1.styles",
            kind: .branch,
            label: "Styles",
            glyph: .sfSymbol(on: ToggleSpec.styles.onGlyph, off: ToggleSpec.styles.offGlyph),
            statusKind: .branch,
            statusExample: "Mosaic · Painterly · Sticker",
            children: [mosaic, painterly, sticker, appDefault]
        )
    }

    // MARK: - Stream

    struct StreamInputs {
        var directionGlyph: () -> String
        var directionWord: () -> String
        var setDirection: (String) -> Void  // "both" | "in" | "out"
        var currentDirection: () -> String
        var selectOn: () -> Bool
        var setSelect: (Bool) -> Void
        var heartOn: () -> Bool
        var setHeart: (Bool) -> Void
        var showHiddenOn: () -> Bool
        var setShowHidden: (Bool) -> Void
        var unseenOn: () -> Bool
        var unseenCount: () -> Int
        var setUnseen: (Bool) -> Void
        var clickChips: () -> [(id: String, name: String, on: Bool)]
        var toggleClick: (String) -> Void
        var selectionCount: () -> Int
        var canDownload: () -> Bool
        var onDownload: () -> Void
        var canRetract: () -> Bool
        var onRetract: () -> Void
    }

    static func stream(_ i: StreamInputs) -> PillChrome {
        let direction = PillNode(
            id: "pill.surface.stream.l1.direction",
            kind: .branch,
            label: "Direction",
            glyph: .sfSymbol(on: i.directionGlyph(), off: nil),
            statusKind: .branch,
            statusExample: i.directionWord(),
            children: [
                dirChild("both", "Both", "arrow.up.arrow.down", i),
                dirChild("inbound", "In", "arrow.down", i),
                dirChild("outbound", "Out", "arrow.up", i),
            ]
        )
        let select = PillNode(
            id: "pill.surface.stream.l1.select",
            kind: .toggle,
            label: "Select",
            glyph: .sfSymbol(on: "checkmark.circle.fill", off: "checkmark.circle"),
            statusKind: .onOff,
            isOn: i.selectOn,
            activate: { i.setSelect(!i.selectOn()) }
        )
        let filters = PillNode(
            id: "pill.surface.stream.l1.filters",
            kind: .branch,
            label: "Filters",
            glyph: .sfSymbol(on: "line.3.horizontal.decrease.circle", off: nil),
            statusKind: .branch,
            statusExample: "Heart · Hidden · Unseen",
            children: [
                PillNode(
                    id: "pill.surface.stream.l1.filters.heart",
                    kind: .toggle,
                    label: "Heart",
                    glyph: .sfSymbol(on: "heart.fill", off: "heart"),
                    statusKind: .onOff,
                    isOn: i.heartOn,
                    activate: { i.setHeart(!i.heartOn()) }
                ),
                PillNode(
                    id: "pill.surface.stream.l1.filters.showHidden",
                    kind: .toggle,
                    label: "Show hidden",
                    glyph: .sfSymbol(on: "eye", off: "eye.slash"),
                    statusKind: .onOff,
                    isOn: i.showHiddenOn,
                    activate: { i.setShowHidden(!i.showHiddenOn()) }
                ),
                PillNode(
                    id: "pill.surface.stream.l1.filters.unseen",
                    kind: .toggle,
                    label: "Unseen",
                    glyph: .sfSymbol(on: "circle.dotted", off: "circle.dotted"),
                    statusKind: .onOff,
                    badge: { i.unseenCount() },
                    isOn: i.unseenOn,
                    activate: { i.setUnseen(!i.unseenOn()) }
                ),
            ]
        )
        let clickChildren = i.clickChips().map { chip in
            PillNode(
                id: "pill.surface.stream.l1.clicks.\(chip.id)",
                kind: .toggle,
                label: chip.name,
                glyph: .unset,
                statusKind: .onOff,
                isOn: { chip.on },
                activate: { i.toggleClick(chip.id) }
            )
        }
        let clicks = PillNode(
            id: "pill.surface.stream.l1.clicks",
            kind: .branch,
            label: "Clicks",
            glyph: .sfSymbol(on: "person.2", off: nil),
            statusKind: .branch,
            statusExample: "Tap to filter",
            children: clickChildren
        )
        let misc = PillNode(
            id: "pill.surface.stream.l1.misc",
            kind: .branch,
            label: "Misc",
            glyph: .unset,
            statusKind: .branch,
            statusExample: "Download · Retract",
            children: [
                PillNode(
                    id: "pill.surface.stream.l1.misc.download",
                    kind: .action,
                    label: "Download",
                    glyph: .sfSymbol(on: "square.and.arrow.down", off: nil),
                    statusKind: .action,
                    requiresConfirm: true,
                    visibility: PillVisibility(
                        default: .hidden,
                        when: [PillEnvPredicate(selectionMin: 1)]
                    ),
                    isEnabled: i.canDownload,
                    activate: i.onDownload
                ),
                PillNode(
                    id: "pill.surface.stream.l1.misc.retract",
                    kind: .action,
                    label: "Retract",
                    glyph: .sfSymbol(on: "arrow.uturn.up", off: nil),
                    statusKind: .action,
                    requiresConfirm: true,
                    isEnabled: i.canRetract,
                    activate: i.onRetract
                ),
            ]
        )
        return PillChrome(nodes: [direction, select, filters, clicks, misc])
    }

    private static func dirChild(_ id: String, _ label: String, _ glyph: String, _ i: StreamInputs) -> PillNode {
        PillNode(
            id: "pill.surface.stream.l1.direction.\(id)",
            kind: .action,
            label: label,
            glyph: .sfSymbol(on: glyph, off: nil),
            statusKind: .action,
            isOn: { i.currentDirection() == id },
            activate: { i.setDirection(id) }
        )
    }
}
