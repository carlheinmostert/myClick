#if MYCLICK_DEVELOPER
import XCTest
@testable import MyClick

/// Unit tests for the DEBUG multi-account switcher's one-shot add-account flag lifecycle.
///
/// The switcher arms `pendingAddAccount` in `beginAddAccount()` so the next sign-in callback is
/// treated as an ADDITIONAL held account (suffixed tags, crypto re-pointed, re-provisioned). The
/// flag is one-shot. The risk these tests pin down: if an add-account is ABANDONED (the sign-in
/// sheet is dismissed without signing in), the flag must be cleared by `cancelAddAccount()` so the
/// NEXT ordinary sign-in is NOT silently mis-routed into the add-account path.
///
/// The flag lifecycle is purely in-memory (`beginAddAccount` / `cancelAddAccount` /
/// `consumePendingAddAccount`); it touches neither the Keychain nor the live Supabase session, so it
/// is tested in isolation with the store's default init.
@MainActor
final class DevAccountSwitcherTests: XCTestCase {

    func test_beginAddAccount_armsFlag_consumeReturnsTrueOnce() {
        let switcher = DevAccountSwitcher()

        switcher.beginAddAccount()
        // Consuming an armed flag returns true exactly once...
        XCTAssertTrue(switcher.consumePendingAddAccount(),
                      "An armed add-account must consume as true.")
        // ...and is one-shot: a second read is false.
        XCTAssertFalse(switcher.consumePendingAddAccount(),
                       "The add-account flag is one-shot; a second consume must be false.")
    }

    func test_cancelAddAccount_clearsFlag_nextSignInNotTreatedAsAdd() {
        let switcher = DevAccountSwitcher()

        // Arm the add-account path...
        switcher.beginAddAccount()
        // ...then abandon it (sheet dismissed without signing in).
        switcher.cancelAddAccount()

        // The NEXT ordinary sign-in must NOT be treated as an add: the consumed flag is false.
        XCTAssertFalse(switcher.consumePendingAddAccount(),
                       "After cancelAddAccount(), the next sign-in must NOT be routed as an add.")
    }

    func test_cancelAddAccount_isIdempotent_whenNotArmed() {
        let switcher = DevAccountSwitcher()

        // Safe to call when not armed (a successful add already consumed the flag).
        switcher.cancelAddAccount()
        XCTAssertFalse(switcher.consumePendingAddAccount(),
                       "cancelAddAccount() on an unarmed switcher leaves the flag clear.")

        // And safe to call twice.
        switcher.beginAddAccount()
        switcher.cancelAddAccount()
        switcher.cancelAddAccount()
        XCTAssertFalse(switcher.consumePendingAddAccount(),
                       "Repeated cancelAddAccount() calls keep the flag clear.")
    }
}
#endif
