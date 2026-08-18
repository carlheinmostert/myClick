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
        /// What the server reports as the account's REGISTERED identity key (ADR-0048 Stage 0).
        /// `nil` = nothing published yet, i.e. this device is the first — the default, so every
        /// pre-existing test keeps exercising the primary-device path unchanged.
        var registeredPubkeyBase64: String?
        /// When set, `fetchAccountPubkey` throws — exercising the deliberate fail-OPEN.
        var pubkeyFetchError: Error?

        @discardableResult
        func createAccount(authRef: String, identityPubkeyBase64: String?) async throws -> UUID {
            if let errorToThrow { throw errorToThrow }
            calls.append(CreateCall(authRef: authRef, identityPubkeyBase64: identityPubkeyBase64))
            return returnedAccountID
        }

        func fetchAccountPubkey(accountID: UUID) async throws -> String? {
            if let pubkeyFetchError { throw pubkeyFetchError }
            return registeredPubkeyBase64
        }

        // ADR-0048 §10 — the dormancy gate's two calls.
        //
        // `reclaimSucceeds` defaults FALSE, i.e. the reclaim throws, i.e. the incumbent device is
        // still live. That is deliberately the pre-amendment behaviour, so every expectation already
        // written in this file about `.secondaryDevice` keeps meaning what it meant.
        var reclaimSucceeds = false
        private(set) var assertCount = 0
        private(set) var reclaimCount = 0
        @discardableResult
        func assertIdentityKey(pubkeyBase64: String) async throws -> String {
            assertCount += 1
            return "stamped"
        }
        @discardableResult
        func reclaimIdentityKey(pubkeyBase64: String) async throws -> String {
            reclaimCount += 1
            guard reclaimSucceeds else { throw NSError(domain: "reclaim", code: 1) }
            return "reclaimed"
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
        private(set) var streamingEnabledCalls: [(clickID: UUID, enabled: Bool)] = []

        /// The purpose set each `createClick` was handed (migration 0078 / slice 812), recorded
        /// SEPARATELY from `CreateCall` so the existing `CreateCall` equality assertions keep their
        /// shape. Lets a test assert the family auto-create declares NO purposes
        /// (consent-purposes-spec §5.4) — i.e. `createPurposes == [[]]` after `ensureFirstClick`.
        private(set) var createPurposes: [[ClickPurpose]] = []

        @discardableResult
        func createClick(
            nameCiphertextBase64: String, category: ClickCategory, purposes: [ClickPurpose],
            nameServerVisible: String?
        ) async throws -> UUID {
            if let errorToThrow { throw errorToThrow }
            if artificialDelayNanos > 0 { try? await Task.sleep(nanoseconds: artificialDelayNanos) }
            calls.append(CreateCall(nameCiphertextBase64: nameCiphertextBase64, category: category))
            createPurposes.append(purposes)
            return returnedClickID
        }

        func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws {
            memberNameCalls.append((clickID, nameCiphertextBase64))
        }

        func setStreamingEnabled(clickID: UUID, enabled: Bool) async throws {
            streamingEnabledCalls.append((clickID, enabled))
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

    /// A `ClicksReadApi` stand-in for the server-side idempotency read (issue #320). It returns a
    /// canned set of `list_my_clicks` rows, can be primed to THROW (the offline path the provisioner
    /// must fall back from gracefully), and records how many times it was consulted so a test can prove
    /// the read actually ran.
    private final class MockClicksReadApi: ClicksReadApi, @unchecked Sendable {
        /// The rows `list_my_clicks` "returns". Default empty = "this account owns no Clicks yet".
        var rows: [MyClickRow] = []
        /// When set, `listMyClicks` throws this — to exercise the offline / transient-failure fallback.
        /// If `throwOnlyFirstNCalls` is also set, only the first N calls throw (the retry-then-succeed
        /// path, issue #396); otherwise every call throws (the retries-exhausted path).
        var errorToThrow: Error?
        /// When > 0 (with `errorToThrow` set), only the FIRST N invocations throw and subsequent ones
        /// succeed — so a test can prove the retry loop rides out a transient blip (issue #396).
        var throwOnlyFirstNCalls = 0
        /// How many times the read was invoked (so a test can assert it was consulted / retried).
        private(set) var callCount = 0

        /// Build a single `.family` admin row as `list_my_clicks` would emit for an account that already
        /// owns its family Click (the reinstall / second-device case the server read heals).
        static func familyAdminRow(clickID: UUID) -> MyClickRow {
            MyClickRow(
                clickID: clickID,
                nameCiphertextBase64: "ZmFr", // opaque, irrelevant to the idempotency decision
                nameNeedsBackfill: false,
                category: .family,
                canCapture: true,
                isAdmin: true,
                state: .active,
                memberCount: 1)
        }

        func listMyClicks() async throws -> [MyClickRow] {
            callCount += 1
            if let errorToThrow {
                // `throwOnlyFirstNCalls == 0` → every call throws (retries-exhausted). Otherwise throw
                // only while callCount is within the first N, then succeed (retry-then-succeed, #396).
                if throwOnlyFirstNCalls == 0 || callCount <= throwOnlyFirstNCalls { throw errorToThrow }
            }
            return rows
        }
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

        // LT-3: a non-family Click auto-enables streaming for the creator so it is a valid publish
        // destination immediately (server default streaming_enabled=false).
        XCTAssertEqual(clickApi.streamingEnabledCalls.count, 1)
        XCTAssertEqual(clickApi.streamingEnabledCalls.first?.clickID, clickApi.returnedClickID)
        XCTAssertEqual(clickApi.streamingEnabledCalls.first?.enabled, true)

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

    // MARK: - Server-side idempotency (issue #320 — list_my_clicks replaces the local stamp)

    /// (#320-a) The reinstall / second-device case: NO local stamp, but the server (`list_my_clicks`)
    ///          reports the account already owns a family Click. The provisioner must NOT mint a second
    ///          Click — it returns `.alreadyPresent` for the server's Click and HEALS the local stamp,
    ///          so the offline self-enrolment target works thereafter. This is the duplicate-family-Click
    ///          failure mode the local-stamp-only bridge could not see.
    func test_ensureFirstClick_serverReportsExistingFamily_noStamp_doesNotCreateSecondClick() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()                 // EMPTY — as on a fresh install / second device
        let serverClickID = UUID()
        let clicksRead = MockClicksReadApi()
        clicksRead.rows = [MockClicksReadApi.familyAdminRow(clickID: serverClickID)]

        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp, clicksRead: clicksRead)
        let accountID = UUID()

        let outcome = try await provisioner.ensureFirstClick(accountID: accountID)

        // The decisive assertion: the server-reported Click is adopted, no second Click is minted.
        XCTAssertEqual(outcome, .alreadyPresent(clickID: serverClickID))
        XCTAssertEqual(clickApi.calls.count, 0, "an existing server family Click must NOT trigger a second create")
        XCTAssertEqual(port.distributedGroupKeys.count, 0)
        XCTAssertEqual(clicksRead.callCount, 1, "the server idempotency read was consulted")
        // The local stamp is healed to the server's Click (the self-enrolment target now resolves offline).
        XCTAssertEqual(stamp.homeClickID(forAccount: accountID), serverClickID)
    }

    /// (#320-b) A NON-family or non-admin server Click does NOT count as "already provisioned my family
    ///          Click": the account still mints its own `.family` Click. Proves the server match is
    ///          narrowed to `category == .family && isAdmin` (the exact shape the provisioner creates),
    ///          so e.g. a school Click the account administers, or a family Click it merely joined, does
    ///          not suppress the onboarding family Click.
    func test_ensureFirstClick_serverHasOnlyNonFamilyOrJoined_stillCreatesFamilyClick() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()
        let clicksRead = MockClicksReadApi()
        clicksRead.rows = [
            // A school Click the account administers — wrong category.
            MyClickRow(clickID: UUID(), nameCiphertextBase64: "ZmFr", nameNeedsBackfill: false,
                       category: .school, canCapture: true, isAdmin: true, state: .active, memberCount: 3),
            // A family Click the account merely JOINED (not admin) — does not count as "my own family".
            MyClickRow(clickID: UUID(), nameCiphertextBase64: "ZmFr", nameNeedsBackfill: false,
                       category: .family, canCapture: false, isAdmin: false, state: .active, memberCount: 4),
        ]

        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp, clicksRead: clicksRead)
        let accountID = UUID()

        let outcome = try await provisioner.ensureFirstClick(accountID: accountID)

        // None of the server rows is an own-admin family Click → the family Click IS created.
        XCTAssertEqual(outcome, .created(clickID: clickApi.returnedClickID))
        XCTAssertEqual(clickApi.calls.count, 1)
        XCTAssertEqual(clickApi.calls.first?.category, .family)
        XCTAssertEqual(stamp.homeClickID(forAccount: accountID), clickApi.returnedClickID)
    }

    /// (#320-c) OFFLINE-graceful with a stamp: the server read THROWS (no network), and a local stamp
    ///          already exists. The provisioner must fall back to the stamp — `.alreadyPresent`, no
    ///          create — never hard-fail sign-in for lack of network (CLAUDE.md "behaviour correct offline").
    func test_ensureFirstClick_serverReadThrows_withStamp_fallsBackToStamp() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()
        let stamped = UUID()
        stamp.setHomeClickID(stamped, forAccount: UUID())   // unrelated; replaced below for the real account
        let clicksRead = MockClicksReadApi()
        clicksRead.errorToThrow = ProvisionFailed()         // offline / transient read failure (every attempt)

        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp, clicksRead: clicksRead,
            serverReadRetryBaseDelayNanos: 0)   // #396: no real sleeping in the retry loop under test
        let accountID = UUID()
        stamp.setHomeClickID(stamped, forAccount: accountID)  // a prior launch minted the family Click

        let outcome = try await provisioner.ensureFirstClick(accountID: accountID)

        XCTAssertEqual(outcome, .alreadyPresent(clickID: stamped), "offline → honour the local stamp")
        XCTAssertEqual(clickApi.calls.count, 0, "a failed read must NOT cause a duplicate when a stamp exists")
        XCTAssertEqual(port.distributedGroupKeys.count, 0)
        // #396: the read is RETRIED (3 attempts total) before falling back to the stamp.
        XCTAssertEqual(clicksRead.callCount, 3, "the read was retried to exhaustion before falling back")
    }

    /// (#320-d) OFFLINE-graceful with NO stamp: the server read THROWS and there is no local stamp.
    ///          The provisioner degrades to the original v1 behaviour — it mints exactly one family
    ///          Click (better to create than to block sign-in with no network). The failed read is
    ///          fail-SOFT (swallowed to a log), unlike a genuine create failure which still fails loud.
    func test_ensureFirstClick_serverReadThrows_noStamp_degradesToCreatingOneClick() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()                  // EMPTY
        let clicksRead = MockClicksReadApi()
        clicksRead.errorToThrow = ProvisionFailed()  // offline (every attempt)

        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp, clicksRead: clicksRead,
            serverReadRetryBaseDelayNanos: 0)   // #396: no real sleeping in the retry loop under test
        let accountID = UUID()

        let outcome = try await provisioner.ensureFirstClick(accountID: accountID)

        // The read failed SOFT (not propagated, after retries) and the provisioner created the Click once.
        XCTAssertEqual(outcome, .created(clickID: clickApi.returnedClickID))
        XCTAssertEqual(clickApi.calls.count, 1, "no stamp + failed read → degrade to creating exactly one Click")
        XCTAssertEqual(port.distributedGroupKeys.count, 1)
        XCTAssertEqual(stamp.homeClickID(forAccount: accountID), clickApi.returnedClickID)
        XCTAssertEqual(clicksRead.callCount, 3, "the read was retried to exhaustion before degrading to create")
    }

    // MARK: - Tri-state read: confirmed-empty vs read-failure (issue #396)

    /// (#396-a) THE CORE BUG: a STALE local stamp + the server CONFIRMS no family Click. Before the fix
    ///          `existingFamilyClickIDFromServer` returned `nil` for "confirmed empty", indistinguishable
    ///          from a read failure, and the caller honoured the stale stamp → the account was left with
    ///          no family Click and no path to auto-create one. The tri-state fix makes a confirmed-empty
    ///          server read ALWAYS create, regardless of the stale stamp, and overwrite it with the real id.
    func test_ensureFirstClick_confirmedEmpty_withStaleStamp_createsAndHealsStamp() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()
        let accountID = UUID()
        let staleClickID = UUID()
        stamp.setHomeClickID(staleClickID, forAccount: accountID)   // a leftover id for a Click that no longer exists
        let clicksRead = MockClicksReadApi()
        clicksRead.rows = []                                         // server SUCCEEDS and confirms: no family Click

        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp, clicksRead: clicksRead,
            serverReadRetryBaseDelayNanos: 0)

        let outcome = try await provisioner.ensureFirstClick(accountID: accountID)

        // The decisive #396 assertion: a confirmed-empty server read CREATES, ignoring the stale stamp.
        XCTAssertEqual(outcome, .created(clickID: clickApi.returnedClickID),
                       "a confirmed-empty server read must create even when a stale stamp is present")
        XCTAssertEqual(clickApi.calls.count, 1, "the genuinely-missing family Click is created")
        XCTAssertEqual(clickApi.calls.first?.category, .family)
        XCTAssertEqual(port.distributedGroupKeys.count, 1)
        // The stale stamp is overwritten with the real, freshly-created Click id (no longer dangling).
        XCTAssertEqual(stamp.homeClickID(forAccount: accountID), clickApi.returnedClickID)
        XCTAssertEqual(clicksRead.callCount, 1, "a successful read is not retried")
    }

    /// (#396-b) The stamp is consulted ONLY on a read failure, NEVER on a confirmed-empty result. With the
    ///          server confirming empty AND a stale stamp present, the stamp must NOT short-circuit creation
    ///          — proved by the create actually running (the contrast to the #320-c read-FAILURE case, where
    ///          the same stamp DOES short-circuit). Together these pin the invariant from both sides.
    func test_ensureFirstClick_confirmedEmpty_doesNotConsultStamp_whileReadFailureDoes() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let stampedID = UUID()

        // Case 1 — CONFIRMED EMPTY + stamp present → CREATE (stamp ignored).
        do {
            let clickApi = MockClickApi()
            let stamp = MockHomeClick()
            let accountID = UUID()
            stamp.setHomeClickID(stampedID, forAccount: accountID)
            let clicksRead = MockClicksReadApi()
            clicksRead.rows = []   // confirmed empty
            let provisioner = AccountProvisioner(
                crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp, clicksRead: clicksRead,
                serverReadRetryBaseDelayNanos: 0)
            let outcome = try await provisioner.ensureFirstClick(accountID: accountID)
            XCTAssertEqual(outcome, .created(clickID: clickApi.returnedClickID))
            XCTAssertEqual(clickApi.calls.count, 1, "confirmed-empty ignores the stamp and creates")
        }

        // Case 2 — READ FAILURE + same stamp present → ADOPT the stamp (no create).
        do {
            let clickApi = MockClickApi()
            let stamp = MockHomeClick()
            let accountID = UUID()
            stamp.setHomeClickID(stampedID, forAccount: accountID)
            let clicksRead = MockClicksReadApi()
            clicksRead.errorToThrow = ProvisionFailed()   // every attempt fails
            let provisioner = AccountProvisioner(
                crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp, clicksRead: clicksRead,
                serverReadRetryBaseDelayNanos: 0)
            let outcome = try await provisioner.ensureFirstClick(accountID: accountID)
            XCTAssertEqual(outcome, .alreadyPresent(clickID: stampedID), "read-failure adopts the stamp")
            XCTAssertEqual(clickApi.calls.count, 0, "read-failure with a stamp does not create")
        }

        _ = port   // silence unused warning; both sub-cases assert via clickApi
    }

    /// (#396-c) Retry-then-SUCCEED (approved option 1): the first read attempt fails transiently but a
    ///          RETRY succeeds and reports the real answer. With the server (on retry) reporting an
    ///          existing family Click, the provisioner adopts it — proving the retry result is acted on,
    ///          not discarded as a failure. The stamp is never consulted because the read ultimately
    ///          succeeded.
    func test_ensureFirstClick_serverReadFailsThenSucceeds_actsOnRetryResult() async throws {
        let (core, idStore, vaultStore, port) = try makeCoreWithPort()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        _ = try core.bootstrap()

        let clickApi = MockClickApi()
        let stamp = MockHomeClick()                 // EMPTY — so only a real read result can yield .alreadyPresent
        let accountID = UUID()
        let serverClickID = UUID()
        let clicksRead = MockClicksReadApi()
        clicksRead.errorToThrow = ProvisionFailed()
        clicksRead.throwOnlyFirstNCalls = 1                                  // fail once, then succeed
        clicksRead.rows = [MockClicksReadApi.familyAdminRow(clickID: serverClickID)]

        let provisioner = AccountProvisioner(
            crypto: core, api: MockAccountApi(), clickApi: clickApi, homeClick: stamp, clicksRead: clicksRead,
            serverReadRetryBaseDelayNanos: 0)

        let outcome = try await provisioner.ensureFirstClick(accountID: accountID)

        // The retry SUCCEEDED and its real answer (an existing family Click) was acted on — no create.
        XCTAssertEqual(outcome, .alreadyPresent(clickID: serverClickID),
                       "a successful retry's real answer is acted on, not treated as a failure")
        XCTAssertEqual(clickApi.calls.count, 0, "the existing server Click suppresses creation")
        XCTAssertEqual(port.distributedGroupKeys.count, 0)
        XCTAssertEqual(clicksRead.callCount, 2, "one failure, then one successful retry")
        // The stamp (empty before) is healed to the server's Click.
        XCTAssertEqual(stamp.homeClickID(forAccount: accountID), serverClickID)
    }

    // MARK: - ADR-0048 §10 — the dormancy gate

    /// A public key that is structurally valid and definitely not this device's.
    private var foreignKeyBase64: String {
        Data([0x04] + Array(repeating: UInt8(0xAB), count: 64)).base64EncodedString()
    }

    /// THE REGRESSION THIS FIXES. A wiped phone finds the slot holding a key it does not have. If that
    /// key has been silent past the dormancy window it is not a rival device — it is this phone's own
    /// dead predecessor — and standing down would lock the account out of every Click permanently, which
    /// is exactly what Stage 0 did before the amendment.
    func test_dormantIncumbent_isReclaimed_andThisDeviceProvisionsNormally() async throws {
        let (core, idStore, vaultStore) = try makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let api = MockAccountApi()
        api.registeredPubkeyBase64 = foreignKeyBase64
        api.reclaimSucceeds = true          // the incumbent has gone quiet
        let provisioner = AccountProvisioner(
            crypto: core, api: api, clickApi: MockClickApi(), homeClick: MockHomeClick())

        let outcome = try await provisioner.ensureProvisioned(accountID: UUID(), authRef: "a@b.c")

        XCTAssertEqual(outcome, .provisioned,
                       "a dormant incumbent must not strand this device in secondary mode — that is the lockout")
        XCTAssertEqual(api.reclaimCount, 1, "the gate is consulted exactly once")
    }

    /// AND THE HALF THAT MUST NOT REGRESS. A live incumbent is a real second phone, and taking its slot
    /// is precisely the destruction ADR-0048 §3 refused to build. The answer stays "stand down".
    func test_liveIncumbent_isNotDisplaced_andThisDeviceStandsDown() async throws {
        let (core, idStore, vaultStore) = try makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let api = MockAccountApi()
        api.registeredPubkeyBase64 = foreignKeyBase64
        api.reclaimSucceeds = false         // still in use
        let provisioner = AccountProvisioner(
            crypto: core, api: api, clickApi: MockClickApi(), homeClick: MockHomeClick())

        let outcome = try await provisioner.ensureProvisioned(accountID: UUID(), authRef: "a@b.c")

        XCTAssertEqual(outcome, .secondaryDevice,
                       "a device in use must never be displaced on demand — §3's rejection stands")
        XCTAssertEqual(api.reclaimCount, 1, "asked, refused, and not retried into a loop")
    }

    /// The gate is only as good as the clock feeding it: the registered device has to keep saying it is
    /// here, or the window protecting it decays into one that opens on its own.
    func test_theRegisteredDevice_stampsItsOwnLiveness() async throws {
        let (core, idStore, vaultStore) = try makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let api = MockAccountApi()          // no key registered → ordinary first registration
        let provisioner = AccountProvisioner(
            crypto: core, api: api, clickApi: MockClickApi(), homeClick: MockHomeClick())

        let outcome = try await provisioner.ensureProvisioned(accountID: UUID(), authRef: "a@b.c")

        XCTAssertEqual(outcome, .provisioned)
        XCTAssertGreaterThan(api.assertCount, 0,
                             "without a stamp this device could itself be reclaimed later while in use")
        XCTAssertEqual(api.reclaimCount, 0, "nothing was held by anyone else, so nothing to reclaim")
    }

    /// A device that stood down must NOT stamp — it would be holding open a window belonging to the
    /// device it just lost to, which inverts the mechanism.
    func test_aStoodDownDevice_doesNotStampLiveness() async throws {
        let (core, idStore, vaultStore) = try makeCore()
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        let api = MockAccountApi()
        api.registeredPubkeyBase64 = foreignKeyBase64
        api.reclaimSucceeds = false
        let provisioner = AccountProvisioner(
            crypto: core, api: api, clickApi: MockClickApi(), homeClick: MockHomeClick())

        _ = try await provisioner.ensureProvisioned(accountID: UUID(), authRef: "a@b.c")

        XCTAssertEqual(api.assertCount, 0,
                       "a secondary device stamping would keep the incumbent's window open for it")
    }
}
