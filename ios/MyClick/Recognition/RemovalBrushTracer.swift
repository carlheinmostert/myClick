import CoreImage
import CoreGraphics
import CoreVideo
import Foundation

/// The whole-body target region a "brush to remove" stroke produced (person-removal v2, Obscure Styles design
/// spec section 4.2). `mask` is white over the pixels to erase, full-extent on a black canvas in CoreImage
/// (bottom-left) space — the same shape `PersonInstanceMasker.roiScopedMask` and `PersonRemover` consume.
/// `bbox` is that mask's bounding box in TOP-LEFT full-res pixels (the `FaceRecord.rect` convention), used to
/// persist the removal as a synthesized removal face so a later restyle re-derives the erase. `confident` records
/// whether it SNAPPED to the ROI-scoped person silhouette (true) or fell back to the smoothed brushed region.
struct TracedRemoval: Equatable {
    let mask: CIImage
    let bbox: CGRect
    let confident: Bool
}

/// Turns a brushed region into a whole-body removal target (person-removal v2, spec section 4.2) — the trace half
/// of "brush to trace". When a brush lands on a person the face detector MISSED (the v1 "missed real people"
/// failure), this scopes person-instance segmentation to the brushed ROI (`PersonInstanceMasker.roiScopedMask`,
/// the SHARED brush->people plumbing the DoF refine also uses), SNAPS to that silhouette when it's confident, and
/// otherwise falls back to a smoothed raster of the brushed strokes. Result is always a WHOLE-BODY mask, never a
/// head box.
///
/// DEVICE-TRUTH: positive person segmentation needs a real photo on device; the camera-less simulator can't
/// segment synthetic images. The CONFIDENCE DECISION (`isConfident`), the smoothed-brush RASTER (CoreGraphics,
/// runs on the sim), and the SNAP wiring (with an injected fake masker) are unit-tested; the real silhouette is
/// judged on the iPhone.
struct RemovalBrushTracer {
    private let masker: any PersonInstanceMasking

    init(masker: any PersonInstanceMasking = PersonInstanceMasker()) { self.masker = masker }

    /// The ROI-scoped segmentation is CONFIDENT when its white coverage of the (grown) segmentation ROI sits in a
    /// plausible person band: enough of the ROI to be a body (not a stray speck), but not essentially the WHOLE
    /// ROI (which means it grabbed the background too). A NAMED, unit-tested pure decision. `maxCoverage` was
    /// 0.97 — too strict: a body that fills a tightly-brushed ROI was rejected for being "too complete" (item 5b).
    /// We now measure coverage against a GROWN ROI (see `expandedROI`), so a real person leaves margin around it
    /// and the ceiling only needs to reject a segmentation that swallowed the whole (grown) crop.
    static let minCoverage = 0.05
    static let maxCoverage = 0.99
    static func isConfident(coverageInROI cov: Double) -> Bool { cov >= minCoverage && cov <= maxCoverage }

    /// GROW the brushed ROI outward by a margin before segmenting (item 5a), so a PARTIAL brush (e.g. over a head
    /// or torso) still captures the WHOLE person instance. The margin is a fraction of the ROI's longest side on
    /// every side, with extra room BELOW (a standing body extends downward from a head/torso brush). Clamped to
    /// the image and pixel-integral. Pure, so the margin math is unit-tested off-device.
    static func expandedROI(_ roi: CGRect, imageSize: CGSize,
                            margin: CGFloat = 0.5, extraBelow: CGFloat = 0.6) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, roi.width > 0, roi.height > 0 else { return roi }
        let m = max(roi.width, roi.height) * margin
        let below = max(roi.width, roi.height) * extraBelow
        let grown = CGRect(x: roi.minX - m, y: roi.minY - m,
                           width: roi.width + 2 * m, height: roi.height + 2 * m + below)
        let bounds = CGRect(x: 0, y: 0, width: imageSize.width, height: imageSize.height)
        return grown.intersection(bounds).integral
    }

    /// Trace the brushed person into a whole-body target. nil (fail-closed) when the brush is empty or degenerate
    /// — the caller then refuses the removal, never erases a guess.
    func trace(brush: PersonBrushMask, in image: CGImage) -> TracedRemoval? {
        let imageSize = CGSize(width: image.width, height: image.height)
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let roi = brush.pixelROI(imageSize: imageSize), roi.width >= 1, roi.height >= 1 else { return nil }

        // 1. SNAP to the ROI-scoped person silhouette when segmentation is confident (whole-body, per-instance).
        //    Segment on the GROWN ROI (item 5a) so a partial brush still captures the whole instance; measure
        //    coverage against that same grown ROI so a real person sits mid-band (item 5b).
        let segROI = Self.expandedROI(roi, imageSize: imageSize)
        if let scoped = masker.roiScopedMask(in: image, roi: segROI) {
            let cov = Self.whiteCoverage(of: scoped, withinTopLeftROI: segROI, imageSize: imageSize)
            if Self.isConfident(coverageInROI: cov), let bbox = Self.maskBBoxTopLeft(scoped, extent: extent) {
                return TracedRemoval(mask: scoped, bbox: bbox, confident: true)
            }
        }

        // 2. FALL BACK to a smoothed raster of the brushed region itself (segmentation wasn't confident).
        guard let smoothed = Self.smoothedBrushMask(brush: brush, imageSize: imageSize),
              let bbox = Self.maskBBoxTopLeft(smoothed, extent: extent) else { return nil }
        return TracedRemoval(mask: smoothed, bbox: bbox, confident: false)
    }

    // MARK: - smoothed brushed-region raster (CoreGraphics — runs on the sim)

    /// A smoothed white mask over the brushed strokes: filled discs along each stroke (radius = the stroke's
    /// normalised radius x the image's longest side), blurred + thresholded so a fast flick reads as one soft
    /// blob rather than a chain of hard circles. Drawn TOP-LEFT so it aligns with `CIImage(cgImage:)` of the base.
    /// Returns a full-extent CIImage (black elsewhere). nil for a degenerate brush/size.
    static func smoothedBrushMask(brush: PersonBrushMask, imageSize: CGSize) -> CIImage? {
        let w = Int(imageSize.width), h = Int(imageSize.height)
        guard w > 0, h > 0, !brush.isEmpty else { return nil }
        let longest = max(imageSize.width, imageSize.height)

        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        // Draw with a TOP-LEFT origin (flip the default bottom-left CG context) so normalised (0,0) is top-left.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        for stroke in brush.strokes where !stroke.points.isEmpty {
            let rPx = max(stroke.radius * longest, 2)
            for p in stroke.points {
                let cx = p.x * imageSize.width, cy = p.y * imageSize.height
                ctx.fillEllipse(in: CGRect(x: cx - rPx, y: cy - rPx, width: rPx * 2, height: rPx * 2))
            }
        }
        guard let cg = ctx.makeImage() else { return nil }
        let extent = CGRect(x: 0, y: 0, width: imageSize.width, height: imageSize.height)
        let blurR = max(longest * 0.01, 2)
        // CLEANER FALLBACK (item 5c): a morphological CLOSE (dilate then erode) knits the per-sample discs of a
        // fast flick into one solid blob and fills the small gaps between them BEFORE the blur+threshold — so the
        // fallback mask reads as a coherent region, not a lumpy chain of circles. Net size is preserved (the
        // erode undoes the dilate's growth); only the interior gaps close.
        let closeR = max(longest * 0.012, 2)
        let smoothed = CIImage(cgImage: cg)
            .applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": closeR])
            .applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": closeR])
            .cropped(to: extent)
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurR])
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.4])
            .cropped(to: extent)
        // Normalise onto an opaque black full-extent canvas (the blur bleeds a transparent skirt past the extent).
        let black = CIImage(color: .black).cropped(to: extent)
        return smoothed.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: black])
            .cropped(to: extent)
    }

    // MARK: - measurement helpers (CoreImage render — runs on the sim)

    /// The fraction of the brushed ROI covered by the mask's white pixels. Crops the mask to the ROI, renders it
    /// small, and counts white / total. `roi` is TOP-LEFT full-res pixels; the mask is upright once rendered, so
    /// the crop is converted to CoreImage (bottom-left) space first.
    static func whiteCoverage(of mask: CIImage, withinTopLeftROI roi: CGRect, imageSize: CGSize) -> Double {
        let ciROI = CGRect(x: roi.minX, y: imageSize.height - roi.maxY, width: roi.width, height: roi.height)
        let side = 64
        let scaleX = CGFloat(side) / max(roi.width, 1), scaleY = CGFloat(side) / max(roi.height, 1)
        let cropped = mask.cropped(to: ciROI)
            .transformed(by: CGAffineTransform(translationX: -ciROI.minX, y: -ciROI.minY))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        guard let buffer = makeGrayBuffer(width: side, height: side) else { return 0 }
        sharedObscurerContext.render(cropped, to: buffer,
                                     bounds: CGRect(x: 0, y: 0, width: side, height: side),
                                     colorSpace: CGColorSpaceCreateDeviceGray())
        return whiteFraction(buffer)
    }

    /// The mask's white-pixel bounding box in TOP-LEFT full-res pixels (the `FaceRecord.rect` convention). Renders
    /// the mask into a bounded working raster (upright — row 0 = top), scans for white, scales back up. nil when
    /// the mask is empty.
    static func maskBBoxTopLeft(_ mask: CIImage, extent: CGRect) -> CGRect? {
        let W = extent.width, H = extent.height
        let workSide: CGFloat = 256
        let scale = min(1, workSide / max(W, H))
        let workW = max(1, Int(W * scale)), workH = max(1, Int(H * scale))
        guard let buffer = makeGrayBuffer(width: workW, height: workH) else { return nil }
        sharedObscurerContext.render(mask.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
                                     to: buffer, bounds: CGRect(x: 0, y: 0, width: workW, height: workH),
                                     colorSpace: CGColorSpaceCreateDeviceGray())
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var minX = workW, maxX = -1, minR = workH, maxR = -1
        for r in 0..<workH {
            let row = ptr + r * stride
            for x in 0..<workW where row[x] > 127 {
                if x < minX { minX = x }; if x > maxX { maxX = x }
                if r < minR { minR = r }; if r > maxR { maxR = r }
            }
        }
        guard maxX >= minX, maxR >= minR else { return nil }
        // The render is upright (row 0 = top), so buffer rows map straight to TOP-LEFT y — no flip.
        let inv = 1 / scale
        return CGRect(x: CGFloat(minX) * inv, y: CGFloat(minR) * inv,
                      width: CGFloat(maxX - minX + 1) * inv, height: CGFloat(maxR - minR + 1) * inv)
            .intersection(extent)
    }

    private static func whiteFraction(_ buffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var white = 0
        for r in 0..<h {
            let row = ptr + r * stride
            for x in 0..<w where row[x] > 127 { white += 1 }
        }
        let total = w * h
        return total > 0 ? Double(white) / Double(total) : 0
    }

    private static func makeGrayBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_OneComponent8,
                            attrs as CFDictionary, &pb)
        return pb
    }
}
