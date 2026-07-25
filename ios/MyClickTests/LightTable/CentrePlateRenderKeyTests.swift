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

    /// An ERASE (person-removal v2) changes `removedCount`, so the centred plate remounts immediately and shows
    /// the person gone — no unrelated pinch needed (requirement 5). Same source/frame/style, one more removed.
    func test_centrePlateKey_changesWhenAPersonIsRemoved() {
        let frameID = UUID()
        let source = ObjectIdentifier(image())
        let before = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: false,
                                          styleToken: "watercolor", dofBrushFingerprint: 0, removedCount: 0)
        let after  = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: false,
                                          styleToken: "watercolor", dofBrushFingerprint: 0, removedCount: 1)
        XCTAssertNotEqual(before, after, "an erase must change the centred plate's render identity")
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

    /// Make Key Photo (AN-T4 B / build 2082): committing a Live key must remount the filmstrip Live plate
    /// even when SwiftUI's nested-CGImage diff misses the new still — fold key time into the identity.
    func test_centrePlateKey_changesWhenLiveKeyPhotoTimeChanges() {
        let frameID = UUID()
        let source = ObjectIdentifier(image())
        let shutter = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: false,
                                           styleToken: "watercolor", keyPhotoTimeSeconds: nil)
        let keyed = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: false,
                                         styleToken: "watercolor", keyPhotoTimeSeconds: 0.42)
        XCTAssertNotEqual(shutter, keyed, "a Live key-photo commit must change the centred plate identity")
    }

    /// A restyle (or any re-render that mints a new source image) also changes the identity, so the base plate
    /// refreshes on those edits too — the same class of change DoF exposed.
    func test_centrePlateKey_changesOnSourceAndStyle() {
        let frameID = UUID()
        // Hold both images ALIVE for the test's duration: `ObjectIdentifier` of an unretained CGImage is
        // undefined — the allocator can hand the second allocation the freed address of the first, making
        // s1 == s2 and the assertion below fail spuriously. Retaining them guarantees distinct identities.
        let img1 = image(); let img2 = image()
        let s1 = ObjectIdentifier(img1)
        let s2 = ObjectIdentifier(img2)
        let base = CentrePlateRenderKey(frameID: frameID, source: s1, dofApplied: false, styleToken: "watercolor")
        let restyled = CentrePlateRenderKey(frameID: frameID, source: s1, dofApplied: false, styleToken: "dots")
        let rerendered = CentrePlateRenderKey(frameID: frameID, source: s2, dofApplied: false, styleToken: "watercolor")
        XCTAssertNotEqual(base, restyled, "a style change must change the render identity")
        XCTAssertNotEqual(base, rerendered, "a new source image (re-render / hydration) must change the render identity")
    }

    // MARK: The ZOOMED LOUPE photo path (item 4) — the loupe reuses CentrePlateRenderKey as its `.id`

    /// The zoomed loupe holds its own drawn image and SwiftUI's nested-CGImage value diff MISSED a DoF toggle,
    /// leaving stale pre-DoF pixels until an unrelated re-zoom. The loupe now keys its photo view on this same
    /// identity (`LightTableInspectEditor.loupeRenderKey`). Two proofs the zoomed path relies on: (a) flipping
    /// `dofApplied` with the SAME source identity changes the key, and (b) the refreshed `display` (a NEW drawn
    /// image) changes it too — either forces an immediate remount while zoomed.
    func test_loupeRenderKey_remountsOnDofToggle_evenWithSameSource() {
        let frameID = UUID()
        let source = ObjectIdentifier(image())   // the SAME drawn pixels' identity, held stable
        let preDoF  = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: false, styleToken: "watercolor")
        let postDoF = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: true,  styleToken: "watercolor")
        XCTAssertNotEqual(preDoF, postDoF, "a DoF toggle must remount the zoomed loupe photo even if the CGImage identity is unchanged")
    }

    func test_loupeRenderKey_remountsWhenDisplayImageRefreshes() {
        let frameID = UUID()
        let img1 = image(); let img2 = image()   // retain both so their identities stay distinct
        let before = CentrePlateRenderKey(frameID: frameID, source: ObjectIdentifier(img1),
                                          dofApplied: true, styleToken: "watercolor")
        let after  = CentrePlateRenderKey(frameID: frameID, source: ObjectIdentifier(img2),
                                          dofApplied: true, styleToken: "watercolor")
        XCTAssertNotEqual(before, after, "a rebuilt loupe display (new drawn pixels) must remount the zoomed photo")
    }

    /// An erase while zoomed changes `removedCount`, so the loupe photo remounts and shows the person gone.
    func test_loupeRenderKey_remountsOnErase() {
        let frameID = UUID()
        let source = ObjectIdentifier(image())
        let before = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: false,
                                          styleToken: "watercolor", removedCount: 0)
        let after  = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: false,
                                          styleToken: "watercolor", removedCount: 1)
        XCTAssertNotEqual(before, after, "an erase must remount the zoomed loupe photo")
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

    // MARK: DoF "auto-first-then-brush" refine — the brush fingerprint invalidates cached renders

    /// A brush correction changes the depth-of-field keep-set. Folding the brush fingerprint into the
    /// centred plate's identity means a brush change remounts the plate immediately (the same fix DoF
    /// toggling got), even holding the source identity and every other axis equal.
    func test_centrePlateKey_changesWhenBrushFingerprintChanges() {
        let frameID = UUID()
        let source = ObjectIdentifier(image())
        let auto = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: true,
                                        styleToken: "watercolor", dofBrushFingerprint: 0)
        let brushed = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: true,
                                           styleToken: "watercolor", dofBrushFingerprint: 12345)
        XCTAssertNotEqual(auto, brushed, "a brush correction must change the centred plate's render identity")
    }

    /// The brush fingerprint defaults to 0 (no brush) and does not perturb the key when absent.
    func test_centrePlateKey_brushFingerprintDefaultsToZero() {
        let frameID = UUID()
        let source = ObjectIdentifier(image())
        let defaulted = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: true, styleToken: "dots")
        let explicitZero = CentrePlateRenderKey(frameID: frameID, source: source, dofApplied: true,
                                                styleToken: "dots", dofBrushFingerprint: 0)
        XCTAssertEqual(defaulted, explicitZero, "the brush fingerprint defaults to 0 and must not perturb the key")
    }

    /// The destination-lens path also fingerprints the brush, so a pre-brush cached lens render is
    /// unaddressable for a brushed selection (the same covenant `dofApplied` follows).
    func test_lensKey_changesWhenBrushFingerprintChanges() {
        let source = image()
        let photo = UUID(), destination = UUID()
        let auto = DestinationLensEngine.Key(photoID: photo, destinationID: destination, style: .mosaic(.square),
                                             faces: [], distribute: [:], reviewed: source,
                                             dofApplied: true, dofBrushFingerprint: 0)
        let brushed = DestinationLensEngine.Key(photoID: photo, destinationID: destination, style: .mosaic(.square),
                                                faces: [], distribute: [:], reviewed: source,
                                                dofApplied: true, dofBrushFingerprint: 999)
        XCTAssertNotEqual(auto, brushed, "a brush correction must invalidate the cached destination-lens render")
    }
}
