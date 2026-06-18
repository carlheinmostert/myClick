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
final class AuthService {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    /// Request a magic link for `email`. Supabase emails a one-time link / OTP.
    ///
    /// `redirectTo` is the deep-link / universal-link the magic link should return to
    /// (so the tap reopens the app). On staging the built-in (rate-limited) email
    /// sender works with no SMTP/redirect/template configuration; production needs the
    /// dashboard config Carl owns (supabase/README.md). Defaults to `nil` — Supabase's
    /// configured Site URL is then used.
    func signIn(email: String, redirectTo: URL? = nil) async throws {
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

    /// The current session, if the user is signed in; `nil` otherwise.
    ///
    /// Reads the locally-stored (and auto-refreshed) session without a network round
    /// trip. Returns `nil` rather than throwing when there is no session, so callers
    /// can branch on "signed in?" without exception-driven control flow.
    func currentSession() async -> Session? {
        try? await client.auth.session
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
