import XCTest
@testable import MyClick

/// Pure loupe brush-vs-paging policy + named-confirm copy (build 1568 F6 / F3).
final class LoupeBrushGesturePolicyTests: XCTestCase {

    func testBrushArmed_removalBrushOnEditablePhoto() {
        XCTAssertTrue(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: true))
        XCTAssertFalse(LoupeBrushGesturePolicy.pagingEnabled(brushArmed: true))
    }

    func testBrushArmed_dofBrushOnlyWhenDoFOnThisPhoto() {
        XCTAssertTrue(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: true, dofOnThisPhoto: true,
            removeMode: false, removeBrushMode: false))
        // DoF brush mode on but this photo does not carry DoF — paging stays live.
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: true, dofOnThisPhoto: false,
            removeMode: false, removeBrushMode: false))
        XCTAssertTrue(LoupeBrushGesturePolicy.pagingEnabled(brushArmed: false))
    }

    func testBrushArmed_removeModeWithoutBrushDoesNotArm() {
        // Remove mode alone (brush not armed) must leave paging live — the sub-menu brush button arms it.
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: true, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: false))
    }

    func testBrushArmed_notEditableKeepsPaging() {
        XCTAssertFalse(LoupeBrushGesturePolicy.brushArmed(
            editable: false, dofBrushMode: false, dofOnThisPhoto: false,
            removeMode: true, removeBrushMode: true))
    }

    func testRemovalConfirmCopy_namesRecognisedPerson() {
        XCTAssertEqual(RemovalConfirmCopy.title(personName: "Lauren"),
                       "Remove Lauren from this photo?")
        XCTAssertEqual(RemovalConfirmCopy.title(personName: "  Mia  "),
                       "Remove Mia from this photo?")
    }

    func testRemovalConfirmCopy_fallsBackWhenNameless() {
        XCTAssertEqual(RemovalConfirmCopy.title(personName: nil), "Remove this person?")
        XCTAssertEqual(RemovalConfirmCopy.title(personName: ""), "Remove this person?")
        XCTAssertEqual(RemovalConfirmCopy.title(personName: "   "), "Remove this person?")
    }

    func testStripPhotoFrame_portraitUsesFillLargerThanAperture() {
        // Portrait image in a portrait-ish strip aperture → aspect-fill. Height overflows; width matches aperture.
        let image = CGSize(width: 100, height: 200)
        let picture = CGSize(width: 308, height: 392)
        XCTAssertFalse(StripFaceProjection.usesFit(imageSize: image, picture: picture))
        let frame = StripFaceProjection.photoFrame(imageSize: image, picture: picture)
        XCTAssertEqual(frame.width, picture.width, accuracy: 0.001)
        XCTAssertGreaterThan(frame.height, picture.height)
    }

    func testStripPhotoFrame_landscapeUsesFitInsideAperture() {
        let image = CGSize(width: 400, height: 200)
        let picture = CGSize(width: 308, height: 392)
        XCTAssertTrue(StripFaceProjection.usesFit(imageSize: image, picture: picture))
        let frame = StripFaceProjection.photoFrame(imageSize: image, picture: picture)
        XCTAssertLessThanOrEqual(frame.width, picture.width + 0.001)
        XCTAssertLessThan(frame.height, picture.height)
    }
}
