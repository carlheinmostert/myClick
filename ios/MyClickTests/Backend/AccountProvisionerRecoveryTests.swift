import XCTest
import CryptoKit
@testable import MyClick

/// Behavioral tests for `AccountProvisioner.recoverDurableGroupKeys(accountID:)` — the ADR-0019
/// **Option B** group-key durability pass that re-keys a Click whose group key this device lost to
/// an identity-key swap (reinstall / sign-out mints a fresh Secure-Enclave identity key, orphaning
/// every `group_key_wrap` sealed to the old one).
///
/// ## How these tests drive recovery
///
/// `recoverDurableGroupKeys` is public and runs AFTER the sign-in gate dismisses (so
/// `list_my_clicks` cannot hold the camera). Production wires that via `AuthSessionModel`; these
/// tests use `provisionAndRecover` (ensureProvisioned + recover when `.provisioned`) and assert at
/// the OBSERVABLE seams. The method is non-throwing best-effort (it can never fail sign-in), so
/// failure-path assertions are "`provisionAndRecover` still returns `.provisioned` and didn't throw"
/// plus the recorded port effects.
///
/// ## The seam map (why a real `CryptoCore` and the stateful double)
///
/// `recoverDurableGroupKeys` calls the CONCRETE `CryptoCore` (not a protocol) — `heldGroupKeyVersion`
/// and `recoverGroupKeysFromVault` — so the orchestrator can only be exercised through a real core.
/// To model identity-key LOSS while keeping the vault key (the iCloud-escrowed key SURVIVES a
/// reinstall — that asymmetry is the whole point of Option B), the tests:
///   1. set up the escrow under an OLD software identity key + a vault key (the `GroupKeyService` /
///      `GroupKeyDurabilityService` layer, exactly as `GroupKeyDurabilityServiceTests` does), then
///   2. build the `CryptoCore` the provisioner holds over a FRESH software identity key but the SAME
///      vault key (a second `VaultKeyStore` on the same Keychain account — the reinstall shape), so
///      `heldGroupKeyVersion` returns `nil` (the orphan signature) and recovery heals it.
///
/// The surviving server is `StatefulKeyDistributionApi` (the only double that models per-(version,
/// account) group-key + vault wraps and the membership gate, so it survives the identity swap). The
/// two port-level observables — `fetchMyGroupKeyVaultWraps` and `distributeGroupKey` — are counted by
/// a thin `CountingStoragePort` decorator so a test can prove a Click was (or was NOT) touched.
///
/// House conventions followed: XCTest, `@testable import MyClick`, isolated software-backed key stores
/// with mandatory `deleteForTesting()` cleanup, fail-loud assertions, no live `SupabaseClient`.
final class AccountProvisionerRecoveryTests: XCTestCase {


    /// Production shape: provision, then recover only for a primary device (`.provisioned`).
    @discardableResult
    private func provisionAndRecover(
        _ provisioner: AccountProvisioner,
        accountID: UUID,
        authRef: String
    ) async throws -> AccountProvisioner.Outcome {
        let outcome = try await provisioner.ensureProvisioned(accountID: accountID, authRef: authRef)
        if outcome == .provisioned {
            await provisioner.recoverDurableGroupKeys(accountID: accountID)
        }
        return outcome
    }

    // MARK: - Provisioner dependency doubles (these are `private` in AccountProvisionerTests, so a
    //         sibling test file re-declares the minimal versions it needs).

    /// The family-1 `create_account` double — satisfies `ensureProvisioned`'s account-row step.
    private final class FakeAccountApi: AccountProvisioningApi {
        let returnedAccountID = UUID()
        /// ADR-0048 Stage 0. `nil` = nothing registered, so these recovery tests continue to run
        /// as the PRIMARY device and the Option B pass they assert on still executes.
        var registeredPubkeyBase64: String?
        @discardableResult
        func createAccount(authRef: String, identityPubkeyBase64: String?) async throws -> UUID {
            returnedAccountID
        }
        func fetchAccountPubkey(accountID: UUID) async throws -> String? { registeredPubkeyBase64 }
        // ADR-0048 §10. Reclaim THROWS by default — the incumbent is live, which is the ordinary
        // second-device path and what every pre-existing expectation in this file assumes.
        var reclaimSucceeds = false
        private(set) var assertCount = 0
        @discardableResult
        func assertIdentityKey(pubkeyBase64: String) async throws -> String { assertCount += 1; return "stamped" }
        @discardableResult
        func reclaimIdentityKey(pubkeyBase64: String) async throws -> String {
            guard reclaimSucceeds else { throw NSError(domain: "reclaim", code: 1) }
            return "reclaimed"
        }
    }

    /// Satisfies the `AccountProvisioner.init` signature only — `ensureProvisioned` never creates a
    /// Click, so these methods are never called in these tests.
    private final class FakeClickApi: ClickProvisioningApi {
        @discardableResult
        func createClick(
            nameCiphertextBase64: String, category: ClickCategory, purposes: [ClickPurpose],
            nameServerVisible: String?
        ) async throws -> UUID { UUID() }
        func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws {}
        func setStreamingEnabled(clickID: UUID, enabled: Bool) async throws {}
    }

    /// In-memory `HomeClickStore` — required by the initializer; unused by the recovery pass.
    private final class FakeHomeClick: HomeClickStore, @unchecked Sendable {
        private var map: [UUID: UUID] = [:]
        func homeClickID(forAccount accountID: UUID) -> UUID? { map[accountID] }
        func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) { map[accountID] = clickID }
    }

    /// A `ClicksReadApi` stand-in for `list_my_clicks` (the click-discovery read the recovery pass
    /// iterates). Returns canned rows, can be primed to THROW, and spies the call count so a test can
    /// prove the read actually ran (or — when `nil`-injected — that recovery short-circuited before it).
    private final class FakeClicksReadApi: ClicksReadApi, @unchecked Sendable {
        var rows: [MyClickRow] = []
        var errorToThrow: Error?
        private(set) var callCount = 0

        /// One admin, `.active`, `.family` row as `list_my_clicks` emits for an owned Click.
        static func adminRow(clickID: UUID, state: MembershipState = .active) -> MyClickRow {
            MyClickRow(
                clickID: clickID,
                nameCiphertextBase64: "ZmFr",
                nameNeedsBackfill: false,
                category: .family,
                canCapture: true,
                isAdmin: true,
                state: state,
                memberCount: 1)
        }

        func listMyClicks() async throws -> [MyClickRow] {
            callCount += 1
            if let errorToThrow { throw errorToThrow }
            return rows
        }
    }

    private struct ReadFailed: Error {}

    // MARK: - Crypto fixtures

    /// Build an isolated `CryptoCore` over a unique software-backed identity-key store (the
    /// simulator/test path — the Secure Enclave is device-only) and a vault store on the given account,
    /// wrapped in a `CountingStoragePort` over the supplied stateful server double. Returns the core, its
    /// stores (for cleanup), and the counting port (for the port-effect assertions).
    private func makeCore(
        identityAccount: String,
        vaultAccount: String,
        api: StatefulKeyDistributionApi
    ) -> (core: CryptoCore, idStore: IdentityKeyStore, vaultStore: VaultKeyStore, port: CountingStoragePort) {
        let idStore = IdentityKeyStore(account: identityAccount, forceSoftwareKey: true)
        let vaultStore = VaultKeyStore(account: vaultAccount)
        let port = CountingStoragePort(inner: ApiClientStoragePort(api: api))
        let core = CryptoCore(identityKeyStore: idStore, vaultKeyStore: vaultStore, storagePort: port)
        return (core, idStore, vaultStore, port)
    }

    /// Stage the "escrowed-then-orphaned admin Click" fixture on the surviving server, under the OLD
    /// identity key but a vault key persisted on `vaultAccount` (so a second store on the same account
    /// recovers the SAME vault key — the reinstall shape). Establishes group-key v1, escrows it under the
    /// vault key, and opts one child into the roster so the orphan signature is visible. Returns the
    /// child's id (so a payoff test can assert the roster decrypts again) and the v1 version id.
    @discardableResult
    private func stageEscrowedAdminClick(
        accountID: UUID,
        clickID: UUID,
        vaultAccount: String,
        api: StatefulKeyDistributionApi,
        versions: Int = 1
    ) async throws -> (childID: UUID, versionIDs: [UUID]) {
        let oldIdentity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        // The vault key MUST be the one a fresh store on `vaultAccount` will recover, so escrow uses the
        // store-minted key (the same key the provisioner's core later reads on the same account).
        let setupVaultStore = VaultKeyStore(account: vaultAccount)
        let vaultKey = try setupVaultStore.loadOrCreate()
        let vault = VaultCryptoService(vaultKey: vaultKey)

        let port = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: port)
        let durability = GroupKeyDurabilityService(storagePort: port, vaultCrypto: vault)

        // v1: establish + escrow under the OLD identity key (self the sole member).
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(accountID, oldIdentity.publicKey)])
        await durability.backUpGroupKey(groupKey, versionID: v1.versionID, clickID: clickID)
        XCTAssertNotNil(api.groupKeyVaultWrapBase64(versionID: v1.versionID, accountID: accountID),
                        "setup: the group key was escrowed under the vault key")

        // A child on the roster under v1, so the orphaned-roster signature is observable.
        let childCK = vault.newPersonContentKey()
        let childCT = try vault.encryptTemplate(Data("child face".utf8), with: childCK)
        let childID = UUID()
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
                                         ciphertextBase64: childCT.base64EncodedString(), modelVersion: "mfn-v1")
        api.optins[clickID] = [childID]
        try await service.optInPerson(
            personID: childID, contentKey: childCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))

        var versionIDs = [v1.versionID]

        // Optional rotation history: each extra version is minted, escrowed, and the child carried over,
        // so a multi-version recovery test can assert ALL versions (incl. the LATEST) are re-wrapped.
        var liveKey = groupKey
        var liveVersion = v1.version
        for _ in 1..<max(versions, 1) {
            let next = try await service.rotate(
                clickID: clickID,
                expectedVersion: liveVersion,
                oldGroupKey: liveKey,
                remainingMembers: [(accountID, oldIdentity.publicKey)],
                rosterContentKeys: [(personID: childID, contentKey: childCK)],
                clickNameCiphertext: nil,
                memberNames: [],
                removedAccountID: nil)
            let nextKey = try XCTUnwrap(next.newGroupKey, "rotate threads the new key out for escrow")
            await durability.backUpGroupKey(nextKey, versionID: next.versionID, clickID: clickID)
            versionIDs.append(next.versionID)
            liveKey = nextKey
            liveVersion = next.version
        }

        return (childID, versionIDs)
    }

    /// Build the provisioner over a FRESH-identity core (same vault account), with `clicksRead` wired.
    /// `registeredPubkeyBase64` is the ADR-0048 Stage 0 seam: what the server reports as the
    /// account's registered identity key. Defaults to `nil` (nothing registered → this device is
    /// the primary), which is the shape every recovery test below assumes.
    private func makeProvisioner(
        api: StatefulKeyDistributionApi,
        clicksRead: ClicksReadApi?,
        vaultAccount: String,
        idSuffix: String,
        registeredPubkeyBase64: String? = nil
    ) -> (provisioner: AccountProvisioner, idStore: IdentityKeyStore, vaultStore: VaultKeyStore, port: CountingStoragePort, accountApi: FakeAccountApi) {
        let made = makeCore(identityAccount: "apr.id.\(idSuffix)", vaultAccount: vaultAccount, api: api)
        let accountApi = FakeAccountApi()
        accountApi.registeredPubkeyBase64 = registeredPubkeyBase64
        let provisioner = AccountProvisioner(
            crypto: made.core,
            api: accountApi,
            clickApi: FakeClickApi(),
            homeClick: FakeHomeClick(),
            clicksRead: clicksRead)
        return (provisioner, made.idStore, made.vaultStore, made.port, accountApi)
    }

    // MARK: - 1. Happy path — orphaned admin Click recovers from the vault (THE acceptance scenario)

    /// Enrol → create Click → reinstall (fresh identity key) → sign in: the orphaned admin Click is
    /// re-keyed from the iCloud-escrowed vault wrap under the FRESH identity key, and its roster
    /// decrypts again. This is the literal ADR-0019 acceptance test, driven through `ensureProvisioned`.
    func test_recoversOrphanedAdminClick_reWrapsVaultedKeyToFreshIdentityKey_rosterDecryptsAgain() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)

        // Setup: escrow under the OLD identity + a child on the roster.
        let staged = try await stageEscrowedAdminClick(
            accountID: accountID, clickID: clickID, vaultAccount: vaultAccount, api: api)

        // The provisioner holds a FRESH-identity core over the SAME vault account (the reinstall shape).
        let clicksRead = FakeClicksReadApi()
        clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID)]
        let made = makeProvisioner(api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: UUID().uuidString)
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }
        // The provisioner's core bootstraps THIS same `made.idStore`, so its key is the fresh identity the
        // recovery re-wraps under; loading the store here returns that same software key (idempotent).
        let freshIdentity = try made.idStore.loadOrCreate()

        // BEFORE recovery: the fresh identity holds no group key → the roster is orphaned.
        let beforeService = GroupKeyService(storagePort: ApiClientStoragePort(api: api))
        let before = try await beforeService.decryptRoster(clickID: clickID, identity: freshIdentity)
        XCTAssertTrue(before.groupKeyUnavailable, "pre-recovery: the orphaned Click holds no group key (Option D signature)")

        // Act: sign-in provisioning runs the recovery pass.
        let outcome = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "p@example.com")

        // The pass ran end-to-end without blocking sign-in.
        XCTAssertEqual(outcome, .provisioned)
        XCTAssertEqual(clicksRead.callCount, 1, "list_my_clicks was consulted by the recovery pass")
        // The orphan was recovered: exactly one vault fetch + one self-wrap re-distribution for the Click.
        XCTAssertEqual(made.port.vaultFetchCount(clickID: clickID), 1, "the vault wraps were fetched once for the orphaned Click")
        XCTAssertEqual(made.port.distributeCount(clickID: clickID), 1, "the recovered key was re-distributed to self once")

        // PAYOFF: the roster now decrypts the child again under the FRESH identity key.
        let after = try await beforeService.decryptRoster(clickID: clickID, identity: freshIdentity)
        XCTAssertFalse(after.groupKeyUnavailable, "after recovery: the device holds the group key again")
        XCTAssertEqual(after.roster[staged.childID]?.count, 1, "after recovery: the child is recognisable again")
        // The self-wrap targets THIS account (the sole member-wrap target on re-distribution).
        XCTAssertNotNil(api.groupKeyVaultWrapBase64(versionID: staged.versionIDs[0], accountID: accountID),
                        "the escrow row is unchanged (recovery reads it, never deletes it)")
    }

    // MARK: - 2. Non-member Click is never touched (must NOT recover — revocation boundary)

    /// A Click the account `.left` / `.removed` / `.pending` is EXCLUDED by the `state == .active` filter
    /// BEFORE any crypto runs. Recovering a key for a Click you were removed from would resurrect access
    /// to a roster you no longer have rights to — a revocation bypass. The membership filter is the
    /// access-control boundary; this proves the orchestrator respects it.
    func test_skipsClickAccountIsNoLongerMemberOf_neverAttemptsRecovery() async throws {
        for endedState in [MembershipState.left, .removed, .pending] {
            let accountID = UUID()
            let clickID = UUID()
            let vaultAccount = "apr.vault.\(UUID().uuidString)"
            let api = StatefulKeyDistributionApi(currentAccountID: accountID)

            // The vault wrap still exists server-side — it must NOT matter; the row is never read.
            _ = try await stageEscrowedAdminClick(
                accountID: accountID, clickID: clickID, vaultAccount: vaultAccount, api: api)

            let clicksRead = FakeClicksReadApi()
            clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID, state: endedState)]
            let made = makeProvisioner(api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: UUID().uuidString)
            defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }

            let outcome = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "p@example.com")

            XCTAssertEqual(outcome, .provisioned, "[\(endedState)] sign-in still succeeds")
            XCTAssertEqual(clicksRead.callCount, 1, "[\(endedState)] the read ran")
            // The state filter excludes the Click BEFORE the held-key check and the vault fetch.
            XCTAssertEqual(made.port.vaultFetchCount(clickID: clickID), 0,
                           "[\(endedState)] a non-active Click must never reach the vault fetch")
            XCTAssertEqual(made.port.distributeCount(clickID: clickID), 0,
                           "[\(endedState)] a non-active Click must never be re-keyed")
        }
    }

    // MARK: - 4. Held key short-circuits (no-op — the every-sign-in common case)

    /// A Click whose key the device STILL holds (`heldGroupKeyVersion != nil`) is skipped by the
    /// `held == nil` guard. Recovery runs on every sign-in, so a held Click must cost nothing — no vault
    /// fetch, no re-distribution — and must never clobber the good current wrap.
    func test_clickStillHoldingItsKey_isSkipped_noRecoveryAttempted() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)

        // Build ONE core (one identity key). Establish the Click + escrow under THAT SAME identity key, so
        // the same core still holds the key → the orphan guard short-circuits.
        let made = makeCore(identityAccount: "apr.id.\(UUID().uuidString)", vaultAccount: vaultAccount, api: api)
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }
        let identityPubkey = try made.core.bootstrap()
        let identity = try made.idStore.loadOrCreate()

        // Establish v1 + escrow under the core's OWN (still-held) identity key.
        let vault = try made.core.vaultCrypto()
        let service = GroupKeyService(storagePort: ApiClientStoragePort(api: api))
        let durability = GroupKeyDurabilityService(storagePort: ApiClientStoragePort(api: api), vaultCrypto: vault)
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(accountID, identity.publicKey)])
        await durability.backUpGroupKey(groupKey, versionID: v1.versionID, clickID: clickID)

        // Sanity: the core DOES hold the key (so the guard will short-circuit).
        let held = try await made.core.heldGroupKeyVersion(forClick: clickID)
        XCTAssertNotNil(held, "the device still holds the Click's key (normal-launch state)")

        let clicksRead = FakeClicksReadApi()
        clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID)]
        let provisioner = AccountProvisioner(
            crypto: made.core, api: FakeAccountApi(), clickApi: FakeClickApi(),
            homeClick: FakeHomeClick(), clicksRead: clicksRead)

        // Reset the counters to measure ONLY what the recovery pass does (setup also used the port).
        made.port.reset()
        let outcome = try await provisionAndRecover(provisioner, accountID: accountID, authRef: "p@example.com")

        XCTAssertEqual(outcome, .provisioned)
        XCTAssertEqual(clicksRead.callCount, 1, "the read ran")
        XCTAssertEqual(made.port.vaultFetchCount(clickID: clickID), 0,
                       "a held Click must NOT trigger the vault fetch (the held==nil guard)")
        XCTAssertEqual(made.port.distributeCount(clickID: clickID), 0,
                       "a held Click must NOT be re-distributed (no clobbering the good wrap)")
        _ = identityPubkey
    }

    // MARK: - 6. Multiple group-key versions — recovers ALL, including the LATEST the roster is under

    /// A Click that rotated holds historical + current keys. `recoverAndReWrap` iterates every escrowed
    /// version, so recovery re-wraps ALL of them — and crucially the LATEST (the version the live roster
    /// is sealed under), so recognition actually resumes. Recovering only an older version would leave
    /// the roster undecryptable — a silent recognition failure that looks like success.
    func test_multipleVaultedVersions_recoversAll_includingLatestRosterVersion() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)

        // Three versions (v1 + two rotations), each escrowed; child carried over to the latest.
        let staged = try await stageEscrowedAdminClick(
            accountID: accountID, clickID: clickID, vaultAccount: vaultAccount, api: api, versions: 3)
        XCTAssertEqual(staged.versionIDs.count, 3, "setup minted three escrowed versions")

        let clicksRead = FakeClicksReadApi()
        clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID)]
        let made = makeProvisioner(api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: UUID().uuidString)
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }
        let freshIdentity = try made.idStore.loadOrCreate()

        let outcome = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "p@example.com")

        XCTAssertEqual(outcome, .provisioned)
        // One vault fetch returns all three versions; each is re-wrapped → three self-wrap distributions.
        XCTAssertEqual(made.port.vaultFetchCount(clickID: clickID), 1, "one fetch returns the whole escrow history")
        XCTAssertEqual(made.port.distributeCount(clickID: clickID), 3, "all three versions are re-wrapped (rotation history)")

        // PAYOFF: the roster decrypts under the LATEST version the child's content key was carried to.
        let after = try await GroupKeyService(storagePort: ApiClientStoragePort(api: api))
            .decryptRoster(clickID: clickID, identity: freshIdentity)
        XCTAssertFalse(after.groupKeyUnavailable, "after recovery: the latest version is held again")
        XCTAssertEqual(after.roster[staged.childID]?.count, 1,
                       "the child decrypts under the re-wrapped LATEST version — recovering only an older one would fail silently")
    }

    // MARK: - 7. No vault wrap escrowed — cheap no-op, stays orphaned (Option B honest limit)

    /// An orphaned `.active` Click with NOTHING escrowed (e.g. one the account joined as non-admin, or a
    /// pre-fix orphan) is out of Option B's scope. Recovery degrades to a quiet no-op: the fetch runs
    /// once, returns empty, NO re-distribution, no error — the Click stays orphaned (needs an admin
    /// re-admit), never fabricating a key.
    func test_orphanedClickWithNoVaultWrap_recoversNothing_staysOrphaned() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)

        // Establish the Click + roster under an OLD identity, but DO NOT escrow (no vault wrap) — the
        // account is a member (so it appears in list_my_clicks and is gated through the fetch) but never
        // backed the key up. Then the provisioner runs under a fresh identity (orphaned, no escrow).
        let oldIdentity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        let setupVaultStore = VaultKeyStore(account: vaultAccount)
        let vault = VaultCryptoService(vaultKey: try setupVaultStore.loadOrCreate())
        let setupPort = ApiClientStoragePort(api: api)
        let service = GroupKeyService(storagePort: setupPort)
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(accountID, oldIdentity.publicKey)])
        // (No backUpGroupKey — nothing escrowed.)
        let childCK = vault.newPersonContentKey()
        let childCT = try vault.encryptTemplate(Data("child face".utf8), with: childCK)
        let childID = UUID()
        _ = try await api.storeEmbedding(personID: childID, templateIndex: 0,
                                         ciphertextBase64: childCT.base64EncodedString(), modelVersion: "mfn-v1")
        api.optins[clickID] = [childID]
        try await service.optInPerson(
            personID: childID, contentKey: childCK,
            groupKeyVersion: GroupKeyVersionRef(versionID: v1.versionID, key: groupKey, version: v1.version))

        let clicksRead = FakeClicksReadApi()
        clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID)]
        let made = makeProvisioner(api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: UUID().uuidString)
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }
        let freshIdentity = try made.idStore.loadOrCreate()

        let outcome = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "p@example.com")

        XCTAssertEqual(outcome, .provisioned, "an empty escrow never blocks sign-in")
        // The orphan IS active + key-less, so the fetch is attempted exactly once — the one-fetch cost ceiling.
        XCTAssertEqual(made.port.vaultFetchCount(clickID: clickID), 1, "exactly one vault fetch (the cost ceiling)")
        // Empty result → NO re-distribution, no fabricated key.
        XCTAssertEqual(made.port.distributeCount(clickID: clickID), 0, "nothing escrowed → no re-wrap, no fabricated key")

        // The Click stays orphaned (out of Option B scope — recovery did not silently 'fix' it).
        let after = try await GroupKeyService(storagePort: ApiClientStoragePort(api: api))
            .decryptRoster(clickID: clickID, identity: freshIdentity)
        XCTAssertTrue(after.groupKeyUnavailable, "with nothing escrowed the Click correctly stays orphaned")
    }

    // MARK: - 8. list_my_clicks read failure / no reader wired — recovery skipped, sign-in never blocked

    /// (a) `clicksRead == nil` (no reader wired): the whole pass is a silent no-op early-return; sign-in
    ///     still completes. The bare-test-double path.
    func test_noClicksReadReader_skipsRecovery_neverBlocksSignIn() async throws {
        let accountID = UUID()
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        let made = makeCore(identityAccount: "apr.id.\(UUID().uuidString)", vaultAccount: "apr.vault.\(UUID().uuidString)", api: api)
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }

        let provisioner = AccountProvisioner(
            crypto: made.core, api: FakeAccountApi(), clickApi: FakeClickApi(),
            homeClick: FakeHomeClick(), clicksRead: nil)   // no reader

        let outcome = try await provisionAndRecover(provisioner, accountID: accountID, authRef: "p@example.com")

        XCTAssertEqual(outcome, .provisioned, "no reader wired → recovery no-ops, sign-in completes")
        XCTAssertEqual(made.port.totalVaultFetches, 0, "no reader → no Click is ever iterated")
        XCTAssertEqual(made.port.totalDistributes, 0)
    }

    /// (b) `list_my_clicks` THROWS (offline / transient): recovery is skipped this sign-in (logged), no
    ///     per-Click crypto runs, and provisioning still completes. The durability pass never gates auth.
    func test_clicksReadThrows_skipsRecovery_signInStillCompletes() async throws {
        let accountID = UUID()
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        let made = makeCore(identityAccount: "apr.id.\(UUID().uuidString)", vaultAccount: "apr.vault.\(UUID().uuidString)", api: api)
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }

        let clicksRead = FakeClicksReadApi()
        clicksRead.errorToThrow = ReadFailed()
        let provisioner = AccountProvisioner(
            crypto: made.core, api: FakeAccountApi(), clickApi: FakeClickApi(),
            homeClick: FakeHomeClick(), clicksRead: clicksRead)

        let outcome = try await provisionAndRecover(provisioner, accountID: accountID, authRef: "p@example.com")

        XCTAssertEqual(outcome, .provisioned, "a failed list_my_clicks read must not block sign-in")
        XCTAssertEqual(clicksRead.callCount, 1, "the read was attempted once and the throw was swallowed")
        XCTAssertEqual(made.port.totalVaultFetches, 0, "the read failed before any Click was iterated")
        XCTAssertEqual(made.port.totalDistributes, 0)
    }

    // MARK: - 9. Mixed roster — recovers exactly the orphaned admin Clicks; one bad/skipped Click never
    //            starves another's recovery

    /// Real accounts hold several Clicks in different states at once. Recovery must process the per-Click
    /// loop independently: (A) admin + orphaned + escrowed → RECOVERS; (B) admin + key still held → SKIP;
    /// (C) admin + orphaned + nothing escrowed → fetch-empty no-op; (D) `state == .left` → never attempted.
    /// A's recovery must not be starved by B/C/D.
    func test_mixedClicks_recoversOnlyOrphanedEscrowedAdminOnes_inOnePass() async throws {
        let accountID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)

        let clickA = UUID()   // admin, orphaned, escrowed → recovers
        let clickC = UUID()   // admin, orphaned, NO escrow → fetch-empty no-op
        let clickD = UUID()   // left → never attempted

        // A: full escrow + roster (will be orphaned by the fresh identity).
        let stagedA = try await stageEscrowedAdminClick(
            accountID: accountID, clickID: clickA, vaultAccount: vaultAccount, api: api)

        // C: a member + roster but NO escrow.
        let oldIdentity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        let vault = VaultCryptoService(vaultKey: try VaultKeyStore(account: vaultAccount).loadOrCreate())
        let setupService = GroupKeyService(storagePort: ApiClientStoragePort(api: api))
        let gkC = GroupKey.generate()
        let vC = try await setupService.createAndDistribute(
            clickID: clickC, groupKey: gkC, members: [(accountID, oldIdentity.publicKey)])
        _ = vC

        // B: established + escrowed under the FRESH identity (so it stays HELD after the swap) — handled
        // below once the provisioner core exists, because B must be wrapped under the core's own key.

        let clicksRead = FakeClicksReadApi()
        let clickB = UUID()
        clicksRead.rows = [
            FakeClicksReadApi.adminRow(clickID: clickA, state: .active),
            FakeClicksReadApi.adminRow(clickID: clickB, state: .active),
            FakeClicksReadApi.adminRow(clickID: clickC, state: .active),
            FakeClicksReadApi.adminRow(clickID: clickD, state: .left),
        ]
        let made = makeProvisioner(api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: UUID().uuidString)
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }

        // The provisioner's core bootstraps `made.idStore`; loading it here yields that same fresh
        // identity. Establish B's group key wrapped under THAT public key so B stays HELD after the swap.
        let freshIdentity = try made.idStore.loadOrCreate()
        let gkB = GroupKey.generate()
        let vB = try await setupService.createAndDistribute(
            clickID: clickB, groupKey: gkB, members: [(accountID, freshIdentity.publicKey)])
        await GroupKeyDurabilityService(storagePort: ApiClientStoragePort(api: api), vaultCrypto: vault)
            .backUpGroupKey(gkB, versionID: vB.versionID, clickID: clickB)

        made.port.reset()   // measure only the recovery pass
        let outcome = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "p@example.com")

        XCTAssertEqual(outcome, .provisioned)
        XCTAssertEqual(clicksRead.callCount, 1)

        // A: orphaned + escrowed → recovered (one fetch, one re-distribution).
        XCTAssertEqual(made.port.vaultFetchCount(clickID: clickA), 1, "A is fetched")
        XCTAssertEqual(made.port.distributeCount(clickID: clickA), 1, "A is recovered")
        // B: still held → skipped entirely (the held==nil guard), even though it has an escrow.
        XCTAssertEqual(made.port.vaultFetchCount(clickID: clickB), 0, "B still holds its key → never fetched")
        XCTAssertEqual(made.port.distributeCount(clickID: clickB), 0, "B is not re-keyed")
        // C: orphaned but nothing escrowed → fetch-empty no-op.
        XCTAssertEqual(made.port.vaultFetchCount(clickID: clickC), 1, "C is fetched once")
        XCTAssertEqual(made.port.distributeCount(clickID: clickC), 0, "C has no escrow → no re-key")
        // D: left → never attempted (the state filter).
        XCTAssertEqual(made.port.vaultFetchCount(clickID: clickD), 0, "D is filtered out before any crypto")
        XCTAssertEqual(made.port.distributeCount(clickID: clickD), 0)

        // A's recovery was not starved by B/C/D: its roster decrypts again under the fresh identity.
        let after = try await GroupKeyService(storagePort: ApiClientStoragePort(api: api))
            .decryptRoster(clickID: clickA, identity: freshIdentity)
        XCTAssertFalse(after.groupKeyUnavailable)
        XCTAssertEqual(after.roster[stagedA.childID]?.count, 1, "A came back despite the other Clicks' outcomes")
    }

    // MARK: - 5. Re-run idempotency — a second pass re-writes the same self-wrap, no version inflation

    /// Sign-in fires repeatedly (password, magic-link callback, account switcher). The pass must be safe
    /// to repeat. The first sign-in (fresh identity, orphaned) recovers + re-distributes once; the SECOND
    /// sign-in on the SAME device (same identity + vault) now HOLDS the re-wrapped key, so the
    /// `held == nil` guard short-circuits it — zero further re-distributions, no version inflation, and
    /// the roster still decrypts. This is the real every-sign-in idempotency: cheap and non-clobbering.
    func test_secondSignInOnSameDevice_isIdempotent_heldGuardShortCircuits_noVersionInflation() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)

        let staged = try await stageEscrowedAdminClick(
            accountID: accountID, clickID: clickID, vaultAccount: vaultAccount, api: api)

        let clicksRead = FakeClicksReadApi()
        clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID)]

        // FIRST sign-in: fresh identity, Click orphaned → recovers and re-distributes once.
        let idSuffix = UUID().uuidString
        let made1 = makeProvisioner(api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: idSuffix)
        defer { made1.idStore.deleteForTesting(); made1.vaultStore.deleteForTesting() }
        let identity = try made1.idStore.loadOrCreate()

        _ = try await provisionAndRecover(made1.provisioner, accountID: accountID, authRef: "p@example.com")
        XCTAssertEqual(made1.port.distributeCount(clickID: clickID), 1, "first pass re-wraps the single version once")

        // SECOND sign-in on the SAME device: a brand-new provisioner instance (empty in-process
        // `provisioned` set → it re-runs the pass) over the SAME identity tag + vault account. The core
        // now HOLDS the re-wrapped key, so the orphan guard short-circuits — no second re-distribution.
        let made2 = makeCore(identityAccount: "apr.id.\(idSuffix)", vaultAccount: vaultAccount, api: api)
        defer { made2.idStore.deleteForTesting(); made2.vaultStore.deleteForTesting() }
        let provisioner2 = AccountProvisioner(
            crypto: made2.core, api: FakeAccountApi(), clickApi: FakeClickApi(),
            homeClick: FakeHomeClick(), clicksRead: clicksRead)

        _ = try await provisionAndRecover(provisioner2, accountID: accountID, authRef: "p@example.com")
        XCTAssertEqual(made2.port.distributeCount(clickID: clickID), 0,
                       "the second sign-in HOLDS the key → the held==nil guard skips it, no re-distribution")
        XCTAssertEqual(made2.port.vaultFetchCount(clickID: clickID), 0,
                       "a held Click is never even fetched on the repeat sign-in")

        // No version inflation: still exactly the original escrowed versions, and the roster still decrypts.
        XCTAssertEqual(staged.versionIDs.count, 1)
        let after = try await GroupKeyService(storagePort: ApiClientStoragePort(api: api))
            .decryptRoster(clickID: clickID, identity: identity)
        XCTAssertFalse(after.groupKeyUnavailable, "after the idempotent re-sign-in the roster still decrypts")
        XCTAssertEqual(after.roster[staged.childID]?.count, 1, "the recovered child remains recognisable")
    }

    // MARK: - 10. ADR-0048 Stage 0 (#880) — a SECOND device must not clobber the registered one

    /// THE regression test for #880. Sign in on a device whose identity key is NOT the one the server
    /// has registered — the second-phone shape — against an orphaned, escrowed, admin Click: exactly
    /// the setup that makes the Option B recovery pass fire in test 1.
    ///
    /// Before Stage 0 this device would happily recover and re-wrap the group key under ITS key, and
    /// because `distribute_group_key` upserts on `(group_key_version_id, account_id)` that overwrite
    /// destroys the wrap the registered device depends on. Repeat on both phones' cold launches and
    /// you get the ping-pong. The fix is not "register more carefully" — it is refusing to write
    /// shared key state from a device that is not the registered one.
    func test_secondaryDevice_skipsRecovery_neverOverwritesTheRegisteredDevicesWrap() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)

        // Same setup as the happy path: an escrowed admin Click, orphaned to a fresh identity.
        _ = try await stageEscrowedAdminClick(
            accountID: accountID, clickID: clickID, vaultAccount: vaultAccount, api: api)

        let clicksRead = FakeClicksReadApi()
        clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID)]

        // The server's registered key belongs to SOME OTHER device. A 65-byte X9.63 point is what a
        // real P-256 public key is; the value only has to differ from this device's.
        let otherDeviceKey = Data([0x04] + (0..<64).map { UInt8($0) })
        let made = makeProvisioner(
            api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: UUID().uuidString,
            registeredPubkeyBase64: otherDeviceKey.base64EncodedString())
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }
        made.port.reset()

        let outcome = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "b@example.com")

        // Sign-in still SUCCEEDS — this is not an auth failure, and must not be presented as one.
        XCTAssertEqual(outcome, .secondaryDevice, "a second device provisions, but reports itself as secondary")

        // The whole point: shared key state is untouched.
        XCTAssertEqual(made.port.distributeCount(clickID: clickID), 0,
                       "#880: a secondary device must NEVER re-wrap — that overwrite is what orphans the registered device")
        XCTAssertEqual(made.port.vaultFetchCount(clickID: clickID), 0,
                       "the recovery pass is skipped wholesale, not merely prevented from writing")
        XCTAssertEqual(clicksRead.callCount, 0,
                       "list_my_clicks is never consulted — the pass returns before it starts")
    }

    /// The primary device is unaffected: when the registered key IS this device's, everything behaves
    /// exactly as before Stage 0. Guards against the check accidentally disabling recovery for the
    /// device that actually owns the account — the failure mode that would matter most.
    func test_registeredKeyMatchesThisDevice_recoversNormally() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        _ = try await stageEscrowedAdminClick(
            accountID: accountID, clickID: clickID, vaultAccount: vaultAccount, api: api)

        let clicksRead = FakeClicksReadApi()
        clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID)]
        let made = makeProvisioner(api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: UUID().uuidString)
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }
        // Declare THIS device's own key as the registered one — the primary-device shape. The core
        // bootstraps this same store, so the key it publishes is the key loaded here.
        let myKey = try made.idStore.loadOrCreate().publicKey.x963Representation
        made.accountApi.registeredPubkeyBase64 = myKey.base64EncodedString()
        made.port.reset()

        let outcome = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "a@example.com")
        XCTAssertEqual(outcome, .provisioned, "the registered device provisions normally")
        XCTAssertEqual(made.port.distributeCount(clickID: clickID), 1,
                       "the registered device still recovers + re-wraps its orphaned Click")
    }

    /// Fail-OPEN on a read failure. A network blip must not demote the legitimate primary device to
    /// secondary — that would skip its recovery pass and leave it unable to open its own Clicks. The
    /// asymmetry is deliberate: guessing wrong this way costs one redundant re-wrap, guessing wrong
    /// the other way breaks the device that owns the account.
    func test_registeredKeyReadFails_failsOpen_stillProvisionsAndRecovers() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        _ = try await stageEscrowedAdminClick(
            accountID: accountID, clickID: clickID, vaultAccount: vaultAccount, api: api)

        let clicksRead = FakeClicksReadApi()
        clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID)]
        // A malformed base64 body is the same class of failure as a throw: unreadable → fail open.
        let made = makeProvisioner(
            api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: UUID().uuidString,
            registeredPubkeyBase64: "!!!not-base64!!!")
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }
        made.port.reset()

        let outcome = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "a@example.com")
        XCTAssertEqual(outcome, .provisioned, "an unreadable registered key must not strand the primary device")
        XCTAssertEqual(made.port.distributeCount(clickID: clickID), 1, "recovery still runs on the fail-open path")
    }

    /// `.secondaryDevice` must be a STABLE report, not a once-only one.
    ///
    /// The in-launch fast-path originally stored bare membership in a `Set`, so the first call
    /// returned `.secondaryDevice` and every later call in the same launch returned `.provisioned`
    /// — any UI keyed off the secondary state would show "normal" the moment it re-asked. The
    /// safety invariant never depended on it (recovery is skipped either way, asserted below), but
    /// a state that changes when you look at it twice is not a state.
    func test_secondaryDevice_isReportedConsistently_onRepeatCallsInTheSameLaunch() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let vaultAccount = "apr.vault.\(UUID().uuidString)"
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        _ = try await stageEscrowedAdminClick(
            accountID: accountID, clickID: clickID, vaultAccount: vaultAccount, api: api)

        let clicksRead = FakeClicksReadApi()
        clicksRead.rows = [FakeClicksReadApi.adminRow(clickID: clickID)]
        let otherDeviceKey = Data([0x04] + (0..<64).map { UInt8($0) })
        let made = makeProvisioner(
            api: api, clicksRead: clicksRead, vaultAccount: vaultAccount, idSuffix: UUID().uuidString,
            registeredPubkeyBase64: otherDeviceKey.base64EncodedString())
        defer { made.idStore.deleteForTesting(); made.vaultStore.deleteForTesting() }
        made.port.reset()

        let first  = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "b@example.com")
        let second = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "b@example.com")
        let third  = try await provisionAndRecover(made.provisioner, accountID: accountID, authRef: "b@example.com")

        XCTAssertEqual(first, .secondaryDevice)
        XCTAssertEqual(second, .secondaryDevice, "the in-launch fast-path must replay the recorded outcome, not default to .provisioned")
        XCTAssertEqual(third, .secondaryDevice)
        XCTAssertEqual(made.port.distributeCount(clickID: clickID), 0,
                       "and across all three calls the registered device's wrap is still never touched")
    }
}

// MARK: - A thin StoragePort that COUNTS the two recovery observables (forwards everything else)

/// Wraps an inner `StoragePort` and counts the only two calls the recovery orchestrator makes observable
/// at the port: `fetchMyGroupKeyVaultWraps` (the recovery read) and `distributeGroupKey` (the self-wrap
/// re-distribution). Every other method forwards verbatim. The concrete `CryptoCore` exposes no spy
/// seam, so this decorator is how a test proves a given Click was (or was not) recovered. Counters are
/// per-Click; `reset()` clears them so a test can measure ONLY the recovery pass after the setup phase.
private final class CountingStoragePort: StoragePort, @unchecked Sendable {
    private let inner: StoragePort
    private var vaultFetches: [UUID: Int] = [:]
    private var distributes: [UUID: Int] = [:]

    init(inner: StoragePort) { self.inner = inner }

    func reset() { vaultFetches = [:]; distributes = [:] }
    func vaultFetchCount(clickID: UUID) -> Int { vaultFetches[clickID] ?? 0 }
    func distributeCount(clickID: UUID) -> Int { distributes[clickID] ?? 0 }
    var totalVaultFetches: Int { vaultFetches.values.reduce(0, +) }
    var totalDistributes: Int { distributes.values.reduce(0, +) }

    // The two counted calls.
    func fetchMyGroupKeyVaultWraps(clickID: UUID) async throws -> [GroupKeyVaultWrapEntry] {
        vaultFetches[clickID, default: 0] += 1
        return try await inner.fetchMyGroupKeyVaultWraps(clickID: clickID)
    }

    @discardableResult
    func distributeGroupKey(clickID: UUID, version: Int, memberWraps: [GroupKeyMemberWrap]) async throws -> UUID {
        distributes[clickID, default: 0] += 1
        return try await inner.distributeGroupKey(clickID: clickID, version: version, memberWraps: memberWraps)
    }

    // Everything else forwards verbatim.
    func storeOwnedTemplate(personID: UUID, templateIndex: Int, embeddingCiphertext: Data, wrappedContentKey: Data, modelVersion: String) async throws {
        try await inner.storeOwnedTemplate(personID: personID, templateIndex: templateIndex, embeddingCiphertext: embeddingCiphertext, wrappedContentKey: wrappedContentKey, modelVersion: modelVersion)
    }
    func storeOwnedTemplateSet(personID: UUID, templateCiphertexts: [Data], wrappedContentKey: Data, modelVersion: String) async throws {
        try await inner.storeOwnedTemplateSet(personID: personID, templateCiphertexts: templateCiphertexts, wrappedContentKey: wrappedContentKey, modelVersion: modelVersion)
    }
    func restoreOwnedTemplateCiphertexts(personID: UUID, templateCiphertexts: [Data], modelVersion: String) async throws {
        try await inner.restoreOwnedTemplateCiphertexts(personID: personID, templateCiphertexts: templateCiphertexts, modelVersion: modelVersion)
    }
    func fetchAccountPublicKey(accountID: UUID) async throws -> Data? {
        try await inner.fetchAccountPublicKey(accountID: accountID)
    }
    func storeGroupContentKeyWrap(personID: UUID, groupKeyVersionID: UUID, wrappedContentKey: Data) async throws {
        try await inner.storeGroupContentKeyWrap(personID: personID, groupKeyVersionID: groupKeyVersionID, wrappedContentKey: wrappedContentKey)
    }
    func storeContentKeyWraps(personID: UUID, wraps: [ContentKeyWrapEntry]) async throws {
        try await inner.storeContentKeyWraps(personID: personID, wraps: wraps)
    }
    @discardableResult
    func rotateGroupKey(clickID: UUID, expectedVersion: Int, newVersion: Int, memberWraps: [GroupKeyMemberWrap], rewrappedContentKeys: [GroupRewrappedContentKey], nameReseals: GroupNameReSeals, removedAccountID: UUID?) async throws -> UUID {
        try await inner.rotateGroupKey(clickID: clickID, expectedVersion: expectedVersion, newVersion: newVersion, memberWraps: memberWraps, rewrappedContentKeys: rewrappedContentKeys, nameReseals: nameReseals, removedAccountID: removedAccountID)
    }
    func fetchRotationReSealInputs(clickID: UUID) async throws -> [RotationReSealInputEntry] {
        try await inner.fetchRotationReSealInputs(clickID: clickID)
    }
    func fetchMyGroupKeyWraps(clickID: UUID) async throws -> [GroupKeyWrapEntry] {
        try await inner.fetchMyGroupKeyWraps(clickID: clickID)
    }
    func fetchRosterCiphertext(clickID: UUID) async throws -> [RosterCiphertextEntry] {
        try await inner.fetchRosterCiphertext(clickID: clickID)
    }
    func putGroupKeyVaultWrap(groupKeyVersionID: UUID, wrappedGroupKey: Data) async throws {
        try await inner.putGroupKeyVaultWrap(groupKeyVersionID: groupKeyVersionID, wrappedGroupKey: wrappedGroupKey)
    }
    func fetchMyPersonVaultWrap(personID: UUID) async throws -> Data? {
        try await inner.fetchMyPersonVaultWrap(personID: personID)
    }
    func listMyPeopleClickExposure(personID: UUID) async throws -> [PersonClickExposureID] {
        try await inner.listMyPeopleClickExposure(personID: personID)
    }
}
