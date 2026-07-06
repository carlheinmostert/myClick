import Foundation
import Supabase
import RecognitionKit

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

    /// The ROOT-LEVEL sign-in gate state (#14). Distinct from `provisioning`, which is the
    /// fine-grained Slice-0/Slice-1 readout the Settings screen shows. The gate is the coarse,
    /// app-wide "can the user touch the app yet?" verdict the app root branches on:
    ///
    ///   * `.restoring`  — a saved session is being restored on cold launch; show the calm
    ///     "Signing you in" progress (no button, read-only) over the live, fail-closed viewfinder.
    ///   * `.timedOut`   — the restore took too long (`restoreTimeout`); fail LOUD to a
    ///     "tap to retry" state rather than spin forever.
    ///   * `.signedOut`  — no saved session; show the active "Sign in" prompt.
    ///   * `.dismissed`  — provisioned/clickReady (or a mid-app sign-in from Settings); the gate
    ///     is gone and the main scene is live. Once dismissed it STAYS dismissed for the app's
    ///     lifetime, so a later sign-in from Settings never re-raises the app-level gate.
    ///
    /// `nil` until `beginLaunchGate()` runs, so the very first frame doesn't flash a gate before
    /// we know whether a saved session exists.
    @Published private(set) var gate: GateState?

    /// The coarse, app-root sign-in gate (#14). See `gate` for the meaning of each case.
    enum GateState: Equatable {
        /// A saved session is being restored on cold launch — read-only progress, no button.
        case restoring
        /// The restore exceeded `restoreTimeout` — fail loud to a tap-to-retry state.
        case timedOut
        /// No saved session — show the active "Sign in" prompt.
        case signedOut
        /// Provisioned (or signed in mid-app) — the gate is gone and stays gone.
        case dismissed
    }

    /// How long a cold-launch restore may run before the gate fails loud to `.timedOut`
    /// (#14 — never a perpetual spinner). 20s is generous for a cold launch + key bootstrap +
    /// the `create_account` round-trip on a slow network, while still bounded.
    private static let restoreTimeout: Duration = .seconds(20)

    /// True iff the app-level gate is currently up (restoring, timed out, or signed out). The app
    /// root reads this to decide whether to overlay the gate; `false` once dismissed.
    var isGateUp: Bool {
        guard let gate else { return false }
        return gate != .dismissed
    }

    /// The watchdog backing the `.restoring` → `.timedOut` flip, held so a successful provision
    /// (or a retry) can cancel the previous timer rather than letting a stale one fire. One-shot
    /// per restore attempt.
    private var restoreWatchdog: Task<Void, Never>?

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
    /// The idempotent enrolment writer the sign-in back-fill (item 7) reuses to opt locally-enrolled
    /// people into the family Click — the SAME writer the per-person enrolment dual-write uses, so the
    /// back-fill rides the proven write path rather than a parallel one. Already-present people return
    /// `newlyWritten == false` (a no-op), so the back-fill is safe to run on every sign-in.
    private let enrolmentWriter: EnrolmentWriting
    /// Reads the device's locally-enrolled people — the back-fill SOURCE. Returns `[]` when there are
    /// none (nothing to back-fill). Injectable so a test passes a deterministic roster.
    private let localRoster: @Sendable () -> [EnrolledPerson]
    /// The embedder model version stamped on a back-filled person's templates (matches the live writer).
    private let modelVersion: String
    /// Heal the LOCAL roster from the server on sign-in (Phase 1 RosterAuthority, #473) — the seam the app
    /// root wires to `RosterAuthority.rehydrateFromServerIfNeeded(accountID:)`. Fired ONCE on sign-in,
    /// account-scoped, right next to `backfillLocalRosterIntoFamilyClick` (after `.clickReady`). Defaults to
    /// a no-op so a test / preview without an authority is unaffected, and so this stays additive: it never
    /// throws into the provisioning flow and never blocks sign-in.
    private let rehydrateRoster: @MainActor (UUID) async -> Void

    /// Offline-mode entry seam (Feature K14). When a cold-launch restore has a SAVED session but the
    /// provision/restore fails (offline), we call this INSTEAD of trapping the user behind the blocking
    /// `.timedOut` gate. It engages offline mode (which dismisses the gate) so the camera runs on the
    /// last-known Click data cache. Returns `true` when offline mode was engaged — in which case this
    /// model dismisses its gate rather than raising the loud tap-to-retry card. Defaults to a no-op that
    /// returns `false`, so a test / preview without an offline coordinator keeps the original gate
    /// behaviour (this is purely additive). See docs/engineering/offline-mode-design.md.
    private let engageOfflineIfPossible: @MainActor () -> Bool

    /// Build the model over the app's shared `AuthService` + `AccountProvisioner` (+ the back-fill
    /// collaborators, item 7). Defaults to the `Backend` singletons so call sites stay terse; explicit
    /// collaborators are injectable for tests.
    init(auth: AuthService = Backend.auth,
         provisioner: AccountProvisioner = Backend.provisioner,
         enrolmentWriter: EnrolmentWriting = Backend.enrolmentWriter,
         localRoster: @escaping @Sendable () -> [EnrolledPerson] = { RosterStore.production().all() },
         modelVersion: String = Backend.embedderModelVersion,
         rehydrateRoster: @escaping @MainActor (UUID) async -> Void = { _ in },
         engageOfflineIfPossible: @escaping @MainActor () -> Bool = { false }) {
        self.auth = auth
        self.provisioner = provisioner
        self.enrolmentWriter = enrolmentWriter
        self.localRoster = localRoster
        self.modelVersion = modelVersion
        self.rehydrateRoster = rehydrateRoster
        self.engageOfflineIfPossible = engageOfflineIfPossible
    }

    /// Opt every locally-enrolled person not yet on the family Click into it (item 7) — the idempotent
    /// back-fill that replaces the old manual one-time import. Reuses the same `LocalRosterImporter` the
    /// removed button used (the writer is idempotent on `person.id`, so already-present people are no-ops),
    /// but runs it AUTOMATICALLY on sign-in once the home Click is ensured. FAIL-SOFT by construction: the
    /// importer never throws (it aggregates per-person failures into a summary), and nothing here surfaces
    /// or stamps anything — a failed person simply retries on the next sign-in. A no-op when the local
    /// roster is empty.
    private func backfillLocalRosterIntoFamilyClick(accountID: UUID) async {
        let people = localRoster()
        guard !people.isEmpty else { return }
        let importer = LocalRosterImporter(
            writer: enrolmentWriter,
            // Curated public-facing reason (never the raw error) — only used inside the aggregated summary,
            // which we don't surface here; the full technical error is logged privately by AuthDiagnostics.
            reason: { AuthDiagnostics.userFacingMessage(for: $0, context: .provisioning) })
        _ = await importer.run(people: people, accountID: accountID, modelVersion: modelVersion)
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

    // MARK: - Root sign-in gate (#14)

    /// Open the app-level sign-in gate on COLD LAUNCH, before the launch provision runs.
    ///
    /// This reads the LOCALLY-stored session (no network) to decide the gate's opening state:
    ///   * a saved session exists  → `.restoring` (calm progress, no button) + arm the timeout;
    ///   * no saved session        → `.signedOut` (active "Sign in" prompt).
    ///
    /// Idempotent and one-shot: if the gate has ALREADY been dismissed (e.g. a mid-app sign-in
    /// from Settings flipped it before this ran, or the app was already past the gate), it does
    /// nothing — the gate never re-raises over a running app. Call this from the app root's launch
    /// `.task` BEFORE `refreshAndProvision()`.
    func beginLaunchGate() async {
        // Already past the gate — never re-raise it (mid-app Settings sign-in path, #14).
        if gate == .dismissed { return }

        let hasSavedSession = await auth.currentSession() != nil
        if hasSavedSession {
            enterRestoring()
        } else {
            gate = .signedOut
        }
    }

    /// Enter (or re-enter, on retry) the `.restoring` progress state and arm the watchdog that
    /// fails loud to `.timedOut` if the restore doesn't complete within `restoreTimeout`. The
    /// previous watchdog (if any) is cancelled first so only one timer is ever live.
    private func enterRestoring() {
        restoreWatchdog?.cancel()
        gate = .restoring
        restoreWatchdog = Task { [weak self] in
            try? await Task.sleep(for: Self.restoreTimeout)
            guard !Task.isCancelled else { return }
            await self?.restoreTimedOut()
        }
    }

    /// The watchdog fired: the restore is still in flight after `restoreTimeout`. Fail LOUD to the
    /// tap-to-retry state — but only while we're still genuinely restoring (a race where provision
    /// just finished must not stomp the dismissed gate).
    private func restoreTimedOut() {
        guard gate == .restoring else { return }
        gate = .timedOut
        AuthDiagnostics.log.error("sign-in gate: restore timed out after \(Self.restoreTimeout.components.seconds, privacy: .public)s")
    }

    /// Dismiss the app-level gate for good and cancel any pending restore watchdog. Called when
    /// provisioning succeeds (launch restore or a mid-app sign-in). Idempotent.
    private func dismissGate() {
        restoreWatchdog?.cancel()
        restoreWatchdog = nil
        gate = .dismissed
    }

    /// Retry a timed-out (or failed) cold-launch restore (#14 — "tap to retry"). Re-enters the
    /// `.restoring` progress + re-arms the timeout, then re-runs the idempotent provision. A retry
    /// is itself idempotent: while `.restoring` the gate shows progress and no button, so a stray
    /// second tap can't start a parallel flow. Fail-soft: a thrown provision error is logged and
    /// the watchdog still governs the spinner, so it can never hang.
    func retryRestore() async {
        // Only meaningful from the loud failure state; ignore taps in any other gate state so a
        // double-fire (or a tap mid-restore) can't kick off a second flow.
        guard gate == .timedOut else { return }
        enterRestoring()
        do {
            try await refreshAndProvision()
        } catch {
            // A thrown provision error is already published to `provisioning` and logged privately
            // by `refreshAndProvision`, whose catch also flips the still-`.restoring` gate straight
            // back to `.timedOut` — so a failing retry surfaces the tap-to-retry state again at
            // once rather than spinning out the watchdog. This log is just the gate-context trace.
            AuthDiagnostics.log.error("sign-in gate: retry provision failed: \(error.localizedDescription, privacy: .private)")
        }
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
        guard let accountID else {
            // KNOWN-UNUSABLE RESTORE — fail FAST, don't spin out the 20s watchdog (review). `beginLaunchGate`
            // raised `.restoring` because a session blob existed on disk, but the refresh just resolved NO
            // account from it (an expired / corrupt token that can't refresh into an account). Waiting the full
            // `restoreTimeout` before the watchdog flips the gate makes a launch with a dead session sit on a
            // calm spinner for 20s for nothing. We already KNOW it's unusable, so flip the gate to its loud
            // tap-to-retry state immediately and cancel the watchdog. Only while still `.restoring` — a mid-app
            // Settings sign-out path (already `.dismissed`) must not re-raise the gate.
            if gate == .restoring {
                restoreWatchdog?.cancel()
                restoreWatchdog = nil
                // Offline Mode (K14): a saved session blob existed (that's why we were restoring) but it
                // couldn't resolve a live account — the classic "logged in on the phone but the server
                // won't sign me in" case. Prefer offline mode (run on the last-known Click data cache)
                // over the blocking tap-to-retry card, when a fallback cache exists. Only fall through to
                // the loud `.timedOut` gate if there is genuinely nothing cached to run on.
                if engageOfflineIfPossible() {
                    gate = .dismissed
                    AuthDiagnostics.log.error("sign-in gate: saved session resolved no account — engaging offline mode on last-known Click data")
                } else {
                    gate = .timedOut
                    AuthDiagnostics.log.error("sign-in gate: saved session resolved no account and no offline cache — failing to tap-to-retry")
                }
            }
            return
        }

        // The auth ref the account row stores is the signed-in email.
        let authRef = (await auth.currentSession())?.user.email ?? ""

        provisioning = .provisioning
        do {
            _ = try await provisioner.ensureProvisioned(accountID: accountID, authRef: authRef)
            // Issue #609: seed a stored display name from the email local-part when unset, so member-name
            // reconcile has a real name to fan out (the inline "You" default was never persisted).
            await ProfileNameModel.ensureDefaultDisplayName(accountID: accountID, email: authRef)
            provisioning = .provisioned
            // Root sign-in gate (#14): the account row exists and the identity key is published —
            // enough to let the user into the app. Dismiss the app-level gate HERE (not at
            // `.clickReady`) so a slow or failing first-Click step (Slice 1) can't keep the gate up;
            // the calmer Slice-1 readout still shows in Settings. Dismiss is idempotent and one-shot,
            // and `dismissGate()` cancels the restore watchdog. This is also the seam that handles a
            // mid-app sign-in from Settings: if the gate was never raised (already `.dismissed`),
            // this is a harmless no-op, so a Settings sign-in never flashes the app-level gate.
            dismissGate()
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

            // Issue #609: fan the stored display name into every active Click (idempotent, fail-soft).
            await ProfileNameModel.reconcileMemberName(accountID: accountID)

            // Item 7: idempotent local-roster back-fill. Enrolment already auto-opts each person into the
            // family Click as it is enrolled, so the only gap is people enrolled while SIGNED OUT (no
            // account to opt under at the time). Now that the home (family) Click is ensured, opt any
            // locally-enrolled person not yet on the family Click into it — replacing the old manual
            // one-time "Add to my Click" import button. FAIL-SOFT: this runs AFTER the terminal
            // `.clickReady` and never throws into the provisioning flow, so a back-fill blip can't block
            // sign-in; the idempotent writer makes a retry cheap on the next sign-in. The local roster is
            // NOT retired — it stays the source the camera-side recognition reads names from.
            await backfillLocalRosterIntoFamilyClick(accountID: accountID)

            // Phase 1 RosterAuthority (#473): heal the LOCAL roster FROM the server on sign-in and persist
            // what we could genuinely rebuild — so a reinstall (or a first sign-in on a new device) no
            // longer leaves the Clicks opt-in picker empty. Fired ONCE here, account-scoped, right beside
            // the back-fill above (the back-fill pushes local → server; this pulls server → local). The
            // authority's method is idempotent + fail-soft (a blip keeps the current list, logs loudly,
            // never blanks or crashes) and the default seam is a no-op, so this is purely additive.
            await rehydrateRoster(accountID)
        } catch {
            // Fail loud, but show a curated message — never the raw error, which can name RPCs,
            // internal field names, or SQL. `AuthDiagnostics` logs the full technical error
            // privately for diagnosis and returns the public-facing line.
            provisioning = .failed(AuthDiagnostics.userFacingMessage(for: error, context: .provisioning))
            // Root sign-in gate (#14): if a cold-launch RESTORE fails (e.g. offline at launch),
            // surface the loud tap-to-retry state IMMEDIATELY rather than spinning out the full
            // 20s watchdog. Only while still `.restoring` — a failure on a mid-app sign-in (gate
            // already dismissed) or after the gate has moved on must not re-raise it.
            if gate == .restoring {
                restoreWatchdog?.cancel()
                restoreWatchdog = nil
                // Offline Mode (K14): a cold-launch RESTORE failed (e.g. offline at launch) but we hold a
                // saved session. Rather than trap the user behind the blocking tap-to-retry card, engage
                // offline mode so the camera runs on last-known Click data; publish/stream stay blocked and
                // fail loud. Fall through to `.timedOut` only when there is no offline cache to fall back on.
                if engageOfflineIfPossible() {
                    gate = .dismissed
                } else {
                    gate = .timedOut
                }
            }
            throw error
        }
    }
}
