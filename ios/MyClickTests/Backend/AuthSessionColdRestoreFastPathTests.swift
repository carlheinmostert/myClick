import XCTest
import CryptoKit
import Security
import Supabase
@testable import MyClick

/// Pins the AS1 **cold-launch restore fast path** in `AuthSessionModel.refreshAndProvision()` — the
/// branch `if gate == .restoring && hasLocalCaptureCache()` (and its consequences) added by the
/// uncommitted AS1 change. That branch dismisses the "Signing you in" gate as soon as local identity
/// keys are bootstrapped, BEFORE `create_account` + durability recovery finish, so the camera opens
/// from the cached roster instead of blocking on a multi-second remote round-trip.
///
/// ## Why these tests drive the model through a REAL provisioner + a REAL AuthService
///
/// `AuthSessionModel`'s two heavy collaborators are concrete, not protocols:
///   * `provisioner: AccountProvisioner` is a concrete `actor`, so it cannot be subclassed. It IS
///     driveable, exactly as `AccountProvisionerRecoveryTests` does it: a real `AccountProvisioner`
///     over protocol doubles (`AccountProvisioningApi`, `ClickProvisioningApi`, `ClicksReadApi`) and a
///     real software-key `CryptoCore`. Suspending / throwing / counting inside those doubles is how we
///     observe ordering and control the flow.
///   * `auth: AuthService` is `final` and wraps a `SupabaseClient`, so it cannot be subclassed either.
///     It IS driveable: a `SupabaseClient` built over an in-memory `AuthLocalStorage` pre-seeded with a
///     `Session` reports that session's account id through `currentSession` (a pure local read, no
///     network). `makeSignedInAuth` builds exactly that.
///
/// ## What is deliberately NOT reached
///
/// None of these tests run `refreshAndProvision()` all the way to `.clickReady`. The tail past
/// `ensureFirstClick` calls `ProfileNameModel.ensureDefaultDisplayName` / `reconcileMemberName`, whose
/// `api` parameter defaults to the live `Backend.api` (staging) and is NOT injectable through
/// `AuthSessionModel`. Reaching it would make a real network call. Each test therefore controls the
/// flow so it suspends, or throws, at or before `ensureFirstClick` — every assertion lands before that
/// tail. The end-to-end cold-start on a device (real keys, real cache, real remote) remains
/// device-only and unverified here.
@MainActor
final class AuthSessionColdRestoreFastPathTests: XCTestCase {

    private var identityStoresToClean: [IdentityKeyStore] = []
    private var vaultStoresToClean: [VaultKeyStore] = []

    override func tearDown() {
        for s in identityStoresToClean { s.deleteForTesting() }
        for s in vaultStoresToClean { s.deleteForTesting() }
        identityStoresToClean = []
        vaultStoresToClean = []
        super.tearDown()
    }

    // MARK: - Harness sanity — the seeded AuthService must actually report the account

    /// The whole approach rests on the seeded `AuthService` reporting the account id (otherwise
    /// `refreshAndProvision`'s `guard let accountID` bails before the fast path ever runs). Pin it on
    /// its own so a seeding regression fails HERE with a clear message, not as a confusing green-but-
    /// vacuous fast-path test elsewhere.
    func test_seededAuth_reportsTheAccountAndEmail() async {
        let accountID = UUID()
        let auth = makeSignedInAuth(accountID: accountID, email: "harness@example.com")
        let resolved = await auth.currentAccountID()
        XCTAssertEqual(resolved, accountID, "the in-memory-seeded session must resolve to the account id")
        let email = await auth.currentSession()?.user.email
        XCTAssertEqual(email, "harness@example.com")
    }

    // MARK: - 1. Fast path: cache present + bootstrap OK → gate dismissed EARLY (before provision returns)

    /// `gate == .restoring` + `hasLocalCaptureCache() == true` + `ensureBootstrapped()` succeeds: the
    /// gate must be `.dismissed` WHILE `ensureProvisioned` is still in flight — i.e. before the network
    /// provision returns. Proven by suspending `createAccount` on a gate the test controls and reading
    /// `session.gate` while it is parked there. A test that only checked the FINAL gate would pass even
    /// if the dismiss happened late (the normal `dismissGate()` at the end still fires), so the in-flight
    /// read is what gives this bite.
    func test_restoringWithCache_dismissesGateEarly_beforeProvisionReturns() async {
        let accountID = UUID()
        let auth = makeSignedInAuth(accountID: accountID, email: "early@example.com")

        let accountApi = GatedAccountApi(returnedAccountID: accountID, behavior: .suspendThenThrow)
        let provisioner = makeProvisioner(accountID: accountID, accountApi: accountApi,
                                          clickApi: NoopClickApi(), clicksRead: CountingClicksReadApi())

        let session = AuthSessionModel(auth: auth, provisioner: provisioner,
                                       engageOfflineIfPossible: { true },
                                       hasLocalCaptureCache: { true },
                                       disengageOffline: {})
        await session.beginLaunchGate()
        XCTAssertEqual(session.gate, .restoring, "precondition: a saved session opens the restore gate")

        let task = Task { try? await session.refreshAndProvision() }
        // Block until provisioning has REACHED create_account and parked there — the fast path (bootstrap
        // + dismiss) has therefore already run, and the network provision has NOT yet returned.
        await accountApi.entered.wait()

        XCTAssertEqual(session.gate, .dismissed,
                       "the gate must be dismissed from cache BEFORE ensureProvisioned returns")
        XCTAssertEqual(session.provisioning, .provisioning,
                       "provision is still in flight when the early dismiss is observed")

        // Teardown: release create_account (it throws a sentinel) so the task unwinds without reaching
        // the ProfileNameModel tail. The assertions above already captured the behaviour under test.
        await accountApi.release.open()
        _ = await task.value
    }

    // MARK: - 2. No cache → NO early dismiss; normal provision path

    /// `gate == .restoring` but `hasLocalCaptureCache() == false`: the fast path is skipped, so the gate
    /// must STILL be `.restoring` while `ensureProvisioned` is in flight. Reaching `create_account` at
    /// all proves the normal provision path runs regardless. Mutating the guard to ignore the cache
    /// signal (dismiss unconditionally) makes this read `.dismissed` — RED.
    func test_restoringWithoutCache_doesNotDismissEarly() async {
        let accountID = UUID()
        let auth = makeSignedInAuth(accountID: accountID, email: "nocache@example.com")

        let accountApi = GatedAccountApi(returnedAccountID: accountID, behavior: .suspendThenThrow)
        let provisioner = makeProvisioner(accountID: accountID, accountApi: accountApi,
                                          clickApi: NoopClickApi(), clicksRead: CountingClicksReadApi())

        let session = AuthSessionModel(auth: auth, provisioner: provisioner,
                                       engageOfflineIfPossible: { false },
                                       hasLocalCaptureCache: { false },
                                       disengageOffline: {})
        await session.beginLaunchGate()
        XCTAssertEqual(session.gate, .restoring)

        let task = Task { try? await session.refreshAndProvision() }
        await accountApi.entered.wait()

        XCTAssertEqual(session.gate, .restoring,
                       "no cache → the fast path must NOT dismiss the gate; it stays up until provision completes")

        await accountApi.release.open()
        _ = await task.value
    }

    // MARK: - 3. Early-dismissed + network provision throws → engage offline, gate NOT re-raised

    /// After the fast path opened the camera from cache, a subsequent `ensureProvisioned` failure must
    /// engage offline mode (so the UI reflects last-known data) and must NOT re-raise the gate. Pins the
    /// `else if openedFromLocalCache { engageOfflineIfPossible() }` catch branch: deleting it leaves the
    /// engage count at 0 — RED.
    func test_earlyDismissed_thenProvisionThrows_engagesOffline_gateStaysDismissed() async {
        let accountID = UUID()
        let auth = makeSignedInAuth(accountID: accountID, email: "offline@example.com")

        let accountApi = GatedAccountApi(returnedAccountID: accountID, behavior: .throwImmediately)
        let provisioner = makeProvisioner(accountID: accountID, accountApi: accountApi,
                                          clickApi: NoopClickApi(), clicksRead: CountingClicksReadApi())

        var offlineEngaged = 0
        let session = AuthSessionModel(auth: auth, provisioner: provisioner,
                                       engageOfflineIfPossible: { offlineEngaged += 1; return true },
                                       hasLocalCaptureCache: { true },
                                       disengageOffline: {})
        await session.beginLaunchGate()

        await assertThrows { try await session.refreshAndProvision() }

        XCTAssertEqual(session.gate, .dismissed,
                       "we already let the user in from cache — a later provision failure must not re-raise the gate")
        XCTAssertEqual(offlineEngaged, 1,
                       "a provision failure AFTER an early dismiss must engage offline mode")
    }

    // MARK: - 4. Bootstrap throws in the fast path → gate stays up, falls through to normal provision (fail-loud)

    /// If `ensureBootstrapped()` throws inside the fast path, the gate must NOT be early-dismissed; the
    /// error is swallowed there and the flow falls through to the normal provision path, which fails
    /// loud. With a poisoned identity key, `crypto.bootstrap()` throws in BOTH the fast path and the
    /// normal path, so the observable result is: gate ends `.timedOut` (never `.dismissed`) and
    /// `provisioning == .failed`. Mutating the fast path to dismiss regardless of bootstrap success
    /// makes the gate `.dismissed` — RED.
    func test_bootstrapThrowsInFastPath_gateStaysUp_failsLoud() async {
        let accountID = UUID()
        let auth = makeSignedInAuth(accountID: accountID, email: "boom@example.com")

        // A poisoned identity-key store: `bootstrap()` reads garbage bytes and throws reconstructing
        // the P-256 key. This is the only way to force `ensureBootstrapped()` to fail on the simulator,
        // where the software-key path otherwise always succeeds.
        let idStore = poisonedIdentityStore()
        identityStoresToClean.append(idStore)
        let vaultStore = VaultKeyStore(account: "as1cov.vault.\(UUID().uuidString)")
        vaultStoresToClean.append(vaultStore)
        let core = CryptoCore(identityKeyStore: idStore, vaultKeyStore: vaultStore,
                              storagePort: ApiClientStoragePort(api: StatefulKeyDistributionApi(currentAccountID: accountID)))
        let provisioner = AccountProvisioner(crypto: core, api: SucceedingAccountApi(returnedAccountID: accountID),
                                             clickApi: NoopClickApi(), homeClick: FakeHomeClick(),
                                             clicksRead: CountingClicksReadApi(), serverReadRetryBaseDelayNanos: 0)

        let session = AuthSessionModel(auth: auth, provisioner: provisioner,
                                       engageOfflineIfPossible: { false },   // no offline cache → fail loud to .timedOut
                                       hasLocalCaptureCache: { true },
                                       disengageOffline: {})
        await session.beginLaunchGate()
        XCTAssertEqual(session.gate, .restoring)

        await assertThrows { try await session.refreshAndProvision() }

        XCTAssertEqual(session.gate, .timedOut,
                       "a bootstrap failure in the fast path must NOT early-dismiss; it fails loud through the normal path")
        if case .failed = session.provisioning {} else {
            XCTFail("provisioning must be .failed after the normal provision path surfaces the bootstrap error, was \(session.provisioning)")
        }
    }

    // MARK: - 5. recoverDurableGroupKeys is gated on outcome == .provisioned

    /// The production call site `if outcome == .provisioned { recoverDurableGroupKeys }` must run the
    /// durability pass for a primary device and SKIP it for a secondary device. `recoverDurableGroupKeys`
    /// reads `list_my_clicks`; so does `ensureFirstClick`. So the durability pass is observable as ONE
    /// EXTRA `listMyClicks` call: a primary device calls it twice (recover + first-Click), a secondary
    /// device once (first-Click only). Both flows are stopped at `ensureFirstClick` (its `create_click`
    /// throws) so neither reaches the network tail.

    func test_provisionedOutcome_runsDurabilityRecovery() async {
        let accountID = UUID()
        let auth = makeSignedInAuth(accountID: accountID, email: "primary@example.com")

        let clicksRead = CountingClicksReadApi()   // returns [] → recover no-ops the loop, first-Click confirms-none
        // fetchAccountPubkey == nil → this device is the PRIMARY (outcome .provisioned).
        let accountApi = SucceedingAccountApi(returnedAccountID: accountID, registeredPubkeyBase64: nil)
        let provisioner = makeProvisioner(accountID: accountID, accountApi: accountApi,
                                          clickApi: ThrowingClickApi(), clicksRead: clicksRead)

        let session = AuthSessionModel(auth: auth, provisioner: provisioner,
                                       hasLocalCaptureCache: { false })

        await assertThrows { try await session.refreshAndProvision() }

        XCTAssertFalse(session.isSecondaryDevice, "a nil registered key means this is the primary device")
        XCTAssertEqual(clicksRead.callCount, 2,
                       "primary device: recoverDurableGroupKeys (1) + ensureFirstClick (1) each read list_my_clicks")
    }

    func test_secondaryDeviceOutcome_skipsDurabilityRecovery() async {
        let accountID = UUID()
        let auth = makeSignedInAuth(accountID: accountID, email: "secondary@example.com")

        let clicksRead = CountingClicksReadApi()
        // fetchAccountPubkey returns SOME OTHER device's key → outcome .secondaryDevice.
        let otherDeviceKey = Data([0x04] + (0..<64).map { UInt8($0) }).base64EncodedString()
        let accountApi = SucceedingAccountApi(returnedAccountID: accountID, registeredPubkeyBase64: otherDeviceKey)
        let provisioner = makeProvisioner(accountID: accountID, accountApi: accountApi,
                                          clickApi: ThrowingClickApi(), clicksRead: clicksRead)

        let session = AuthSessionModel(auth: auth, provisioner: provisioner,
                                       hasLocalCaptureCache: { false })

        await assertThrows { try await session.refreshAndProvision() }

        XCTAssertTrue(session.isSecondaryDevice, "a foreign registered key marks this device secondary")
        XCTAssertEqual(clicksRead.callCount, 1,
                       "secondary device: recovery is SKIPPED, so only ensureFirstClick reads list_my_clicks")
    }

    // MARK: - Doubles + helpers

    /// A real `AccountProvisioner` over a software-key `CryptoCore` and the supplied protocol doubles —
    /// the same shape `AccountProvisionerRecoveryTests` uses. The identity/vault stores are registered
    /// for teardown so no Keychain state leaks between tests.
    private func makeProvisioner(accountID: UUID,
                                 accountApi: AccountProvisioningApi,
                                 clickApi: ClickProvisioningApi,
                                 clicksRead: ClicksReadApi) -> AccountProvisioner {
        let idStore = IdentityKeyStore(account: "as1cov.id.\(UUID().uuidString)", forceSoftwareKey: true)
        let vaultStore = VaultKeyStore(account: "as1cov.vault.\(UUID().uuidString)")
        identityStoresToClean.append(idStore)
        vaultStoresToClean.append(vaultStore)
        let core = CryptoCore(identityKeyStore: idStore, vaultKeyStore: vaultStore,
                              storagePort: ApiClientStoragePort(api: StatefulKeyDistributionApi(currentAccountID: accountID)))
        return AccountProvisioner(crypto: core, api: accountApi, clickApi: clickApi,
                                  homeClick: FakeHomeClick(), clicksRead: clicksRead,
                                  serverReadRetryBaseDelayNanos: 0)
    }

    /// Build an `AuthService` that reports `accountID` / `email` from a pre-seeded in-memory session —
    /// no network. The session is stored under an explicit `storageKey` in an `InMemoryAuthStorage`, so
    /// `SupabaseClient.auth.currentSession` (a pure local read) decodes it back.
    private func makeSignedInAuth(accountID: UUID, email: String) -> AuthService {
        let now = Date()
        let user = User(id: accountID, appMetadata: [:], userMetadata: [:], aud: "authenticated",
                        email: email, createdAt: now, updatedAt: now, isAnonymous: false)
        let session = Session(accessToken: "as1cov-access", tokenType: "bearer",
                              expiresIn: 3600, expiresAt: now.timeIntervalSince1970 + 3600,
                              refreshToken: "as1cov-refresh", user: user)
        // Encode with a BARE JSONEncoder so it round-trips through the bare JSONDecoder the SDK's
        // session storage uses on read; the storage migrations no-op on this shape.
        let data = try! JSONEncoder().encode(session)
        let key = "as1cov.session.\(UUID().uuidString)"
        let storage = InMemoryAuthStorage(seed: [key: data])
        let client = SupabaseClient(
            supabaseURL: SupabaseConfig.url,
            supabaseKey: SupabaseConfig.publishableKey,
            options: SupabaseClientOptions(
                auth: SupabaseClientOptions.AuthOptions(storage: storage, storageKey: key,
                                                        autoRefreshToken: false)))
        return AuthService(client: client)
    }

    /// Seed garbage bytes under the identity-key Keychain slot so `IdentityKeyStore.loadOrCreate()`
    /// reads them and throws reconstructing the P-256 key — the only reliable way to make
    /// `crypto.bootstrap()` throw on the simulator. The service string mirrors `IdentityKeyStore`'s
    /// private constant; if it ever drifts the poison won't land, the store mints a fresh key, and
    /// `test_bootstrapThrowsInFastPath...` fails LOUD (gate would dismiss) rather than silently passing.
    private func poisonedIdentityStore() -> IdentityKeyStore {
        let account = "as1cov.poison.\(UUID().uuidString)"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "camera.myclick.identity-key",
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: Data([0x01, 0x02, 0x03]),   // not a valid 32-byte P-256 raw key
        ]
        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        precondition(status == errSecSuccess, "failed to seed poison Keychain item (OSStatus \(status))")
        let store = IdentityKeyStore(account: account, forceSoftwareKey: true)
        // Belt and braces: the poison must actually make bootstrap-time read throw.
        XCTAssertThrowsError(try store.loadOrCreate(),
                             "poison did not take — the fast-path bootstrap-failure test would be vacuous")
        return store
    }

    /// `XCTAssertThrowsError` for an async autoclosure.
    private func assertThrows(_ body: () async throws -> Void,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected an error to be thrown", file: file, line: line)
        } catch {
            // expected
        }
    }
}

// MARK: - File-scoped test doubles

private struct SentinelError: Error {}

/// A tiny one-shot async gate: `wait()` suspends until `open()` is called (or returns immediately if
/// already open). Used to (a) signal when `createAccount` has been entered and (b) release it on demand.
private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !isOpen else { return }
        isOpen = true
        for w in waiters { w.resume() }
        waiters.removeAll()
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiters.append(c)
        }
    }
}

/// `create_account` double whose timing the test controls. It opens `entered` the instant it is called
/// (so the test can observe state while the provision is mid-flight), then either throws immediately or
/// suspends on `release` before throwing a sentinel (so the flow unwinds without reaching the network
/// tail). It never RETURNS a success outcome — the tests that need a successful provision use
/// `SucceedingAccountApi` instead.
private final class GatedAccountApi: AccountProvisioningApi, @unchecked Sendable {
    enum Behavior { case throwImmediately, suspendThenThrow }
    let returnedAccountID: UUID
    let behavior: Behavior
    let entered = AsyncGate()
    let release = AsyncGate()

    init(returnedAccountID: UUID, behavior: Behavior) {
        self.returnedAccountID = returnedAccountID
        self.behavior = behavior
    }

    @discardableResult
    func createAccount(authRef: String, identityPubkeyBase64: String?) async throws -> UUID {
        await entered.open()
        if behavior == .suspendThenThrow { await release.wait() }
        throw SentinelError()
    }

    func fetchAccountPubkey(accountID: UUID) async throws -> String? { nil }
    // ADR-0048 §10 — inert here: this double never reaches the mismatch branch.
    @discardableResult
    func assertIdentityKey(pubkeyBase64: String) async throws -> String { "stamped" }
    @discardableResult
    func reclaimIdentityKey(pubkeyBase64: String) async throws -> String { throw NSError(domain: "reclaim", code: 1) }
}

/// A `create_account` double that SUCCEEDS. `registeredPubkeyBase64` is the ADR-0048 Stage 0 seam: nil
/// (nothing registered) → this device is the primary (outcome `.provisioned`); a foreign key → secondary.
private final class SucceedingAccountApi: AccountProvisioningApi, @unchecked Sendable {
    let returnedAccountID: UUID
    let registeredPubkeyBase64: String?

    init(returnedAccountID: UUID, registeredPubkeyBase64: String? = nil) {
        self.returnedAccountID = returnedAccountID
        self.registeredPubkeyBase64 = registeredPubkeyBase64
    }

    @discardableResult
    func createAccount(authRef: String, identityPubkeyBase64: String?) async throws -> UUID {
        returnedAccountID
    }

    func fetchAccountPubkey(accountID: UUID) async throws -> String? { registeredPubkeyBase64 }
    // ADR-0048 §10 — reclaim throws (incumbent live), preserving the secondary-device expectation
    // these tests were written against.
    @discardableResult
    func assertIdentityKey(pubkeyBase64: String) async throws -> String { "stamped" }
    @discardableResult
    func reclaimIdentityKey(pubkeyBase64: String) async throws -> String { throw NSError(domain: "reclaim", code: 1) }
}

/// A `create_click` double that never runs (the tests using it never reach `ensureFirstClick`).
private final class NoopClickApi: ClickProvisioningApi {
    @discardableResult
    func createClick(nameCiphertextBase64: String, category: ClickCategory, purposes: [ClickPurpose],
                     nameServerVisible: String?) async throws -> UUID { UUID() }
    func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws {}
    func setStreamingEnabled(clickID: UUID, enabled: Bool) async throws {}
}

/// A `create_click` double that THROWS — used to stop `refreshAndProvision` at `ensureFirstClick`,
/// AFTER the durability-recovery call site, so the network tail is never reached.
private final class ThrowingClickApi: ClickProvisioningApi {
    @discardableResult
    func createClick(nameCiphertextBase64: String, category: ClickCategory, purposes: [ClickPurpose],
                     nameServerVisible: String?) async throws -> UUID {
        throw SentinelError()
    }
    func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws {}
    func setStreamingEnabled(clickID: UUID, enabled: Bool) async throws {}
}

/// A `list_my_clicks` double that returns an empty roster and counts how many times it is read — the
/// observable that distinguishes "recovery ran" (an extra read) from "recovery skipped".
private final class CountingClicksReadApi: ClicksReadApi, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0
    var callCount: Int { lock.lock(); defer { lock.unlock() }; return _callCount }

    func listMyClicks() async throws -> [MyClickRow] {
        lock.lock(); _callCount += 1; lock.unlock()
        return []
    }
}

/// In-memory `HomeClickStore` — required by the provisioner init, unused by these tests.
private final class FakeHomeClick: HomeClickStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [UUID: UUID] = [:]
    func homeClickID(forAccount accountID: UUID) -> UUID? { lock.lock(); defer { lock.unlock() }; return map[accountID] }
    func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) { lock.lock(); map[accountID] = clickID; lock.unlock() }
}

/// A thread-safe in-memory `AuthLocalStorage` pre-seeded with a session blob, so a `SupabaseClient`
/// built over it reports that session through `currentSession` without any network.
private final class InMemoryAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data]

    init(seed: [String: Data]) { self.items = seed }

    func store(key: String, value: Data) throws { lock.lock(); items[key] = value; lock.unlock() }
    func retrieve(key: String) throws -> Data? { lock.lock(); defer { lock.unlock() }; return items[key] }
    func remove(key: String) throws { lock.lock(); items[key] = nil; lock.unlock() }
}
