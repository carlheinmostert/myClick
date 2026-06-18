import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

/// THE PRIVACY-CRITICAL coverage proof for the reduced-resolution segmentation (the burst-memory fix).
///
/// The fix runs `VNGeneratePersonSegmentation` on a downscaled INPUT (≤ ~2MP) to shrink Vision's working
/// set, then scales the mask back up to full resolution. A downscaled-then-upscaled mask is COARSE: its
/// silhouette edge can sit up to one low-res-pixel-block INSIDE where a true full-res segmentation would
/// draw it. To make that safe, `SegmentationObscurer` DILATES the upscaled silhouette outward by that
/// worst-case block size, so the result is a guaranteed SUPERSET of the full-res mask.
///
/// THE INVARIANT THESE TESTS PIN: every pixel a full-resolution segmentation would have covered is STILL
/// covered after downscale + dilation — coverage >= the full-res baseline, NEVER less. If this ever fails,
/// the downscale must NOT ship (lever 2 — the in-flight cap — stands alone).
final class SegmentationDownscaleCoverageTests: XCTestCase {

    // MARK: - The dilation radius math (pure)

    /// A 12MP 4:3 still (4032x3024) is downscaled by the segmenter to a 1536 longest side, so each low-res
    /// mask pixel covers 4032/1536 = 2.625 full-res px. The dilation must be at LEAST that block size so the
    /// upscaled-coarse edge can be pulled back out past where a full-res mask sat. (Plus the safety margin.)
    func test_dilationRadius_coversWorstCaseBlock_for12MPStill() {
        let r = SegmentationObscurer.silhouetteDilationRadius(imageWidth: 4032, imageHeight: 3024)
        let scale = 1536.0 / 4032.0
        let block = (1.0 / scale)                 // ~2.625 full-res px per low-res pixel
        XCTAssertGreaterThanOrEqual(r, block,
            "dilation must cover the worst-case per-pixel block so the coarse mask is a superset")
        // And it must carry the safety margin on top of the (ceiled) block.
        XCTAssertGreaterThanOrEqual(r, block.rounded(.up) + 1.0)
    }

    /// A still already at or below the segmenter's longest-side cap is NOT downscaled, so its mask is already
    /// full-res and needs no dilation — the radius is 0 (the path is byte-for-byte the old behaviour there).
    func test_dilationRadius_isZero_whenStillFitsWithoutDownscale() {
        let r = SegmentationObscurer.silhouetteDilationRadius(imageWidth: 1200, imageHeight: 900)
        XCTAssertEqual(r, 0, "no downscale -> no coarsening -> no dilation needed")
    }

    // MARK: - End-to-end coverage superset (rendered pixels)

    /// A fake segmenter returning a vertical half-plane silhouette: white (person) for x >= `edgeX`, black
    /// otherwise. Two instances model the two paths — a crisp full-res edge, and a COARSENED edge pulled
    /// `inwardPx` to the right (toward the person), which is exactly how a downscaled-then-upscaled mask can
    /// erode the silhouette boundary inward.
    private struct HalfPlaneSegmenter: PersonSegmenting {
        let edgeX: CGFloat
        func silhouetteMask(for image: CGImage) -> CIImage? {
            let w = CGFloat(image.width), h = CGFloat(image.height)
            // White person region to the RIGHT of edgeX; black to the left. CIImage colour fills are
            // infinite-extent, so crop the white half-plane to the person side and lay it over black.
            let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            let white = CIImage(color: .white).cropped(to: CGRect(x: edgeX, y: 0, width: w - edgeX, height: h))
            return white.applyingFilter("CISourceOverCompositing",
                                        parameters: [kCIInputBackgroundImageKey: black])
        }
    }

    /// Solid mid-grey so a blur of the region visibly changes pixels we can read as "covered". (A flat colour
    /// has nothing to mix, so this fixture is textured: vertical stripes give the blur something to smear.)
    private func stripes(width w: Int, height h: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in stride(from: 0, to: w, by: 8) {
            let on = (x / 8) % 2 == 0
            ctx.setFillColor(CGColor(red: on ? 0.9 : 0.1, green: on ? 0.2 : 0.8, blue: 0.5, alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 8, height: h))
        }
        return ctx.makeImage()!
    }

    private func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let cs = CGColorSpaceCreateDeviceRGB()
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
        return px
    }

    private func changed(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        for i in 0..<4 where abs(Int(a[i]) - Int(b[i])) > 6 { return true }
        return false
    }

    /// THE SUPERSET PROOF. Render the SAME image two ways through `SegmentationObscurer`:
    ///   - FULL-RES reference: a crisp silhouette edge (no coarsening).
    ///   - COARSE+DILATED: the edge eroded inward by `inwardPx` (modelling the downscale-upscale loss), then
    ///     dilated by a radius >= `inwardPx`.
    /// Assert: every pixel the FULL-RES path covered (changed) is ALSO covered by the coarse+dilated path.
    /// This is the privacy invariant — coverage can only grow, never shrink, under the downscale.
    func test_coarseDilatedMask_coversSupersetOfFullResMask() {
        let w = 240, h = 160
        let img = stripes(width: w, height: h)
        // A wide face box that STRADDLES the silhouette edge, so the head-region intersection keeps the
        // silhouette band the dilation acts on (a band entirely outside the head region would be clipped to
        // black in both paths and the dilation would be untestable). The edge sits well inside the box.
        let box = CGRect(x: 60, y: 40, width: 130, height: 80)

        let edgeX: CGFloat = 110       // inside the box's x-range [60, 190]
        let inwardPx: CGFloat = 6      // how far the coarse edge erodes toward the person

        // FULL-RES reference: crisp edge, NO dilation (radius 0 for a small image anyway).
        let full = SegmentationObscurer(segmenter: HalfPlaneSegmenter(edgeX: edgeX))
        // COARSE: edge pulled inward by inwardPx, with a dilation radius that MORE than covers it. The small
        // fixture would get radius 0 from the size-derived rule, so inject an explicit margin >= inwardPx to
        // model the 12MP downscale's dilation at test scale.
        var coarse = SegmentationObscurer(segmenter: HalfPlaneSegmenter(edgeX: edgeX + inwardPx))
        coarse.silhouetteDilationSafetyMargin = Double(inwardPx) + 2

        // The size-derived radius is 0 here, so drive the dilation through the obscurer's own path by
        // rendering with an explicit radius. Re-create obscure() coverage by reading the rendered output.
        guard let fullOut = full.renderForCoverageTest(img, blurring: [box], forcedDilation: 0),
              let coarseOut = coarse.renderForCoverageTest(img, blurring: [box],
                                                           forcedDilation: Double(inwardPx) + 2) else {
            return XCTFail("obscure render returned nil")
        }

        // Sample a grid; every pixel covered by full-res must be covered by coarse+dilated.
        var fullCovered = 0
        var supersetHolds = true
        for y in stride(from: 4, to: h - 4, by: 4) {
            for x in stride(from: 4, to: w - 4, by: 4) {
                let o = pixel(img, x, y)
                let f = changed(pixel(fullOut, x, y), o)
                let c = changed(pixel(coarseOut, x, y), o)
                if f {
                    fullCovered += 1
                    if !c { supersetHolds = false }
                }
            }
        }
        XCTAssertGreaterThan(fullCovered, 0, "the full-res path must cover SOME pixels for the test to mean anything")
        XCTAssertTrue(supersetHolds,
            "every pixel the full-res mask covered must remain covered under the coarse+dilated mask (coverage >= baseline)")
    }
}
