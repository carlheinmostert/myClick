import XCTest
@testable import MyClick

/// A71a — the recipient-preview plate's state machine.
///
/// THE DEFECT: when `DestinationRender.resolve` failed, the plate drew `frame.displayRender` — YOUR copy, in
/// which a sharing-off subject is still perfectly clear — with nothing standing on it. On the one surface
/// whose entire job is to show what the recipients get, that is a misrepresentation, and the only thing that
/// ever said otherwise was a 2.4s caption the engine fires once, for the presented selection only. Re-select
/// the same failed destination and the engine takes the known-failed path, which fires nothing at all.
final class LensPlatePresentationTests: XCTestCase {

    /// No lens chosen: the plate IS your copy and is not claiming to be anything else.
    func test_noLensSelected_isYourCopy_andSaysNothing() {
        XCTAssertEqual(LensPlatePresentation.resolve(lensSelected: false, hasLensImage: false, hasFailed: false),
                       .yourCopy)
        // Even a stale failure flag from a previous selection cannot raise the veil once the lens is off.
        XCTAssertEqual(LensPlatePresentation.resolve(lensSelected: false, hasLensImage: false, hasFailed: true),
                       .yourCopy)
    }

    /// The completed destination render is on screen — the only state that truthfully answers "what do they get".
    func test_lensImagePresent_isLens() {
        XCTAssertEqual(LensPlatePresentation.resolve(lensSelected: true, hasLensImage: true, hasFailed: false),
                       .lens)
    }

    /// THE FIX. A chosen destination whose render failed must NOT read as your copy — it must say it could not
    /// build the preview.
    func test_lensSelectedAndFailed_isUnavailable_neverYourCopy() {
        let state = LensPlatePresentation.resolve(lensSelected: true, hasLensImage: false, hasFailed: true)
        XCTAssertEqual(state, .unavailable)
        XCTAssertNotEqual(state, .yourCopy, "your copy must never stand in for the recipient's, silently")
    }

    /// A render still in flight is not a failure: the view's own flicker threshold owns that window, and a
    /// cache-warm resolve must not flash anything.
    func test_lensSelectedAndInFlight_isNotUnavailable() {
        XCTAssertEqual(LensPlatePresentation.resolve(lensSelected: true, hasLensImage: false, hasFailed: false),
                       .yourCopy)
    }

    /// The sentence has to do two jobs: name the failure, and correct what the pixels underneath are. Pinned
    /// because "couldn't preview" alone would leave the user believing they are looking at the outgoing copy.
    func test_unavailableMessage_namesBothTheFailureAndWhoseCopyThisIs() {
        let message = LensPlatePresentation.unavailableMessage
        XCTAssertTrue(message.localizedCaseInsensitiveContains("couldn't"), message)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("your copy"), message)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("not what they"), message)
    }
}
