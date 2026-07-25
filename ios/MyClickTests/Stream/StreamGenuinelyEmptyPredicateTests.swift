import XCTest
@testable import MyClick

/// AS5 — `StreamViewModel.genuinelyEmpty` / `genuinelyOffline`, one assertion per meaningful input combination.
///
/// Pure predicates (like `showsInitialLoading`) so an OFFLINE first load can never masquerade as "nothing
/// shared with you". The `!initialLoadFailed` term is the load-bearing one: an errored first load is empty on
/// every other axis, so only that term keeps it out of the narrative empty state. The mutation guard below goes
/// red if the term is dropped.
@MainActor
final class StreamGenuinelyEmptyPredicateTests: XCTestCase {

    /// Default inputs = the one state that IS genuinely empty (loaded, empty, un-gated, load succeeded).
    private func empty(loadedOnce: Bool = true, entriesEmpty: Bool = true,
                       entitlementGated: Bool = false, initialLoadFailed: Bool = false) -> Bool {
        StreamViewModel.genuinelyEmpty(loadedOnce: loadedOnce, entriesEmpty: entriesEmpty,
                                       entitlementGated: entitlementGated, initialLoadFailed: initialLoadFailed)
    }

    private func offline(loadedOnce: Bool = true, entriesEmpty: Bool = true,
                         entitlementGated: Bool = false, initialLoadFailed: Bool = true) -> Bool {
        StreamViewModel.genuinelyOffline(loadedOnce: loadedOnce, entriesEmpty: entriesEmpty,
                                         entitlementGated: entitlementGated, initialLoadFailed: initialLoadFailed)
    }

    /// The single true case: loaded, empty, un-gated, and the load actually SUCCEEDED.
    func test_genuinelyEmpty_onlyWhenLoadedEmptyUngatedAndLoadSucceeded() {
        XCTAssertTrue(empty())
    }

    /// Still loading ⇒ NOT genuinely empty (the initial-loading cover owns the surface, not the empty state).
    func test_genuinelyEmpty_falseWhileLoading() {
        XCTAssertFalse(empty(loadedOnce: false))
    }

    /// Entries present ⇒ NOT empty.
    func test_genuinelyEmpty_falseWhenEntriesPresent() {
        XCTAssertFalse(empty(entriesEmpty: false))
    }

    /// Entitlement-gated ⇒ the count-only gate owns the surface, not the narrative empty state.
    func test_genuinelyEmpty_falseWhenEntitlementGated() {
        XCTAssertFalse(empty(entitlementGated: true))
    }

    /// MUTATION GUARD — an offline / errored FIRST load is empty on every OTHER axis (loaded, empty, un-gated),
    /// so ONLY the `!initialLoadFailed` term keeps it out of `genuinelyEmpty`. Drop that term and this goes red.
    func test_genuinelyEmpty_falseWhenInitialLoadFailed_thisIsTheOfflineDistinction() {
        XCTAssertFalse(empty(initialLoadFailed: true),
                       "an offline first load must NOT read as 'nothing shared with you'")
    }

    /// The offline twin: the same loaded/empty/un-gated state, but the first load FAILED.
    func test_genuinelyOffline_onlyWhenInitialLoadFailed() {
        XCTAssertTrue(offline())
        XCTAssertFalse(offline(initialLoadFailed: false),
                       "a successful empty is genuinely-empty, not offline")
    }

    /// Genuinely-empty and genuinely-offline are MUTUALLY EXCLUSIVE for any given input — never both true, so
    /// the view's if-chain can branch on either without ambiguity.
    func test_emptyAndOffline_areMutuallyExclusive() {
        for failed in [false, true] {
            let e = StreamViewModel.genuinelyEmpty(loadedOnce: true, entriesEmpty: true,
                                                   entitlementGated: false, initialLoadFailed: failed)
            let o = StreamViewModel.genuinelyOffline(loadedOnce: true, entriesEmpty: true,
                                                     entitlementGated: false, initialLoadFailed: failed)
            XCTAssertFalse(e && o, "genuinelyEmpty and genuinelyOffline must never both be true")
        }
    }
}
