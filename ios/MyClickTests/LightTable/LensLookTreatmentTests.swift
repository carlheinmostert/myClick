import XCTest
import CoreGraphics
@testable import MyClick

/// The LIQUID-GLASS lens look (founder pivot, build 1526): the DISPLAYED lens preview is treated (rippling
/// refraction + brightness/saturation lift) at PRESENTATION time only. These tests pin the two halves of
/// that contract:
///   1. the treatment itself — same dimensions, genuinely different pixels, a NEW image whose source is
///      never mutated (so the engine's cached render / any shared CGImage stays pristine); and that it is
///      GATED — a treated copy exists only when a lens render is present (`treatment(for:)`);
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

    func test_parameters_stayInTheLiquidGlassEnvelope() {
        // Ripple is a PEEK, not destruction: moderate displacement so faces stay readable, broad blobs.
        XCTAssertTrue((0.01...0.05).contains(LensLookTreatment.displacementFraction),
                      "displacement stays moderate — a readable ripple, not a smear")
        XCTAssertTrue(LensLookTreatment.noiseBlurFraction >= 0.02,
                      "the displacement map is blurred to broad, liquid blobs (not grainy jitter)")
        // The glow is a LIFT, not a wash: subtle positive brightness, a gentle saturation bump.
        XCTAssertTrue((0.0...0.12).contains(LensLookTreatment.brightnessLift), "brightness lift stays subtle")
        XCTAssertTrue((1.0...1.3).contains(LensLookTreatment.saturationLift), "saturation lift stays gentle")
    }

    // MARK: 1b — the treatment is GATED on an active lens

    /// No lens active → no treatment. This is the pure expression of "the liquid-glass look is active only
    /// when a lens is active": the view drives `treatment(for:)` with the current lens render (nil = the
    /// base "As Taken" view), and a nil input yields nil out — the base view is never treated.
    func test_treatment_isNilWhenNoLensActive() {
        XCTAssertNil(LensLookTreatment.treatment(for: nil),
                     "with no lens render, there is nothing to treat — the base view stays untreated")
    }

    /// A lens render present → a treated copy is produced (same dimensions, different pixels), matching the
    /// direct `apply` path.
    func test_treatment_appliesWhenLensActive() throws {
        let lens = checkerboard(side: 96)
        let treated = try XCTUnwrap(LensLookTreatment.treatment(for: lens),
                                    "a present lens render IS treated")
        XCTAssertEqual(treated.width, lens.width)
        XCTAssertEqual(treated.height, lens.height)
        XCTAssertNotEqual(pixels(treated), pixels(lens),
                          "the liquid-glass treatment changes the presentation pixels when a lens is active")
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
        let engine = DestinationLensEngine(resolver: { _, _, _, _, _ in render })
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
