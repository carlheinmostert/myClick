import XCTest
import CoreGraphics
@testable import MyClick

/// The brush→keep decision for depth-of-field "auto-first-then-brush" (Obscure Styles spec section 4.1),
/// with the HARD STRANGER GUARD and fail-closed defaults. Pure logic, unit-tested off-device (positive
/// segmentation is judged on the iPhone; the keep/reject decision is proven here).
final class PersonBrushResolverTests: XCTestCase {

    private let size = CGSize(width: 100, height: 100)

    private func recognised(_ id: UUID, _ rect: CGRect) -> PersonBrushResolver.Candidate {
        .init(id: id, rect: rect, isRecognised: true)
    }
    private func stranger(_ id: UUID, _ rect: CGRect) -> PersonBrushResolver.Candidate {
        .init(id: id, rect: rect, isRecognised: false)
    }
    /// A brush dab centred on a rect (in `size` pixels), radius big enough to cover it.
    private func dab(over rect: CGRect, radius: CGFloat = 0.12) -> PersonBrushMask {
        PersonBrushMask(strokes: [.dab(
            atNormalized: CGPoint(x: rect.midX / size.width, y: rect.midY / size.height), radius: radius)])
    }

    func test_resolve_keepsBrushedRecognised_dropsUnbrushed() {
        let a = UUID(), b = UUID()
        let faceA = CGRect(x: 10, y: 10, width: 12, height: 12)
        let faceB = CGRect(x: 70, y: 70, width: 12, height: 12)
        let brush = dab(over: faceA)   // brush only A
        let r = PersonBrushResolver.resolve(brush: brush,
                                            candidates: [recognised(a, faceA), recognised(b, faceB)],
                                            imageSize: size)
        XCTAssertEqual(r.keptFaceIDs, [a])          // A kept
        XCTAssertFalse(r.keptFaceIDs.contains(b))   // B unbrushed → melts (not kept)
        XCTAssertFalse(r.didRefineStranger)
        XCTAssertFalse(r.keepsNobody)
    }

    // THE STRANGER GUARD (ADR-0039): a stroke over a stranger NEVER produces a fully-sharp keep entry; it
    // narrows the stranger to FACE-ONLY (body back, face obscured) via `refinedToFaceOnlyIDs`.
    func test_resolve_strangerUnderBrush_isNeverKeptSharp_narrowsToFaceOnly() {
        let known = UUID(), unknown = UUID()
        let kept = CGRect(x: 10, y: 10, width: 12, height: 12)
        let strangerRect = CGRect(x: 60, y: 60, width: 12, height: 12)
        // A stroke that sweeps across BOTH the recognised face and the stranger.
        var brush = PersonBrushMask()
        brush.beginStroke(radius: 0.1)
        brush.extend(to: CGPoint(x: kept.midX / size.width, y: kept.midY / size.height), radius: 0.1)
        brush.extend(to: CGPoint(x: strangerRect.midX / size.width, y: strangerRect.midY / size.height), radius: 0.1)
        let r = PersonBrushResolver.resolve(brush: brush,
                                            candidates: [recognised(known, kept), stranger(unknown, strangerRect)],
                                            imageSize: size)
        XCTAssertEqual(r.keptFaceIDs, [known], "only the recognised face may be kept fully sharp")
        XCTAssertFalse(r.keptFaceIDs.contains(unknown), "a stranger can NEVER be brushed fully sharp")
        XCTAssertEqual(r.refinedToFaceOnlyIDs, [unknown], "the stranger is narrowed to face-only, not kept")
        XCTAssertFalse(r.refinedToFaceOnlyIDs.contains(known), "a recognised face is never merely face-only")
        XCTAssertTrue(r.didRefineStranger)
    }

    // FAIL-CLOSED: brushing ONLY a stranger keeps nobody FULLY SHARP — the DoF option needs a recognised
    // anchor, so it still refuses even though the stranger is refined to face-only.
    func test_resolve_onlyStrangerBrushed_keepsNobody_butRefinesTheStranger() {
        let unknown = UUID()
        let strangerRect = CGRect(x: 60, y: 60, width: 12, height: 12)
        let r = PersonBrushResolver.resolve(brush: dab(over: strangerRect),
                                            candidates: [stranger(unknown, strangerRect)],
                                            imageSize: size)
        XCTAssertTrue(r.keptFaceIDs.isEmpty)
        XCTAssertTrue(r.keepsNobody, "no recognised subject kept -> DoF refuses (unchanged fail-closed)")
        XCTAssertEqual(r.refinedToFaceOnlyIDs, [unknown])
        XCTAssertTrue(r.didRefineStranger)
    }

    // FAIL-CLOSED: an empty brush keeps nobody (the session treats this as "stay in auto").
    func test_resolve_emptyBrush_keepsNobody() {
        let a = UUID()
        let r = PersonBrushResolver.resolve(brush: PersonBrushMask(),
                                            candidates: [recognised(a, CGRect(x: 10, y: 10, width: 12, height: 12))],
                                            imageSize: size)
        XCTAssertTrue(r.keepsNobody)
    }

    // AUTO-SEED: the starting brush covers every recognised face and NO stranger, so entering brush mode
    // begins as a correction of auto (recognised pre-brushed), not a blank slate.
    func test_seed_coversRecognised_notStrangers() {
        let a = UUID(), b = UUID(), s = UUID()
        let faceA = CGRect(x: 10, y: 10, width: 12, height: 12)
        let faceB = CGRect(x: 70, y: 20, width: 12, height: 12)
        let strangerRect = CGRect(x: 40, y: 80, width: 12, height: 12)
        let seed = PersonBrushResolver.seed(recognisedFaces: [recognised(a, faceA), recognised(b, faceB)],
                                            imageSize: size)
        // Re-resolving the seed against all faces must keep exactly the two recognised — and reject none,
        // because the seed never dabs a stranger.
        let r = PersonBrushResolver.resolve(
            brush: seed,
            candidates: [recognised(a, faceA), recognised(b, faceB), stranger(s, strangerRect)],
            imageSize: size)
        XCTAssertEqual(r.keptFaceIDs, [a, b])
        XCTAssertFalse(r.didRefineStranger)
    }

    func test_seed_isEmptyWhenNoRecognisedFaces() {
        XCTAssertTrue(PersonBrushResolver.seed(recognisedFaces: [], imageSize: size).isEmpty)
    }
}
