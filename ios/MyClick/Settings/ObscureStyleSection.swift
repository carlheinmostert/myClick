import SwiftUI
import CoreGraphics

/// A GENERATED face-like sample graphic for the style swatches — deliberately synthetic: no real
/// person's photo ever ships in the bundle. Simple CoreGraphics shapes (face disc, hair, eyes,
/// mouth) on a muted backdrop; deterministic so swatch renders are cacheable and testable.
enum SyntheticFace {
    /// The face box within a `side` x `side` sample (top-left origin) — what the swatch obscures.
    static func faceBox(side: CGFloat) -> CGRect {
        CGRect(x: side * 0.25, y: side * 0.22, width: side * 0.5, height: side * 0.56)
    }

    static func image(side: Int) -> CGImage {
        let s = CGFloat(side)
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Backdrop (muted slate).
        ctx.setFillColor(CGColor(red: 0.28, green: 0.32, blue: 0.38, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
        // CG context is bottom-left origin; the face is drawn centred so the flip is immaterial.
        // Shoulders.
        ctx.setFillColor(CGColor(red: 0.45, green: 0.52, blue: 0.60, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.15, y: -s * 0.15, width: s * 0.7, height: s * 0.4))
        // Head.
        ctx.setFillColor(CGColor(red: 0.87, green: 0.72, blue: 0.60, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.28, y: s * 0.25, width: s * 0.44, height: s * 0.5))
        // Hair cap.
        ctx.setFillColor(CGColor(red: 0.32, green: 0.24, blue: 0.18, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.27, y: s * 0.52, width: s * 0.46, height: s * 0.26))
        // Eyes.
        ctx.setFillColor(CGColor(red: 0.15, green: 0.13, blue: 0.12, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.37, y: s * 0.48, width: s * 0.06, height: s * 0.07))
        ctx.fillEllipse(in: CGRect(x: s * 0.57, y: s * 0.48, width: s * 0.06, height: s * 0.07))
        // Mouth.
        ctx.setStrokeColor(CGColor(red: 0.55, green: 0.30, blue: 0.28, alpha: 1))
        ctx.setLineWidth(max(1, s * 0.02))
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: s * 0.42, y: s * 0.36))
        ctx.addQuadCurve(to: CGPoint(x: s * 0.58, y: s * 0.36),
                         control: CGPoint(x: s * 0.5, y: s * 0.32))
        ctx.strokePath()
        return ctx.makeImage()!
    }

    /// One swatch: the sample face with `style` applied through the REAL render path (the ellipse
    /// obscurer at develop quality — the same fill the photo pipeline uses), so the swatch IS the
    /// look, never an approximation. Nil only if the render path fails.
    static func swatch(style: ObscureStyle, side: Int) -> CGImage? {
        EllipseObscurer().obscure(image(side: side), blurring: [faceBox(side: CGFloat(side))],
                                  style: style, quality: .develop)
    }
}

/// The Settings "Strangers" section (Obscure Styles v2, spec section 5 layer 2): the app-default
/// style picked from LIVE-RENDERED visual swatches — each swatch is the style applied to the
/// synthetic sample face through the real render path. Never a blank form, never a dropdown of
/// words. Inline selection persists immediately (no Save). Monochrome chrome; the blue accent ring
/// marks the selection (an action state).
struct ObscureStyleSection: View {
    @ObservedObject var settings: AppSettings
    /// Rendered once per appearance; keyed by token. Rendering happens off-main in `.task`.
    @State private var swatches: [String: CGImage] = [:]

    private static let swatchSide = 88

    private var currentGlyph: ObscureStyle.StickerGlyph {
        if case .sticker(let g) = settings.obscureStyle { return g }
        return .smiley
    }

    /// The picker row: the flat selectable looks, with Sticker shown in the CURRENT glyph.
    private var pickerStyles: [ObscureStyle] {
        ObscureStyle.allSelectable.map {
            if case .sticker = $0 { return .sticker(currentGlyph) }
            return $0
        }
    }

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(pickerStyles, id: \.token) { style in
                        swatchCell(style)
                    }
                }
                .padding(.vertical, 4)
            }
            if case .sticker = settings.obscureStyle {
                HStack(spacing: 10) {
                    ForEach(ObscureStyle.StickerGlyph.allCases, id: \.rawValue) { glyph in
                        glyphCell(glyph)
                    }
                }
            }
        } header: {
            Text("Strangers")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("How people outside your Clicks look in every photo you take or import. Pick a look here as your default; you can restyle any single photo on the Light Table before it develops. Photos already developed keep the look they were developed with.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
        .task { await renderSwatches() }
        .onChange(of: settings.obscureStyle) { _, _ in Task { await renderSwatches() } }
    }

    private func swatchCell(_ style: ObscureStyle) -> some View {
        let selected = isSelected(style)
        return Button {
            settings.obscureStyle = style
        } label: {
            VStack(spacing: 6) {
                Group {
                    if let cg = swatches[style.token] {
                        Image(decorative: cg, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.white.opacity(0.08)   // brief placeholder while the swatch renders
                    }
                }
                .frame(width: CGFloat(Self.swatchSide), height: CGFloat(Self.swatchSide))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(selected ? Color.accentColor : Color.white.opacity(0.2),
                                lineWidth: selected ? 3 : 1)
                )
                Text(style.displayName)
                    .font(.caption)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("styleSwatch.\(style.token)")
        .accessibilityLabel("\(style.displayName)\(selected ? ", selected" : "")")
    }

    private func glyphCell(_ glyph: ObscureStyle.StickerGlyph) -> some View {
        let selected = currentGlyph == glyph
        return Button {
            settings.obscureStyle = .sticker(glyph)
        } label: {
            Group {
                if let ui = UIImage(named: StickerGlyphLoader.assetName(for: glyph)) {
                    Image(uiImage: ui).resizable().scaledToFit().padding(6)
                } else {
                    Text(glyph.rawValue.capitalized).font(.caption2)
                }
            }
            .frame(width: 44, height: 44)
            .background(
                Circle().fill(Color.white.opacity(0.08))
                    .overlay(Circle().stroke(selected ? Color.accentColor : Color.white.opacity(0.2),
                                             lineWidth: selected ? 3 : 1))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("styleGlyph.\(glyph.rawValue)")
    }

    private func isSelected(_ style: ObscureStyle) -> Bool {
        if case .sticker = style, case .sticker = settings.obscureStyle { return true }
        return settings.obscureStyle == style
    }

    /// Render every swatch off the main actor (each is a real CoreImage obscure pass).
    private func renderSwatches() async {
        let styles = pickerStyles
        let side = Self.swatchSide
        let rendered: [String: CGImage] = await Task.detached(priority: .userInitiated) {
            var out: [String: CGImage] = [:]
            for style in styles {
                if let cg = SyntheticFace.swatch(style: style, side: side) { out[style.token] = cg }
            }
            return out
        }.value
        swatches = rendered
    }
}
