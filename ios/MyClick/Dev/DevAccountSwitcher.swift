// MyClick/Dev/DevAccountSwitcher.swift
#if MYCLICK_ACCOUNT_SWITCHER
import Foundation
import Security
import Supabase

/// The narrow server-pubkey read the switcher needs for its identity-key MISMATCH GUARD (BUG 1).
///
/// The switcher loads a held account's on-device identity PRIVATE key under its own Keychain tag and
/// must check that the matching PUBLIC key is the one the server still has for that account — because
/// the account's `group_key_wrap` rows are ECIES-sealed to whatever pubkey the server held when the
/// wraps were made. If the device's loaded key and the server's published key DIVERGE, every
/// group-key unwrap on this device fails closed (empty recognition roster, id-stub Click names) with
/// no signal. This seam lets the switcher SEE that divergence and surface it loudly rather than
/// silently proceeding (CLAUDE.md "no silent fallbacks").
///
/// Mirrors the other narrow API protocols (`AccountProvisioningApi`): names exactly the one read the
/// switcher calls, so the guard is unit-testable with a double instead of a live `SupabaseClient`.
/// `ApiClient` already implements `fetchAccountPubkey`, so the conformance adds nothing.
protocol IdentityKeyPublishApi {
    /// The base64 of the account's published `identity_public_key`, or `nil` if none is published yet.
    func fetchAccountPubkey(accountID: UUID) async throws -> String?
    /// Republish the caller's CURRENT device pubkey (the recovery write — `publish_identity_key`).
    func publishIdentityKey(pubkeyBase64: String) async throws
}

extension ApiClient: IdentityKeyPublishApi {}

/// A DEBUG-only store that lets ONE physical iPhone hold several signed-in accounts
/// and switch the live one — so the two-user Clicks flow (admit / opt-in / approve) can be
/// exercised end-to-end on a single phone.
///
/// **The crypto stays real.** Each held account gets its OWN Secure-Enclave identity key under a
/// DISTINCT Keychain tag, so a switch genuinely re-points the crypto core at different key material
/// and the cross-account E2EE handshake is actually exercised (not faked). The first / legacy
/// account keeps the BARE tags (`identity-key.v1` / `vault-key.v1`) it was minted under — it is
/// never re-keyed — so production for the single-account case is byte-identical. Only ADDITIONAL
/// switcher accounts get suffixed tags.
///
/// **The whole type is gated behind `MYCLICK_ACCOUNT_SWITCHER`, a DEBUG-ONLY condition** (ADR-0047):
/// it is genuinely compiled OUT of the Release / App Store build. Unlike the rest of the Settings ->
/// Developer section (which now SHIPS in Release and is merely hidden at runtime), the switcher changes
/// auth + deep-link behaviour, so it must not ship at all. Keeping it on its own condition — never
/// `MYCLICK_DEVELOPER` — ensures a future MYCLICK_DEVELOPER-guard sweep cannot re-expose it. A Release
/// build has no multi-account surface and behaves as today.
///
/// **What the Supabase SDK does vs. what this does.** The SDK only ever persists ONE session (the
/// `supabase.auth.token` Keychain item) — exactly one account is the live RPC principal at a time.
/// Holding N accounts is THIS structure's job: it keeps each account's live tokens in its own
/// dedicated Keychain item and, on a switch, hands the chosen account's tokens to
/// `AuthService.setSession` to make it the live one.
///
/// **Never logged, never `UserDefaults`.** The stored access + refresh tokens are live credentials;
/// they live only in a dedicated Keychain item and are never printed (the same rule the magic-link
/// callback URL follows in `MyClickApp.onOpenURL`).
@MainActor
final class DevAccountSwitcher: ObservableObject {
    /// The bare tags the single / first account was minted under (`IdentityKeyStore` /
    /// `VaultKeyStore` defaults). The legacy account adopts these unchanged — it is never re-keyed.
    static let bareIdentityTag = "identity-key.v1"
    static let bareVaultTag = "vault-key.v1"

    /// One held account: its Supabase user id, a human label (the email), and the Keychain tags its
    /// identity + vault keys live under. The live tokens are stored separately (see `Persisted`),
    /// never on this Codable struct that the UI sees.
    struct StoredAccount: Codable, Identifiable, Equatable {
        /// The Supabase account / user id (`auth.uid()` / JWT `sub`). Stable identity.
        let id: UUID
        /// A human-readable label — the account's email. Shown in the switcher list.
        var label: String
        /// The Keychain tag this account's Secure-Enclave identity key lives under.
        let identityKeyTag: String
        /// The Keychain tag this account's iCloud-escrowed vault key lives under.
        let vaultKeyTag: String
    }

    /// The accounts held on this device, oldest first. Published so the switcher list reacts.
    @Published private(set) var accounts: [StoredAccount] = []

    /// The id of the account that is currently the live RPC principal, or `nil` if none is.
    @Published private(set) var activeID: UUID?

    /// Errors are surfaced loudly to the UI rather than swallowed (CLAUDE.md "no silent fallbacks").
    /// A short, public-facing line; the switcher view renders it.
    @Published private(set) var lastError: String?

    /// Set by `beginAddAccount()`: the NEXT magic-link / password sign-in callback is treated as a
    /// NEW switcher account (suffixed tags minted from its user id) rather than a normal sign-in.
    /// One-shot — cleared the moment it is consumed (`isAddingAccount` read-and-reset).
    private var pendingAddAccount = false

    /// The persisted shape: the account list plus, keyed by account id, each account's live tokens.
    /// Serialised as ONE JSON blob into a single dedicated Keychain item (`tokensByAccount` holds
    /// live credentials, so the whole blob is Keychain-only, never `UserDefaults`).
    private struct Persisted: Codable {
        var accounts: [StoredAccount]
        var activeID: UUID?
        var tokensByAccount: [String: Tokens]   // key = account id uuidString
    }

    /// A held account's live Supabase tokens. Re-captured after every switch (a switch may rotate
    /// them via refresh) so the stored pair never goes stale.
    private struct Tokens: Codable {
        var accessToken: String
        var refreshToken: String
    }

    /// The in-memory token map, mirrored to the Keychain on every mutation.
    private var tokensByAccount: [UUID: Tokens] = [:]

    private let keychain: SwitcherKeychain

    /// The server-pubkey read/write seam for the identity-key mismatch guard + recovery (BUG 1).
    /// Defaults to the shared `Backend.api`; injectable for tests.
    private let identityApi: IdentityKeyPublishApi

    init(keychain: SwitcherKeychain = SwitcherKeychain(),
         identityApi: IdentityKeyPublishApi = Backend.api) {
        self.keychain = keychain
        self.identityApi = identityApi
        load()
    }

    // MARK: - Adopting the pre-existing account

    /// If there is a live session whose account is not yet in the list, add it as the FIRST account
    /// with the BARE tags — making the pre-existing single account "account 1" WITHOUT re-keying it.
    ///
    /// Idempotent: a no-op once the live account is already held. Call on the switcher surface
    /// appearing, so the account Carl is already signed into shows up as the (active) first row.
    ///
    /// `viewfinder` is optional so the internal `finishAddingAccount` caller (which re-points the
    /// roster itself) can omit it; the switcher-surface `.task` passes it so the legacy account's
    /// local roster is pointed at the bare `roster.json` on first appearance — making the local
    /// store agree with the live principal even before any explicit switch.
    func adoptCurrentIfNeeded(session: AuthSessionModel, viewfinder: ViewfinderModel? = nil) async {
        guard let liveID = session.accountID else { return }
        let email = (await Backend.auth.currentSession())?.user.email ?? liveID.uuidString
        adopt(id: liveID,
              label: email,
              identityKeyTag: Self.bareIdentityTag,
              vaultKeyTag: Self.bareVaultTag,
              captureTokensFrom: await Backend.auth.currentSession())
        // Point the local roster at the legacy account's bare file (it is adopted on the bare tags),
        // so the People list reflects the live principal as soon as the switcher surface appears.
        if let viewfinder, let legacy = accounts.first(where: { $0.id == liveID }) {
            repointRoster(to: legacy, viewfinder: viewfinder)
        }
        // The live account is, by definition, the active principal.
        if activeID != liveID { activeID = liveID; persist() }
    }

    /// Insert (or refresh) an account row and capture its tokens. Shared by `adoptCurrentIfNeeded`
    /// and the add-account callback. Does not change `activeID`.
    private func adopt(id: UUID, label: String, identityKeyTag: String, vaultKeyTag: String,
                       captureTokensFrom session: Session?) {
        if let session {
            tokensByAccount[id] = Tokens(accessToken: session.accessToken,
                                         refreshToken: session.refreshToken)
        }
        if let existing = accounts.firstIndex(where: { $0.id == id }) {
            accounts[existing].label = label   // keep the label fresh; tags are immutable per account
        } else {
            accounts.append(StoredAccount(id: id, label: label,
                                          identityKeyTag: identityKeyTag, vaultKeyTag: vaultKeyTag))
        }
        persist()
    }

    // MARK: - Per-account tag minting

    /// The suffixed identity-key tag for an ADDITIONAL account — never the bare legacy tag.
    static func identityTag(for accountID: UUID) -> String {
        "\(bareIdentityTag).\(accountID.uuidString)"
    }

    /// The suffixed vault-key tag for an ADDITIONAL account — never the bare legacy tag.
    static func vaultTag(for accountID: UUID) -> String {
        "\(bareVaultTag).\(accountID.uuidString)"
    }

    /// The bare local-roster file the single / first account uses — `RosterStore`'s production default.
    /// The legacy account keeps this unchanged so production is byte-identical (it is never re-pathed in
    /// practice; a switch BACK to it just re-points the store at the same file).
    static let bareRosterFileName = "roster.json"

    /// The per-account local-roster file name for a held account, derived the SAME way as its key tags:
    /// the legacy / bare-tag account uses the bare `roster.json`, every ADDITIONAL account gets an
    /// id-suffixed file — so a roster file, an identity tag and a vault tag all agree per account.
    static func rosterFileName(for account: StoredAccount) -> String {
        account.identityKeyTag == bareIdentityTag ? bareRosterFileName : "roster-\(account.id.uuidString).json"
    }

    /// Re-point the shared local `RosterStore` (reached via the viewfinder) at `account`'s per-account
    /// roster file, so the People / Family list shows only THIS account's locally-enrolled people. The
    /// roster store is the one the camera AND the People list share by reference, so the swap is visible
    /// to both. Mirrors the per-account crypto re-point — called at every activation point alongside it.
    private func repointRoster(to account: StoredAccount, viewfinder: ViewfinderModel) {
        // Route through the viewfinder model (not `store` directly) so the swap publishes a change the
        // People / Family list reacts to immediately — no stale, previous-account roster window (BUG 2).
        viewfinder.repointLocalRoster(toFileNamed: Self.rosterFileName(for: account))
    }

    // MARK: - Launch restore (BUG 1: keep the active account's keys consistent across cold launch)

    /// Re-point the crypto core + local roster at the persisted ACTIVE account on cold launch, BEFORE
    /// the app's launch-time `refreshAndProvision()` runs.
    ///
    /// **Why this exists (BUG 1, the serious one).** `Backend.crypto` is constructed with the BARE
    /// (legacy) Keychain tags. After a switch to an ADDITIONAL (suffixed-tag) account, the Supabase
    /// SDK persists THAT account as the live session — so on the next cold launch the live RPC
    /// principal is the suffixed account, but the crypto core is still pointed at the LEGACY key. The
    /// launch-time `refreshAndProvision()` would then bootstrap the LEGACY identity key and publish
    /// ITS pubkey AS the suffixed account (`create_account` overwrites `identity_public_key`),
    /// orphaning every `group_key_wrap` row that account holds (they were sealed to its OWN pubkey).
    /// Result: id-stub Click names + an empty recognition roster, failing closed and silent.
    ///
    /// Re-pointing here makes the loaded private key match the pubkey the account's wraps were made to,
    /// so the launch provision republishes the SAME pubkey (an idempotent no-op server-side) instead
    /// of clobbering it. Call this from `MyClickApp.task` BEFORE `refreshAndProvision()`.
    ///
    /// **Production is unaffected.** The legacy account uses the bare tags, so a restore to it re-points
    /// the core at the exact stores it already holds — byte-identical to never calling this. Only an
    /// ADDITIONAL active account changes anything. A no-op when no account is active or the active one
    /// is the legacy/bare account (the core is already on its tags).
    ///
    /// **Fail loud.** A throw from the re-point sets `lastError`; nothing is swallowed.
    func restoreActiveOnLaunch(session: AuthSessionModel, viewfinder: ViewfinderModel) async {
        lastError = nil
        // Only the SDK's live principal matters; trust it over a stale persisted activeID. If the live
        // session's account is a held suffixed account, re-point to it; otherwise leave the bare core.
        guard let liveID = await Backend.auth.currentAccountID(),
              let active = accounts.first(where: { $0.id == liveID }) else { return }
        // The legacy/bare account already owns the core's default tags — nothing to re-point.
        guard active.identityKeyTag != Self.bareIdentityTag else {
            // Still re-point the local roster so the People list isolates correctly even for the legacy
            // account (it shares the device-wide store with any held accounts).
            repointRoster(to: active, viewfinder: viewfinder)
            if activeID != liveID { activeID = liveID; persist() }
            return
        }
        do {
            let devicePubkey = try Backend.crypto.repoint(
                identityKeyStore: IdentityKeyStore(account: active.identityKeyTag),
                vaultKeyStore: VaultKeyStore(account: active.vaultKeyTag))
            repointRoster(to: active, viewfinder: viewfinder)
            // Surface (do not swallow) a server/device pubkey divergence for this account — the BUG-1
            // diagnostic. This does NOT block the launch; it makes "empty roster / id-stub names"
            // legible to a developer instead of failing closed-and-silent.
            await warnIfServerPubkeyDiverges(accountID: active.id, devicePubkey: devicePubkey)
            if activeID != liveID { activeID = liveID; persist() }
        } catch {
            lastError = AuthDiagnostics.userFacingMessage(for: error, context: .signIn)
            AuthDiagnostics.log.error("dev launch-restore re-point failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// The BUG-1 fail-LOUD mismatch diagnostic. Compares the account's CURRENT on-device identity
    /// pubkey (just loaded by the re-point) against the pubkey the SERVER has published for it. A
    /// divergence means this device's private key can no longer open the account's `group_key_wrap`
    /// rows (they were ECIES-sealed to the server's pubkey) — recognition will be empty and Click
    /// names will render as id-stubs, with no other signal. Rather than let that fail closed-and-
    /// silent, set a loud `lastError` a developer can see in the switcher.
    ///
    /// Read-only and best-effort: a network blip (the read throws) is NOT treated as a mismatch — we
    /// only warn on a CONFIRMED divergence (server has a key, and it differs). Never overwrites the
    /// server pubkey here; the recovery path (`repairActiveAccountKeys`) does the republish on demand.
    private func warnIfServerPubkeyDiverges(accountID: UUID, devicePubkey: Data) async {
        if let diagnostic = await pubkeyMismatchDiagnostic(accountID: accountID, devicePubkey: devicePubkey) {
            lastError = diagnostic
            AuthDiagnostics.log.error("dev identity-key mismatch for active account (server pubkey != device pubkey)")
        }
    }

    /// The pure comparison behind `warnIfServerPubkeyDiverges`, factored out so the BUG-1 mismatch
    /// guard can be unit-tested with an injected `IdentityKeyPublishApi` double (no Backend / no
    /// Enclave). Returns the loud diagnostic string ONLY on a CONFIRMED divergence (the server has a
    /// published key AND it differs from this device's pubkey); returns `nil` when the keys match, when
    /// the account has no published key yet, or when the read is unreachable — none of which is a
    /// confirmed mismatch, so the guard stays quiet rather than crying wolf.
    func pubkeyMismatchDiagnostic(accountID: UUID, devicePubkey: Data) async -> String? {
        let deviceBase64 = devicePubkey.base64EncodedString()
        guard let serverBase64 = try? await identityApi.fetchAccountPubkey(accountID: accountID) else {
            return nil   // unpublished or unreachable → not a confirmed mismatch; stay quiet
        }
        guard serverBase64 != deviceBase64 else { return nil }
        return "This account's on-device identity key does not match the key the server has "
            + "for it, so its Click keys can't be unwrapped (recognition will be empty and Click "
            + "names show as codes). Use \"Repair keys\" to republish this device's key and "
            + "re-distribute the Clicks you admin; for Clicks you don't admin, ask an admin to "
            + "re-send your key."
    }

    // MARK: - Recovery (BUG 1): republish this device's key + re-distribute the Clicks I admin

    /// Repair the ACTIVE account whose `group_key_wrap` rows were orphaned by an earlier wrong-key
    /// publish (BUG 1). Two parts, both running as the live principal under its now-correct on-device
    /// key (the launch restore / a switch must have re-pointed the crypto core first):
    ///
    ///   1. **Republish this device's CURRENT identity pubkey** (`publish_identity_key`), so the
    ///      server pubkey once again matches the private key this device holds. From here on, any wrap
    ///      made to the account (e.g. a fresh admit) targets a key this device CAN unwrap.
    ///   2. **Self-re-distribute the group key for every Click the account ADMINS** that it can still
    ///      open — re-wrapping the CURRENT group key under its OWN (correct) pubkey. This reuses the
    ///      admit path (`distributeCurrentGroupKey(toNewMember: self)`); `distribute_group_key` upserts
    ///      per (version, account), so it just replaces the account's own stale self-wrap.
    ///
    /// **Honest limit (reported, not hidden).** Part 2 can only fix a Click whose current group key
    /// this device can STILL unwrap. If the account's own self-wrap was already orphaned (the common
    /// case after the bug) it holds NO openable key, so there is nothing to re-distribute and the Click
    /// is unrecoverable from this side — it must be re-created, or (for a Click the account does NOT
    /// admin) the ADMIN must re-admit the account so a fresh wrap lands under the now-correct pubkey.
    /// This method republishes the key (which makes a future re-admit work) and re-distributes whatever
    /// it can, then reports exactly what remains for a human / the admin to do via `lastError`.
    ///
    /// Fail-LOUD per CLAUDE.md: a republish failure aborts with `lastError`; a per-Click re-distribute
    /// failure is collected and reported, never silently swallowed.
    func repairActiveAccountKeys() async {
        lastError = nil
        guard let liveID = await Backend.auth.currentAccountID() else {
            lastError = "No live session to repair. Switch to the account first."
            return
        }
        // 1. Republish this device's current pubkey.
        let devicePubkey: Data
        do {
            devicePubkey = try Backend.crypto.bootstrap()   // idempotent; returns the current pubkey
            try await identityApi.publishIdentityKey(pubkeyBase64: devicePubkey.base64EncodedString())
        } catch {
            lastError = "Repair: could not republish this device's identity key — \(AuthDiagnostics.userFacingMessage(for: error, context: .signIn))"
            AuthDiagnostics.log.error("dev repair republish failed: \(error.localizedDescription, privacy: .private)")
            return
        }
        // 2. Re-distribute the current group key to self for every Click this account ADMINS and can
        //    still open. Collect the ones it can't (orphaned self-wrap) to report.
        var adminClicks: [MyClickRow] = []
        do {
            adminClicks = try await Backend.api.listMyClicks().filter { $0.isAdmin }
        } catch {
            lastError = "Repair: republished the key, but couldn't list your Clicks to re-distribute — \(AuthDiagnostics.userFacingMessage(for: error, context: .signIn)). Re-create the test data or ask an admin to re-send your key."
            return
        }
        var redistributed = 0
        var unrecoverable: [UUID] = []
        for click in adminClicks {
            do {
                // Re-wrap the CURRENT group key under self's (now-correct) pubkey. Works only if this
                // device can still unwrap the held key; otherwise this throws (no openable key) and the
                // Click is unrecoverable from this side.
                try await Backend.crypto.distributeCurrentGroupKey(toNewMember: liveID, inClick: click.clickID)
                redistributed += 1
            } catch {
                unrecoverable.append(click.clickID)
                AuthDiagnostics.log.error("dev repair re-distribute failed for a Click: \(error.localizedDescription, privacy: .private)")
            }
        }
        // Report the outcome honestly (founder voice; fail-loud on what remains).
        var line = "Republished this device's key. Re-distributed \(redistributed) Click(s) you admin."
        if !unrecoverable.isEmpty {
            line += " \(unrecoverable.count) Click(s) you admin could not be repaired from here (this "
                + "device no longer holds an openable key for them) — re-create them. For any Click you "
                + "do NOT admin, ask an admin to re-send your key now that it is republished."
        } else {
            line += " For any Click you do NOT admin, ask an admin to re-send your key now that it is republished."
        }
        lastError = line
    }

    // MARK: - Switching the live account

    /// Make a held account the live RPC principal, end to end:
    ///   1. load its stored tokens and hand them to `AuthService.setSession` (the SDK's one session
    ///      becomes this account; an expired access token is refreshed from the refresh token);
    ///   2. re-point `Backend.crypto` at this account's identity + vault Keychain tags IN PLACE, so
    ///      the SAME core that the provisioner / enrolment writer hold by reference now serves this
    ///      account's keys (the real cross-account key swap);
    ///   3. re-run `refreshAndProvision()` — idempotent per account — so the account row + first
    ///      Click are ensured under the now-current keys;
    ///   4. refresh the camera roster for the now-active recognition context;
    ///   5. re-capture the (possibly rotated) tokens from the live session and persist them, so the
    ///      held credentials never go stale;
    ///   6. mark this account active.
    ///
    /// **Fail loud.** Any thrown step aborts the switch with `lastError` set; nothing is swallowed.
    func switchTo(_ account: StoredAccount,
                  session: AuthSessionModel,
                  viewfinder: ViewfinderModel) async {
        lastError = nil
        guard let tokens = tokensByAccount[account.id] else {
            lastError = "No stored tokens for \(account.label). Re-add the account."
            return
        }
        do {
            // 1. Make the SDK's one session this account (refreshes if the access token expired).
            _ = try await Backend.auth.setSession(accessToken: tokens.accessToken,
                                                  refreshToken: tokens.refreshToken)
            // 2. Re-point the crypto core at THIS account's keys, in place (the real key swap). The
            //    returned pubkey is this device's CURRENT key for the account — the one step 3's
            //    provision republishes, so on a switch the server pubkey always ends up matching the
            //    loaded private key (the BUG-1 consistency invariant: mint once per tag, publish THAT).
            _ = try Backend.crypto.repoint(
                identityKeyStore: IdentityKeyStore(account: account.identityKeyTag),
                vaultKeyStore: VaultKeyStore(account: account.vaultKeyTag))
            // 2a. Re-point the shared LOCAL roster at this account's per-account file, so the People /
            //     Family list isolates per account (the local store, unlike the server roster, is not
            //     account-partitioned on its own). Same place / same legacy-vs-added rule as the keys.
            repointRoster(to: account, viewfinder: viewfinder)
            // 3 + 4. Ensure the account is provisioned under the now-current keys + refresh roster.
            //        `refreshAndProvision` republishes THIS device's (correct) pubkey for the account,
            //        which is a no-op when it already matches and self-heals the server row when it
            //        doesn't — so a switch can never leave the server pointed at a divergent key.
            try await session.refreshAndProvision()
            await viewfinder.refreshRoster()
            // 5. Re-capture the live (possibly rotated) tokens so the stored pair stays valid.
            if let live = await Backend.auth.currentSession() {
                tokensByAccount[account.id] = Tokens(accessToken: live.accessToken,
                                                     refreshToken: live.refreshToken)
            }
            // 6. This account is now the live principal.
            activeID = account.id
            persist()
        } catch {
            lastError = AuthDiagnostics.userFacingMessage(for: error, context: .signIn)
            AuthDiagnostics.log.error("dev account switch failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    // MARK: - Adding a new account

    /// Arm the add-account path: the NEXT sign-in callback is treated as a new switcher account
    /// (suffixed tags minted from its user id, crypto re-pointed to them before provisioning) rather
    /// than a normal first sign-in. The switcher view calls this, then kicks the existing sign-in /
    /// magic-link flow.
    ///
    /// **Dev-rig constraint (DEBUG-only tool, not a production path).** Additional accounts MUST be
    /// added and selected through this switcher ("Add account" / "Switch"). Signing in to a
    /// non-primary account through the ORDINARY (non-switcher) flow would bootstrap it under the BARE
    /// tags (`identity-key.v1` / `vault-key.v1`) and publish a different identity key for it, since
    /// the bare-tag path is reserved for the single legacy account. This is a limitation of the DEBUG
    /// multi-account rig only; production has exactly one account and never touches this surface.
    func beginAddAccount() {
        pendingAddAccount = true
        lastError = nil
    }

    /// Disarm the add-account path. Called when the add-account sign-in sheet is dismissed WITHOUT a
    /// successful add, so an abandoned add never leaves the one-shot flag armed (which would silently
    /// mis-route the NEXT ordinary sign-in into the add-account path: minting suffixed tags,
    /// re-pointing crypto, re-provisioning).
    ///
    /// Idempotent and safe to call when not armed: a SUCCESSFUL add has already consumed (cleared)
    /// the flag via `consumePendingAddAccount()`, so this is then a no-op.
    func cancelAddAccount() {
        pendingAddAccount = false
    }

    /// True iff an add-account is armed; reading it CONSUMES the flag (one-shot). The DEBUG
    /// `onOpenURL` / sign-in seam reads this once to decide whether the just-landed session is a new
    /// switcher account.
    func consumePendingAddAccount() -> Bool {
        defer { pendingAddAccount = false }
        return pendingAddAccount
    }

    /// Finish adding the just-signed-in session as a NEW switcher account. Called from the gated
    /// add-account callback AFTER `Backend.auth.handle(url:)` (or password sign-in) has landed a
    /// session for the new account and `consumePendingAddAccount()` returned true.
    ///
    /// It mints suffixed tags from the new user id, re-points the crypto core at them IN PLACE
    /// (so the new account's identity key is minted in its OWN Secure-Enclave slot, distinct from
    /// every other held account), provisions under those keys, refreshes the roster, stores the
    /// account + its tokens, and makes it active. Fail-loud into `lastError`.
    func finishAddingAccount(session: AuthSessionModel, viewfinder: ViewfinderModel) async {
        lastError = nil
        guard let newID = session.accountID else {
            lastError = "Add account: no session landed."
            return
        }
        // Guard: if this id is already the bare/legacy account, do NOT mint suffixed tags for it —
        // adopt it on the bare tags instead (it must never be re-keyed).
        if accounts.contains(where: { $0.id == newID && $0.identityKeyTag == Self.bareIdentityTag }) {
            await adoptCurrentIfNeeded(session: session)
            // This is the legacy / bare-tag account: re-point the local roster at the bare `roster.json`.
            if let legacy = accounts.first(where: { $0.id == newID }) {
                repointRoster(to: legacy, viewfinder: viewfinder)
            }
            activeID = newID
            persist()
            return
        }
        let identityTag = Self.identityTag(for: newID)
        let vaultTag = Self.vaultTag(for: newID)
        let email = (await Backend.auth.currentSession())?.user.email ?? newID.uuidString
        do {
            // Re-point to the NEW account's own (suffixed) tags before provisioning, so bootstrap
            // mints/loads the right key material for it.
            _ = try Backend.crypto.repoint(
                identityKeyStore: IdentityKeyStore(account: identityTag),
                vaultKeyStore: VaultKeyStore(account: vaultTag))
            // Re-point the shared LOCAL roster at this NEW account's own per-account file before
            // provisioning + refresh, so it starts from its own (empty) local roster rather than
            // inheriting the previously-active account's locally-enrolled people. Added accounts are
            // never the bare/legacy account, so this always resolves to the id-suffixed file.
            let newAccount = StoredAccount(id: newID, label: email,
                                           identityKeyTag: identityTag, vaultKeyTag: vaultTag)
            repointRoster(to: newAccount, viewfinder: viewfinder)
            try await session.refreshAndProvision()
            await viewfinder.refreshRoster()
            adopt(id: newID, label: email,
                  identityKeyTag: identityTag, vaultKeyTag: vaultTag,
                  captureTokensFrom: await Backend.auth.currentSession())
            activeID = newID
            persist()
        } catch {
            lastError = AuthDiagnostics.userFacingMessage(for: error, context: .provisioning)
            AuthDiagnostics.log.error("dev add-account failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    // MARK: - Removing an account

    /// Drop a held account: remove its row, clear its stored tokens, and — UNLESS it is the bare /
    /// legacy account — crypto-shred its per-account Enclave + vault keys. The bare tags are NEVER
    /// deleted (that is the production single account's key material).
    ///
    /// **Re-point off the deleted store when removing the ACTIVE account.** Shredding the active
    /// account's keys must not leave `Backend.crypto` still pointed at the now-deleted store: the next
    /// crypto op would `loadOrCreate` under the deleted tag and silently mint a FRESH key — a silent
    /// fallback, against house rules. So when the active account is removed we either:
    ///   * switch to another held account (reuse `switchTo`, so session + crypto stay consistent;
    ///     prefer the bare/legacy account if one remains); or
    ///   * if NO account remains, sign the live Supabase session out and re-point the crypto core
    ///     back to the DEFAULT bare-tag stores, so it is never left pointed at the deleted suffixed
    ///     store.
    ///
    /// **Fail loud.** Any thrown step sets `lastError`; nothing is swallowed (CLAUDE.md "no silent
    /// fallbacks").
    func removeAccount(_ account: StoredAccount,
                       session: AuthSessionModel,
                       viewfinder: ViewfinderModel) async {
        let wasActive = activeID == account.id

        accounts.removeAll { $0.id == account.id }
        tokensByAccount[account.id] = nil
        if activeID == account.id { activeID = nil }
        // Only shred SUFFIXED (additional-account) keys — never the bare/legacy tags.
        if account.identityKeyTag != Self.bareIdentityTag {
            IdentityKeyStore(account: account.identityKeyTag).deleteForTesting()
        }
        if account.vaultKeyTag != Self.bareVaultTag {
            VaultKeyStore(account: account.vaultKeyTag).deleteForTesting()
        }
        persist()

        // If the removed account was NOT the live principal, the crypto core is still pointed at
        // whichever account remains active — nothing to re-point.
        guard wasActive else { return }

        // The active account's keys were just shredded. Make sure the crypto core is no longer
        // pointed at the deleted store, so no later op can silently mint under the deleted tag.
        if let next = accounts.first(where: { $0.identityKeyTag == Self.bareIdentityTag })
            ?? accounts.first {
            // Another account remains: switch to it (prefer the bare/legacy account). `switchTo`
            // re-points crypto + restores that account's session, so everything stays consistent.
            await switchTo(next, session: session, viewfinder: viewfinder)
        } else {
            // No account remains. Sign the live session out and re-point the crypto core back to the
            // DEFAULT bare-tag stores so it is never left pointed at the deleted suffixed store.
            lastError = nil
            do {
                try await Backend.auth.signOut()
                _ = try Backend.crypto.repoint(identityKeyStore: IdentityKeyStore(),
                                               vaultKeyStore: VaultKeyStore())
            } catch {
                lastError = AuthDiagnostics.userFacingMessage(for: error, context: .signIn)
                AuthDiagnostics.log.error("dev remove-active-account cleanup failed: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    // MARK: - Persistence (one JSON blob in a dedicated Keychain item)

    private func load() {
        guard let data = keychain.read(),
              let decoded = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        accounts = decoded.accounts
        activeID = decoded.activeID
        tokensByAccount = Dictionary(uniqueKeysWithValues:
            decoded.tokensByAccount.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
    }

    private func persist() {
        let blob = Persisted(
            accounts: accounts,
            activeID: activeID,
            tokensByAccount: Dictionary(uniqueKeysWithValues:
                tokensByAccount.map { ($0.key.uuidString, $0.value) }))
        guard let data = try? JSONEncoder().encode(blob) else {
            lastError = "Failed to encode held accounts."
            return
        }
        keychain.write(data)
    }
}

/// The dedicated Keychain item the `DevAccountSwitcher` persists its (credential-bearing) JSON blob
/// into. Device-only, never synchronised to iCloud — these are live session tokens for a DEBUG rig,
/// not something to escrow. A thin generic-password wrapper; no cryptography of its own.
struct SwitcherKeychain {
    private let service = "camera.myclick.dev-account-switcher"
    private let account = "held-accounts.v1"

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read() -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    func write(_ data: Data) {
        // Idempotent write: delete any prior blob, then add. No exception-driven control flow.
        SecItemDelete(baseQuery() as CFDictionary)
        var attrs = baseQuery()
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attrs[kSecAttrSynchronizable as String] = false   // device-bound; never to iCloud
        attrs[kSecValueData as String] = data
        SecItemAdd(attrs as CFDictionary, nil)
    }
}
#endif
