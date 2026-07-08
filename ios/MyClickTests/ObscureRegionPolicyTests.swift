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
}
