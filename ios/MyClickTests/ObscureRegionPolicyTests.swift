import XCTest
@testable import MyClick

/// The context-aware obscure-region policy (CLAUDE.md "obscuring is context-aware"; PROTOCOL.md §7.13):
/// WHOLE_BODY when the render is softened (DoF) OR the person is a melted stranger; FACE_FOCUSED otherwise
/// (a normal sharp photo — the aggressive-look case we keep avoiding).
final class ObscureRegionPolicyTests: XCTestCase {

    func test_softenedRender_isWholeBody() {
        XCTAssertEqual(ObscureRegionPolicy.resolve(sceneSoftened: true, meltedStranger: false), .wholeBody)
    }

    func test_meltedStranger_isWholeBody() {
        XCTAssertEqual(ObscureRegionPolicy.resolve(sceneSoftened: false, meltedStranger: true), .wholeBody)
    }

    func test_softenedAndMelted_isWholeBody() {
        XCTAssertEqual(ObscureRegionPolicy.resolve(sceneSoftened: true, meltedStranger: true), .wholeBody)
    }

    /// THE normal-photo case: a sharp render, not a melted stranger — obscuring stays face-focused so a
    /// whole-body blur never makes an ordinary photo read aggressive.
    func test_normalSharpPhoto_isFaceFocused() {
        XCTAssertEqual(ObscureRegionPolicy.resolve(sceneSoftened: false, meltedStranger: false), .faceFocused)
    }

    // MARK: two-way Refine — the manual face-only override (ADR-0039)

    /// THE FACE FLOOR: the manual override forces `.faceFocused` for EVERY combination of the other inputs —
    /// it can only ever shrink the extent DOWN to the floor, and there is no lower state to reach (the enum has
    /// exactly two cases). This is the structural proof that "Refine may shrink whole-body -> face-only but
    /// never below".
    func test_manualFaceOnly_clampsToFaceFocused_forEveryInputCombination() {
        for softened in [true, false] {
            for melted in [true, false] {
                XCTAssertEqual(
                    ObscureRegionPolicy.resolve(sceneSoftened: softened, meltedStranger: melted,
                                                manualFaceOnly: true),
                    .faceFocused,
                    "manualFaceOnly must clamp to the face floor (softened=\(softened), melted=\(melted))")
            }
        }
    }

    /// Sharpen STOPS at face-only: applying the override to an already-face-focused case is idempotent — it
    /// stays `.faceFocused` (there is nothing narrower to resolve to).
    func test_manualFaceOnly_onNormalSharpPhoto_staysFaceFocused_idempotent() {
        XCTAssertEqual(
            ObscureRegionPolicy.resolve(sceneSoftened: false, meltedStranger: false, manualFaceOnly: true),
            .faceFocused)
    }

    /// The override DEFAULTS off, so every existing consent-path call site keeps its exact behaviour: a
    /// softened or melted person is still whole-body when not manually narrowed.
    func test_withoutManualOverride_softenedOrMelted_stayWholeBody() {
        XCTAssertEqual(ObscureRegionPolicy.resolve(sceneSoftened: true, meltedStranger: false,
                                                   manualFaceOnly: false), .wholeBody)
        XCTAssertEqual(ObscureRegionPolicy.resolve(sceneSoftened: false, meltedStranger: true,
                                                   manualFaceOnly: false), .wholeBody)
    }

    /// PER-PERSON INDEPENDENCE at the policy level: in the SAME softened scene, a manually-narrowed person is
    /// face-only while an un-narrowed person stays whole-body — one person's override never changes the other's.
    func test_perPersonIndependence_narrowedIsFaceOnly_otherStaysWholeBody() {
        let narrowed = ObscureRegionPolicy.resolve(sceneSoftened: true, meltedStranger: true, manualFaceOnly: true)
        let other    = ObscureRegionPolicy.resolve(sceneSoftened: true, meltedStranger: true, manualFaceOnly: false)
        XCTAssertEqual(narrowed, .faceFocused, "the narrowed person's body returns, face stays obscured")
        XCTAssertEqual(other, .wholeBody, "the un-narrowed person is unaffected — still whole-body melt")
    }
}
