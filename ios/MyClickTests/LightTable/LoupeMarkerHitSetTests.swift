import XCTest
import CoreGraphics
@testable import MyClick

/// THE LOUPE'S MARKERS-OFF TAP SET (A65) — what a tap can reach while Face Markers are switched off.
///
/// THE DEFECT THESE LOCK OUT: the loupe's STILL tap path had TWO ungated hit-tests, not one. `onScreenHit(among:
/// editFaces)` (the K16 on-screen pass) and the `editFaces.map(PhotoTapRouter.Region.init)` image-space second
/// pass both ran regardless of `session.showMarkers`, so with markers off a tap where a face sat still opened
/// "Who is this?". Only the score caption gated. The strip has gated since X44; A64 gated the loupe's TRACK path
/// by feeding its router an empty picture. The still path was the one left — and the help contract A64 shipped
/// already promised the fixed behaviour on both surfaces, so this was a load-bearing claim being false in the
/// product, not merely a rough edge.
///
/// WHY THE RULE IS THE DRAW RULE AND NOT A BLANKET KILL. `markerLayer` draws ONE marker while markers are off —
/// the actively-selected manual mask (`session.showMarkers || isActiveManualMask`) — and `MarkerHandles` mounts
/// its move/resize/delete row on that same selection with no `showMarkers` term at all. Filtering it out with
/// the rest would leave a visible dashed outline, with visible buttons, that the tap router could not see. Worse
/// than invisible: under Blur mode a tap on it would fall to `PhotoTapRouter` with an EMPTY region set, where
/// K31's `placementClearance` has nothing to defer to, and drop a SECOND mask over the first.
///
/// The last section pins the WIRING structurally, for the same reason `StripPlateTapTargetTests` does: the
/// decision is pure and provable, but which set the SwiftUI body passes is not reachable from a unit test, and
/// "ungated" is precisely a call-site fact.
final class LoupeMarkerHitSetTests: XCTestCase {

    private func face(_ id: UUID, source: FaceSource, rect: CGRect = CGRect(x: 0, y: 0, width: 10, height: 10))
    -> ReviewFace {
        ReviewFace(rect: rect, isMatch: false, isHidden: true, source: source, id: id)
    }

    // MARK: - markers ON: nothing changes

    /// The ON case must be the identity function. Every existing loupe tap behaviour — K16 select, the detected
    /// toggle, K31 placement clearance — runs through this set, so anything but pass-through here is a
    /// regression with a very wide blast radius.
    func test_markersOn_passesEveryFaceThrough() {
        let detected = UUID(), manual = UUID(), other = UUID()
        let faces = [face(detected, source: .detected),
                     face(manual, source: .manual),
                     face(other, source: .manual)]
        XCTAssertEqual(LoupeMarkerHitSet.interactive(faces: faces, showMarkers: true, selectedID: manual)
                        .map(\.id),
                       [detected, manual, other])
        // ...and with nothing selected, which is the ordinary browsing state.
        XCTAssertEqual(LoupeMarkerHitSet.interactive(faces: faces, showMarkers: true, selectedID: nil)
                        .map(\.id),
                       [detected, manual, other])
    }

    // MARK: - markers OFF: only what is still DRAWN

    /// THE HEADLINE. With markers off and nothing selected, there is nothing drawn and therefore nothing to
    /// touch — a detected face under the finger is empty picture. This is the assertion that goes red if either
    /// hit-test is reverted to the raw `editFaces`.
    func test_markersOff_nothingSelected_isAnEmptySet() {
        let faces = [face(UUID(), source: .detected), face(UUID(), source: .manual)]
        XCTAssertTrue(LoupeMarkerHitSet.interactive(faces: faces, showMarkers: false, selectedID: nil).isEmpty)
    }

    /// WHAT YOU SEE IS WHAT YOU TOUCH. The actively-selected manual mask is the one marker `markerLayer` still
    /// draws with markers off, so it is the one marker that stays tappable — which is also what stops a
    /// near-miss under Blur mode from dropping a duplicate on top of it (K31).
    func test_markersOff_theSelectedManualMaskStaysReachable_andOnlyIt() {
        let detected = UUID(), selectedManual = UUID(), otherManual = UUID()
        let faces = [face(detected, source: .detected),
                     face(selectedManual, source: .manual),
                     face(otherManual, source: .manual)]
        XCTAssertEqual(LoupeMarkerHitSet.interactive(faces: faces, showMarkers: false,
                                                     selectedID: selectedManual).map(\.id),
                       [selectedManual],
                       "the drawn mask stays; the undrawn ones — detected AND other manual — do not")
    }

    /// A SELECTED DETECTED FACE IS NOT DRAWN WITH MARKERS OFF, so it is not reachable either. The draw predicate
    /// is `source == .manual && selected`, not `selected` — `markerLayer`'s exemption exists so a mask you are
    /// placing stays grabbable, and a detected face is never being placed.
    func test_markersOff_aSelectedDetectedFaceIsStillUnreachable() {
        let detected = UUID()
        let faces = [face(detected, source: .detected)]
        XCTAssertTrue(LoupeMarkerHitSet.interactive(faces: faces, showMarkers: false,
                                                    selectedID: detected).isEmpty)
    }

    /// A selection pointing at a face that is no longer in the working copy resolves to an empty set, not to a
    /// stale entry: the filter matches on identity, so a dangling id simply matches nothing.
    func test_markersOff_aDanglingSelectionMatchesNothing() {
        let faces = [face(UUID(), source: .manual)]
        XCTAssertTrue(LoupeMarkerHitSet.interactive(faces: faces, showMarkers: false,
                                                    selectedID: UUID()).isEmpty)
    }

    // MARK: - THE WIRING, pinned structurally

    private struct WiringGuardFailure: Error, CustomStringConvertible {
        let description: String
    }

    private func inspectEditorSource() throws -> String {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // .../ios/MyClickTests/LightTable
            .deletingLastPathComponent()      // .../ios/MyClickTests
            .deletingLastPathComponent()      // .../ios
        let source = iosRoot
            .appendingPathComponent("MyClick").appendingPathComponent("Review")
            .appendingPathComponent("LightTable").appendingPathComponent("LightTableInspectEditor.swift")
        let text = try XCTUnwrap(
            try? String(contentsOf: source, encoding: .utf8),
            "could not read \(source.path) — this guard asserts on the source text, so a missing source is a "
            + "failure, not a skip")
        XCTAssertFalse(text.isEmpty, "LightTableInspectEditor.swift read as empty")
        return text
    }

    private func body(containing marker: String, in source: String) throws -> String {
        let start = try XCTUnwrap(source.range(of: marker),
                                  "`\(marker)` is gone from LightTableInspectEditor.swift — the guard has lost "
                                  + "its subject")
        let openBrace = try XCTUnwrap(source.range(of: "{", range: start.lowerBound..<source.endIndex),
                                      "no opening brace after \(marker)")
        var depth = 0
        var index = openBrace.lowerBound
        while index < source.endIndex {
            if source[index] == "{" { depth += 1 }
            if source[index] == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[source.index(after: openBrace.lowerBound)..<index])
                }
            }
            index = source.index(after: index)
        }
        throw WiringGuardFailure(description: "unbalanced braces after \(marker)")
    }

    private func codeOnly(_ body: String) -> String {
        body.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                guard let comment = line.range(of: "//") else { return String(line) }
                return String(line[line.startIndex..<comment.lowerBound])
            }
            .joined(separator: "\n")
    }

    /// BOTH still hit-tests must read the gated set. Asserting `editFaces` absent from the two consuming
    /// expressions is the whole point — A65 was not a missing gate in one place, it was the same set being read
    /// raw in two, and fixing only the first would have left the second as a back door the moment the on-screen
    /// pass missed by a pixel.
    ///
    /// `editFaces` is still read elsewhere in this body (the seam takes it as a parameter, and `stillIDs` builds
    /// the video branch's identifiable set from it), so the assertions name the exact consuming expressions
    /// rather than the bare identifier.
    func test_bothStillHitTests_readTheGatedSet() throws {
        let source = try inspectEditorSource()
        let code = codeOnly(try body(containing: "private func handlePhotoTap(", in: source))

        XCTAssertTrue(code.contains("PhotoTapRouter.route"),
                      "sanity: the extracted body is not `handlePhotoTap`")
        XCTAssertTrue(code.contains("LoupeMarkerHitSet.interactive("),
                      "A65: the still path must derive its hit set from the draw rule")
        XCTAssertTrue(code.contains("among: interactiveFaces"),
                      "A65: the K16 on-screen pass must hit-test the gated set")
        XCTAssertTrue(code.contains("interactiveFaces.map {"),
                      "A65: the image-space second pass must build its regions from the gated set too")
        XCTAssertFalse(code.contains("among: editFaces"),
                       "A65: the on-screen hit-test must not read the raw working copy — with markers off that "
                       + "opens 'Who is this?' on an invisible face")
        XCTAssertFalse(code.contains("editFaces.map {"),
                       "A65: nor may the region pass. Leaving this one raw re-opens the menu by the back door, "
                       + "and its regions also carry K31's placement clearance.")
    }

    /// The DRAW rule this filter mirrors, pinned at its source. If `markerLayer` ever stops exempting the
    /// selected manual mask — or starts exempting something else — the filter must move with it, and this is
    /// what says so out loud.
    func test_theDrawRuleThisMirrors_isStillTheSelectedManualMask() throws {
        let source = try inspectEditorSource()
        let code = codeOnly(try body(containing: "private func markerLayer(fit: CGRect)", in: source))

        XCTAssertTrue(code.contains("MarkerShape("), "sanity: the extracted body is not `markerLayer`")
        XCTAssertTrue(code.contains("let isActiveManualMask = (face.source == .manual && selectedFaceId == face.id)"),
                      "A65: `LoupeMarkerHitSet.interactive` is this predicate transcribed. If the draw rule "
                      + "changes, the hit rule must change with it — otherwise the loupe goes back to drawing "
                      + "one thing and touching another.")
        XCTAssertTrue(code.contains("if session.showMarkers || isActiveManualMask {"),
                      "A65: and this is the gate it mirrors")
    }
}
