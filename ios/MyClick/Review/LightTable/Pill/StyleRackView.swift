import SwiftUI

/// The pure family-chip selection rule the rack and its test share: a chip is lit when the effective
/// style is ANY member of its family (variant/glyph strips refine within the family).
enum StyleRackSelection {
    static func isSelected(chip: ObscureStyle, selected: ObscureStyle) -> Bool {
        switch (chip, selected) {
        case (.mosaic, .mosaic), (.sticker, .sticker): return true
        case (.painterly(let a), .painterly(let b)):   return a == b
        default:                                       return false
        }
    }
}

/// THE STYLE RACK (Obscure Styles v2, spec section 5 layer 4) — grown from the floating tool pill's
/// Styles toggle as an **in-place expanding row** inside the self-expanding multi-row capsule (#667 /
/// D16). One row of family chips (Mosaic / Watercolor / Dots / Sticker), plus a variant sub-strip when
/// Mosaic is selected and a glyph sub-strip when Sticker is. Selection restyles the CURRENT photo's
/// strangers live, pre-develop (the host wires `onSelect` to `session.setStyleOverride`). Monochrome
/// chrome; the blue accent marks the selected chip (selection is an action state). No blank forms, no
/// popups. When `embeddedInPill` is true the rack draws NO own background — the pill's continuous
/// capsule outline is the chrome (never a detached slab).
struct StyleRackView: View {
    /// The current photo's EFFECTIVE style (override or app default) — drives the lit chips.
    let selected: ObscureStyle
    /// Whether the photo carries its own override (shows the "App default" reset chip).
    let isOverridden: Bool
    let onSelect: (ObscureStyle) -> Void
    let onClear: () -> Void
    /// When true (the #667 in-pill path), omit the rack's own rounded slab — the FloatingToolPill
    /// capsule is the single outline. Defaults false only for any leftover standalone preview.
    var embeddedInPill: Bool = true

    /// One sub-strip entry (a struct, not a tuple — ForEach needs an Identifiable/keypath-able id).
    private struct SubItem: Identifiable {
        let label: String
        let style: ObscureStyle
        let on: Bool
        var id: String { style.token }
    }

    private var stickerGlyphForSelection: ObscureStyle.StickerGlyph {
        if case .sticker(let g) = selected { return g }
        return .smiley
    }

    private var mosaicVariantForSelection: ObscureStyle.MosaicVariant {
        if case .mosaic(let v) = selected { return v }
        return .square
    }

    var body: some View {
        VStack(spacing: 8) {
            // Variant / glyph SUB-STRIP (above the family row, nearest the photo).
            if case .mosaic = selected {
                subStrip(items: ObscureStyle.MosaicVariant.allCases.map {
                    SubItem(label: $0.rawValue.capitalized, style: .mosaic($0),
                            on: mosaicVariantForSelection == $0)
                })
            }
            if case .sticker = selected {
                subStrip(items: ObscureStyle.StickerGlyph.allCases.map {
                    SubItem(label: $0.rawValue.capitalized, style: .sticker($0),
                            on: stickerGlyphForSelection == $0)
                })
            }
            // FAMILY ROW.
            HStack(spacing: 8) {
                familyChip("Mosaic", .mosaic(mosaicVariantForSelection))
                familyChip("Watercolor", .painterly(.watercolor))
                familyChip("Dots", .painterly(.dots))
                familyChip("Sticker", .sticker(stickerGlyphForSelection))
                if isOverridden {
                    Button(action: onClear) {
                        Text("App default")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("styleRack.clear")
                }
            }
        }
        .padding(.horizontal, embeddedInPill ? 8 : 10)
        .padding(.vertical, embeddedInPill ? 6 : 10)
        .background {
            if !embeddedInPill {
                RoundedRectangle(cornerRadius: 16).fill(.black.opacity(0.62))
            }
        }
    }

    private func familyChip(_ label: String, _ style: ObscureStyle) -> some View {
        let on = StyleRackSelection.isSelected(chip: style, selected: selected)
        return Button { onSelect(style) } label: {
            Text(label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(on ? Color.white : Color.white.opacity(0.85))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(on ? Color.accentColor : Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("styleRack.\(style.token)")
    }

    private func subStrip(items: [SubItem]) -> some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                Button { onSelect(item.style) } label: {
                    Text(item.label)
                        .font(.caption)
                        .foregroundStyle(item.on ? Color.white : Color.white.opacity(0.8))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(item.on ? Color.accentColor : Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("styleRack.variant.\(item.style.token)")
            }
        }
    }
}
