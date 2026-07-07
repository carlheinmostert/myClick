import SwiftUI
import CoreGraphics

// THE STYLE ADAPTER — the ONE place `ObscureStyle` meets the generic `MultiLevelSelectBar`. It maps the
// ObscureStyle catalog into a `MultiLevelSelectNode<ObscureStyle>` tree and renders each chip's round
// disc (the Settings sample-face swatch for image styles; a glyph-only disc for stickers). The generic
// component and its model stay entirely style-free; nothing about styles leaks past this file.

/// Builds the generic select tree from the ObscureStyle catalog, mirroring `toolbar-proto-3.html`:
///
///   Styles (root)
///     ├─ App default (leaf → the app default look)
///     ├─ Mosaic    ─┬─ Square / Hex / Crystal
///     ├─ Painterly ─┬─ Watercolor / Dots
///     └─ Sticker   ─┬─ Smiley / Star / Heart
///
/// Node ids are the vocabulary tokens where a leaf maps to a concrete look; the App-default leaf carries
/// a stable synthetic id so it is distinct from whichever concrete look it currently resolves to.
enum StylePickerTree {
    /// The id of the "App default" leaf (distinct from the concrete look it resolves to).
    static let appDefaultID = "style.appDefault"

    static func root(appDefault: ObscureStyle) -> MultiLevelSelectNode<ObscureStyle> {
        MultiLevelSelectNode(id: "style.root", label: "Styles", children: [
            MultiLevelSelectNode(id: appDefaultID, label: "App default", value: appDefault),
            MultiLevelSelectNode(id: "mosaic", label: "Mosaic", children: [
                leaf(.mosaic(.square),  label: "Square"),
                leaf(.mosaic(.hex),     label: "Hex"),
                leaf(.mosaic(.crystal), label: "Crystal"),
            ]),
            MultiLevelSelectNode(id: "painterly", label: "Painterly", children: [
                leaf(.painterly(.watercolor), label: "Watercolor"),
                leaf(.painterly(.dots),       label: "Dots"),
            ]),
            MultiLevelSelectNode(id: "sticker", label: "Sticker", children: [
                leaf(.sticker(.smiley), label: "Smiley"),
                leaf(.sticker(.star),   label: "Star"),
                leaf(.sticker(.heart),  label: "Heart"),
            ]),
        ])
    }

    private static func leaf(_ style: ObscureStyle, label: String) -> MultiLevelSelectNode<ObscureStyle> {
        MultiLevelSelectNode(id: style.token, label: label, value: style)
    }

    /// The leaf id an applied `style` should reopen at: the App-default leaf when the applied look IS the
    /// app default, else the concrete look's token. Drives the model's reopen chain + selected mark.
    static func appliedLeafID(for applied: ObscureStyle, appDefault: ObscureStyle) -> String {
        applied == appDefault ? appDefaultID : applied.token
    }
}

/// The Styles consumer of the generic cascade. Seeds a `MultiLevelSelectModel<ObscureStyle>` from the
/// applied + app-default looks, renders the style chip DISCS (rows only — NO base row of its own; the
/// host's FloatingToolPill owns the one base toolbar and its palette toggle), and forwards single/double
/// taps to the host's per-photo override + live re-render. This is the drop-in replacement for
/// `StyleWheelView`: same `onSelect` / `onCommit` / `onDismiss` contract. The host mounts this directly
/// below the pill's bottom edge so the cascade reads as one seamless southward extension of the pill.
struct StylePickerBar: View {
    /// The current photo's EFFECTIVE style (override or app default) — the applied look on open.
    let selected: ObscureStyle
    /// The app-wide default look — what the App default chip applies + previews.
    let appDefault: ObscureStyle
    /// Whether the picker is open (the pill's palette toggle is on). Bound to the host's toggle; the
    /// double-tap commit untoggles it to close the cascade.
    @Binding var isOpen: Bool
    /// Apply a look (single tap): the host pins the per-photo override + live re-renders. Bar stays open.
    let onSelect: (ObscureStyle) -> Void
    /// Commit a look (double tap): apply if needed, then CLOSE (untoggle the palette).
    let onCommit: (ObscureStyle) -> Void

    @State private var model: MultiLevelSelectModel<ObscureStyle>

    init(selected: ObscureStyle,
         appDefault: ObscureStyle,
         isOpen: Binding<Bool>,
         onSelect: @escaping (ObscureStyle) -> Void,
         onCommit: @escaping (ObscureStyle) -> Void) {
        self.selected = selected
        self.appDefault = appDefault
        self._isOpen = isOpen
        self.onSelect = onSelect
        self.onCommit = onCommit
        let root = StylePickerTree.root(appDefault: appDefault)
        let leafID = StylePickerTree.appliedLeafID(for: selected, appDefault: appDefault)
        _model = State(initialValue: MultiLevelSelectModel(root: root, appliedLeafID: leafID))
    }

    var body: some View {
        MultiLevelSelectBar(
            model: $model,
            isOpen: isOpen,
            chipContent: { chip in StyleChipDisc(chip: chip) },
            onSelect: onSelect,
            onCommit: { style in onCommit(style); isOpen = false })
    }
}

/// One round chip disc for a style node — the Settings sample-face swatch for image looks (the exact
/// `SyntheticFace.swatch` render Settings shows, cached), a glyph-only disc for stickers. No text.
struct StyleChipDisc: View {
    let chip: MultiLevelSelectChip<ObscureStyle>

    var body: some View {
        // A parent chip has no `value`; preview it with a representative look so the disc is never blank.
        let preview = chip.value ?? StyleChipDisc.previewStyle(forParent: chip.id)
        Group {
            if case .sticker(let glyph)? = preview {
                ZStack {
                    Color(red: 0.24, green: 0.24, blue: 0.255)
                    StickerGlyphDisc(glyph: glyph).padding(9)
                }
            } else if let preview, let cg = StyleSwatchCache.shared.swatch(for: preview) {
                Image(decorative: cg, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFill()
            } else {
                Color(red: 0.23, green: 0.23, blue: 0.24)
            }
        }
    }

    /// The representative preview look for a drillable parent id (matching the proto's parent previews).
    static func previewStyle(forParent id: String) -> ObscureStyle? {
        switch id {
        case "mosaic":    return .mosaic(.square)
        case "painterly": return .painterly(.watercolor)
        case "sticker":   return .sticker(.smiley)
        default:          return nil
        }
    }
}

/// A friendly sticker glyph drawn at chip scale — the app's bundled vector sticker art if present,
/// falling back to a themed SF Symbol so a sticker chip is never blank (identifiability is the point).
/// (Carried over from the retired wheel; the glyph disc is a style-adapter concern.)
struct StickerGlyphDisc: View {
    let glyph: ObscureStyle.StickerGlyph

    var body: some View {
        if let ui = UIImage(named: StickerGlyphLoader.assetName(for: glyph)) {
            Image(uiImage: ui).resizable().scaledToFit()
        } else {
            Image(systemName: fallbackSymbol)
                .resizable().scaledToFit()
                .foregroundStyle(fallbackColor)
        }
    }

    private var fallbackSymbol: String {
        switch glyph {
        case .smiley: return "face.smiling.fill"
        case .star:   return "star.fill"
        case .heart:  return "heart.fill"
        }
    }
    private var fallbackColor: Color {
        switch glyph {
        case .smiley: return Color(red: 0.95, green: 0.79, blue: 0.30)
        case .star:   return Color(red: 0.95, green: 0.79, blue: 0.30)
        case .heart:  return Color(red: 0.88, green: 0.32, blue: 0.31)
        }
    }
}

/// A tiny process-wide cache of the Settings sample-face swatches (`SyntheticFace.swatch`) keyed by style
/// token, so the toolbar's chip fills are the SAME render Settings shows and are computed once. The
/// renders are cheap (a small CoreImage pass) and deterministic, so a synchronous first-touch build is
/// fine for the handful of styles in the picker. (Carried over from the retired wheel's cache.)
final class StyleSwatchCache {
    static let shared = StyleSwatchCache()
    private var cache: [String: CGImage] = [:]
    private static let side = 128

    func swatch(for style: ObscureStyle) -> CGImage? {
        if case .sticker = style { return nil }   // stickers are glyph-only, never a swatch
        if let hit = cache[style.token] { return hit }
        guard let cg = SyntheticFace.swatch(style: style, side: Self.side) else { return nil }
        cache[style.token] = cg
        return cg
    }
}
