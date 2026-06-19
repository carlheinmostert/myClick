import XCTest
import CryptoKit
@testable import MyClick

/// Tests for `AccountProvisioner` — the Slice-0 account-provisioning orchestration.
///
/// The provisioner ties two halves of the post-sign-in round-trip together:
///   1. `CryptoCore.bootstrap()` mints/loads the identity + vault keys and yields the
///      identity **public** key bytes;
///   2. `ApiClient.createAccount(authRef:identityPubkeyBase64:)` mints the account row and
///      publishes that key (base64).
///
/// These tests drive the orchestration with a mock account API and an isolated, software-
/// backed `CryptoCore` (a stub identity key on a unique keychain account, exactly as
/// `CryptoCoreTests` does), asserting the wiring, idempotence, and fail-loud propagation —
/// without a live `SupabaseClient`/auth session.
final class AccountProvisionerTests: XCTestCase {

    /// Records what `AccountProvisioner` hands to the family-1 `create_account` RPC, and can
    /// be primed to throw so the fail-loud path is exercised.
    private final class MockAccountApi: AccountProvisioningApi {
        struct CreateCall: Equatable {
            let authRef: String
            let identityPubkeyBase64: String?
        }
        private(set) var calls: [CreateCall] = []
        /// The account id the RPC "returns" (the server resolves it from auth.uid()).
        let returnedAccountID = UUID()
        /// When set, every `createAccount` throws this — to exercise fail-loud propagation.
        var errorToThrow: Error?

        @discardableResult
        func createAccount(authRef: String, identityPubkeyBase64: String?) async throws -> UUID {
            if let errorToThrow { throw errorToThrow }
            calls.append(CreateCall(authRef: authRef, identityPubkeyBase64: identityPubkeyBase64))
            return returnedAccountID
        }
    }

    private struct ProvisionFailed: Error, Equatable {}

    /// Build an isolated `CryptoCore` over a unique, software-backed identity-key store (the
    /// simulator/test path) and vault store, plus a mock Storage Port API — so `bootstrap()`
    /// mints a real, stable software identity key we can read back. Returns the core, its
    /// stores (for cleanup), and the public key bytes `bootstrap()` will yield.
    private func makeCore() throws -> (CryptoCore, IdentityKeyStore, VaultKeyStore) {
        let suffix = UUID().uuidString
        let idStore = IdentityKeyStore(account: "ap.id.\(suffix)", forceSoftwareKey: true)
        let vaultStore = VaultKeyStore(account: "ap.vault.\(suffix)")
        let core = CryptoCore(
            identityKeyStore: idStore,
            vaultKeyStore: vaultStore,
            storagePort: ApiClientStoragePort(api: MockKeyDistributionApi()))
        return (core, idStore, vaultStore)
    }

    /// (a) bootstrap's public key is what gets passed to createAccount, base64-encoded; and
    /// (b) createAccount is called with the correct auth ref.
    func test_ensureProvisioned_publishesBootstrapPublicKey_base64_withAuthRef() async throws {
        let (core, idStore, vaultStore) = try makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let api = MockAccountApi()
        let provisioner = AccountProvisioner(crypto: core, api: api)

        // The public key bootstrap will yield (idempotent: this mints it once; the
        // provisioner's own bootstrap call returns the same key).
        let expectedPubkey = try core.bootstrap()

        let accountID = UUID()
        let outcome = try await provisioner.ensureProvisioned(
            accountID: accountID, authRef: "parent@example.com")

        XCTAssertEqual(outcome, .provisioned)
        XCTAssertEqual(api.calls.count, 1)
        // (b) correct auth ref.
        XCTAssertEqual(api.calls.first?.authRef, "parent@example.com")
        // (a) the base64 of bootstrap's public key, exactly.
        XCTAssertEqual(api.calls.first?.identityPubkeyBase64, expectedPubkey.base64EncodedString())
        // And that base64 round-trips back to the public key bytes (not some other value).
        let sent = Data(base64Encoded: try XCTUnwrap(api.calls.first?.identityPubkeyBase64))
        XCTAssertEqual(sent, expectedPubkey)
    }

    /// (c) calling ensureProvisioned twice for the same account is safe and idempotent — the
    /// RPC is not re-issued once it has succeeded this launch.
    func test_ensureProvisioned_isIdempotent_acrossRepeatCalls() async throws {
        let (core, idStore, vaultStore) = try makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let api = MockAccountApi()
        let provisioner = AccountProvisioner(crypto: core, api: api)
        let accountID = UUID()

        let first = try await provisioner.ensureProvisioned(accountID: accountID, authRef: "p@example.com")
        let second = try await provisioner.ensureProvisioned(accountID: accountID, authRef: "p@example.com")

        XCTAssertEqual(first, .provisioned)
        XCTAssertEqual(second, .provisioned)
        // Exactly one create_account call despite two ensureProvisioned calls.
        XCTAssertEqual(api.calls.count, 1)
    }

    /// (d) a backend error PROPAGATES (fail-loud) — it is not swallowed — and a failed
    /// attempt does NOT mark the account provisioned, so the next sign-in retries.
    func test_ensureProvisioned_propagatesBackendError_andDoesNotMarkProvisioned() async throws {
        let (core, idStore, vaultStore) = try makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let api = MockAccountApi()
        api.errorToThrow = ProvisionFailed()
        let provisioner = AccountProvisioner(crypto: core, api: api)
        let accountID = UUID()

        do {
            _ = try await provisioner.ensureProvisioned(accountID: accountID, authRef: "p@example.com")
            XCTFail("expected the backend error to propagate (fail loud), but it was swallowed")
        } catch is ProvisionFailed {
            // expected — the error reached the caller, not absorbed.
        }

        // The failed attempt left the account un-provisioned: a retry re-issues the RPC.
        api.errorToThrow = nil
        let retry = try await provisioner.ensureProvisioned(accountID: accountID, authRef: "p@example.com")
        XCTAssertEqual(retry, .provisioned)
        XCTAssertEqual(api.calls.count, 1, "retry after a failure should issue exactly one successful call")
    }
}
