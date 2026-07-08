import XCTest
import CoreGraphics
@testable import MyClick

/// The pure "brush to remove" targeting decision (person-removal v2, spec section 4.2) — recognised-overlap
/// refusal, detected-stranger targeting, and the trace fallback. No CoreImage / Vision; the camera-less sim
/// proves this geometry off-device.
final class RemovalBrushResolverTests: XCTestCase {
    private let imageSize = CGSize(width: 200, height: 200)
    private let strangerA = UUID(), strangerB = UUID(), recognised = UUID()

    /// A brush whose single dab covers `rect`'s centre generously (radius spans the rect).
    private func brush(over rect: CGRect) -> PersonBrushMask {
        let longest = max(imageSize.width, imageSize.height)
        let r = max(rect.width, rect.height) / longest
        let c = CGPoint(x: rect.midX / imageSize.width, y: rect.midY / imageSize.height)
        return PersonBrushMask(strokes: [.dab(atNormalized: c, radius: r)])
    }

    private func candidate(_ id: UUID, _ rect: CGRect, recognised: Bool) -> RemovalBrushResolver.Candidate {
        RemovalBrushResolver.Candidate(id: id, rect: rect, isRecognised: recognised)
    }

    func testEmptyBrushIsEmpty() {
        let res = RemovalBrushResolver.resolve(brush: PersonBrushMask(), candidates: [], imageSize: imageSize)
        XCTAssertEqual(res, .empty)
    }

    func testBrushOverStrangerTargetsThem() {
        let rect = CGRect(x: 40, y: 40, width: 30, height: 30)
        let res = RemovalBrushResolver.resolve(
            brush: brush(over: rect),
            candidates: [candidate(strangerA, rect, recognised: false)], imageSize: imageSize)
        XCTAssertEqual(res, .targetStranger(strangerA))
    }

    func testBrushOverRecognisedPersonRefuses() {
        // The HARD invariant: you never erase your own people (spec section 4.2).
        let rect = CGRect(x: 40, y: 40, width: 30, height: 30)
        let res = RemovalBrushResolver.resolve(
            brush: brush(over: rect),
            candidates: [candidate(recognised, rect, recognised: true)], imageSize: imageSize)
        XCTAssertEqual(res, .refusedRecognised([recognised]))
    }

    func testRecognisedOverlapWinsEvenWhenAStrangerIsAlsoTouched() {
        // A stroke that grazes a recognised person while aiming at a stranger REFUSES — never risks the child.
        let strangerRect = CGRect(x: 40, y: 40, width: 40, height: 40)
        let recognisedRect = CGRect(x: 60, y: 60, width: 40, height: 40)   // overlaps the same brushed disc
        let res = RemovalBrushResolver.resolve(
            brush: brush(over: CGRect(x: 40, y: 40, width: 60, height: 60)),
            candidates: [candidate(strangerA, strangerRect, recognised: false),
                         candidate(recognised, recognisedRect, recognised: true)],
            imageSize: imageSize)
        XCTAssertEqual(res, .refusedRecognised([recognised]))
    }

    func testBrushOverNoKnownFaceTraces() {
        // A person the detector missed: the stroke touches no known face -> trace the brushed region.
        let strangerRect = CGRect(x: 10, y: 10, width: 20, height: 20)
        let res = RemovalBrushResolver.resolve(
            brush: brush(over: CGRect(x: 140, y: 140, width: 20, height: 20)),
            candidates: [candidate(strangerA, strangerRect, recognised: false)], imageSize: imageSize)
        XCTAssertEqual(res, .traceRegion)
    }

    func testTopmostStrangerWinsOnOverlap() {
        // Two overlapping strangers under the stroke: the last-added (topmost) is the target.
        let rect = CGRect(x: 40, y: 40, width: 40, height: 40)
        let res = RemovalBrushResolver.resolve(
            brush: brush(over: rect),
            candidates: [candidate(strangerA, rect, recognised: false),
                         candidate(strangerB, rect, recognised: false)], imageSize: imageSize)
        XCTAssertEqual(res, .targetStranger(strangerB))
    }
}
