import XCTest
import CoreImage
import CoreGraphics
@testable import MyClick

/// The brush-to-trace target builder (person-removal v2, spec section 4.2). Positive person segmentation is
/// device-truth (the sim can't segment synthetic images), so the CONFIDENCE decision, the SNAP wiring (with an
/// injected fake masker), and the smoothed-brush RASTER (CoreGraphics, runs on the sim) are proven here.
final class RemovalBrushTracerTests: XCTestCase {
    private let side = 200
    private var image: CGImage { TestBuffers.cgImage(side: 200) }
    private var imageSize: CGSize { CGSize(width: side, height: side) }

    /// A fake instance masker whose ROI-scoped result is injectable, so the snap-vs-fallback branch is testable
    /// without Vision. `roiScopedMask` returns `scoped`; `keptUnionMask` is unused here.
    private struct FakeInstanceMasker: PersonInstanceMasking {
        var scoped: CIImage?
        func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? { nil }
        func roiScopedMask(in image: CGImage, roi: CGRect) -> CIImage? { scoped }
    }

    /// A white rectangle in CoreImage (bottom-left) space on a black full-extent canvas — a synthetic silhouette.
    private func whiteRectCI(_ rect: CGRect) -> CIImage {
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        return CIImage(color: .white).cropped(to: rect)
            .composited(over: CIImage(color: .black).cropped(to: extent)).cropped(to: extent)
    }

    /// A brush dab over the image centre with a radius that spans ~40% of the longest side.
    private func centreBrush() -> PersonBrushMask {
        PersonBrushMask(strokes: [.dab(atNormalized: CGPoint(x: 0.5, y: 0.5), radius: 0.2)])
    }

    // MARK: - confidence decision (pure)

    func testIsConfidentBand() {
        XCTAssertFalse(RemovalBrushTracer.isConfident(coverageInROI: 0.0), "empty -> not a person")
        XCTAssertFalse(RemovalBrushTracer.isConfident(coverageInROI: 0.01), "a speck -> not confident")
        XCTAssertTrue(RemovalBrushTracer.isConfident(coverageInROI: 0.5), "half the ROI -> a plausible body")
        XCTAssertFalse(RemovalBrushTracer.isConfident(coverageInROI: 1.0), "the WHOLE ROI -> grabbed background")
        XCTAssertTrue(RemovalBrushTracer.isConfident(coverageInROI: RemovalBrushTracer.minCoverage))
        XCTAssertTrue(RemovalBrushTracer.isConfident(coverageInROI: RemovalBrushTracer.maxCoverage))
    }

    /// Item 5b — the ceiling was raised (0.97 -> 0.99): a well-brushed, nearly-complete body is no longer
    /// rejected for being "too complete". 0.98 is now confident; a segmentation that swallows the whole ROI
    /// (1.0) still fails closed.
    func testConfidenceCeilingAcceptsANearlyCompleteBody() {
        XCTAssertTrue(RemovalBrushTracer.isConfident(coverageInROI: 0.98), "a nearly-complete body is confident")
        XCTAssertFalse(RemovalBrushTracer.isConfident(coverageInROI: 1.0), "swallowing the whole ROI still fails")
    }

    // MARK: - grown segmentation ROI (item 5a)

    func testExpandedROIGrowsBeyondBrushWithExtraBelow() {
        // A small central brushed box grows outward on every side (a partial brush captures the whole instance),
        // with extra room BELOW for a standing body, clamped to the image.
        let roi = CGRect(x: 80, y: 80, width: 40, height: 40)
        let grown = RemovalBrushTracer.expandedROI(roi, imageSize: imageSize)
        XCTAssertLessThan(grown.minX, roi.minX, "grows left")
        XCTAssertLessThan(grown.minY, roi.minY, "grows up")
        XCTAssertGreaterThan(grown.maxX, roi.maxX, "grows right")
        XCTAssertGreaterThan(grown.maxY, roi.maxY, "grows down")
        // Extra room below: the downward growth exceeds the upward growth.
        XCTAssertGreaterThan(roi.maxY.distance(to: grown.maxY), roi.minY.distance(to: grown.minY),
                             "a standing body gets more room below the brush than above")
        // Clamped inside the image.
        XCTAssertGreaterThanOrEqual(grown.minX, 0)
        XCTAssertGreaterThanOrEqual(grown.minY, 0)
        XCTAssertLessThanOrEqual(grown.maxX, CGFloat(side))
        XCTAssertLessThanOrEqual(grown.maxY, CGFloat(side))
    }

    func testExpandedROIClampsToImageBounds() {
        // A brush near the edge can't grow past the image.
        let roi = CGRect(x: 0, y: 0, width: 30, height: 30)
        let grown = RemovalBrushTracer.expandedROI(roi, imageSize: imageSize)
        XCTAssertGreaterThanOrEqual(grown.minX, 0)
        XCTAssertGreaterThanOrEqual(grown.minY, 0)
        XCTAssertLessThanOrEqual(grown.maxX, CGFloat(side))
        XCTAssertLessThanOrEqual(grown.maxY, CGFloat(side))
    }

    // MARK: - SNAP to a confident ROI-scoped silhouette

    func testSnapsToConfidentScopedSilhouette() {
        // The brushed ROI is ~[60,140]^2 (top-left px). A white silhouette covering roughly half of it in CI
        // space -> confident coverage -> snap, confident == true, bbox non-empty inside the image.
        let scoped = whiteRectCI(CGRect(x: 70, y: 70, width: 60, height: 60))
        let tracer = RemovalBrushTracer(masker: FakeInstanceMasker(scoped: scoped))
        guard let traced = tracer.trace(brush: centreBrush(), in: image) else {
            return XCTFail("expected a traced target from a confident scoped mask")
        }
        XCTAssertTrue(traced.confident, "a confident scoped mask snaps to the silhouette")
        XCTAssertFalse(traced.bbox.isEmpty)
        XCTAssertGreaterThanOrEqual(traced.bbox.minX, 0)
        XCTAssertLessThanOrEqual(traced.bbox.maxX, CGFloat(side))
    }

    // MARK: - FALL BACK to the smoothed brushed region

    func testFallsBackToSmoothedBrushWhenSegmentationUnconfident() {
        // Segmentation returns nothing -> fall back to a smoothed raster of the brushed region (confident false).
        let tracer = RemovalBrushTracer(masker: FakeInstanceMasker(scoped: nil))
        guard let traced = tracer.trace(brush: centreBrush(), in: image) else {
            return XCTFail("expected a smoothed-brush fallback target")
        }
        XCTAssertFalse(traced.confident, "no confident segmentation -> smoothed brush region")
        // The smoothed blob is centred on the brushed disc (~[60,140]).
        XCTAssertTrue(traced.bbox.contains(CGPoint(x: 100, y: 100)), "the smoothed target covers the brushed centre")
    }

    func testFallsBackWhenScopedMaskGrabsTheWholeROI() {
        // A scoped mask that fills the WHOLE image (coverage ~1.0) is NOT confident -> smoothed fallback.
        let scoped = whiteRectCI(CGRect(x: 0, y: 0, width: side, height: side))
        let tracer = RemovalBrushTracer(masker: FakeInstanceMasker(scoped: scoped))
        guard let traced = tracer.trace(brush: centreBrush(), in: image) else {
            return XCTFail("expected a fallback when the scoped mask over-covers")
        }
        XCTAssertFalse(traced.confident)
    }

    func testEmptyBrushTracesNothing() {
        let tracer = RemovalBrushTracer(masker: FakeInstanceMasker(scoped: nil))
        XCTAssertNil(tracer.trace(brush: PersonBrushMask(), in: image), "an empty brush is fail-closed nil")
    }

    // MARK: - smoothed raster geometry (CoreGraphics)

    func testSmoothedBrushMaskProducesWholeBodyBBoxOverStroke() {
        // A vertical stroke down the middle -> a tall whole-body-ish mask, not a head speck.
        let stroke = PersonBrushMask.Stroke(
            points: [CGPoint(x: 0.5, y: 0.2), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.8)], radius: 0.08)
        let brush = PersonBrushMask(strokes: [stroke])
        guard let mask = RemovalBrushTracer.smoothedBrushMask(brush: brush, imageSize: imageSize),
              let bbox = RemovalBrushTracer.maskBBoxTopLeft(mask, extent: CGRect(x: 0, y: 0, width: side, height: side))
        else { return XCTFail("expected a smoothed mask + bbox") }
        XCTAssertGreaterThan(bbox.height, CGFloat(side) * 0.4, "the stroke traces a tall (whole-body) region")
        XCTAssertTrue(bbox.contains(CGPoint(x: 100, y: 100)))
    }
}
