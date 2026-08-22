import Foundation
import os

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
    /// The identity public key the SERVER currently has registered for an account (base64), or nil
    /// when none is published. Needed by ADR-0048 Stage 0 so a device can tell whether the single
    /// `account.identity_public_key` slot holds ITS key or another device's — see
    /// `AccountProvisioner.Outcome.secondaryDevice`.
    func fetchAccountPubkey(accountID: UUID) async throws -> String?
    /// ADR-0048 §10 — stamp "this device still holds the registered key". The liveness input to the
    /// dormancy gate; a no-op server-side unless the key byte-equals the stored one.
    @discardableResult
    func assertIdentityKey(pubkeyBase64: String) async throws -> String
    /// ADR-0048 §10 — take the slot from a device that has been silent for the dormancy window.
    /// THROWS while the incumbent is still live, which is the ordinary second-device path.
    @discardableResult
    func reclaimIdentityKey(pubkeyBase64: String) async throws -> String
}

extension ApiClient: AccountProvisioningApi {}

/// The narrow Click-creation surface the provisioner depends on for Slice 1 (data-model.md
/// §7.4). Mirrors `AccountProvisioningApi`: it names exactly the one family-3 method the
/// provisioner calls — `create_click`, which server-side also mints the creator's admin
/// membership and the first `group_key_version` — so the first-Click orchestration can be
/// unit-tested with a test double instead of a live `SupabaseClient`. `ApiClient` already
/// implements `createClick`, so the conformance adds nothing to its behaviour.
protocol ClickProvisioningApi {
    /// `purposes` is the Click's IMMUTABLE purpose set (migration 0078 / slice 812) — written once at
    /// creation, never mutable afterwards. `nameServerVisible` optionally publishes the Click's name in
    /// READABLE form (migration 0134, ADR-0063 Decision 1); `nil` — what the family auto-create and
    /// every current caller pass — means the Click has no server-visible name, and the sealed name is
    /// still REQUIRED either way. Both are spelled out in the requirement because Swift protocols
    /// cannot carry default argument values; `ApiClient`'s concrete method defaults them.
    @discardableResult
    func createClick(
        nameCiphertextBase64: String, category: ClickCategory, purposes: [ClickPurpose],
        nameServerVisible: String?
    ) async throws -> UUID
    /// Set the creator's OWN member name in a Click as base64 ciphertext (sealed under the Click
    /// group key, migration 0027). Called right after group-key v1 is distributed to self, so the
    /// creator is a visible co-member in the member list. `ApiClient` implements it; a test double
    /// can record the write.
    func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws
    /// Turn this Click's streaming on/off (`set_streaming_enabled`, migration 0052). Admin-gated.
    func setStreamingEnabled(clickID: UUID, enabled: Bool) async throws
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
///   2. an **offline idempotency fallback** (a stored id means "I already minted the family Click").
///      As of issue #320 the PRIMARY idempotency source is the server (`list_my_clicks`, migration
///      0016) — this per-device stamp is now only the graceful-degradation path when the server read
///      is unreachable (offline). The server, being durable across reinstall / second device, is what
///      actually prevents duplicate family Clicks; the stamp can be absent on a fresh install.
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
    /// The server read that REPLACES the local-stamp idempotency bridge (issue #320): "do I already
    /// have a family Click?" is answered by `list_my_clicks` (migration 0016) — the data-access layer,
    /// not a per-device `UserDefaults` stamp. The server is the durable source of truth, so a
    /// reinstall / second device that has no local stamp still finds its existing family Click instead
    /// of minting a duplicate (Bridge-1 failure mode (a)), and a retry after a partial failure detects
    /// the orphaned Click instead of creating a second (failure mode (b)).
    ///
    /// **Optional, by design.** A `nil` reader means "no server read wired" (a test double that only
    /// exercises the stamp path); production passes `ApiClient`. When the reader is present but the read
    /// FAILS (offline, after retries), `ensureFirstClick` falls back to the local stamp rather than
    /// hard-failing — behaviour stays correct with no network (the issue's offline requirement). A read
    /// that SUCCEEDS but finds no family Click is a CONFIRMED-empty result (issue #396): the caller then
    /// creates regardless of any stale stamp, so a stale stamp can never block a genuinely-missing Click.
    private let clicksRead: ClicksReadApi?

    /// Base backoff between server-read retries (issue #396), doubled each attempt. Defaults to the
    /// production constant; tests inject `0` so the read-failure paths exercise the retry loop without
    /// the real ~0.9s of sleeping. Production never passes this — it stays at the real value.
    private let serverReadRetryBaseDelayNanos: UInt64

    /// Backend-subsystem logger, following the `Logger(subsystem:category:)` convention used across
    /// the backend layer (`AuthDiagnostics`, `BackendRosterProvider`). Used for the fail-soft note when
    /// the `list_my_clicks` idempotency read is unavailable (offline) and the local stamp is used.
    private static let log = Logger(subsystem: "backend.myclick", category: "AccountProvisioner")

    /// The active-Click name the first family Click is minted with. The first Click a parent
    /// account creates is surfaced in UI as "your family" (CLAUDE.md key domain model); under
    /// the hood it is just a `.family`-category Click.
    static let firstClickName = "My family"

    /// The accounts successfully provisioned this launch, and WHAT the outcome was. Cleared
    /// implicitly by process restart (the server is the durable source of truth; this is only a
    /// cheap fast-path).
    ///
    /// Holds the `Outcome` rather than bare membership so the fast-path replays the SAME answer.
    /// A set would have made `.secondaryDevice` a once-only report: the first call returns it, and
    /// every later call in the same launch returns `.provisioned` — so any UI keyed off the
    /// secondary state would silently show "normal" on a re-ask. The safety invariant never
    /// depended on this (recovery is skipped either way), but the *reported* state has to be
    /// stable or it is not a state, it is a race.
    private var provisioned: [UUID: Outcome] = [:]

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
         homeClick: HomeClickStore = AppSettingsHomeClickStore(),
         clicksRead: ClicksReadApi? = nil,
         serverReadRetryBaseDelayNanos: UInt64 = AccountProvisioner.serverReadRetryBaseDelayNanos) {
        self.crypto = crypto
        self.api = api
        self.clickApi = clickApi
        self.homeClick = homeClick
        self.clicksRead = clicksRead
        self.serverReadRetryBaseDelayNanos = serverReadRetryBaseDelayNanos
    }

    /// The on-screen outcome of the last provisioning attempt, for the signed-in UI.
    enum Outcome: Equatable {
        /// The account row exists and the identity public key was published.
        case provisioned
        /// The account row exists, but the server's single identity-key slot holds a DIFFERENT
        /// device's key — this device is a secondary (ADR-0048 Stage 0, #880).
        ///
        /// Sign-in itself succeeded; what this device must not do is touch shared key state. It
        /// deliberately SKIPS the ADR-0019 Option B recovery pass, because that pass re-wraps the
        /// group key under the LOCAL identity key and `distribute_group_key` upserts on
        /// `(group_key_version_id, account_id)` — so running it here would overwrite the wrap the
        /// registered device depends on, orphaning it. That overwrite, repeated on every cold
        /// launch by both devices, is the ping-pong loop #880 describes. Refusing to re-wrap is
        /// what actually stops it; migration 0085's non-destructive registration only stops the
        /// key-slot half.
        ///
        /// Multi-device support proper needs the per-Click device-key ledger (PROTOCOL.md §6.2)
        /// and per-device recipient wraps (§6.2.2) — ADR-0048 Stages 1+2, indivisible.
        case secondaryDevice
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

    /// Load (or mint) the account's identity + vault keys locally — no network.
    ///
    /// Used by the cold-launch restore fast path so the camera can open from a saved session
    /// + cached roster before `create_account` / durability recovery round-trips finish.
    /// Idempotent with ``ensureProvisioned`` (which bootstraps again as its first step).
    func ensureBootstrapped() async throws {
        _ = try crypto.bootstrap()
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
        // Fast-path: already provisioned this launch — replay the recorded outcome verbatim.
        if let recorded = provisioned[accountID] { return recorded }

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
        let myPubkeyBase64 = identityPublicKey.base64EncodedString()
        try await api.createAccount(
            authRef: authRef,
            identityPubkeyBase64: myPubkeyBase64)

        // 2b. ADR-0048 Stage 0 (#880) — is the registered key OURS?
        //
        // `account.identity_public_key` is a single slot, and before migration 0085 whichever
        // device signed in last silently overwrote it. 0085 makes the stored key win, so on a
        // second device `create_account` is now a no-op rather than a theft — which means the
        // slot may legitimately hold ANOTHER device's key at this point. We have to look.
        //
        // Fail-OPEN on a read failure, deliberately: a network blip must not strand a legitimate
        // primary device in secondary mode (that would skip its recovery pass and leave it unable
        // to open its own Clicks). The cost of guessing wrong in this direction is one extra
        // re-wrap; guessing wrong in the other direction breaks the device that actually owns the
        // account. Compared on the base64 the server returns, decoded, so whitespace/newline
        // differences in the encoding can never masquerade as a key mismatch.
        if let registered = try? await api.fetchAccountPubkey(accountID: accountID),
           let registeredBytes = Data(base64Encoded: registered, options: .ignoreUnknownCharacters),
           registeredBytes != identityPublicKey {

            // 2c. ADR-0048 §10 — IS THE INCUMBENT ACTUALLY THERE?
            //
            // A wiped phone and a genuine second phone are indistinguishable at this point: both are
            // holding a key the server does not have. Stage 0 treated every mismatch as a second
            // device, which is right for a second device and a permanent lockout for a reinstalled
            // one — it disabled ADR-0019 Option B's recovery for exactly the case Option B was
            // written for, because that recovery needs the fresh key to become the registered key.
            //
            // So we ask time instead of asking the user (an on-demand takeover was rejected in §3
            // and stays rejected). `reclaim_identity_key` succeeds ONLY after the registered key has
            // been silent for the dormancy window; while the incumbent is live it throws, and that
            // throw is the ordinary, expected second-device path — not something to shout about.
            if (try? await api.reclaimIdentityKey(pubkeyBase64: myPubkeyBase64)) != nil {
                Self.log.error(
                    """
                    ADR-0048 §10: reclaimed the identity-key slot for account \
                    \(accountID, privacy: .public) — the previously registered key had been silent \
                    past the dormancy window, so this device is now the registered one. Old wraps \
                    stay unopenable (nothing resurrects them); what is restored is the ability to \
                    RECEIVE, so the Option B recovery pass below can re-wrap what the vault reaches.
                    """)
                provisioned[accountID] = .provisioned
                return .provisioned
            }

            Self.log.error(
                """
                ADR-0048 Stage 0: this device is NOT the registered identity device for account \
                \(accountID, privacy: .public), and the registered key is still live (a reclaim was \
                refused inside the dormancy window). Skipping the Option B recovery pass so we do not \
                overwrite the registered device's group-key wraps (#880). Sign-in stands; Clicks \
                will not open on this device until the other device goes quiet or Stages 1+2 land.
                """)
            provisioned[accountID] = .secondaryDevice
            return .secondaryDevice
        }

        // 2d. ADR-0048 §10 — WE ARE the registered device, so say so. This is what keeps the dormancy
        // window open for this phone, and it is the reason a reclaim can never displace a device that
        // is actually in use. Best-effort: a liveness stamp must never fail a sign-in. `AuthSessionModel`
        // repeats it on every foreground, because launches alone are too rare to be honest.
        try? await api.assertIdentityKey(pubkeyBase64: myPubkeyBase64)

        // Durability recovery (ADR-0019 Option B) used to run here before return. It is now invoked
        // by `AuthSessionModel` AFTER the sign-in gate dismisses — the pass is best-effort and must
        // not hold the camera behind `list_my_clicks`. See `recoverDurableGroupKeys(accountID:)`.

        // Only mark provisioned AFTER a successful round-trip, so a failure retries.
        provisioned[accountID] = .provisioned
        return .provisioned
    }

    /// ADR-0019 Option B recovery pass — re-key the Clicks this device lost to an identity-key swap.
    ///
    /// For every Click the account is a member of where the device holds NO current group-key version
    /// (the orphan signature of identity-key loss), recover + re-wrap the escrowed group key under the
    /// fresh identity key (`CryptoCore.recoverGroupKeysFromVault`, which fetches the vault wraps and
    /// re-distributes to self). `distribute_group_key` is admin-gated server-side, so this only
    /// SUCCEEDS for Clicks the account administers — the Option B scope; a non-admin Click is logged +
    /// skipped inside the service. A Click with nothing escrowed is a cheap no-op.
    ///
    /// **Best-effort, idempotent, never throws.** The account list comes from `list_my_clicks` (the
    /// existing click-discovery path); if no reader is wired or the read fails, recovery is simply
    /// skipped (logged) — sign-in must never be blocked by a durability pass. Safe to run on every
    /// sign-in: a Click that still holds its key is skipped by the `heldGroupKeyVersion != nil` guard,
    /// and a re-recovered Click just re-writes the same self-wrap (an upsert).
    ///
    /// Call AFTER the root sign-in gate has dismissed (and skip for ``Outcome/secondaryDevice`` —
    /// recovery would overwrite the registered device's wraps; see Stage 0 above).
    func recoverDurableGroupKeys(accountID: UUID) async {
        guard let clicksRead else { return }   // no click-discovery wired (a test double) → nothing to do
        let myClicks: [MyClickRow]
        do {
            myClicks = try await clicksRead.listMyClicks()
        } catch {
            Self.log.error(
                "ADR-0019 Option B recovery: list_my_clicks failed; skipping durability recovery this sign-in: \(String(describing: error), privacy: .public)")
            return
        }
        for click in myClicks where click.state == .active {
            // Only Clicks the device has LOST the key for — the identity-key-loss signature. A Click
            // that still holds its key needs no recovery (and the guard keeps this idempotent + cheap).
            let held: GroupKeyVersionRef?
            do {
                held = try await crypto.heldGroupKeyVersion(forClick: click.clickID)
            } catch {
                Self.log.error(
                    "ADR-0019 Option B recovery: held-key check failed for Click \(click.clickID, privacy: .public); skipping it: \(String(describing: error), privacy: .public)")
                continue
            }
            guard held == nil else { continue }   // still holds the key → nothing orphaned
            // Recover + re-wrap every escrowed version (the service fetches the vault wraps; an empty
            // escrow is a no-op, so a non-admin / non-owned Click costs only the one fetch).
            await crypto.recoverGroupKeysFromVault(forClick: click.clickID, accountID: accountID)
        }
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
    /// **Idempotency (server-sourced, issue #320).** The PRIMARY check is the server: `list_my_clicks`
    /// (migration 0016) is consulted for an existing `.family` Click this account administers; if one
    /// exists, this returns `.alreadyPresent` WITHOUT creating a second Click and heals the local stamp.
    /// The server is durable across reinstall / second device, so this is what kills the
    /// duplicate-family-Click failure modes the old local-stamp-only bridge could not see. When the
    /// server read is UNAVAILABLE (offline, or no reader wired), the persisted home-Click id is used as
    /// a graceful fallback. A process-local set additionally short-circuits repeat calls within one
    /// launch. See `existingFamilyClickIDFromServer` and `HomeClickStore`.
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

        // Server-side idempotency (issue #320; tri-state since issue #396 — the server is the source of
        // truth): ask `list_my_clicks` whether this account ALREADY owns a family Click. The server is
        // durable across reinstall / second device, so this kills the duplicate-family-Click failure
        // modes the local stamp could not see. The tri-state result is what fixes #396 — a read FAILURE
        // is no longer mistaken for a confirmed-empty result, so a stale local stamp can never block
        // creation of a genuinely-missing family Click.
        switch await existingFamilyClickIDFromServer(accountID: accountID) {
        case .found(let existingFamily):
            // The server confirms an own-admin family Click. Heal the local stamp (so the offline
            // self-enrolment target + the per-launch fast-path keep working) and return without creating.
            homeClick.setHomeClickID(existingFamily, forAccount: accountID)
            firstClickEnsured.insert(accountID)
            return .alreadyPresent(clickID: existingFamily)

        case .confirmedNone:
            // The server CONFIRMS the account owns no family Click. Create one — regardless of any local
            // stamp, which (if present) is stale and must not block creation (the #396 bug). Fall through
            // to the create path below; do NOT consult the stamp. We deliberately leave a stale stamp in
            // place here — `performFirstClick` overwrites it with the freshly-created Click id on success.
            break

        case .readFailed:
            // The read could not be completed even after retries — outcome UNKNOWN. This is the ONLY case
            // in which the local stamp may be consulted: a stored home-Click id is taken as graceful proof
            // the family Click was already minted, so we don't mint a duplicate during a transient outage
            // (the offline behaviour #320 intended). When there is no stamp either, we fall through and
            // create exactly one Click — better than blocking sign-in with no network — and the server's
            // idempotency heals any duplicate on the next reachable sign-in.
            if let existing = homeClick.homeClickID(forAccount: accountID) {
                firstClickEnsured.insert(accountID)
                return .alreadyPresent(clickID: existing)
            }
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

    /// The TRI-STATE outcome of the server idempotency read (issue #396). The old `UUID?` return
    /// collapsed two structurally different facts into one `nil` — "the server confirmed I own NO family
    /// Click" and "the read could not be completed (offline / transient)" — so the caller treated a read
    /// FAILURE as proof of an empty result and consulted a possibly-STALE local stamp as authoritative.
    /// When that stamp was stale (server-side deletion, account reset, the dev-rig staging wipe — see the
    /// `gotcha_dev_rig_staging_reset` memory), the account was left with no family Click AND no path to
    /// auto-create one. The three cases are now distinct so the stamp is consulted ONLY on `readFailed`.
    private enum ServerFamilyClickReadResult: Equatable {
        /// The read SUCCEEDED and the account already owns an own-admin family Click → adopt it.
        case found(clickID: UUID)
        /// The read SUCCEEDED and the account owns NO own-admin family Click → create one, regardless of
        /// any (stale) local stamp. A confirmed-empty server fact must always lead to creation.
        case confirmedNone
        /// The read could NOT be completed (offline / transient, even after retries) — outcome unknown.
        /// This is the ONLY case in which the local home-Click stamp may be consulted as a last resort.
        case readFailed
    }

    /// How many extra attempts the server read makes after the first one fails, before giving up and
    /// returning `.readFailed` (issue #396, approved option 1 "retry-then-create"). Three total attempts.
    private static let serverReadRetryAttempts = 2
    /// The production base backoff between server-read retries; doubles each attempt (0.3s, 0.6s). Short
    /// enough not to stall onboarding, long enough to ride out a transient blip before falling back to the
    /// stamp. The instance copy (`self.serverReadRetryBaseDelayNanos`) is what the loop uses; tests inject
    /// `0` so they can exercise the retry loop without the real sleeping.
    private static let serverReadRetryBaseDelayNanos: UInt64 = 300_000_000

    /// Ask the server whether this account ALREADY owns a family Click (issue #320 — the server-side
    /// replacement for the local-stamp idempotency bridge; tri-state since issue #396). Reads
    /// `list_my_clicks` (migration 0016) and returns the first `.family`-category Click the account
    /// ADMINISTERS, distinguishing a confirmed-empty result from a read failure.
    ///
    /// **Family-only + admin-only on purpose.** `ensureFirstClick` only ever mints a `.family` Click the
    /// account creates (hence administers); a non-family Click, or a family Click the account merely
    /// joined, must NOT count as "already provisioned my own family Click". So the match is narrowed to
    /// `category == .family && isAdmin` — the exact shape `performFirstClick` would create.
    ///
    /// **Retry-then-fail (issue #396, approved option 1).** A `nil` reader (no server read wired — e.g. a
    /// test double) returns `.readFailed` so the caller degrades to the stamp exactly as before. A read
    /// that THROWS is RETRIED a couple of times with backoff; if a retry succeeds we act on the real
    /// answer, and only after the retries are exhausted do we return `.readFailed`. The crucial change
    /// over the old code is that a SUCCESSFUL read now reports `.confirmedNone` (not `nil`) when the
    /// account owns no family Click — so the caller creates one regardless of any stale local stamp,
    /// instead of trusting the stamp as proof a server Click exists.
    private func existingFamilyClickIDFromServer(accountID: UUID) async -> ServerFamilyClickReadResult {
        guard let clicksRead else { return .readFailed }
        var attempt = 0
        while true {
            do {
                let myClicks = try await clicksRead.listMyClicks()
                if let clickID = myClicks.first(where: { $0.category == .family && $0.isAdmin })?.clickID {
                    return .found(clickID: clickID)
                }
                // The read SUCCEEDED and there is no own-admin family Click: this is a CONFIRMED empty
                // result, not an unknown one. The caller must create — never consult a stale stamp.
                return .confirmedNone
            } catch {
                if attempt < Self.serverReadRetryAttempts {
                    // Transient — back off and retry rather than immediately giving up. Each retry doubles
                    // the delay (0.3s, 0.6s). A retry that succeeds yields the real answer above.
                    let delay = serverReadRetryBaseDelayNanos << attempt
                    Self.log.error(
                        "list_my_clicks idempotency read failed (attempt \(attempt + 1, privacy: .public)/\(Self.serverReadRetryAttempts + 1, privacy: .public)); retrying after backoff: \(String(describing: error), privacy: .public)")
                    try? await Task.sleep(nanoseconds: delay)
                    attempt += 1
                    continue
                }
                // Retries exhausted — the outcome is genuinely UNKNOWN. Return `.readFailed` so the caller
                // may consult the local stamp as a last resort (the only case in which it is consulted).
                // This is fail-SOFT for an idempotency *check*; a genuine create-failure still fails loud
                // later in `performFirstClick`.
                Self.log.error(
                    "list_my_clicks idempotency read failed after \(Self.serverReadRetryAttempts + 1, privacy: .public) attempts; falling back to local home-Click stamp: \(String(describing: error), privacy: .public)")
                return .readFailed
            }
        }
    }

    /// The actual first-Click work, run exactly once per concurrent burst via the in-flight cache.
    /// Mints the family Click + its group-key v1, then stamps the home-Click id. Throws loud on any
    /// failure, leaving no stamp so the next sign-in retries cleanly (the v1-bridge semantics).
    private func performFirstClick(accountID: UUID) async throws -> ClickOutcome {
        // Mint the Click AND establish its group-key v1 held by self — the shared create+distribute
        // step (used identically by the user-initiated CreateClickView path, so the two can never
        // drift and leave a Click crypto-inert).
        // A family Click declares NO purposes, and never can (consent-purposes-spec §5.4: family Clicks
        // are auto-created, never go through the creation purposes flow, and are simply not in scope).
        // Passed EXPLICITLY rather than leaning on the parameter default, so the invariant is visible
        // at the one call site that mints a family Click. Because the purpose set is immutable and
        // create_click is its only writer, an empty set here is permanent — a family Click can never
        // acquire an export purpose.
        let clickID = try await createClickEstablishingGroupKey(
            name: Self.firstClickName, category: .family, accountID: accountID, purposes: [])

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
    ///   - purposes: the Click's IMMUTABLE purpose set (migration 0078 / consent-purposes-spec §5.3),
    ///     written once by `create_click` inside the create transaction. This call is the ONLY moment a
    ///     Click can ever acquire a purpose — there is no mutate path, by design. Defaults to EMPTY,
    ///     which is correct for every caller today: the family auto-create must NEVER declare purposes
    ///     (§5.4 — family Clicks are out of scope for the purposes flow entirely), and the user-facing
    ///     purposes screen is a later slice (#817).
    /// - Returns: the new Click's id.
    /// - Throws: any error from `create_click`, group-key distribution, or `ownIdentityPublicKey()`.
    @discardableResult
    func createClickEstablishingGroupKey(
        name: String, category: ClickCategory, accountID: UUID,
        purposes: [ClickPurpose] = []) async throws -> UUID {
        // 0. Mint the group key FIRST so the name can be sealed under it before create_click. The
        //    Click name is E2EE at rest under the Click's group key (migration 0023) — the server
        //    never sees a readable name. Minting here (rather than inside createAndDistribute) lets
        //    the SAME key seal the name AND be distributed to self, so the audience is identical.
        let groupKey = GroupKey.generate()

        // 1. Seal the name under that group key (fail-loud: a crypto error throws before create_click,
        //    so a Click is never created with a plaintext name).
        let nameCiphertext = try crypto.sealClickName(name, underGroupKey: groupKey)

        // 2. Mint the Click with the name CIPHERTEXT. The RPC also mints our admin membership +
        //    group_key_version 1, and writes the IMMUTABLE purpose set (migration 0078) in the SAME
        //    transaction; it stores only ciphertext for the name. Purposes are opaque, server-blind
        //    enum tokens — the server never sees a readable purpose name.
        // nameServerVisible: nil — a Click created on the phone gets NO server-visible name unless
        // somebody publishes one deliberately (migration 0134, ADR-0063 Decision 1). That is the
        // default the whole decision rests on: it is scoped to Clicks whose admin chose to publish,
        // not to every Click in the product, and this is the path every family and peer Click takes.
        let clickID = try await clickApi.createClick(
            nameCiphertextBase64: nameCiphertext.base64EncodedString(), category: category,
            purposes: purposes, nameServerVisible: nil)

        // 3. Distribute that SAME group key (v1) to the sole initial member — self — wrapped under
        //    our OWN identity public key (reused from the Slice-0 bootstrap, never re-minted). The key
        //    that sealed the name is the key every member recovers, so a member can decrypt the name.
        let myPublicKey = try crypto.ownIdentityPublicKey()
        let distributed = try await crypto.groupKeyService().createAndDistribute(
            clickID: clickID,
            groupKey: groupKey,
            members: [(accountID: accountID, identityPublicKey: myPublicKey)])

        // ADR-0019 Option B (site 1 — click-create): escrow this Click's group key v1 under the
        // account's vault key, so it survives identity-key loss (reinstall / sign-out) and the Click
        // keeps recognising after a fresh identity key is minted. Best-effort + fail-loud-LOGGED — the
        // Click and its group key already exist; a durability write that fails must NOT fail Click
        // creation (it heals on the next backup / admit / rotation). Uses the server-assigned version id.
        await crypto.backUpGroupKey(groupKey, versionID: distributed.versionID, clickID: clickID)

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

        // LT-3: peer/school Clicks exist to share photos — default streaming on for the creator so the
        // new Click is a valid Light Table publish destination immediately. The server defaults
        // streaming_enabled=false (migration 0052); family Clicks are rejected fail-loud by the RPC.
        if category != .family {
            try? await clickApi.setStreamingEnabled(clickID: clickID, enabled: true)
        }

        return clickID
    }

    /// The default display name minted for an account that has not set a "Your name" yet — the
    /// project's "never a blank form" default (a sensible value shown immediately, edited inline).
    static let defaultDisplayName = "You"

    /// Derive a default display name from the registered email — the local-part before `@`, trimmed.
    /// Falls back to ``defaultDisplayName`` when the email is empty or has no usable local-part.
    static func defaultDisplayName(fromEmail email: String) -> String {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultDisplayName }
        guard let at = trimmed.firstIndex(of: "@") else { return trimmed }
        let local = String(trimmed[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? defaultDisplayName : local
    }
}
