import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MyClick

/// Round-trip coverage for `CapturedFrame`, the compressed-hold capture wrapper (the rapid-fire burst memory
/// fix). The contract under test: `.compressed(data:orientation:)` holds the output's compressed bytes plus the
/// upright `CGImagePropertyOrientation`, and `decode()` re-decodes the bytes and BAKES IN that orientation so the
/// produced `CGImage` is the same upright frame the old eager `cgImage(from photo:)` path produced. `.seeded`
/// hands its image straight back. A corrupt/empty representation decodes to nil (fail-closed).
///
/// These build a known CGImage with an asymmetric corner marker, JPEG-encode it (standing in for
/// `AVCapturePhoto.fileDataRepresentation()`), wrap it as `.compressed`, and assert the decode preserves
/// dimensions AND applies the orientation — proven by reading back where the bright marker lands, so a dropped or
/// identity orientation is caught by pixel, not just by size.
///
/// COORDINATE CONVENTION (kept deliberately simple and consistent): both the fixture builder and the pixel reader
/// use `CGContext`'s native bottom-left origin and apply NO y-flip. So "marker at context (0,0)" and the reader's
/// corner sampler speak the same language. The exact landing corners under each orientation were verified on
/// device-class CoreImage rather than reasoned about — the values below are the observed truth.
final class CapturedFrameTests: XCTestCase {

    // MARK: Fixtures

    /// A non-square RGBA image: a near-black field with a bright WHITE quarter-block whose lower-left origin is at
    /// context `(originX, originY)`. Non-square so a 90deg orientation visibly swaps width<->height; the marker so
    /// applying (vs dropping) the orientation moves the bright block to a different corner.
    private func marked(width: Int, height: Int, markerOriginX: Int, markerOriginY: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let mw = max(1, width / 4), mh = max(1, height / 4)
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: markerOriginX, y: markerOriginY, width: mw, height: mh))
        return ctx.makeImage()!
    }

    /// JPEG-encode a CGImage to `Data` — stands in for the output's `fileDataRepresentation()` compressed bytes.
    private func jpegData(_ image: CGImage) -> Data {
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest), "JPEG encode of fixture failed")
        return out as Data
    }

    private enum ReaderCorner { case lowerLeft, lowerRight, upperLeft, upperRight }

    /// Average luminance (0..1) over one corner of a decoded `CGImage`, read straight from its pixel buffer in the
    /// SAME bottom-left context convention the fixture uses (no y-flip). Corners are named in that convention:
    /// `.lowerLeft` = small x, small y; `.upperLeft` = small x, large y.
    private func cornerLuma(of image: CGImage, _ corner: ReaderCorner) -> CGFloat {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sw = max(1, w / 4), sh = max(1, h / 4)
        let x0 = (corner == .lowerLeft || corner == .upperLeft) ? 0 : w - sw
        let y0 = (corner == .lowerLeft || corner == .lowerRight) ? 0 : h - sh
        var sum: CGFloat = 0, n = 0
        for y in y0..<(y0 + sh) {
            for x in x0..<(x0 + sw) {
                let i = (y * w + x) * 4
                let r = CGFloat(px[i]), g = CGFloat(px[i + 1]), b = CGFloat(px[i + 2])
                sum += (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
                n += 1
            }
        }
        return n == 0 ? 0 : sum / CGFloat(n)
    }

    // MARK: .compressed round-trip — dimensions

    func test_compressed_upRoundTrip_preservesDimensions() throws {
        let original = marked(width: 64, height: 48, markerOriginX: 0, markerOriginY: 0)  // non-square
        let frame = CapturedFrame.compressed(data: jpegData(original), orientation: .up, depthPayload: nil)
        let decoded = try XCTUnwrap(frame.decode(), "decode of a valid .up representation must not be nil")
        XCTAssertEqual(decoded.width, 64)   // .up is identity
        XCTAssertEqual(decoded.height, 48)
    }

    func test_compressed_rightRoundTrip_swapsDimensions() throws {
        // A .right (90deg) orientation is the real portrait-back capture value (CameraOrientationTests pins it).
        // Applying it must SWAP width<->height — proving decode() bakes the orientation in rather than handing
        // back the raw landscape buffer.
        let original = marked(width: 64, height: 48, markerOriginX: 0, markerOriginY: 0)
        let frame = CapturedFrame.compressed(data: jpegData(original), orientation: .right, depthPayload: nil)
        let decoded = try XCTUnwrap(frame.decode())
        XCTAssertEqual(decoded.width, 48, "a 90deg orientation must swap width->height")
        XCTAssertEqual(decoded.height, 64, "a 90deg orientation must swap height->width")
    }

    // MARK: .compressed round-trip — orientation actually applied (upright pixels)

    func test_compressed_upRoundTrip_keepsMarkerInPlace() throws {
        // Identity orientation: a marker at context (0,0) reads back in the upper-left corner (CGContext.draw of a
        // CGImage lands it there) and must STAY there. This guards the pixel-fidelity half of the contract — the
        // decode reproduces the frame, not a blank/garbled image.
        let original = marked(width: 64, height: 48, markerOriginX: 0, markerOriginY: 0)
        let frame = CapturedFrame.compressed(data: jpegData(original), orientation: .up, depthPayload: nil)
        let decoded = try XCTUnwrap(frame.decode())
        let marker = cornerLuma(of: decoded, .upperLeft)
        let opposite = cornerLuma(of: decoded, .lowerRight)
        XCTAssertGreaterThan(marker, 0.6, "the bright marker must survive the round-trip in its corner")
        XCTAssertLessThan(opposite, 0.3, "the opposite corner must stay dark")
        XCTAssertGreaterThan(marker - opposite, 0.4, "marker corner must be clearly brighter than the opposite")
    }

    func test_compressed_rightRoundTrip_rotatesMarkerUpright() throws {
        // The load-bearing orientation assertion. A marker at context (0,0) — read-back upper-left under .up —
        // rotates to the LOWER-LEFT under .right (verified empirically), and the frame becomes 48x64 portrait. If
        // decode() dropped the orientation it would stay upper-left AND keep the 64x48 size; this catches that by
        // pixel, not just by size.
        let original = marked(width: 64, height: 48, markerOriginX: 0, markerOriginY: 0)
        let frame = CapturedFrame.compressed(data: jpegData(original), orientation: .right, depthPayload: nil)
        let decoded = try XCTUnwrap(frame.decode())
        XCTAssertEqual(decoded.width, 48)
        XCTAssertEqual(decoded.height, 64)
        let rotatedTo = cornerLuma(of: decoded, .lowerLeft)
        let wouldBeIfDropped = cornerLuma(of: decoded, .upperLeft)
        XCTAssertGreaterThan(rotatedTo, 0.6, "under .right the marker must rotate to the lower-left corner")
        XCTAssertGreaterThan(rotatedTo - wouldBeIfDropped, 0.4,
                             "the marker must NOT remain upper-left — that would mean the orientation was dropped")
    }

    // MARK: Corrupt / empty representation -> nil (fail-closed)

    func test_compressed_garbageBytes_decodesToNil() {
        let frame = CapturedFrame.compressed(data: Data([0x00, 0x01, 0x02, 0x03]), orientation: .up, depthPayload: nil)
        XCTAssertNil(frame.decode(), "a non-image byte run must fail-closed to nil, not crash or return blank")
    }

    func test_compressed_emptyData_decodesToNil() {
        let frame = CapturedFrame.compressed(data: Data(), orientation: .up, depthPayload: nil)
        XCTAssertNil(frame.decode(), "an empty representation must fail-closed to nil")
    }

    // MARK: .seeded passthrough — the SimRig backing returns its image directly (no decode)

    func test_seeded_decodeReturnsSameImageDimensions() throws {
        let seed = marked(width: 40, height: 72, markerOriginX: 0, markerOriginY: 0)
        let frame = CapturedFrame.seeded(cgImage: seed, depthPayload: nil)
        let decoded = try XCTUnwrap(frame.decode(), ".seeded must always decode to its backing image")
        XCTAssertEqual(decoded.width, 40)
        XCTAssertEqual(decoded.height, 72)
    }

    // MARK: placeholderProxy — cheap proxy keeps the upright aspect ratio, capped small

    func test_compressed_placeholderProxy_keepsUprightAspect() throws {
        // The proxy is a downscaled thumbnail used only to SIZE the review placeholder; it must still apply the
        // orientation so its aspect matches the final upright card. A .right proxy of a 64x48 landscape source is
        // a portrait (taller-than-wide) thumbnail.
        let original = marked(width: 64, height: 48, markerOriginX: 0, markerOriginY: 0)
        let frame = CapturedFrame.compressed(data: jpegData(original), orientation: .right, depthPayload: nil)
        let proxy = try XCTUnwrap(frame.placeholderProxy(), "proxy of a valid representation must not be nil")
        XCTAssertGreaterThan(proxy.height, proxy.width, "the .right proxy must be upright (portrait) like the card")
        XCTAssertLessThanOrEqual(max(proxy.width, proxy.height), 256, "proxy longest side is capped small")
    }

    func test_seeded_placeholderProxy_returnsSeededImage() throws {
        let seed = marked(width: 30, height: 30, markerOriginX: 0, markerOriginY: 0)
        let frame = CapturedFrame.seeded(cgImage: seed, depthPayload: nil)
        let proxy = try XCTUnwrap(frame.placeholderProxy())
        XCTAssertEqual(proxy.width, 30)
        XCTAssertEqual(proxy.height, 30)
    }
}
