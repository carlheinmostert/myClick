import Foundation
import Supabase

/// The view-facing mirror of the auth session — a small `@MainActor` observable the
/// sign-in UI binds to, and the one thing the app's `onOpenURL` magic-link handler
/// pokes after a successful callback so the open Account view flips to signed-in.
///
/// `AuthService` is the source of truth (it wraps the Supabase client's stored,
/// auto-refreshed session). This model holds nothing the client doesn't; it only
/// *publishes* the current signed-in account id so SwiftUI can react. It refreshes
/// from `AuthService` on `.onAppear` and after the magic-link round-trip:
///
/// 1. The user requests a link with `signIn(email:)`.
/// 2. They tap it; the OS reopens the app on `myclick://login-callback`.
/// 3. `MyClickApp.onOpenURL` calls `Backend.auth.handle(url:)`, then — on success —
///    `Backend.session.refresh()`. That `@Published` write (on the main actor) is
///    what drives the open Account view from "signed out" to showing the account id.
///
/// Reads are exception-free (`AuthService.currentAccountID()` returns `nil` rather
/// than throwing when there's no session), so this model never deals in thrown
/// control flow — it just maps "is there an account id?" onto `accountID`.
@MainActor
final class AuthSessionModel: ObservableObject {
    /// The signed-in account's UUID (the JWT `sub` / `auth.uid()`), or `nil` when
    /// signed out. The single piece of session state the UI binds to.
    @Published private(set) var accountID: UUID?

    /// True iff a session exists. Derived from `accountID` so there is one source of
    /// truth for "signed in?" and the two can never disagree.
    var isSignedIn: Bool { accountID != nil }

    private let auth: AuthService

    /// Build the model over the app's shared `AuthService`. Defaults to
    /// `Backend.auth` so call sites stay terse; an explicit service is injectable
    /// for tests.
    init(auth: AuthService = Backend.auth) {
        self.auth = auth
    }

    /// Re-read the current session from `AuthService` and publish it. Idempotent and
    /// safe to call repeatedly: on `.onAppear`, after `signIn`, after the magic-link
    /// callback, and after `signOut`. A no-op write when nothing changed.
    func refresh() async {
        accountID = await auth.currentAccountID()
    }
}
