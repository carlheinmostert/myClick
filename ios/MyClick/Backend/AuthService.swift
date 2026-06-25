import Foundation
import Supabase

/// The app's authentication surface: email magic-link sign-in, session inspection,
/// and sign-out.
///
/// v1 auth is **email magic link only** (data-model.md §8.4, supabase/README.md).
/// There are no federated logins. The flow:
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
/// ## Password is the reliable primary path
///
/// Magic link works end-to-end, but it depends on Supabase's built-in email sender,
/// which is rate-limited and unreliable. Email + password (``signInPassword(email:password:)``,
/// ``signUpPassword(email:password:)``, ``setPassword(_:)``) is the dependable path that
/// needs no email round-trip to sign in. The two coexist: magic link stays a secondary
/// option, password is primary.
final class AuthService {
    /// The outcome of ``signUpPassword(email:password:)``.
    ///
    /// `signUp` behaves differently depending on the production dashboard's "Confirm email"
    /// setting, and we surface that honestly rather than pretending sign-up always logs the
    /// user in:
    ///
    /// - ``signedIn``: a `Session` came back — the account is provisioned and signed in
    ///   right now ("Confirm email" is disabled on the dashboard).
    /// - ``confirmationEmailSent``: no session yet — Supabase emailed a confirmation link the
    ///   user must tap before they can sign in ("Confirm email" is enabled).
    enum SignUpOutcome: Equatable {
        /// A session exists immediately; the user is signed in.
        case signedIn
        /// No session yet; a confirmation email was sent and must be acted on first.
        case confirmationEmailSent
    }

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

    /// Sign in an existing account with email + password — the reliable primary path.
    ///
    /// Unlike ``signIn(email:)`` (magic link), this needs no email round-trip: on success a
    /// `Session` exists immediately and subsequent RPC calls are authenticated. Wrong
    /// password / unknown account / unconfirmed email surface as a thrown error — fail-loud,
    /// no silent fallback. The UI maps it to a short public message via `AuthDiagnostics` and
    /// logs the full technical error privately (it never shows the raw `localizedDescription`).
    func signInPassword(email: String, password: String) async throws {
        try await client.auth.signIn(email: email, password: password)
    }

    /// Create a new account with email + password.
    ///
    /// The outcome depends on the production Supabase dashboard's **"Confirm email"** setting
    /// (`Authentication > Providers > Email`):
    ///
    /// - **Disabled** → Supabase returns a `Session` immediately and the user is signed in.
    ///   This method reports ``SignUpOutcome/signedIn``.
    /// - **Enabled** → no session yet; Supabase emails a confirmation link the user must tap
    ///   before they can sign in. This method reports ``SignUpOutcome/confirmationEmailSent``
    ///   so the UI can say "check your email to confirm" rather than falsely claiming the user
    ///   is signed in.
    ///
    /// We branch on the presence of a session in the `AuthResponse` (not on a thrown error):
    /// the confirmation-email case is an expected outcome, not a failure, so it is not
    /// exception-driven. Only genuine errors throw; the UI surfaces a short public message via
    /// `AuthDiagnostics` (the full technical error is logged privately, never shown as-is).
    @discardableResult
    func signUpPassword(email: String, password: String) async throws -> SignUpOutcome {
        let response = try await client.auth.signUp(email: email, password: password)
        return response.session != nil ? .signedIn : .confirmationEmailSent
    }

    /// Set or change the password of the **already-signed-in** user. No email involved.
    ///
    /// This is the path a magic-link user takes to gain a password: sign in via the link,
    /// then call this to set a password they can use next time with ``signInPassword(email:password:)``.
    /// Requires a live session (it updates `auth.uid()`'s own user record); throws if there is
    /// no session or the update is rejected.
    func setPassword(_ password: String) async throws {
        try await client.auth.update(user: UserAttributes(password: password))
    }

    /// Complete sign-in from the magic-link URL the OS handed back to the app.
    ///
    /// Call this from the app's `onOpenURL` / `application(_:open:options:)` handler.
    /// On success a `Session` exists and subsequent RPC calls are authenticated.
    @discardableResult
    func handle(url: URL) async throws -> Session {
        try await client.auth.session(from: url)
    }

    /// The current session, if the user is signed in; `nil` otherwise.
    ///
    /// Reads the locally-stored (and auto-refreshed) session without a network round
    /// trip. Returns `nil` rather than throwing when there is no session, so callers
    /// can branch on "signed in?" without exception-driven control flow.
    func currentSession() async -> Session? {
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
