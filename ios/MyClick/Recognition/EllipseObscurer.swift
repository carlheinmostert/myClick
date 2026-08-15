import CoreImage
import CoreGraphics

/// Small helpers for building mask CIImages. `CIImage(color:)` has infinite extent and interacts
/// badly with blend filters (zero-extent results), so masks are accumulated over a concrete opaque
/// black base image instead.
enum MaskCanvas {
    /// An opaque black CIImage at the given extent, or nil if the bitmap context can't be created.
    static func black(extent: CGRect) -> CIImage? {
        // Obscure-cost probe TIMING BRACKET ONLY (the live viewfinder's `canvas` bucket). Thread-identity
        // armed: a call from the capture / render / Mode B paths records nothing (see `ObscureCostProbe`).
        // Pixel production below is byte-identical — deliberately NO caching or extent memoisation here;
        // that is the separate, undecided G7, and this probe exists to decide it with clean numbers.
        #if DEBUG || MYCLICK_DEVELOPER
        let probeStart = ObscureCostProbe.shared.stageStartIfArmed()
        defer { ObscureCostProbe.shared.recordCanvas(startedAt: probeStart) }
        #endif
        let w = Int(extent.width.rounded()), h = Int(extent.height.rounded())
        guard let ctx = makeBitmapContext(width: w, height: h, space: CGColorSpaceCreateDeviceRGB())
        else { return nil }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }
}

/// Live-path obscurer: blurs the original within a feathered ellipse around each face box,
/// so the masked region follows the head rather than a hard rectangle. No per-frame ML.
///
/// The ellipse is the box expanded modestly (wider, and taller toward crown/chin) so it fully
/// covers the face, then its mask is Gaussian-feathered for a soft blend. Background corners of
/// the box stay sharp - that is the point. Coordinates: `boxes` are top-left origin pixel rects;
/// CoreImage is bottom-left origin, so Y is flipped to convert between the two conventions.
struct EllipseObscurer: ImageObscuring {
    // Shared tuning (blur scale/floor, feather scale/floor) lives in RecognitionConfig.
    let config: RecognitionConfig
    /// Ellipse grows the box outward so it never clips the face: wider and noticeably taller.
    /// These expansions are strategy-specific geometry, not shared tuning, so they stay here.
    var widthExpand: Double = 0.10
    var heightExpand: Double = 0.25

    init(config: RecognitionConfig = .default) {
        self.config = config
    }

    func obscure(_ image: CGImage, blurring boxes: [CGRect],
                 style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
        guard !boxes.isEmpty else { return image }
        let width = image.width, height = image.height
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let base = CIImage(cgImage: image)

        guard let mask = featheredEllipseMask(for: boxes, imageHeight: CGFloat(height), extent: extent) else {
            return nil   // fail-closed: never return the clear original when we cannot build the mask
        }

        // THE PLUGGABLE FILL (Obscure Styles v2): the style renders the full-frame obscured layer the
        // mask blends in — the shape (mask + outward feather) is unchanged. Nil fill -> nil (fail-closed).
        guard let fill = StyleFill.fillLayer(style: style, quality: quality, base: base,
                                             extent: extent, boxes: boxes, config: config) else {
            return nil
        }

        var composited = fill.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: base,
            kCIInputMaskImageKey: mask,
        ])

        // Sticker decoration (develop only — the live preview shows the guarantee blur without the
        // glyph). A missing asset logs loud and ships fill-only: the guarantee never rests on artwork.
        if case .sticker(let glyph) = style, quality == .develop {
            let glyphImage = StickerGlyphLoader.cgImage(for: glyph)
            if glyphImage == nil {
                print("[Obscure] sticker glyph asset '\(StickerGlyphLoader.assetName(for: glyph))' missing — rendering fill-only (anonymity unaffected)")
            }
            composited = StyleFill.decorateSticker(over: composited, boxes: boxes,
                                                   glyphImage: glyphImage,
                                                   imageHeight: CGFloat(height), extent: extent)
        }

        // Heap-backed (not GPU/IOSurface-backed) — the burst-memory fix; see `renderObscured` in ObscurerSupport.
        return renderObscured(composited, from: extent)
    }

    /// Build a single soft-edged white-on-black mask: a filled ellipse per box (expanded outward),
    /// unioned by max-compositing, then Gaussian-blurred to feather the edges. Returns nil if the
    /// black base image can't be created or any ellipse filter is unavailable (fail-closed: a nil
    /// mask propagates to obscure() returning nil rather than leaking the clear original).
    func featheredEllipseMask(for boxes: [CGRect], imageHeight h: CGFloat, extent: CGRect) -> CIImage? {
        guard var mask = MaskCanvas.black(extent: extent) else { return nil }
        for box in boxes {
            let dw = box.width * widthExpand
            let dh = box.height * heightExpand
            // Expand the box outward (never inward) so the ellipse fully contains the face.
            let grown = box.insetBy(dx: -dw, dy: -dh)
            // Flip Y: top-left rect -> bottom-left CoreImage rect.
            let ciRect = CGRect(x: grown.minX, y: h - grown.maxY, width: grown.width, height: grown.height)
            guard let ellipse = filledEllipse(in: ciRect, extent: extent) else { return nil }
            mask = ellipse.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: mask])
        }
        // Feather the union OUTWARD ONLY so the soft edge lives entirely outside the face and the
        // opaque core stays a hard 1.0 — a plain Gaussian here would erode inward and leave a
        // translucent ring over the face (see featherOutward). Feather radius derives from the
        // largest face, identically to the blur radius.
        let feather = obscureRadii(for: boxes, config: config).feather
        return featherOutward(mask, radius: feather, config: config, extent: extent)
    }

    /// A white filled ellipse inscribed in `rect`, on a transparent canvas cropped to `extent`.
    /// Returns nil if the CIRadialGradient filter is unavailable or yields no output (fail-closed:
    /// the caller propagates nil so we never blend with an unbuilt mask).
    private func filledEllipse(in rect: CGRect, extent: CGRect) -> CIImage? {
        // CIRadialGradient gives a soft disc; squash via a transform to fit the rect's aspect,
        // and threshold-free feathering happens later. Use a simple radial: white inside, black out.
        let cx = rect.midX, cy = rect.midY
        let rx = max(rect.width / 2, 1), ry = max(rect.height / 2, 1)
        // Build a unit circle radial, then scale to (rx, ry) and translate to (cx, cy).
        guard let filter = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: 0, y: 0),
            "inputRadius0": 0.92,
            "inputRadius1": 1.0,
            "inputColor0": CIColor.white,
            "inputColor1": CIColor.black,
        ]), let gradient = filter.outputImage else { return nil }
        let transform = CGAffineTransform(translationX: cx, y: cy)
            .scaledBy(x: rx, y: ry)
        return gradient.transformed(by: transform).cropped(to: extent)
    }
}
