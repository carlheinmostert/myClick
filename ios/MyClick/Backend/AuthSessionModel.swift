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

    /// The signed-in account's email address (the GoTrue identity), or `nil` when signed out
    /// or when the session carries no email. The account screen shows this as the human-readable
    /// identity instead of the raw account UUID. Kept in step with `accountID` by `refresh()`.
    @Published private(set) var email: String?

    /// The on-screen provisioning state for the signed-in account (Slice 0). Drives the
    /// "Account provisioned · identity key published" line in the signed-in section so the
    /// sign-in → RPC → Secure Enclave → RPC round-trip is visibly confirmed. Reset on
    /// sign-out so it can never bleed across accounts.
    @Published private(set) var provisioning: ProvisioningState = .idle

    /// The lifecycle of the account-provisioning + first-Click steps (Slice 0 + Slice 1),
    /// surfaced in the UI as a single progressing status row.
    enum ProvisioningState: Equatable {
        /// Not started (signed out, or a fresh sign-in not yet provisioned).
        case idle
        /// In flight: minting/loading keys and calling `create_account`.
        case provisioning
        /// Account row exists and the identity public key is published (Slice 0). Transient —
        /// the first-Click step (Slice 1) runs immediately after and advances this to
        /// `.clickReady`. Kept as its own case so a Slice-1 failure can still show the Slice-0
        /// success line truthfully.
        case provisioned
        /// First (family) Click exists with group-key v1 held by self (Slice 1) — the terminal
        /// success state. The visible "Your family Click is ready" line.
        case clickReady
        /// Failed loud — carries a short, public-facing message (mapped via `AuthDiagnostics`,
        /// not the raw error) that the UI shows; the full technical error is logged privately.
        case failed(String)
    }

    /// True iff a session exists. Derived from `accountID` so there is one source of
    /// truth for "signed in?" and the two can never disagree.
    var isSignedIn: Bool { accountID != nil }

    private let auth: AuthService
    private let provisioner: AccountProvisioner

    /// Build the model over the app's shared `AuthService` + `AccountProvisioner`. Defaults
    /// to the `Backend` singletons so call sites stay terse; explicit collaborators are
    /// injectable for tests.
    init(auth: AuthService = Backend.auth,
         provisioner: AccountProvisioner = Backend.provisioner) {
        self.auth = auth
        self.provisioner = provisioner
    }

    /// Re-read the current session from `AuthService` and publish it. Idempotent and
    /// safe to call repeatedly: on `.onAppear`, after `signIn`, after the magic-link
    /// callback, and after `signOut`. A no-op write when nothing changed.
    ///
    /// On a transition to signed-out it also clears the provisioning state so a prior
    /// account's success/failure line can't linger.
    func refresh() async {
        accountID = await auth.currentAccountID()
        email = await auth.currentSession()?.user.email
        if accountID == nil { provisioning = .idle }
    }

    /// Re-read the session and, if signed in, provision the backend account (Slice 0).
    ///
    /// Call this from every sign-in success seam — password sign-in, sign-up that returns a
    /// session, and the magic-link callback. It is idempotent and fail-loud:
    ///
    ///   * publishes the in-flight / success / failure state to ``provisioning`` for the UI;
    ///   * runs `AccountProvisioner.ensureProvisioned` (bootstrap keys → `create_account`),
    ///     which is itself idempotent — safe to call on every sign-in;
    ///   * on error, records `.failed(message)` — a short, public-facing message (the full
    ///     technical error is logged privately via `AuthDiagnostics`, never the raw text in the
    ///     UI) — and **rethrows** so the calling view's own status line shows it too. Nothing is
    ///     swallowed.
    ///
    /// - Throws: any error from key bootstrap or the `create_account` RPC.
    func refreshAndProvision() async throws {
        await refresh()
        guard let accountID else { return }

        // The auth ref the account row stores is the signed-in email.
        let authRef = (await auth.currentSession())?.user.email ?? ""

        provisioning = .provisioning
        do {
            _ = try await provisioner.ensureProvisioned(accountID: accountID, authRef: authRef)
            provisioning = .provisioned
            // Slice 1: give the account its first family Click + group-key v1 held by self.
            // Idempotent (skips if already stamped) and fail-loud — chained right after
            // provisioning so the identity key is bootstrapped and published first.
            //
            // Maintainer note: the idempotency here rides on a deliberately-simple v1 bridge —
            // the local home-Click stamp (see `HomeClickStore`). It stores only the Click id
            // with NO validation, so a corrupted or stale stamped id is NOT caught at this seam;
            // it would surface downstream instead (e.g. the viewfinder failing to load a group
            // key for a Click that no longer exists, or never did). The real fix is the
            // server-side list-my-clicks read RPC (backlog), which would let provisioning verify
            // the stamp against the source of truth instead of trusting it blind.
            _ = try await provisioner.ensureFirstClick(accountID: accountID)
            provisioning = .clickReady
        } catch {
            // Fail loud, but show a curated message — never the raw error, which can name RPCs,
            // internal field names, or SQL. `AuthDiagnostics` logs the full technical error
            // privately for diagnosis and returns the public-facing line.
            provisioning = .failed(AuthDiagnostics.userFacingMessage(for: error, context: .provisioning))
            throw error
        }
    }
}
