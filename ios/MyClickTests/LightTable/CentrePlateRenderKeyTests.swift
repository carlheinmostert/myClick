import XCTest
import CoreGraphics
@testable import MyClick

/// THE DoF-REFRESH FIX (device bug 1559): toggling depth-of-field on the centred Light Table photo rewrote the
/// frame's persisted render, but the centred plate kept the PRE-DoF pixels until an unrelated gesture forced a
/// SwiftUI body re-evaluation (the "pinch-zoom to see the blur" symptom). The plate is now keyed on
/// `CentrePlateRenderKey` (and the destination-lens path on `DestinationLensEngine.Key`), both of which fold
/// `dofApplied` into their identity so a toggle changes the identity and forces a fresh render.
///
/// The simulator cannot show the render, so these prove the LOGIC: flipping `dofApplied` changes the key.
final class CentrePlateRenderKeyTests: XCTestCase {

    /// A plain CGImage whose object identity backs `source` in the render key.
    private func image(side: Int = 8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    // MARK: CentrePlateRenderKey — the base ("As Taken") centred plate

    /// Flipping `dofApplied` — with the SAME source image, frame, and style — MUST change the key, so the
    /// centred plate remounts and the DoF render is shown immediately (the device bug's root cause).
    func test_centrePlateKey_changesWhenDofFlips_sameSource() {
        let frameID = UUID()
        let source = ObjectIdentifier(image())
        let off = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: false, styleToken: "watercolor")
        let on  = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: true,  styleToken: "watercolor")
        XCTAssertNotEqual(off, on, "a depth-of-field toggle must change the centred plate's render identity")
    }

    /// Identical inputs (incl. `dofApplied`) MUST compare equal — the plate does not remount for free, so a
    /// toggle back to the same state is a cache-warm re-toggle, not a churn.
    func test_centrePlateKey_equalForIdenticalInputs() {
        let frameID = UUID()
        let source = ObjectIdentifier(image())
        let a = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: true, styleToken: "mosaic.square")
        let b = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: true, styleToken: "mosaic.square")
        XCTAssertEqual(a, b, "identical render inputs must produce an identical identity")
    }

    /// A restyle (or any re-render that mints a new source image) also changes the identity, so the base plate
    /// refreshes on those edits too — the same class of change DoF exposed.
    func test_centrePlateKey_changesOnSourceAndStyle() {
        let frameID = UUID()
        let s1 = ObjectIdentifier(image())
        let s2 = ObjectIdentifier(image())
        let base = CentrePlateRenderKey(frameID: frameID, source: s1, dofApplied: false, styleToken: "watercolor")
        let restyled = CentrePlateRenderKey(frameID: frameID, source: s1, dofApplied: false, styleToken: "dots")
        let rerendered = CentrePlateRenderKey(frameID: frameID, source: s2, dofApplied: false, styleToken: "watercolor")
        XCTAssertNotEqual(base, restyled, "a style change must change the render identity")
        XCTAssertNotEqual(base, rerendered, "a new source image (re-render / hydration) must change the render identity")
    }

    // MARK: DestinationLensEngine.Key — the destination-lens centred plate

    /// The destination-lens path: with everything else held equal, flipping `dofApplied` MUST change the lens
    /// cache key so a pre-DoF cached lens render is unaddressable for a DoF selection (build 1521 covenant).
    func test_lensKey_changesWhenDofFlips_sameInputs() {
        let source = image()
        let photo = UUID(), destination = UUID()
        let noDoF = DestinationLensEngine.Key(photoID: photo, destinationID: destination, style: .mosaic(.square),
                                              faces: [], distribute: [:], reviewed: source, dofApplied: false)
        let doF = DestinationLensEngine.Key(photoID: photo, destinationID: destination, style: .mosaic(.square),
                                            faces: [], distribute: [:], reviewed: source, dofApplied: true)
        XCTAssertNotEqual(noDoF, doF, "a depth-of-field toggle must invalidate the cached destination-lens render")
    }

    /// The default is DoF-off, and two off-keys with identical inputs compare equal (no spurious invalidation).
    func test_lensKey_defaultsToDofOff_andIsStable() {
        let source = image()
        let photo = UUID(), destination = UUID()
        let defaulted = DestinationLensEngine.Key(photoID: photo, destinationID: destination, style: .mosaic(.square),
                                                  faces: [], distribute: [:], reviewed: source)
        let explicitOff = DestinationLensEngine.Key(photoID: photo, destinationID: destination, style: .mosaic(.square),
                                                    faces: [], distribute: [:], reviewed: source, dofApplied: false)
        XCTAssertEqual(defaulted, explicitOff, "the DoF flag defaults to off and must not perturb the key")
    }
}
