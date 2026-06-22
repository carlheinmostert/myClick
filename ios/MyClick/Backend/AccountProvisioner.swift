import Foundation

/// The narrow account-lifecycle surface the provisioner depends on (data-model.md §7.2).
///
/// Mirrors `KeyDistributionApi`: it names exactly the family-1 method the provisioner
/// calls, so the orchestration can be unit-tested with a test double instead of a live
/// `SupabaseClient`/auth session. `ApiClient` already implements `createAccount`, so the
/// conformance below adds nothing to its behaviour — it only lets the provisioner depend
/// on the protocol, not the concrete client.
protocol AccountProvisioningApi {
    @discardableResult
    func createAccount(authRef: String, identityPubkeyBase64: String?) async throws -> UUID
}

extension ApiClient: AccountProvisioningApi {}

/// The narrow Click-creation surface the provisioner depends on for Slice 1 (data-model.md
/// §7.4). Mirrors `AccountProvisioningApi`: it names exactly the one family-3 method the
/// provisioner calls — `create_click`, which server-side also mints the creator's admin
/// membership and the first `group_key_version` — so the first-Click orchestration can be
/// unit-tested with a test double instead of a live `SupabaseClient`. `ApiClient` already
/// implements `createClick`, so the conformance adds nothing to its behaviour.
protocol ClickProvisioningApi {
    @discardableResult
    func createClick(nameCiphertextBase64: String, category: ClickCategory) async throws -> UUID
    /// Set the creator's OWN member name in a Click as base64 ciphertext (sealed under the Click
    /// group key, migration 0027). Called right after group-key v1 is distributed to self, so the
    /// creator is a visible co-member in the member list. `ApiClient` implements it; a test double
    /// can record the write.
    func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws
}

extension ApiClient: ClickProvisioningApi {}

/// The persistence seam for the account's **home (family) Click** id, isolated so the provisioner +
/// enrolment can be unit-tested without `UserDefaults` global state (data-model.md §7.4; CLAUDE.md
/// "no exception-driven control flow" → an idempotent stamp). The production binding is `AppSettings`'
/// per-account store; a test substitutes an in-memory double.
///
/// **What this id IS (recognition-union spec §8).** It is the account's HOME (family) Click — the
/// Click `AccountProvisioner.ensureFirstClick` mints, the default target self-enrolment opts a
/// freshly-enrolled person INTO, and the source the cross-Click opt-in flow reads its already-enrolled
/// children from. It serves two surviving roles:
///   1. the **self-enrolment target** (`EnrolmentBackendWriter` writes a person into the family Click);
///   2. the **first-Click idempotency stamp** (a stored id means "I already minted the family Click";
///      an absent id means "mint one"). The Slice-1 v1 bridge, pending a server-side list-my-clicks read.
///
/// **What it is NOT (any more).** It is NO LONGER the camera's recognition context. Recognition is the
/// premises-scoped UNION of all the photographer's `can_capture` Clicks, computed automatically
/// (`BackendRosterProvider`) — it does not read this store at all. The rename from "active Click" (a
/// recognition idea) to "home Click" (an enrolment + provisioning idea) keeps the two concerns from
/// sharing a name. The persisted id is UNCHANGED — same value, clearer contract.
protocol HomeClickStore: Sendable {
    func homeClickID(forAccount accountID: UUID) -> UUID?
    func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID)
}

/// The production `HomeClickStore`: the per-account home (family) Click store on `AppSettings`,
/// backed by `UserDefaults` (the SAME persisted id the "active Click" stamp used — only the name and
/// intent changed; recognition no longer reads it).
struct AppSettingsHomeClickStore: HomeClickStore {
    func homeClickID(forAccount accountID: UUID) -> UUID? {
        AppSettings.storedHomeClickID(forAccount: accountID)
    }
    func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) {
        AppSettings.storeHomeClickID(clickID, forAccount: accountID)
    }
}

/// Provisions the backend account after sign-in — the Slice-0 tracer bullet.
///
/// The contract (AuthService docs; data-model.md §7.2): on first sign-in GoTrue mints the
/// `auth.users` row, and the app must then explicitly mint the `public.account` row. There
/// is no auto-provision trigger. This type is that deliberate client action, and it ties
/// the two halves of the round-trip together:
///
///   1. `CryptoCore.bootstrap()` mints (or loads) the account's Secure-Enclave identity
///      key + vault key and returns the identity **public** key bytes — the wrap target
///      that the server publishes (§3.1).
///   2. `ApiClient.createAccount(authRef:identityPubkeyBase64:)` mints the account row and,
///      in the same call, publishes that public key (base64). The RPC is idempotent — a
///      repeat call is a no-op return — so this whole method is safe to run on **every**
///      sign-in (password, sign-up, magic-link callback).
///
/// **Fail loud.** Any error from bootstrap or the RPC propagates to the caller, which
/// surfaces it in the sign-in status line. Nothing is swallowed (CLAUDE.md "no silent
/// fallbacks").
///
/// **Idempotence** is threefold: the server RPC is idempotent; a process-local guard skips the
/// work once it has succeeded for a given account id this launch (so the common "view re-appears /
/// refresh fires again" case costs nothing); and an in-flight-task cache coalesces *concurrent*
/// calls for the same account so the work runs once even when two seams fire at the same instant
/// (issue #337 — the add-account-via-switcher path had `SignInView` and the switcher both calling
/// `refreshAndProvision` ~35 ms apart, and both passed the post-success guard before either set it,
/// minting two family Clicks). The guards only short-circuit after a *successful* provision; a
/// failure leaves them unset so the next sign-in retries.
actor AccountProvisioner {
    private let crypto: CryptoCore
    private let api: AccountProvisioningApi
    private let clickApi: ClickProvisioningApi
    private let homeClick: HomeClickStore

    /// The active-Click name the first family Click is minted with. The first Click a parent
    /// account creates is surfaced in UI as "your family" (CLAUDE.md key domain model); under
    /// the hood it is just a `.family`-category Click.
    static let firstClickName = "My family"

    /// The account ids successfully provisioned this launch. Cleared implicitly by process
    /// restart (the server is the durable source of truth; this is only a cheap fast-path).
    private var provisioned: Set<UUID> = []

    /// The account ids whose first Click has been ensured this launch (the in-process fast-path
    /// twin of `provisioned`). The durable cross-launch idempotency is the persisted home-Click
    /// stamp (`HomeClickStore`); this only skips repeat work within one launch.
    private var firstClickEnsured: Set<UUID> = []

    /// In-flight `ensureProvisioned` tasks, keyed by account id — the concurrency-coalescing seam.
    /// The `provisioned`/stamp fast-paths only short-circuit AFTER the work succeeds; this closes the
    /// window BEFORE that, when two callers both see the fast-path as empty and would each start the
    /// work. The first caller installs the task here; concurrent callers `await` the SAME task instead
    /// of starting a second `create_account`. Removed once the task completes (success or failure), so
    /// a post-failure retry starts fresh (issue #337).
    private var provisioningInFlight: [UUID: Task<Outcome, Error>] = [:]

    /// In-flight `ensureFirstClick` tasks, keyed by account id — the concurrency-coalescing seam that
    /// fixes the observed duplicate-family-Click race (issue #337). The home-Click stamp is the durable
    /// idempotency signal, but it is only written AFTER `createClickEstablishingGroupKey` returns; two
    /// concurrent calls both read the stamp as absent and both create a family Click. The first caller
    /// installs its task here; concurrent callers `await` the SAME task and receive `.alreadyPresent`
    /// for the single Click it created — so exactly one family Click is minted regardless of how many
    /// `refreshAndProvision` calls fire at once. Removed on completion so a post-failure retry is clean.
    private var firstClickInFlight: [UUID: Task<ClickOutcome, Error>] = [:]

    init(crypto: CryptoCore,
         api: AccountProvisioningApi,
         clickApi: ClickProvisioningApi,
         homeClick: HomeClickStore = AppSettingsHomeClickStore()) {
        self.crypto = crypto
        self.api = api
        self.clickApi = clickApi
        self.homeClick = homeClick
    }

    /// The on-screen outcome of the last provisioning attempt, for the signed-in UI.
    enum Outcome: Equatable {
        /// The account row exists and the identity public key was published.
        case provisioned
    }

    /// The on-screen outcome of ensuring the account's first (family) Click, for the signed-in
    /// UI. Either case means "a family Click + held group key exists for this account" — the
    /// distinction is only whether THIS call minted it or found it already stamped.
    enum ClickOutcome: Equatable {
        /// A new family Click was minted and its group-key v1 distributed to self this call.
        case created(clickID: UUID)
        /// A family Click was already stamped for this account; no new Click was created.
        case alreadyPresent(clickID: UUID)

        /// The active-Click id, whichever path produced it.
        var clickID: UUID {
            switch self {
            case .created(let id), .alreadyPresent(let id): return id
            }
        }
    }

    /// Ensure the signed-in account is provisioned and its identity key published.
    ///
    /// - Parameters:
    ///   - accountID: the signed-in account's id (`auth.uid()` / JWT `sub`) — used both as
    ///     the idempotence key and to confirm we are acting for the right principal.
    ///   - authRef: the auth provider's reference for the account (the email), stored as
    ///     `account.auth_ref`.
    /// - Returns: `.provisioned` on success.
    /// - Throws: any error from `CryptoCore.bootstrap()` or `createAccount` — never swallowed.
    @discardableResult
    func ensureProvisioned(accountID: UUID, authRef: String) async throws -> Outcome {
        // Fast-path: already provisioned this launch.
        if provisioned.contains(accountID) { return .provisioned }

        // Coalesce concurrent calls: if a provision is already in flight for this account, await
        // the SAME task rather than starting a second `create_account` (issue #337). The actor's
        // serial execution makes this check-then-install atomic — no second task can slip in.
        if let inFlight = provisioningInFlight[accountID] {
            return try await inFlight.value
        }

        let task = Task { try await self.performProvisioning(accountID: accountID, authRef: authRef) }
        provisioningInFlight[accountID] = task
        defer { provisioningInFlight[accountID] = nil }
        return try await task.value
    }

    /// The actual provisioning work, run exactly once per concurrent burst via the in-flight cache.
    /// Throws loud on any failure (the caller leaves nothing stamped, so a retry re-issues the RPC).
    private func performProvisioning(accountID: UUID, authRef: String) async throws -> Outcome {
        // 1. Mint/load the identity + vault keys; obtain the identity public key bytes.
        //    On a real device this is the Secure Enclave; on the simulator it is the
        //    runtime-gated software fallback (IdentityKeyStore). Throws loud on failure.
        let identityPublicKey = try crypto.bootstrap()

        // 2. Mint the account row and publish the identity public key (base64) in one
        //    idempotent RPC. The server resolves the principal from auth.uid(); we pass the
        //    auth ref (email) it stores and the base64 public key it records.
        try await api.createAccount(
            authRef: authRef,
            identityPubkeyBase64: identityPublicKey.base64EncodedString())

        // Only mark provisioned AFTER a successful round-trip, so a failure retries.
        provisioned.insert(accountID)
        return .provisioned
    }

    /// Ensure the signed-in account has its first (family) Click, with group-key v1 distributed
    /// to self — the Slice-1 step. Run right after `ensureProvisioned` (so the identity key is
    /// bootstrapped and published), and ONLY if the account has no Click yet.
    ///
    /// On a first run for an un-stamped account it:
    ///   1. calls `create_click` with name "My family" and the `.family` category — the RPC also
    ///      mints the creator's admin membership and the first `group_key_version` server-side;
    ///   2. mints a fresh AES-256 group key and distributes it to the SOLE initial member (self),
    ///      wrapped under the account's OWN identity public key via `GroupKeyService`
    ///      (`createAndDistribute`, version 1) — only self's Secure Enclave can unwrap it; the
    ///      server stores opaque wraps and never holds a usable group key (PROTOCOL.md §5.2/§6.2);
    ///   3. persists the returned Click id as the active recognition context (and the stamp).
    ///
    /// **Idempotency (the v1 bridge).** There is no "list my Clicks" read RPC yet, so the
    /// persisted home-Click id IS the stamp: if one is already stored for this account, this
    /// returns `.alreadyPresent` WITHOUT creating a second Click. A process-local set additionally
    /// short-circuits repeat calls within one launch. This bridge is to be replaced by a
    /// server-side list-my-clicks RPC (backlog) — see `HomeClickStore`.
    ///
    /// **Fail loud.** Any error from `create_click`, the group-key distribution, or the identity
    /// public key (not bootstrapped) propagates to the caller; nothing is swallowed (CLAUDE.md
    /// "no silent fallbacks"). The active-Click id is stamped only AFTER both the Click and its
    /// group-key distribution succeed, so a partial failure leaves the account un-stamped and the
    /// next sign-in retries cleanly.
    ///
    /// - Parameter accountID: the signed-in account's id (the sole initial member, and the
    ///   per-account stamp key).
    /// - Returns: `.created(clickID:)` if this call minted the Click, else `.alreadyPresent(clickID:)`.
    /// - Throws: any error from `create_click`, group-key distribution, or `ownIdentityPublicKey()`.
    @discardableResult
    func ensureFirstClick(accountID: UUID) async throws -> ClickOutcome {
        // Fast-path: already ensured this launch.
        if firstClickEnsured.contains(accountID),
           let existing = homeClick.homeClickID(forAccount: accountID) {
            return .alreadyPresent(clickID: existing)
        }
        // Durable bridge stamp: a stored home-Click id means this account's family Click was
        // already minted — skip creation (no second family Click on a later sign-in).
        if let existing = homeClick.homeClickID(forAccount: accountID) {
            firstClickEnsured.insert(accountID)
            return .alreadyPresent(clickID: existing)
        }

        // Coalesce concurrent calls: if a first-Click provision is already in flight for this
        // account, await the SAME task rather than starting a second create (issue #337). Because
        // the actor runs this body serially, the stamp-check-then-install above is atomic — a
        // second concurrent caller reaches HERE (the stamp not yet written) and joins the first
        // caller's task instead of minting a duplicate family Click.
        if let inFlight = firstClickInFlight[accountID] {
            let outcome = try await inFlight.value
            // The task that did the work returns `.created`; a coalesced caller reports the same
            // Click as `.alreadyPresent` (it did not create it).
            return .alreadyPresent(clickID: outcome.clickID)
        }

        let task = Task { try await self.performFirstClick(accountID: accountID) }
        firstClickInFlight[accountID] = task
        defer { firstClickInFlight[accountID] = nil }
        return try await task.value
    }

    /// The actual first-Click work, run exactly once per concurrent burst via the in-flight cache.
    /// Mints the family Click + its group-key v1, then stamps the home-Click id. Throws loud on any
    /// failure, leaving no stamp so the next sign-in retries cleanly (the v1-bridge semantics).
    private func performFirstClick(accountID: UUID) async throws -> ClickOutcome {
        // Mint the Click AND establish its group-key v1 held by self — the shared create+distribute
        // step (used identically by the user-initiated CreateClickView path, so the two can never
        // drift and leave a Click crypto-inert).
        let clickID = try await createClickEstablishingGroupKey(
            name: Self.firstClickName, category: .family, accountID: accountID)

        // Persist the home-Click id only AFTER create+distribute succeeded — this is the
        // self-enrolment target AND the first-Click idempotency stamp (the v1 bridge). It is NOT the
        // camera's recognition context any more: recognition is the premises-scoped union, which does
        // not read this store (recognition-union spec §8). NB: stamping is the FIRST-Click contract
        // only; the shared helper deliberately does not stamp, so creating a later non-family Click
        // never changes which Click self-enrolment opts into.
        homeClick.setHomeClickID(clickID, forAccount: accountID)
        firstClickEnsured.insert(accountID)
        return .created(clickID: clickID)
    }

    /// Create a Click AND establish the creator's group key for it — the one shared path that
    /// guarantees a freshly-created Click is never crypto-inert (data-model.md §7.4; PROTOCOL.md
    /// §5.2/§6.2). Used both by `ensureFirstClick` (the onboarding family Click) and by the
    /// user-initiated `CreateClickView` flow, so the two can never drift apart and leave a Click
    /// with a `group_key_version` row but no `group_key_wrap` for anyone — the exact state that
    /// later breaks admitting a member ("the admin's device has no group key to distribute").
    ///
    /// Two steps, in order:
    ///   1. `create_click` mints the Click row, the creator's admin membership, and the first
    ///      `group_key_version` server-side (the server never holds a usable key);
    ///   2. a fresh AES-256 group key is distributed to the SOLE initial member — self —
    ///      wrapped under the account's OWN identity public key via `GroupKeyService`
    ///      (`createAndDistribute`, version 1). Only self's Secure Enclave can unwrap it.
    ///
    /// **Does NOT stamp the active Click.** Stamping the active-Click id is the first-Click
    /// (onboarding) contract; callers that need it (i.e. `ensureFirstClick`) stamp after this
    /// returns. A user creating a later non-family Click must NOT move the camera's recognition
    /// roster (CreateClickView's type doc), so this helper leaves the stamp untouched.
    ///
    /// **Fail loud.** Any error from `create_click`, the group-key distribution, or the identity
    /// public key (not bootstrapped) propagates to the caller; nothing is swallowed (CLAUDE.md
    /// "no silent fallbacks"). On a create-success + distribute-fail the Click is orphaned
    /// server-side and the error propagates — the caller stamps nothing, so the next attempt
    /// retries cleanly (same v1-bridge semantics as `ensureFirstClick`).
    ///
    /// - Parameters:
    ///   - name: the Click's display name (the family name, or a CreateClickView starter name).
    ///   - category: the Click category (`.family` for onboarding; `.school`/`.peer` from the picker).
    ///   - accountID: the signed-in account's id — the sole initial member and the group-key wrap target.
    /// - Returns: the new Click's id.
    /// - Throws: any error from `create_click`, group-key distribution, or `ownIdentityPublicKey()`.
    @discardableResult
    func createClickEstablishingGroupKey(
        name: String, category: ClickCategory, accountID: UUID) async throws -> UUID {
        // 0. Mint the group key FIRST so the name can be sealed under it before create_click. The
        //    Click name is E2EE at rest under the Click's group key (migration 0023) — the server
        //    never sees a readable name. Minting here (rather than inside createAndDistribute) lets
        //    the SAME key seal the name AND be distributed to self, so the audience is identical.
        let groupKey = GroupKey.generate()

        // 1. Seal the name under that group key (fail-loud: a crypto error throws before create_click,
        //    so a Click is never created with a plaintext name).
        let nameCiphertext = try crypto.sealClickName(name, underGroupKey: groupKey)

        // 2. Mint the Click with the name CIPHERTEXT. The RPC also mints our admin membership +
        //    group_key_version 1; it stores only ciphertext for the name.
        let clickID = try await clickApi.createClick(
            nameCiphertextBase64: nameCiphertext.base64EncodedString(), category: category)

        // 3. Distribute that SAME group key (v1) to the sole initial member — self — wrapped under
        //    our OWN identity public key (reused from the Slice-0 bootstrap, never re-minted). The key
        //    that sealed the name is the key every member recovers, so a member can decrypt the name.
        let myPublicKey = try crypto.ownIdentityPublicKey()
        try await crypto.groupKeyService().createAndDistribute(
            clickID: clickID,
            groupKey: groupKey,
            members: [(accountID: accountID, identityPublicKey: myPublicKey)])

        // 4. Seal the creator's OWN display name under the SAME group key (now held by self) and store
        //    it as this member's name (migration 0027 / design §3.2), so the creator shows up named in
        //    the member list rather than as an id-stub. The name is the account's local datum (the
        //    "Your name" field; default "You" if unset). Best-effort + fail-closed: the Click and its
        //    group key already exist and are stamped; a member-name write that fails (e.g. transient
        //    network) must NOT fail Click creation — the name simply stays unset until the next "Your
        //    name" save re-seals it. A plaintext name is never sent (sealMemberName fails loud on a
        //    crypto error, which would propagate; only the RPC write is best-effort).
        let myName = AppSettings.storedDisplayName(forAccount: accountID) ?? Self.defaultDisplayName
        if let nameCiphertext = try? crypto.sealMemberName(myName, underGroupKey: groupKey) {
            try? await clickApi.setMemberName(
                clickID: clickID, nameCiphertextBase64: nameCiphertext.base64EncodedString())
        }

        return clickID
    }

    /// The default display name minted for an account that has not set a "Your name" yet — the
    /// project's "never a blank form" default (a sensible value shown immediately, edited inline).
    static let defaultDisplayName = "You"
}
