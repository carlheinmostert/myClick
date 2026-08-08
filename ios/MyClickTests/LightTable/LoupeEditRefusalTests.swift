import XCTest
@testable import MyClick

/// A71b — the loupe's two edit refusals.
///
/// Both used to be a `print`. A failed re-obscure left the previous render on screen with the just-drawn blur
/// missing from it, and a failed persist threw the edit away on close — neither said anything to the person who
/// had just drawn it. Safe against the original in both cases; dishonest about the user's own edit in both.
///
/// These are wording assertions, and that is the honest limit of what a unit test reaches here: the raise
/// itself happens inside `LightTableInspectEditor`'s private methods, which a SwiftUI `View` struct does not
/// expose. What this pins is that the two sentences exist, differ, and each states the fact its own failure
/// creates — so the strings cannot be softened into saying nothing.
final class LoupeEditRefusalTests: XCTestCase {

    /// The redraw refusal has to correct the reading "my edit did nothing": the face set DID change and only
    /// the picture did not, so it must name WHICH picture is on screen.
    func test_couldNotRedraw_saysTheDisplayedPictureIsTheOldOne() {
        let message = LoupeEditRefusal.couldNotRedraw
        XCTAssertTrue(message.localizedCaseInsensitiveContains("couldn't"), message)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("previous version"),
                      "must name what is on screen, not just report a failure: \(message)")
        XCTAssertFalse(message.localizedCaseInsensitiveContains("sorry"), "state the fact; do not apologise")
    }

    /// The persist refusal is the one that costs the user work — it must say the edit was not kept, not merely
    /// that something went wrong.
    func test_couldNotSave_saysTheEditWasNotKept() {
        let message = LoupeEditRefusal.couldNotSave
        XCTAssertTrue(message.localizedCaseInsensitiveContains("couldn't save"), message)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("unchanged"), message)
        XCTAssertFalse(message.localizedCaseInsensitiveContains("sorry"), "state the fact; do not apologise")
    }

    /// TWO FAILURES, TWO SENTENCES. "Your edit isn't drawn yet" and "your edit is gone" are different facts and
    /// must not collapse into one message — collapsing them is how the louder one gets lost.
    func test_theTwoRefusalsAreDistinct() {
        XCTAssertNotEqual(LoupeEditRefusal.couldNotRedraw, LoupeEditRefusal.couldNotSave)
    }
}
