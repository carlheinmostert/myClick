import XCTest
import CoreGraphics
import CoreImage
@testable import MyClick

@MainActor
final class DestinationRenderTests: XCTestCase {

    /// A person-instance masker double that always fails to trace a body — so the whole-person path relies on
    /// its fail-closed expanded-region coverage (never less than the face obscure).
    private final class NilMasker: PersonInstanceMasking {
        func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? { nil }
    }

    /// Records the (boxes, style, quality) it was asked to obscure with, and returns the input
    /// unchanged — so tests assert on WHAT was requested without depending on CoreImage output.
    private final class RecordingObscurer: ImageObscuring {
        var seenBoxes: [[CGRect]] = []
        var seenStyles: [ObscureStyle] = []
        var seenQualities: [StyleFill.Quality] = []
        var returnNil = false
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? {
            seenBoxes.append(boxes)
            seenStyles.append(style)
            seenQualities.append(quality)
            return returnNil ? nil : image
        }
    }

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func face(_ personID: PersonID?, hidden: Bool = false, match: Bool = true,
                      x: CGFloat = 0) -> FaceRecord {
        FaceRecord(rect: CGRect(x: x, y: 0, width: 10, height: 10), isMatch: match, isHidden: hidden,
                   source: "detected", shape: "rect", name: nil, personID: personID)
    }

    /// The reblur rect derivation is the SAME fail-closed rule the seal path uses: a recognised, not-hidden
    /// subject stays clear ONLY when POSITIVELY confirmed (a real person id with an explicit `true`). Everything
    /// else re-blurs — including a recognised face with NO resolved person id (the per-photo fail-open).
    func test_reblurRects_failClosed_onlyExplicitTrueStaysClear() {
        let cleared = UUID(), off = UUID(), unknown = UUID()
        let faces = [
            face(cleared, x: 0),                       // explicit true -> clear
            face(off, x: 20),                          // explicit false -> reblur
            face(unknown, x: 40),                      // absent from map -> reblur (fail-closed)
            face(nil, match: true, x: 60),             // recognised but UNRESOLVED person id -> reblur (fail-closed)
            face(nil, match: false, x: 70),            // true stranger (not a match) -> skip (already obscured)
            face(cleared, hidden: true, x: 80),        // already hidden -> skip (already blurred)
        ]
        let distribute: [PersonID: Bool] = [cleared: true, off: false]
        let (rects, ids) = DestinationRender.reblurRects(faces: faces, distributeByPerson: distribute)
        // Only real person ids are stamped (the nil-id recognised face has none to stamp), but its rect IS added.
        XCTAssertEqual(ids, [off, unknown])
        XCTAssertEqual(Set(rects.map(\.origin.x)), [20, 40, 60])
    }

    /// REGRESSION (build 1511 leak): a recognised face whose person is NOT a confirmed member of a destination
    /// Click must be OBSCURED for that destination EVEN WHEN the distribute/membership data is empty/unloaded —
    /// the "photo 1" cache-cold condition. Cache-cold and cache-warm must BOTH obscure the non-member; the
    /// member-shown case must still pass. This is the per-Click distribution-consent invariant: a resolver that
    /// cannot POSITIVELY confirm membership fails closed, so the result never depends on per-photo cache warmth.
    func test_reblurRects_nonMember_obscuredWhetherCacheColdOrWarm() {
        let lauren = UUID()   // a member of A-Click; NOT a member of B-Click
        let faces = [face(lauren, match: true, x: 0)]

        // PHOTO 1 (cache COLD for B-Click): the async distribute read has not landed -> empty map. Lauren cannot
        // be confirmed a B-Click member -> she MUST be re-blurred. (Pre-fix she leaked here because her nil/…
        // was skipped; here she has a real id but the map is empty, still fail-closed.)
        let (coldRects, _) = DestinationRender.reblurRects(faces: faces, distributeByPerson: [:])
        XCTAssertEqual(coldRects.map(\.origin.x), [0], "cache-cold non-member must obscure")

        // PHOTO 1 with an UNRESOLVED person id (the exact per-photo fail-open): recognised, clear in the reviewed
        // render, but no server person id yet -> still MUST re-blur, not skip.
        let (unresolvedRects, _) = DestinationRender.reblurRects(
            faces: [face(nil, match: true, x: 5)], distributeByPerson: [:])
        XCTAssertEqual(unresolvedRects.map(\.origin.x), [5], "recognised-but-unresolved face must obscure")

        // PHOTO 2 (cache WARM, B-Click membership known and Lauren absent -> false/absent): still obscured.
        let (warmNonMemberRects, _) = DestinationRender.reblurRects(
            faces: faces, distributeByPerson: [UUID(): true])   // some OTHER member cleared, Lauren absent
        XCTAssertEqual(warmNonMemberRects.map(\.origin.x), [0], "cache-warm non-member must still obscure")

        // A-Click (Lauren IS a confirmed member, sharing-on): shown — the member-shown case still passes.
        let (memberRects, _) = DestinationRender.reblurRects(
            faces: faces, distributeByPerson: [lauren: true])
        XCTAssertTrue(memberRects.isEmpty, "confirmed sharing-on member stays clear")
    }

    /// resolve() adds the reblur boxes in the REQUESTED style at develop quality, and reports who it blurred.
    func test_resolve_reblursInRequestedStyleAndQuality() throws {
        let off = UUID()
        let obscurer = RecordingObscurer()
        let render = DestinationRender(obscurer: obscurer)
        let result = try XCTUnwrap(render.resolve(
            reviewed: blank(120),
            faces: [face(off, x: 20)],
            distributeByPerson: [:],                      // off is unknown -> reblur
            style: .painterly(.watercolor), quality: .develop))
        XCTAssertEqual(result.reblurredPersonIDs, [off])
        XCTAssertEqual(obscurer.seenStyles, [.painterly(.watercolor)])
        XCTAssertEqual(obscurer.seenQualities, [.develop])
        XCTAssertEqual(obscurer.seenBoxes.first?.map(\.origin.x), [20])
    }

    /// Everyone sharing-on -> NO extra obscure call; the reviewed image is returned as-is.
    func test_resolve_allClear_returnsReviewedUntouched_noObscureCall() throws {
        let cleared = UUID()
        let obscurer = RecordingObscurer()
        let render = DestinationRender(obscurer: obscurer)
        let reviewed = blank(64)
        let result = try XCTUnwrap(render.resolve(
            reviewed: reviewed, faces: [face(cleared)],
            distributeByPerson: [cleared: true], style: .mosaic(.square), quality: .develop))
        XCTAssertTrue(result.reblurredPersonIDs.isEmpty)
        XCTAssertTrue(obscurer.seenBoxes.isEmpty, "no sharing-off subjects -> no re-obscure")
        XCTAssertEqual(result.image.width, reviewed.width)
    }

    /// FAIL-CLOSED: a nil obscure result yields a nil resolve (the caller must not show a clear copy).
    func test_resolve_obscureFailure_returnsNil() {
        let off = UUID()
        let obscurer = RecordingObscurer(); obscurer.returnNil = true
        let render = DestinationRender(obscurer: obscurer)
        XCTAssertNil(render.resolve(reviewed: blank(64), faces: [face(off)],
                                    distributeByPerson: [:], style: .mosaic(.square), quality: .develop))
    }

    // MARK: context-aware region policy (CLAUDE.md "obscuring is context-aware")

    /// GAP #1 — a consent-excluded subject under a SOFTENED (DoF) render is routed to the WHOLE-PERSON melt,
    /// NOT the face-focused obscurer: the face-only obscurer is never touched, and the whole-person path's own
    /// face obscure runs (proving the person is melted whole-body, not face-blurred-with-visible-body).
    func test_resolve_underDoF_routesToWholePersonMelt_notFaceFocused() throws {
        let off = UUID()
        let faceFocused = RecordingObscurer()               // the NON-DoF path — must stay untouched
        let wholePersonFace = RecordingObscurer()           // the whole-person path's internal face obscure
        let wholePerson = WholePersonObscurer(masker: NilMasker(), faceObscurer: wholePersonFace)
        let render = DestinationRender(obscurer: faceFocused, wholePerson: wholePerson)
        let result = try XCTUnwrap(render.resolve(
            reviewed: blank(128), faces: [face(off, x: 20)], distributeByPerson: [:],
            style: .painterly(.watercolor), quality: .develop, dofApplied: true))
        XCTAssertEqual(result.reblurredPersonIDs, [off])
        XCTAssertTrue(faceFocused.seenBoxes.isEmpty, "under DoF the face-focused obscurer must NOT be used")
        XCTAssertEqual(wholePersonFace.seenBoxes.first?.map(\.origin.x), [20],
                       "the whole-person melt (not a bare face blur) handled the consent-excluded subject")
    }

    /// A NORMAL sharp render (no DoF) stays FACE_FOCUSED — the whole-person melt is never engaged, so an
    /// ordinary photo never gains the aggressive whole-body look.
    func test_resolve_normalPhoto_staysFaceFocused_noWholePerson() throws {
        let off = UUID()
        let faceFocused = RecordingObscurer()
        let wholePersonFace = RecordingObscurer()
        let wholePerson = WholePersonObscurer(masker: NilMasker(), faceObscurer: wholePersonFace)
        let render = DestinationRender(obscurer: faceFocused, wholePerson: wholePerson)
        _ = try XCTUnwrap(render.resolve(
            reviewed: blank(128), faces: [face(off, x: 20)], distributeByPerson: [:],
            style: .mosaic(.square), quality: .develop, dofApplied: false))
        XCTAssertEqual(faceFocused.seenBoxes.first?.map(\.origin.x), [20], "normal photo uses the face obscurer")
        XCTAssertTrue(wholePersonFace.seenBoxes.isEmpty, "the whole-person melt must not run for a sharp photo")
    }
}
