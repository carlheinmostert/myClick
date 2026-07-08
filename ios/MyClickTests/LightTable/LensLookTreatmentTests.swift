import XCTest
import CoreGraphics
@testable import MyClick

/// The "photo under glass" lens look (founder pivot, 2026-07-08): the DISPLAYED lens preview is treated
/// (centre bump + faint vignette) at PRESENTATION time only. These tests pin the two halves of that
/// contract:
///   1. the treatment itself — same dimensions, genuinely different pixels, a NEW image whose source is
///      never mutated (so the engine's cached render / any shared CGImage stays pristine);
///   2. THE INVARIANT THAT MATTERS — the seal path's output bytes are the untreated reviewed render:
///      `StreamSharedCopy.build` (the publish pipeline's masking step, fed from
///      `EncryptedPocketStore.sealableReviewedCopy`) provably carries no lens-look treatment, while the
///      treated preview of the very same render visibly differs.
final class LensLookTreatmentTests: XCTestCase {

    // MARK: Fixtures

    /// A STRUCTURED image (checkerboard) — a solid fill would survive a distortion unchanged, hiding a
    /// treatment that silently no-ops.
    private func checkerboard(side: Int, cell: Int = 8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for row in 0..<(side / cell) {
            for col in 0..<(side / cell) where (row + col) % 2 == 0 {
                ctx.fill(CGRect(x: col * cell, y: row * cell, width: cell, height: cell))
            }
        }
        return ctx.makeImage()!
    }

    /// The image's raw RGBA bytes via a fresh bitmap draw — the comparable pixel fingerprint.
    private func pixels(_ image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return data
    }

    // MARK: 1 — the treatment

    func test_apply_preservesPixelDimensions() throws {
        let source = checkerboard(side: 96)
        let treated = try XCTUnwrap(LensLookTreatment.apply(to: source))
        XCTAssertEqual(treated.width, source.width)
        XCTAssertEqual(treated.height, source.height)
    }

    func test_apply_producesNewImage_withVisiblyDifferentPixels() throws {
        let source = checkerboard(side: 96)
        let treated = try XCTUnwrap(LensLookTreatment.apply(to: source))
        XCTAssertFalse(treated === source, "the treatment renders a NEW image, never the input")
        XCTAssertNotEqual(pixels(treated), pixels(source),
                          "bump + vignette must actually change the presentation pixels")
    }

    func test_apply_neverMutatesTheSourceImage() throws {
        let source = checkerboard(side: 96)
        let before = pixels(source)
        _ = try XCTUnwrap(LensLookTreatment.apply(to: source))
        XCTAssertEqual(pixels(source), before,
                       "the source render (the engine's cached, seal-relevant pixels) stays untouched")
    }

    func test_parameters_stayInTheApprovedRange() {
        // The founder brief's envelope: scale 0.08–0.15, radius ~0.8x min dimension, vignette faint.
        XCTAssertTrue((0.08...0.15).contains(LensLookTreatment.bumpScale))
        XCTAssertEqual(LensLookTreatment.bumpRadiusFraction, 0.8, accuracy: 0.15)
        XCTAssertTrue(LensLookTreatment.vignetteIntensity <= 0.7, "vignette stays faint")
    }

    // MARK: 2 — the seal path is untreated (the hard line)

    /// The publish pipeline's bytes are the reviewed render EXACTLY (all-consented short-circuit) — while
    /// the treated PREVIEW of that same render differs. If anyone ever routed the treated presentation into
    /// the seal path, the byte-equality half of this test would fail.
    func test_sealedBytes_areTheUntreatedReviewedRender_whileThePreviewIsTreated() throws {
        let source = checkerboard(side: 96)
        let consented = UUID()
        let face = FaceRecord(rect: CGRect(x: 0, y: 0, width: 10, height: 10), isMatch: true,
                              isHidden: false, source: "detected", shape: "rect", name: nil,
                              personID: consented)
        let reviewedJPEG = try ImageCodec.encodeJPEG(source)

        // The REAL seal-path masking step, as SupabaseStreamRelayApiClient drives it.
        let sealed = try StreamSharedCopy().build(reviewedJPEG: reviewedJPEG, faces: [face],
                                                  distributeByPerson: [consented: true],
                                                  style: .mosaic(.square))
        XCTAssertEqual(sealed.jpeg, reviewedJPEG,
                       "sealed bytes are the reviewed render — no lens-look treatment anywhere in the path")

        // The on-screen lens preview of the SAME render IS treated — and visibly differs from the sealed copy.
        let sealedRender = try ImageCodec.decode(sealed.jpeg)
        let treatedPreview = try XCTUnwrap(LensLookTreatment.apply(to: sealedRender))
        XCTAssertNotEqual(pixels(treatedPreview), pixels(sealedRender),
                          "the preview treatment is real, and provably absent from the sealed bytes")
    }

    /// The engine's cache — the only shared holder of lens renders — keeps serving the UNTREATED instance
    /// after the view derives a treated presentation copy from it.
    @MainActor
    func test_engineCache_staysUntreated_afterPreviewTreatment() async throws {
        let source = checkerboard(side: 32)
        let render = checkerboard(side: 96)
        let engine = DestinationLensEngine(resolver: { _, _, _, _ in render })
        let key = DestinationLensEngine.Key(photoID: UUID(), destinationID: UUID(),
                                            style: .mosaic(.square), faces: [], distribute: [:],
                                            reviewed: source)
        engine.request(key, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        var attempts = 0
        while engine.image(for: key) == nil, attempts < 200 { await Task.yield(); attempts += 1 }
        let cached = try XCTUnwrap(engine.image(for: key))

        _ = try XCTUnwrap(LensLookTreatment.apply(to: cached))

        XCTAssertTrue(engine.image(for: key) === cached,
                      "treating the presentation never swaps or mutates the engine's cached render")
        XCTAssertTrue(cached === render, "the cache holds the resolver's untreated output")
    }
}
