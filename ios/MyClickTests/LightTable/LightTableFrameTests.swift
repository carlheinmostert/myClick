import XCTest
import CoreGraphics
@testable import MyClick

final class LightTableFrameTests: XCTestCase {
    func test_faceBridge_roundTrips() {
        let rf = ReviewFace(rect: CGRect(x: 1, y: 2, width: 3, height: 4),
                            isMatch: true, isHidden: false, source: .manual, shape: .ellipse)
        let record = FaceBridge.record(from: rf)
        XCTAssertEqual(record.source, "manual")
        XCTAssertEqual(record.shape, "ellipse")
        let back = FaceBridge.face(from: record)
        XCTAssertEqual(back.rect, rf.rect)
        XCTAssertEqual(back.isMatch, true)
        XCTAssertEqual(back.source, .manual)
        XCTAssertEqual(back.shape, .ellipse)
    }

    // AH25 — the face's STABLE id must survive persist + reopen, so a just-placed strip mask's returned id
    // matches the reopened face and the loupe selects it (drawing its move/resize/delete handles).
    func test_faceBridge_persistsAndRestoresStableId() {
        let rf = ReviewFace(rect: CGRect(x: 5, y: 6, width: 7, height: 8), isMatch: false, isHidden: true,
                            source: .manual, shape: .ellipse)
        let record = FaceBridge.record(from: rf)
        XCTAssertEqual(record.id, rf.id)                  // the id is carried into the persisted record
        let back = FaceBridge.face(from: record)
        XCTAssertEqual(back.id, rf.id)                    // ...and restored on the way back — same id across reopen
    }

    // AH25 — a face id survives a full JSON round-trip through the encrypted sidecar's codec (the real persist
    // path), so reopening from disk seeds the same id.
    func test_faceRecord_idSurvivesJSONRoundTrip() throws {
        let original = FaceBridge.record(from: ReviewFace(rect: .zero, isMatch: false, isHidden: true,
                                                          source: .manual, shape: .rect))
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(FaceRecord.self, from: data)
        XCTAssertEqual(decoded.id, original.id)
    }

    // AH25 — a LEGACY record written before the id field (no `id` key) decodes cleanly to nil, and the bridge
    // mints a STABLE non-nil id for it on reopen, so even pre-AH25 faces get a usable selection id.
    func test_legacyFaceRecord_withoutId_decodesAndBridgesToStableId() throws {
        // A legacy sidecar JSON: every field EXCEPT the new `id` key. `rect` is a CGRect, whose Foundation
        // Codable conformance encodes as the nested array [[origin.x, origin.y], [size.width, size.height]] —
        // NOT an {"origin":…,"size":…} dictionary — so the legacy fixture must use that exact shape to decode.
        let legacyJSON = """
        {"rect":[[0,0],[2,2]],
         "isMatch":false,"isHidden":true,"source":"manual","shape":"rect"}
        """
        let record = try JSONDecoder().decode(FaceRecord.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(record.id)                           // missing key -> nil (legacy decode is clean)
        let face = FaceBridge.face(from: record)          // ...the bridge mints a fresh, non-nil id
        let again = FaceBridge.face(from: record)
        // Each bridge call mints its own id (the record has no stored id to share), but each is a valid non-nil
        // identity the loupe can select — the placed-mask selection works from the first reopen onward.
        XCTAssertNotEqual(face.id, again.id)
    }

    // AH32 / item 9 — the strip-tap inverse is the exact inverse of `projectedRect`'s origin transform: a point
    // un-projected from picture space maps back to the image point that `projectedRect` would project there. Both
    // directions consult the SAME `usesFit` decision, so the inverse holds whether the image fills or letterboxes.
    func test_stripFaceProjection_inverseIsExactInverseOfFill() {
        let imageSize = CGSize(width: 4000, height: 3000)
        let picture = CGSize(width: 308, height: 392)     // plateSize(320x444) - 2*gutter(6) - 2*rebate(26)
        // Forward-project a known image-pixel rect's origin, then invert that picture-space origin.
        let imageRect = CGRect(x: 1000, y: 800, width: 200, height: 200)
        let projected = StripFaceProjection.projectedRect(imageRect: imageRect, imageSize: imageSize, picture: picture)
        let back = StripFaceProjection.imagePoint(fromPicturePoint: CGPoint(x: projected.minX, y: projected.minY),
                                                  imageSize: imageSize, picture: picture)
        XCTAssertEqual(back.x, imageRect.minX, accuracy: 0.01)
        XCTAssertEqual(back.y, imageRect.minY, accuracy: 0.01)
    }

    // item 9 — a LANDSCAPE image (wider than the portrait-ish aperture) letterboxes (aspect-FIT); a PORTRAIT image
    // (taller) centre-crops (aspect-FILL). `usesFit` is the single source of that decision.
    func test_stripFaceProjection_usesFitForLandscapeOnly() {
        let picture = CGSize(width: 308, height: 392)
        XCTAssertTrue(StripFaceProjection.usesFit(imageSize: CGSize(width: 4000, height: 3000), picture: picture))
        XCTAssertFalse(StripFaceProjection.usesFit(imageSize: CGSize(width: 3000, height: 4000), picture: picture))
    }

    // AH32 — the inverse clamps to the image bounds, so a tap on (or just past) the picture edge maps to a valid
    // in-bounds pixel and never an out-of-range coordinate.
    func test_stripFaceProjection_inverseClampsToImageBounds() {
        let imageSize = CGSize(width: 1000, height: 1000)
        let picture = CGSize(width: 300, height: 400)
        let topLeft = StripFaceProjection.imagePoint(fromPicturePoint: CGPoint(x: -50, y: -50),
                                                     imageSize: imageSize, picture: picture)
        XCTAssertEqual(topLeft.x, 0, accuracy: 0.001)
        XCTAssertEqual(topLeft.y, 0, accuracy: 0.001)
        let bottomRight = StripFaceProjection.imagePoint(fromPicturePoint: CGPoint(x: 9999, y: 9999),
                                                         imageSize: imageSize, picture: picture)
        XCTAssertEqual(bottomRight.x, imageSize.width, accuracy: 0.001)
        XCTAssertEqual(bottomRight.y, imageSize.height, accuracy: 0.001)
    }

    // AH32 — a degenerate (zero) image or picture size returns .zero, the same guard `projectedRect` uses.
    func test_stripFaceProjection_inverseDegenerateReturnsZero() {
        XCTAssertEqual(StripFaceProjection.imagePoint(fromPicturePoint: CGPoint(x: 5, y: 5),
                                                      imageSize: .zero, picture: CGSize(width: 10, height: 10)),
                       .zero)
        XCTAssertEqual(StripFaceProjection.imagePoint(fromPicturePoint: CGPoint(x: 5, y: 5),
                                                      imageSize: CGSize(width: 10, height: 10), picture: .zero),
                       .zero)
    }

    // MARK: - AI4 — match-score strength word + caption composition

    // The band edges are load-bearing (they are what a parent reads), so pin every boundary EXACTLY: the word
    // flips at 0.50 (likely -> strong) and at 0.62 (strong -> very strong), each an inclusive lower edge.
    func test_recognitionStrength_wordBandBoundaries() {
        XCTAssertEqual(RecognitionStrength.word(forCosine: 0.49), "likely")       // just below the first edge
        XCTAssertEqual(RecognitionStrength.word(forCosine: 0.50), "strong")       // the edge itself -> strong
        XCTAssertEqual(RecognitionStrength.word(forCosine: 0.61), "strong")       // just below the second edge
        XCTAssertEqual(RecognitionStrength.word(forCosine: 0.62), "very strong")  // the edge itself -> very strong
    }

    // The extremes stay in the outer bands (a defensive check the ordering never inverts).
    func test_recognitionStrength_wordExtremes() {
        XCTAssertEqual(RecognitionStrength.word(forCosine: 0.0), "likely")
        XCTAssertEqual(RecognitionStrength.word(forCosine: -0.3), "likely")       // a below-threshold cosine
        XCTAssertEqual(RecognitionStrength.word(forCosine: 1.0), "very strong")
    }

    // The composed caption is "name (0.NN) · <word>" — the score to 2 dp, then the strength word. One band per
    // example so the composer and the banding are checked together.
    func test_recognitionMarkerCaption_composesScoreAndWord() {
        XCTAssertEqual(RecognitionMarkerCaption.compose(name: "mary anne", score: 0.46),
                       "mary anne (0.46) · likely")
        XCTAssertEqual(RecognitionMarkerCaption.compose(name: "kai", score: 0.50),
                       "kai (0.50) · strong")
        XCTAssertEqual(RecognitionMarkerCaption.compose(name: "noa", score: 0.66),
                       "noa (0.66) · very strong")
    }

    // Graceful absence: no score -> the name alone (never "(nil)"); no name -> empty, whatever the score.
    func test_recognitionMarkerCaption_gracefulAbsence() {
        XCTAssertEqual(RecognitionMarkerCaption.compose(name: "mary anne", score: nil), "mary anne")
        XCTAssertEqual(RecognitionMarkerCaption.compose(name: "", score: 0.46), "")
        XCTAssertEqual(RecognitionMarkerCaption.compose(name: "", score: nil), "")
    }

    // The tap-to-explain copy fills {name}, or falls back to "this person" when a name isn't known.
    func test_recognitionScoreExplanation_message() {
        XCTAssertEqual(RecognitionScoreExplanation.title, "What the number means")
        XCTAssertEqual(RecognitionScoreExplanation.message(forName: "mary anne"),
                       "How sure myClick is this is mary anne, from 0 to 1. Higher = more certain. "
                       + "Recognised faces clear a set bar; below it, a face is blurred.")
        let fallback = RecognitionScoreExplanation.message(forName: nil)
        XCTAssertTrue(fallback.contains("this person"))
        XCTAssertEqual(RecognitionScoreExplanation.message(forName: ""),
                       RecognitionScoreExplanation.message(forName: nil))   // empty name -> same fallback
    }

    func test_frame_fromPocketItem() {
        // a 1x1 image
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let img = ctx.makeImage()!
        let id = UUID()
        let item = PocketItem(id: id, thumbnail: img, state: .stamped,
                              createdAt: Date(timeIntervalSince1970: 0),
                              faces: [FaceRecord(rect: .zero, isMatch: false, isHidden: true,
                                                 source: "detected", shape: "rect")],
                              displayOrder: 42)
        let frame = LightTableFrame(item)
        XCTAssertEqual(frame.id, id)
        XCTAssertTrue(frame.isKept)             // stamped
        XCTAssertEqual(frame.faces.count, 1)
        XCTAssertEqual(frame.displayOrder, 42)  // the strip-order key carries through (issue #153 item 2)
        // A frame from a pocket item starts THUMBNAIL-ONLY (wave-lazy-render) — the full render is hydrated
        // lazily, so it is nil until the frame enters the hydration window. `displayRender` falls back to the
        // thumbnail.
        XCTAssertNil(frame.render)
        XCTAssertEqual(frame.displayRender.width, img.width)
    }
}
