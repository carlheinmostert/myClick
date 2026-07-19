import XCTest
@testable import MyClick

/// Every exit of `StreamViewModel.showsInitialLoading`, one test per branch.
///
/// This predicate has now been wrong on a real device TWICE — first leaving a black window uncovered on
/// cold launch, then leaving the "Loading your Stream..." spinner up forever for a recipient whose blobs
/// could not be decrypted. Both misses were the same shape: a state nobody enumerated. Hence a pure
/// function with a test per branch instead of prose inside a getter.
@MainActor
final class StreamInitialLoadingPredicateTests: XCTestCase {

    /// Default inputs = the healthy mid-load state (loading, nothing resolved yet).
    private func shows(
        isColdStartLoading: Bool = false,
        bytesEncrypted: Bool = true,
        hasRenderedFirstPhoto: Bool = false,
        loadedOnce: Bool = true,
        visibleIsEmpty: Bool = false,
        anyDisplayDecryptFailed: Bool = false
    ) -> Bool {
        StreamViewModel.showsInitialLoading(
            isColdStartLoading: isColdStartLoading,
            bytesEncrypted: bytesEncrypted,
            hasRenderedFirstPhoto: hasRenderedFirstPhoto,
            loadedOnce: loadedOnce,
            visibleIsEmpty: visibleIsEmpty,
            anyDisplayDecryptFailed: anyDisplayDecryptFailed)
    }

    // MARK: - The regression this file exists for

    /// THE bug, device-observed 2026-07-19. Entries loaded, the surface is FULL, and every decrypt has
    /// failed — so no photo will ever paint and the surface will never be empty. Before the fix this fell
    /// through to `true` and the spinner ran forever while the grid underneath had honest
    /// "Couldn't decrypt — tap to retry" tiles ready to show.
    func test_loadedWithEntries_butEveryDecryptFailed_handsOffToTheGrid_neverAForeverSpinner() {
        XCTAssertFalse(
            shows(hasRenderedFirstPhoto: false, loadedOnce: true, visibleIsEmpty: false,
                  anyDisplayDecryptFailed: true),
            "a resolved failure means the grid has something honest to show — the cover must get out of the way")
    }

    /// The same state WITHOUT a resolved failure is still genuinely loading — the cover stays. This is the
    /// guard that stops the fix above from being over-broad and re-opening the black window it replaced.
    func test_loadedWithEntries_nothingResolvedYet_keepsCovering() {
        XCTAssertTrue(
            shows(hasRenderedFirstPhoto: false, loadedOnce: true, visibleIsEmpty: false,
                  anyDisplayDecryptFailed: false),
            "entries present but nothing painted or failed yet ⇒ still loading, keep covering the black")
    }

    // MARK: - The pre-existing exits, pinned so the fix cannot disturb them

    /// A cold start always covers, whatever else is true — it is the earliest window and outranks the rest.
    func test_coldStart_alwaysCovers() {
        XCTAssertTrue(shows(isColdStartLoading: true, hasRenderedFirstPhoto: true, visibleIsEmpty: true))
    }

    /// The mock / synthetic path paints instantly, so it never needs a cover.
    func test_unencryptedPath_neverCovers() {
        XCTAssertFalse(shows(bytesEncrypted: false))
    }

    /// Once the first photo has painted, hand off to the grid forever.
    func test_firstPhotoPainted_handsOff() {
        XCTAssertFalse(shows(hasRenderedFirstPhoto: true))
    }

    /// Loaded and genuinely empty ⇒ the empty/entitlement state owns the surface, not a spinner.
    func test_loadedAndEmpty_showsTheEmptyState() {
        XCTAssertFalse(shows(loadedOnce: true, visibleIsEmpty: true))
    }

    /// NOT yet loaded and empty is the earliest black window — that one must still be covered. This is the
    /// distinction the first device miss got wrong (it keyed on `visible` being empty alone).
    func test_notYetLoadedAndEmpty_stillCovers() {
        XCTAssertTrue(shows(loadedOnce: false, visibleIsEmpty: true),
                      "pre-entries is the black window the cover exists for")
    }
}
