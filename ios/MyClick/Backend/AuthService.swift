import Foundation
import Supabase

/// The app's authentication surface: email magic-link sign-in, session inspection,
/// and sign-out.
///
/// Auth is **passwordless** (ADR-0017). The PRIMARY credential is a **passkey** (handled by
/// ``PasskeyService``); this type owns the **email magic-link** rail, which is the
/// **recovery and bootstrap** path. There are no passwords (removed entirely — not even a
/// hidden path) and no federated / social logins. The magic-link flow:
///
/// 1. `signIn(email:)` asks Supabase to email a one-time magic link / OTP.
/// 2. The user taps the link; the app's deep-link / universal-link handler hands the
///    URL to `handle(url:)`, which exchanges it for a session (a JWT whose `sub` is
///    the account's UUID).
/// 3. On *first* sign-in the `auth.users` row is minted by GoTrue. The app then calls
///    `ApiClient.createAccount(...)` — the explicit provisioning step — to mint the
///    `public.account` row (`account.id := auth.uid()`) and its free licence. There is
///    no auto-provision trigger; provisioning is a deliberate client action.
///
/// `auth.uid()` inside every RPC resolves to this signed-in account, so the typed
/// `ApiClient` calls automatically carry the principal — no account id is passed.
///
/// `setSession(accessToken:refreshToken:)` and the passkey sign-in's `verifyOTP` exchange (in
/// ``PasskeyService``) are how a server-minted session becomes the live session this surface
/// then reports.
final class AuthService {
    /// The deep-link the magic link returns to, reopening the app.
    ///
    /// Built from the app's OWN registered URL scheme (`Bundle.appURLScheme`), not a
    /// hardcoded `myclick`: the production build resolves to `myclick://login-callback`
    /// and the Debug/.dev build to `myclickdev://login-callback`. That way the magic
    /// link always comes back to the scheme the running flavour actually catches in
    /// `onOpenURL` — the .dev build's callback can't open the production app. Each
    /// flavour's scheme must be on its Supabase project's redirect-URL allow-list
    /// (`Authentication > URL Configuration > Redirect URLs`); production already lists
    /// `myclick://login-callback`, and the dev scheme `myclickdev://login-callback`
    /// must be added there too. `signIn` passes this by default. This is the single
    /// place the callback URL is spelled out in the app.
    static let callbackURL = URL(string: "\(Bundle.appURLScheme)://login-callback")!

    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    /// Request a magic link for `email`. Supabase emails a one-time link / OTP.
    ///
    /// `redirectTo` is the deep-link / universal-link the magic link should return to
    /// (so the tap reopens the app). Defaults to ``callbackURL`` (`myclick://login-callback`)
    /// — the registered URL scheme the app catches in `onOpenURL` and the redirect URL
    /// configured on the production Supabase dashboard. Pass an explicit value only to
    /// override (e.g. a test). The built-in (rate-limited) email sender works on staging
    /// with no SMTP/template configuration; production needs the dashboard config Carl
    /// owns (supabase/README.md).
    func signIn(email: String, redirectTo: URL? = callbackURL) async throws {
        try await client.auth.signInWithOTP(email: email, redirectTo: redirectTo)
    }

    /// Complete sign-in from the magic-link URL the OS handed back to the app.
    ///
    /// Call this from the app's `onOpenURL` / `application(_:open:options:)` handler.
    /// On success a `Session` exists and subsequent RPC calls are authenticated.
    @discardableResult
    func handle(url: URL) async throws -> Session {
        try await client.auth.session(from: url)
    }

    /// The session blob persisted on this device, if any — **may be expired**.
    ///
    /// Pure Keychain / local-storage read via `AuthClient.currentSession`. Never hits the
    /// network. Use this for cold-launch gate decisions ("is there a saved login?") and for
    /// publishing account id / email to the UI. Authenticated RPCs still go through the
    /// Supabase client, which refreshes an expired access token on demand.
    ///
    /// Returns `nil` rather than throwing when there is no stored session, so callers can
    /// branch on "signed in?" without exception-driven control flow.
    func currentSession() async -> Session? {
        client.auth.currentSession
    }

    /// A session guaranteed non-expired — refreshes over the network when the stored access
    /// token has lapsed. Prefer ``currentSession()`` for gate / identity reads; use this only
    /// when a caller specifically needs a live JWT outside the normal RPC path.
    func refreshedSession() async -> Session? {
        try? await client.auth.session
    }

    /// Make the client's ONE active session the one identified by these tokens, returning the
    /// (possibly refreshed) `Session`.
    ///
    /// The Supabase SDK only ever persists a SINGLE session (the `supabase.auth.token` Keychain
    /// item), so "this device holds N accounts" is a structure the app keeps OUTSIDE the SDK
    /// (the DEBUG `DevAccountSwitcher`); exactly one of those accounts is the live RPC principal
    /// at a time, and this is how the switcher makes a held account the live one. If the access
    /// token has expired, `setSession` refreshes it from the refresh token and returns the fresh
    /// pair — the caller MUST re-capture and persist the returned tokens so the held account's
    /// stored credentials don't go stale. Throws on an invalid / unusable token pair — fail loud,
    /// never a silent no-op.
    @discardableResult
    func setSession(accessToken: String, refreshToken: String) async throws -> Session {
        try await client.auth.setSession(accessToken: accessToken, refreshToken: refreshToken)
    }

    #if DEBUG
    /// Exchange a magic-link HASHED token for a real, refreshable Supabase session — the A-B rig's
    /// non-interactive sign-in (DEBUG-only; see `ABTestEntry`). The hashed token is minted
    /// out-of-band by the rig's service-role helper (`scripts/ab-rig/mint-session.mjs`,
    /// `auth.admin.generateLink({type:'magiclink'})`), so no email round-trip and no deep-link callback
    /// is needed. This is the SAME `verifyOTP(tokenHash:type:)` primitive the passkey path uses
    /// (`PasskeyService.signInWithPasskey` step 5) — it turns a server-minted token into a first-class
    /// GoTrue session the SDK persists + refreshes, after which `currentSession()` / every RPC is
    /// authenticated. `.email` is the pinned type. Fail-loud: an invalid/expired token throws.
    ///
    /// `verifyOTP(tokenHash:type:)` returns the SDK's `AuthResponse` (`.session(Session)` /
    /// `.user(User)`), not a bare `Session` — this unwraps `.session` and fails loud if GoTrue
    /// ever returned the `.user`-only shape for an `.email` verify (it shouldn't; that shape is
    /// for flows with no session to mint).
    ///
    /// DEBUG-only: the only call site (`ABTestEntry.signInIfPresent`) is itself DEBUG-only, so this
    /// never ships in the Release binary. `DEBUG` is defined in no shipping configuration — not in
    /// `Release`, and not in `ReleaseDev`, the beta_dev dev-TestFlight lane — so it is absent from
    /// both TestFlight lanes as well as the App Store build.
    ///
    /// The SECOND, independent reason this cannot touch production: `SupabaseConfig.swift:33`
    /// selects the deployment on `#if DEBUG || MYCLICK_STAGING`, so every Debug build points at the
    /// STAGING Supabase project. A session minted through this path is a staging session.
    ///
    /// There is NO simulator gate. This comment used to say "DEBUG + simulator only"; the runtime
    /// `DeviceEnvironment.isSimulator` condition was removed on 2026-07-27 (`9184de82`) so the rig
    /// could run on device. See ADR-0053 §4-§5.
    @discardableResult
    func signInWithTokenHash(_ tokenHash: String) async throws -> Session {
        let response = try await client.auth.verifyOTP(tokenHash: tokenHash, type: .email)
        guard let session = response.session else {
            throw AuthServiceError.tokenHashVerifiedWithoutSession
        }
        return session
    }
    #endif

    /// True if a valid session exists.
    func isSignedIn() async -> Bool {
        await currentSession() != nil
    }

    /// The signed-in account's UUID (the JWT `sub` / `auth.uid()`), or `nil`.
    ///
    /// This is the same id the RPCs resolve via `auth.uid()`; surfaced for the client's
    /// own bookkeeping (e.g. tagging local roster entries with their owning account).
    func currentAccountID() async -> UUID? {
        await currentSession()?.user.id
    }

    /// Sign out, clearing the local session. Subsequent RPC calls are unauthenticated
    /// and will fail their `auth.uid()` guard until the user signs in again.
    func signOut() async throws {
        try await client.auth.signOut()
    }
}

#if DEBUG
/// DEBUG-only: the sole throw site is `signInWithTokenHash`, itself DEBUG-only (the A-B rig's
/// non-interactive sign-in).
enum AuthServiceError: Error {
    /// `verifyOTP(tokenHash:type:.email)` returned the `.user`-only `AuthResponse` shape (no
    /// session minted). Not expected for an `.email` token-hash verify; surfaced instead of
    /// silently discarding the result.
    case tokenHashVerifiedWithoutSession
}
#endif
