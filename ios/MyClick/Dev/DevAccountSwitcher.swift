// MyClick/Dev/DevAccountSwitcher.swift
#if MYCLICK_DEVELOPER
import Foundation
import Security
import Supabase

/// A DEBUG / internal-build store that lets ONE physical iPhone hold several signed-in accounts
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
/// **The whole type is gated behind `MYCLICK_DEVELOPER`** (ADR-0004): it is compiled out of the
/// public App Store build, exactly like the Settings -> Developer section. A non-developer build has
/// no multi-account surface and behaves as today.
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

    init(keychain: SwitcherKeychain = SwitcherKeychain()) {
        self.keychain = keychain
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
        viewfinder.store.usePerAccountFile(named: Self.rosterFileName(for: account))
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
            // 2. Re-point the crypto core at THIS account's keys, in place (the real key swap).
            _ = try Backend.crypto.repoint(
                identityKeyStore: IdentityKeyStore(account: account.identityKeyTag),
                vaultKeyStore: VaultKeyStore(account: account.vaultKeyTag))
            // 2a. Re-point the shared LOCAL roster at this account's per-account file, so the People /
            //     Family list isolates per account (the local store, unlike the server roster, is not
            //     account-partitioned on its own). Same place / same legacy-vs-added rule as the keys.
            repointRoster(to: account, viewfinder: viewfinder)
            // 3 + 4. Ensure the account is provisioned under the now-current keys + refresh roster.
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
