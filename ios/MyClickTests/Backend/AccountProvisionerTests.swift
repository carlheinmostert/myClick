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

    /// Records what `AccountProvisioner` hands to the family-3 `create_click` RPC, and can be
    /// primed to throw so the Slice-1 fail-loud path is exercised. Returns a fixed Click id the
    /// tests assert is persisted as the active-Click stamp.
    private final class MockClickApi: ClickProvisioningApi {
        /// The Click name is E2EE at rest (migration 0023): `create_click` now receives base64
        /// CIPHERTEXT (sealed under the freshly-minted group key), never a plaintext name. The mock
        /// records the ciphertext base64 the provisioner sent + the category.
        struct CreateCall: Equatable {
            let nameCiphertextBase64: String
            let category: ClickCategory
        }
        private(set) var calls: [CreateCall] = []
        /// The Click id the RPC "returns" (the server mints it + the admin membership + v1).
        let returnedClickID = UUID()
        /// When set, every `createClick` throws this — to exercise fail-loud propagation.
        var errorToThrow: Error?
        /// When > 0, `createClick` sleeps this long before returning — a real suspension point so the
        /// concurrency test deterministically interleaves two callers across the create round-trip.
        var artificialDelayNanos: UInt64 = 0

        /// Records the creator's member-name writes (migration 0027): after group-key v1 is
        /// distributed to self, the provisioner seals the creator's own name under the group key and
        /// calls `set_member_name`. Recorded so a test can assert it was attempted.
        private(set) var memberNameCalls: [(clickID: UUID, nameCiphertextBase64: String)] = []

        @discardableResult
        func createClick(nameCiphertextBase64: String, category: ClickCategory) async throws -> UUID {
            if let errorToThrow { throw errorToThrow }
            if artificialDelayNanos > 0 { try? await Task.sleep(nanoseconds: artificialDelayNanos) }
            calls.append(CreateCall(nameCiphertextBase64: nameCiphertextBase64, category: category))
            return returnedClickID
        }

        func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws {
            memberNameCalls.append((clickID, nameCiphertextBase64))
        }
    }

    /// An in-memory `HomeClickStore` — the test stand-in for the per-account home-Click store
    /// on `AppSettings`/`UserDefaults`. The persisted stamp is also the Slice-1 idempotency
    /// bridge, so the tests drive it directly to prove "already stamped → no second Click".
    private final class MockHomeClick: HomeClickStore, @unchecked Sendable {
        private var map: [UUID: UUID] = [:]
        func homeClickID(forAccount accountID: UUID) -> UUID? { map[accountID] }
        func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) { map[accountID] = clickID }
    }

    private struct ProvisionFailed: Error, Equatable {}
    private struct ClickFailed: Error, Equatable {}

    /// Build an isolated `CryptoCore` over a unique, software-backed identity-key store (the
    /// simulator/test path) and vault store, plus a mock Storage Port API — so `bootstrap()`
    /// mints a real, stable software identity key we can read back. Returns the core, its
    /// stores (for cleanup), and the public key bytes `bootstrap()` will yield.
    private func makeCore() throws -> (CryptoCore, IdentityKeyStore, VaultKeyStore) {
        let (core, idStore, vaultStore, _) = try makeCoreWithPort()
        return (core, idStore, vaultStore)
    }

    /// As `makeCore`, but also returns the `MockKeyDistributionApi` behind the Storage Port so
    /// the Slice-1 tests can assert what `GroupKeyService.createAndDistribute` pushed across the
    /// port (the group-key v1 wrap for self) — everything captured is opaque base64 + ids.
    private func makeCoreWithPort() throws
        -> (CryptoCore, IdentityKeyStore, VaultKeyStore, MockKeyDistributionApi) {
        let suffix = UUID().uuidString
        let idStore = IdentityKeyStore(account: "ap.id.\(suffix)", forceSoftwareKey: true)
        let vaultStore = VaultKeyStore(account: "ap.vault.\(suffix)")
        let port = MockKeyDistributionApi()
        let core = CryptoCore(
            identityKeyStore: idStore,
            vaultKeyStore: vaultStore,
            storagePort: ApiClientStoragePort(api: port))
        return (core, idStore, vaultStore, port)
    }

    /// (a) bootstrap's public key is what gets passed to createAccount, base64-encoded; and
    /// (b) createAccount is called with the correct auth ref.
    func test_ensureProvisioned_publishesBootstrapPublicKey_base64_withAuthRef() async throws {
        let (core, idStore, vaultStore) = try makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let api = MockAccountApi()
        let provisioner = AccountProvisioner(
            crypto: core, api: api, clickApi: MockClickApi(), homeClick: MockHomeClick())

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
        let provisioner = AccountProvisioner(
            crypto: core, api: api, clickApi: MockClickApi(), homeClick: MockHomeClick())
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
        let provisioner = AccountProvisioner(
            crypto: core, api: api, clickApi: MockClickApi(), homeClick: MockHomeClick())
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

    // MARK: - Slice 1: first (family) Click + group-key v1 to self

    /// (a) `ensureFirstClick` calls `create_click` once with the family name + `.family`
    ///     category, and (3) the returned Click id is persisted as the active-Click stamp.
    func test_ensureFirstClick_createsFamilyClick_andPersistsActiveClickID() async throws {
        let (core, idStore, vaultStore, _) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()   // the provisioner does this in ensureProvisioned; do it here directly

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()
        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp)
        let accountID = UUID()

        let outcome = try await provisioner.ensureFirstClick(accountID: accountID)

        XCTAssertEqual(outcome, .created(clickID: clickApi.returnedClickID))
        // (a) exactly one create_click, with the `.family` category and the name as CIPHERTEXT (the
        // Click name is E2EE at rest, migration 0023 — never a plaintext name on the wire).
        XCTAssertEqual(clickApi.calls.count, 1)
        XCTAssertEqual(clickApi.calls.first?.category, .family)
        let nameCipher = try XCTUnwrap(clickApi.calls.first?.nameCiphertextBase64)
        XCTAssertFalse(nameCipher.isEmpty, "the Click name is sent as non-empty base64 ciphertext")
        XCTAssertNotEqual(nameCipher, AccountProvisioner.firstClickName, "the plaintext name is never sent")
        // It decodes to AES-256-GCM ciphertext (12-byte nonce + name + 16-byte tag), not the plaintext.
        let nameBytes = try XCTUnwrap(Data(base64Encoded: nameCipher))
        XCTAssertEqual(nameBytes.count, Data(AccountProvisioner.firstClickName.utf8).count + 28,
                       "ciphertext == nonce(12) + plaintext + tag(16); proves a real seal, not double-encoded base64")
        // (3) the returned Click id is the persisted active-Click stamp.
        XCTAssertEqual(stamp.homeClickID(forAccount: accountID), clickApi.returnedClickID)
    }

    /// (b) the group key (v1) is distributed to exactly one member — self — wrapped under self's
    ///     own identity public key, and the embedding ciphertext is never re-encrypted (only the
    ///     small group-key wrap crosses the port). Asserted at the opaque Storage Port boundary.
    func test_ensureFirstClick_distributesGroupKeyV1_toSelfOnly() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: MockHomeClick())
        let accountID = UUID()

        _ = try await provisioner.ensureFirstClick(accountID: accountID)

        // Exactly one distribution, version 1, to the click the RPC returned.
        XCTAssertEqual(port.distributedGroupKeys.count, 1)
        let dist = try XCTUnwrap(port.distributedGroupKeys.first)
        XCTAssertEqual(dist.clickID, clickApi.returnedClickID)
        XCTAssertEqual(dist.version, GroupKeyVersion.initialVersion) // v1
        // One member wrap, and it is for SELF (the sole initial member).
        XCTAssertEqual(dist.memberWraps.count, 1)
        XCTAssertEqual(dist.memberWraps.first?.accountID, accountID)
        // The wrap is non-empty opaque base64 — the group key sealed under self's identity key.
        XCTAssertFalse(try XCTUnwrap(dist.memberWraps.first?.wrappedGroupKeyBase64).isEmpty)
        // No embedding ciphertext was written — Slice 1 only distributes the group key.
        XCTAssertTrue(port.storedEmbeddings.isEmpty)
    }

    /// (c) a SECOND `ensureFirstClick` with the active-Click id already stamped does NOT create
    ///     another Click — idempotent via the v1 bridge stamp (no list-my-clicks RPC yet).
    func test_ensureFirstClick_isIdempotent_doesNotCreateSecondClick() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()
        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp)
        let accountID = UUID()

        let first = try await provisioner.ensureFirstClick(accountID: accountID)
        let second = try await provisioner.ensureFirstClick(accountID: accountID)

        XCTAssertEqual(first, .created(clickID: clickApi.returnedClickID))
        XCTAssertEqual(second, .alreadyPresent(clickID: clickApi.returnedClickID))
        // Exactly one create_click and one distribution despite two ensureFirstClick calls.
        XCTAssertEqual(clickApi.calls.count, 1)
        XCTAssertEqual(port.distributedGroupKeys.count, 1)
    }

    /// (c2) idempotency is DURABLE across a fresh provisioner (a relaunch): a pre-stamped active
    ///      Click is honoured even by a brand-new provisioner instance with an empty process set.
    func test_ensureFirstClick_honoursPreexistingStamp_acrossFreshProvisioner() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()
        let accountID = UUID()
        let preexisting = UUID()
        stamp.setHomeClickID(preexisting, forAccount: accountID)   // as if a prior launch minted it

        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp)
        let outcome = try await provisioner.ensureFirstClick(accountID: accountID)

        XCTAssertEqual(outcome, .alreadyPresent(clickID: preexisting))
        XCTAssertEqual(clickApi.calls.count, 0, "a pre-stamped account must not create a second Click")
        XCTAssertEqual(port.distributedGroupKeys.count, 0)
    }

    /// (c3) CONCURRENCY: two `ensureFirstClick` calls fired at the SAME instant for the same account
    ///      (the issue #337 race — `SignInView` and the dev switcher both calling `refreshAndProvision`
    ///      ~35 ms apart) coalesce into ONE family-Click creation. Before the fix both calls read the
    ///      home-Click stamp as absent (it is written only after create+distribute returns) and each ran
    ///      `create_click`, minting two "My family" Clicks. The in-flight-task cache makes the second
    ///      caller await the first caller's task instead. We assert `create_click` ran EXACTLY ONCE and
    ///      the group key was distributed exactly once, regardless of the concurrent double call.
    func test_ensureFirstClick_concurrentDoubleCall_createsExactlyOneFamilyClick() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        clickApi.artificialDelayNanos = 20_000_000   // 20 ms — a real suspension across the create round-trip
        let stamp = MockHomeClick()
        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp)
        let accountID = UUID()

        // Fire two ensureFirstClick calls concurrently for the SAME account and await both. The actor
        // serializes the entry, but the WORK (create_click round-trip) is async — so without coalescing
        // the second call's stamp-read precedes the first call's stamp-write, and both would create.
        async let first = provisioner.ensureFirstClick(accountID: accountID)
        async let second = provisioner.ensureFirstClick(accountID: accountID)
        let outcomes = try await [first, second]

        // The decisive assertion: the family-Click creation ran EXACTLY ONCE despite two concurrent calls.
        XCTAssertEqual(clickApi.calls.count, 1, "two concurrent ensureFirstClick calls must mint ONE family Click (#337)")
        // And the group key was distributed exactly once (no second crypto-inert/duplicate Click).
        XCTAssertEqual(port.distributedGroupKeys.count, 1, "exactly one group-key v1 distribution for the single Click")
        // Both calls resolve to the SAME Click id — one `.created`, the coalesced one `.alreadyPresent`.
        XCTAssertEqual(Set(outcomes.map(\.clickID)), [clickApi.returnedClickID])
        let createdCount = outcomes.filter { if case .created = $0 { return true } else { return false } }.count
        XCTAssertEqual(createdCount, 1, "exactly one caller reports it created the Click; the other is alreadyPresent")
        // The home-Click stamp is the single created Click.
        XCTAssertEqual(stamp.homeClickID(forAccount: accountID), clickApi.returnedClickID)
    }

    /// (d) a backend error from `create_click` PROPAGATES (fail-loud) — it is not swallowed —
    ///     and a failed attempt leaves the account UN-stamped (no active-Click id), so the next
    ///     sign-in retries cleanly and no group key is distributed for a Click that never landed.
    func test_ensureFirstClick_propagatesClickError_andDoesNotStamp() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        clickApi.errorToThrow = ClickFailed()
        let stamp = MockHomeClick()
        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp)
        let accountID = UUID()

        do {
            _ = try await provisioner.ensureFirstClick(accountID: accountID)
            XCTFail("expected the create_click error to propagate (fail loud), but it was swallowed")
        } catch is ClickFailed {
            // expected — the error reached the caller, not absorbed.
        }

        // No stamp, and no group-key distribution for a Click that never landed.
        XCTAssertNil(stamp.homeClickID(forAccount: accountID))
        XCTAssertTrue(port.distributedGroupKeys.isEmpty)

        // A retry after the backend recovers mints the Click exactly once and stamps it.
        clickApi.errorToThrow = nil
        let retry = try await provisioner.ensureFirstClick(accountID: accountID)
        XCTAssertEqual(retry, .created(clickID: clickApi.returnedClickID))
        XCTAssertEqual(clickApi.calls.count, 1, "retry after a failure should issue exactly one create_click")
        XCTAssertEqual(stamp.homeClickID(forAccount: accountID), clickApi.returnedClickID)
    }

    // MARK: - Shared create+distribute helper (the CreateClickView path)

    /// The user-initiated `CreateClickView` flow and onboarding both go through
    /// `createClickEstablishingGroupKey`. This proves a NON-family Click created that way is NOT
    /// crypto-inert: it both calls `create_click` AND distributes the creator's group-key v1
    /// wrapped to self (the sole initial member). Without this second step the Click would have a
    /// `group_key_version` row but no `group_key_wrap`, and later admitting a member would fail
    /// closed — the bug this method exists to prevent.
    func test_createClickEstablishingGroupKey_nonFamily_createsClickAndDistributesKeyToSelf() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()
        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp)
        let accountID = UUID()

        let clickID = try await provisioner.createClickEstablishingGroupKey(
            name: "New school Click", category: .school, accountID: accountID)

        // create_click was called once, with the given (non-family) category and the name as CIPHERTEXT
        // (E2EE at rest, migration 0023 — sealed under the freshly-minted group key, never plaintext).
        XCTAssertEqual(clickID, clickApi.returnedClickID)
        XCTAssertEqual(clickApi.calls.count, 1)
        XCTAssertEqual(clickApi.calls.first?.category, .school)
        let schoolCipher = try XCTUnwrap(clickApi.calls.first?.nameCiphertextBase64)
        XCTAssertNotEqual(schoolCipher, "New school Click", "the plaintext name is never sent")
        XCTAssertEqual(try XCTUnwrap(Data(base64Encoded: schoolCipher)).count,
                       Data("New school Click".utf8).count + 28, "a real AES-256-GCM seal, not double-encoded base64")

        // The creator's group-key v1 was distributed to exactly one member — self.
        XCTAssertEqual(port.distributedGroupKeys.count, 1)
        let dist = try XCTUnwrap(port.distributedGroupKeys.first)
        XCTAssertEqual(dist.clickID, clickApi.returnedClickID)
        XCTAssertEqual(dist.version, GroupKeyVersion.initialVersion) // v1
        XCTAssertEqual(dist.memberWraps.count, 1)
        XCTAssertEqual(dist.memberWraps.first?.accountID, accountID)
        XCTAssertFalse(try XCTUnwrap(dist.memberWraps.first?.wrappedGroupKeyBase64).isEmpty)

        // It deliberately does NOT stamp the active Click — creating a non-family Click must not
        // move the camera's recognition roster (CreateClickView's "recognition context untouched").
        XCTAssertNil(stamp.homeClickID(forAccount: accountID))
    }

    /// (e) `create_click` SUCCEEDS but the group-key distribution THROWS — the error PROPAGATES
    ///     (fail-loud, not swallowed) and the account is left UN-stamped, so the failure is never
    ///     silently committed and the next sign-in retries.
    ///
    /// Honest partial-failure semantics: this is the path where `ensureFirstClick` is NOT atomic.
    /// There is no server-side reconciliation in this v1 bridge, so a create-success +
    /// distribute-FAIL leaves an ORPHANED Click server-side (the RPC already minted it, its admin
    /// membership, and group_key_version 1) AND no local stamp. Because the stamp is the only
    /// "already minted" signal we have (no list-my-clicks RPC yet), the retry below proceeds and
    /// creates a SECOND Click — exactly what would happen in production. We assert that real
    /// behaviour rather than an idealized "exactly one Click": the orphan-on-partial-failure is a
    /// known v1 bridge limitation, tracked for the list-my-clicks RPC backlog. The point verified
    /// here is fail-loud + no-stamp, NOT atomicity.
    func test_ensureFirstClick_propagatesGroupKeyDistributionError_andDoesNotStamp() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()                 // create_click SUCCEEDS
        port.distributeGroupKeyError = ClickFailed()  // but distribution THROWS
        let stamp = MockHomeClick()
        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp)
        let accountID = UUID()

        do {
            _ = try await provisioner.ensureFirstClick(accountID: accountID)
            XCTFail("expected the group-key distribution error to propagate (fail loud), but it was swallowed")
        } catch is ClickFailed {
            // expected — the distribution error reached the caller, not absorbed.
        }

        // (3) NO active-Click stamp written — the failure was not silently committed.
        XCTAssertNil(stamp.homeClickID(forAccount: accountID))
        // (1) the Click WAS created before distribution ran — i.e. distribution was reached and
        //     attempted (the create_click call landed first). This is the orphaned Click.
        XCTAssertEqual(clickApi.calls.count, 1, "create_click runs before distribution; the Click was minted")
        // No distribution was recorded — the mock threw before appending.
        XCTAssertTrue(port.distributedGroupKeys.isEmpty)

        // Retry after the distribution path recovers. Because there is no stamp and no
        // list-my-clicks RPC, the retry proceeds and creates a SECOND Click — the honest
        // orphan-on-partial-failure behaviour of the v1 bridge (tracked: list-my-clicks RPC).
        port.distributeGroupKeyError = nil
        let retry = try await provisioner.ensureFirstClick(accountID: accountID)
        XCTAssertEqual(retry, .created(clickID: clickApi.returnedClickID))
        XCTAssertEqual(clickApi.calls.count, 2, "no stamp + no reconciliation → the retry creates a SECOND Click")
        XCTAssertEqual(port.distributedGroupKeys.count, 1, "the recovered retry distributes group-key v1 once")
        // Only now, after both halves succeed, is the active-Click id stamped.
        XCTAssertEqual(stamp.homeClickID(forAccount: accountID), clickApi.returnedClickID)
    }
}
