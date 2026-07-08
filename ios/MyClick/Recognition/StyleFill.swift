import CoreImage
import CoreGraphics

/// THE FILL STRATEGY (Obscure Styles v2, Phase 1). The obscurers' mask / feather / fail-closed
/// decision machinery is UNCHANGED — the shape stays; this renders the pluggable FILL that gets
/// masked into the stranger regions. One full-frame layer per render (exactly like the old full-frame
/// CIGaussianBlur it replaces), parameterised by the LARGEST face box — smaller faces in the same
/// frame get proportionally COARSER treatment, which only ever increases anonymity (fail-closed
/// direction).
///
/// ANONYMITY GATE (spec section 8; normative floors land in PROTOCOL.md): the per-style floors below
/// are `max()`ed into every parameter derivation — the renderer cannot be configured below them.
enum StyleFill {
    /// Render budget. `.develop` renders the TRUE style (capture/save, Light Table, Mode B, swatches).
    /// `.live` is the per-frame viewfinder budget: square/hex mosaic render natively (single-pass
    /// samplers, cheaper than the full-frame Gaussian the live path already ran); crystal degrades to
    /// square mosaic; painterly and sticker degrade to a watercolor-strength Gaussian (the same cost
    /// class as the old live blur). Deterministic mapping — no settings flag.
    enum Quality: Equatable { case live, develop }

    // MARK: gate floors (spec section 8)

    /// Mosaic: a fixed block COUNT per face — ~9 blocks across the largest face's width. Count, not
    /// size: a large face at a fixed block size yields fine, ML-reversible pixelation, which must be
    /// impossible.
    static let mosaicBlocksAcrossFace: Double = 9
    /// Absolute lower bound on the mosaic block size (px), so degenerate tiny boxes can never yield
    /// near-invisible pixelation.
    static let minMosaicBlockSize: Double = 8

    /// Watercolor: base-blur radius = faceWidth / 20 (the workshop's ~10 on a ~210 px crop), floored.
    /// The base blur destroys identity BEFORE the painterly treatment — the no-warping hard rule's
    /// enforcement point.
    static let watercolorRadiusDivisor: Double = 20
    static let minWatercolorRadius: Double = 8
    static let posterizeLevels: Double = 8
    static let bloomIntensity: Double = 0.5
    static let bloomRadius: Double = 8

    /// Paint dots: CIPointillize radius = faceWidth / 16, floored.
    static let dotsRadiusDivisor: Double = 16
    static let minDotsRadius: Double = 6

    /// The mosaic block size for the largest face in frame. `max()` of the count-derived size and the
    /// absolute floor — the gate the renderer cannot go below.
    static func mosaicBlockSize(maxFaceWidth: Double) -> Double {
        max(maxFaceWidth / mosaicBlocksAcrossFace, minMosaicBlockSize)
    }

    static func watercolorRadius(maxFaceWidth: Double) -> Double {
        max(maxFaceWidth / watercolorRadiusDivisor, minWatercolorRadius)
    }

    static func dotsRadius(maxFaceWidth: Double) -> Double {
        max(maxFaceWidth / dotsRadiusDivisor, minDotsRadius)
    }

    // MARK: DoF conditional-obscure floor (PROTOCOL.md section 7.12)

    /// The fraction of a stranger head's WIDTH the depth-of-field scene (bokeh) blur radius must reach
    /// before that blur ALONE anonymises the head — the point at which a stranger may safely melt into
    /// the bokeh with no style obscure on top (PROTOCOL.md section 7.12, the conditional-obscure rule).
    ///
    /// DERIVED from the watercolor identity-destruction floor (`watercolorRadiusDivisor` = 1/20 of the
    /// face width, the blur that destroys identity BEFORE the painterly treatment is layered on) and set
    /// to TWICE it, because under depth-of-field the Gaussian is the SOLE anonymiser: no posterize,
    /// mosaic, or dot pass reinforces it. A demanding floor keeps the rule fail-closed — the melt is a
    /// positive confirmation, never a default.
    static let dofAnonymityBlurFraction: Double = 2.0 / watercolorRadiusDivisor   // = 0.10

    /// The scene-blur radius (px) a stranger head of the given width must be blurred by for the blur to
    /// anonymise it on its own. Floored at `minWatercolorRadius` so a degenerately small head still
    /// demands a real blur rather than a near-zero one.
    static func dofAnonymityFloorRadius(faceWidth: Double) -> Double {
        max(faceWidth * dofAnonymityBlurFraction, minWatercolorRadius)
    }

    // MARK: the fill layer

    /// The full-frame obscured LAYER the obscurer masks into the stranger regions via CIBlendWithMask.
    /// Returns nil only when a required CoreImage filter is unavailable — the caller then bails
    /// fail-closed (nil obscure result; the clear original is never surfaced).
    static func fillLayer(style: ObscureStyle, quality: Quality, base: CIImage, extent: CGRect,
                          boxes: [CGRect], config: RecognitionConfig) -> CIImage? {
        let maxFaceWidth = boxes.map { Double($0.width) }.max() ?? config.minBlurRadius
        let clamped = base.clampedToExtent()
        switch (style, quality) {
        case (.mosaic(.square), _):
            return centeredFilter(name: "CIPixellate", input: clamped, extent: extent,
                                  parameters: [kCIInputScaleKey: mosaicBlockSize(maxFaceWidth: maxFaceWidth)])
        case (.mosaic(.hex), _):
            return centeredFilter(name: "CIHexagonalPixellate", input: clamped, extent: extent,
                                  parameters: [kCIInputScaleKey: mosaicBlockSize(maxFaceWidth: maxFaceWidth)])
        case (.mosaic(.crystal), .develop):
            // Cell radius = the block size, so a crystal cell is never finer than a square block.
            return centeredFilter(name: "CICrystallize", input: clamped, extent: extent,
                                  parameters: [kCIInputRadiusKey: mosaicBlockSize(maxFaceWidth: maxFaceWidth)])
        case (.mosaic(.crystal), .live):
            // Live stand-in: square mosaic (Voronoi crystallize unproven at preview cadence).
            return centeredFilter(name: "CIPixellate", input: clamped, extent: extent,
                                  parameters: [kCIInputScaleKey: mosaicBlockSize(maxFaceWidth: maxFaceWidth)])
        case (.painterly(.watercolor), .develop):
            // Diffuse base FIRST (identity destroyed), then posterize + bloom (spec section 3.2).
            let blurred = clamped.applyingFilter("CIGaussianBlur",
                parameters: [kCIInputRadiusKey: watercolorRadius(maxFaceWidth: maxFaceWidth)])
            guard let posterized = CIFilter(name: "CIColorPosterize", parameters: [
                kCIInputImageKey: blurred,
                "inputLevels": posterizeLevels,
            ])?.outputImage else { return nil }
            guard let bloomed = CIFilter(name: "CIBloom", parameters: [
                kCIInputImageKey: posterized.clampedToExtent(),
                kCIInputIntensityKey: bloomIntensity,
                kCIInputRadiusKey: bloomRadius,
            ])?.outputImage else { return nil }
            return bloomed.cropped(to: extent)
        case (.painterly(.dots), .develop):
            return centeredFilter(name: "CIPointillize", input: clamped, extent: extent,
                                  parameters: [kCIInputRadiusKey: dotsRadius(maxFaceWidth: maxFaceWidth)])
        case (.sticker, _), (.painterly, .live):
            // Sticker's GUARANTEE layer (the glyph above it is free decoration, spec section 3.3), and
            // the live stand-in for both painterly variants: a watercolor-strength Gaussian.
            return clamped
                .applyingFilter("CIGaussianBlur",
                    parameters: [kCIInputRadiusKey: watercolorRadius(maxFaceWidth: maxFaceWidth)])
                .cropped(to: extent)
        }
    }

    // MARK: sticker decoration (spec section 3.3 — the glyph is decoration; the blur is the guarantee)

    /// How much of the head box's larger dimension the glyph spans.
    static let stickerGlyphBoxFraction: CGFloat = 0.9
    /// The slight alternating rotation (radians) that keeps a row of stickers looking hand-placed.
    static let stickerTiltRadians: CGFloat = 8 * .pi / 180

    /// Composite the sticker glyph OVER the already-masked composite, one glyph per face box, with a
    /// slight alternating tilt. DECORATION ONLY: a nil `glyphImage` (missing asset) returns the input
    /// UNCHANGED — the photo is still anonymised by the fill underneath; the caller logs the miss.
    /// `boxes` are top-left-origin pixel rects (the obscurer's convention); CoreImage is bottom-left,
    /// so Y flips here exactly as it does for the masks.
    static func decorateSticker(over composited: CIImage, boxes: [CGRect], glyphImage: CGImage?,
                                imageHeight: CGFloat, extent: CGRect) -> CIImage {
        guard let glyphImage, glyphImage.width > 0 else { return composited }
        let glyph = CIImage(cgImage: glyphImage)
        var out = composited
        for (i, box) in boxes.enumerated() {
            let ciBox = CGRect(x: box.minX, y: imageHeight - box.maxY,
                               width: box.width, height: box.height)
            let side = max(ciBox.width, ciBox.height) * stickerGlyphBoxFraction
            guard side > 0 else { continue }
            let scale = side / CGFloat(glyphImage.width)
            let tilt = (i % 2 == 0 ? 1.0 : -1.0) * stickerTiltRadians
            // Applied right-to-left to a glyph pixel: scale to `side`, centre on the origin, tilt,
            // then translate the centre onto the box centre.
            let transform = CGAffineTransform(translationX: ciBox.midX, y: ciBox.midY)
                .rotated(by: tilt)
                .translatedBy(x: -side / 2, y: -side / 2)
                .scaledBy(x: scale, y: scale)
            out = glyph.transformed(by: transform)
                .applyingFilter("CISourceOverCompositing",
                                parameters: [kCIInputBackgroundImageKey: out])
                .cropped(to: extent)
        }
        return out
    }

    /// Apply one geometry filter with `inputCenter` pinned to the extent's origin-side centre so the
    /// block grid is deterministic (CIPixellate-family filters default their centre to (150,150),
    /// which would shift the grid with no functional benefit). Nil when the filter is unavailable.
    private static func centeredFilter(name: String, input: CIImage, extent: CGRect,
                                       parameters: [String: Any]) -> CIImage? {
        var params = parameters
        params[kCIInputImageKey] = input
        params[kCIInputCenterKey] = CIVector(x: extent.midX, y: extent.midY)
        guard let out = CIFilter(name: name, parameters: params)?.outputImage else { return nil }
        return out.cropped(to: extent)
    }
}
