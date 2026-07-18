#if MYCLICK_ACCOUNT_SWITCHER
import XCTest
import Foundation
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

    // MARK: - BUG 1: identity-key MISMATCH GUARD (fail-loud, never silently fail-closed)

    /// A configurable `IdentityKeyPublishApi` double: returns a primed server pubkey (or nil /
    /// throws) and records republish calls. No Backend, no Enclave — pure logic.
    private final class StubIdentityApi: IdentityKeyPublishApi {
        var serverPubkeyBase64: String?
        var fetchError: Error?
        private(set) var published: [String] = []
        init(serverPubkeyBase64: String? = nil) { self.serverPubkeyBase64 = serverPubkeyBase64 }
        func fetchAccountPubkey(accountID: UUID) async throws -> String? {
            if let fetchError { throw fetchError }
            return serverPubkeyBase64
        }
        func publishIdentityKey(pubkeyBase64: String) async throws { published.append(pubkeyBase64) }
    }

    private struct DummyError: Error {}

    /// The guard MUST fire loudly when the server's published pubkey DIFFERS from this device's
    /// just-loaded pubkey: that is the orphaned-wrap state (empty recognition + id-stub Click names)
    /// and a developer must SEE why, not be left with a silent fail-closed.
    func test_pubkeyMismatch_serverDiffersFromDevice_producesLoudDiagnostic() async {
        let device = Data("DEVICE-PUBKEY".utf8)
        // Server holds a DIFFERENT key than this device's.
        let api = StubIdentityApi(serverPubkeyBase64: Data("SERVER-OTHER-PUBKEY".utf8).base64EncodedString())
        let switcher = DevAccountSwitcher(identityApi: api)

        let diagnostic = await switcher.pubkeyMismatchDiagnostic(accountID: UUID(), devicePubkey: device)
        XCTAssertNotNil(diagnostic, "A confirmed server/device pubkey divergence must produce a loud diagnostic, not a silent fail-closed.")
        XCTAssertTrue(diagnostic?.contains("Repair keys") == true,
                      "The diagnostic should point the developer at the recovery affordance.")
    }

    /// When the server's pubkey MATCHES this device's, there is no mismatch — the guard stays quiet
    /// (no false alarm). This is the healthy switched-in account.
    func test_pubkeyMismatch_serverMatchesDevice_isQuiet() async {
        let device = Data("MATCHING-PUBKEY".utf8)
        let api = StubIdentityApi(serverPubkeyBase64: device.base64EncodedString())
        let switcher = DevAccountSwitcher(identityApi: api)

        let diagnostic = await switcher.pubkeyMismatchDiagnostic(accountID: UUID(), devicePubkey: device)
        XCTAssertNil(diagnostic, "Matching keys are not a mismatch; the guard must stay quiet.")
    }

    /// An account that has not published a key yet (server returns nil) is NOT a confirmed mismatch —
    /// the guard stays quiet (e.g. a brand-new account mid-provision), never crying wolf.
    func test_pubkeyMismatch_serverUnpublished_isQuiet() async {
        let api = StubIdentityApi(serverPubkeyBase64: nil)
        let switcher = DevAccountSwitcher(identityApi: api)

        let diagnostic = await switcher.pubkeyMismatchDiagnostic(accountID: UUID(), devicePubkey: Data("DEV".utf8))
        XCTAssertNil(diagnostic, "An unpublished server key is not a confirmed mismatch; stay quiet.")
    }

    /// A transient read failure (network blip) is NOT treated as a mismatch — the guard stays quiet
    /// rather than blaming the keys for a connectivity problem.
    func test_pubkeyMismatch_readUnreachable_isQuiet() async {
        let api = StubIdentityApi(serverPubkeyBase64: "irrelevant")
        api.fetchError = DummyError()
        let switcher = DevAccountSwitcher(identityApi: api)

        let diagnostic = await switcher.pubkeyMismatchDiagnostic(accountID: UUID(), devicePubkey: Data("DEV".utf8))
        XCTAssertNil(diagnostic, "An unreachable read is not a confirmed mismatch; stay quiet.")
    }
}
#endif
