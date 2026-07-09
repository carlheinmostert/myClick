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
/// D16). One row of family chips (Mosaic / Watercolor / Dots / Sticker) shown as **actual style
/// swatches** (the same `SyntheticFace.swatch` Settings uses), plus a variant sub-strip when Mosaic
/// is selected and a glyph sub-strip when Sticker is. Selection restyles the CURRENT photo's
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
    /// capsule is the single outline. Defaults true for the in-pill path.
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

    /// Memoised sample-face swatches for the family chips (Settings' exact renderer).
    @State private var swatches: [String: CGImage] = [:]
    private static let swatchSide = 44

    var body: some View {
        VStack(spacing: embeddedInPill ? 6 : 8) {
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
            // FAMILY ROW — actual style icons (swatches), not word chips.
            HStack(spacing: 8) {
                familyChip("Mosaic", .mosaic(mosaicVariantForSelection))
                familyChip("Watercolor", .painterly(.watercolor))
                familyChip("Dots", .painterly(.dots))
                familyChip("Sticker", .sticker(stickerGlyphForSelection))
                if isOverridden {
                    Button(action: onClear) {
                        Text("App default")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("styleRack.clear")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, embeddedInPill ? 8 : 10)
        .padding(.vertical, embeddedInPill ? 6 : 10)
        .background {
            if !embeddedInPill {
                RoundedRectangle(cornerRadius: 16).fill(.black.opacity(0.62))
            }
        }
        .task { await renderSwatches() }
        .onChange(of: selected) { _, _ in Task { await renderSwatches() } }
    }

    private func familyChip(_ label: String, _ style: ObscureStyle) -> some View {
        let on = StyleRackSelection.isSelected(chip: style, selected: selected)
        let side = CGFloat(Self.swatchSide)
        return Button { onSelect(style) } label: {
            ZStack {
                Group {
                    if let cg = swatches[style.token] {
                        Image(decorative: cg, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.white.opacity(0.12)
                    }
                }
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(on ? Color.accentColor : Color.white.opacity(0.28),
                                lineWidth: on ? 2.5 : 1)
                )
            }
            .accessibilityLabel(label)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("styleRack.\(style.token)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func subStrip(items: [SubItem]) -> some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                Button { onSelect(item.style) } label: {
                    Text(item.label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(item.on ? Color.white : Color.white.opacity(0.8))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(item.on ? Color.accentColor : Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("styleRack.variant.\(item.style.token)")
            }
            Spacer(minLength: 0)
        }
    }

    /// Render the four family swatches off-main (same path Settings uses). Stickers get a glyph-on-grey
    /// tile so the chip still reads as an icon without a full develop-quality sticker composite.
    private func renderSwatches() async {
        let side = Self.swatchSide
        let styles: [ObscureStyle] = [
            .mosaic(mosaicVariantForSelection),
            .painterly(.watercolor),
            .painterly(.dots),
            .sticker(stickerGlyphForSelection),
        ]
        let next = await Task.detached(priority: .userInitiated) { () -> [String: CGImage] in
            var out: [String: CGImage] = [:]
            for style in styles {
                if case .sticker(let glyph) = style {
                    if let g = Self.stickerSwatch(glyph: glyph, side: side) { out[style.token] = g }
                } else if let cg = SyntheticFace.swatch(style: style, side: side) {
                    out[style.token] = cg
                }
            }
            return out
        }.value
        swatches = next
    }

    private static func stickerSwatch(glyph: ObscureStyle.StickerGlyph, side: Int) -> CGImage? {
        let s = CGFloat(side)
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx else { return nil }
        ctx.setFillColor(CGColor(red: 0.22, green: 0.22, blue: 0.24, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        if let glyphImage = StickerGlyphLoader.cgImage(for: glyph, side: CGFloat(side) * 0.7) {
            let inset = s * 0.15
            ctx.draw(glyphImage, in: CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2))
        }
        return ctx.makeImage()
    }
}
