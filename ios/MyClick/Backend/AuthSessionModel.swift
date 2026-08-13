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

    /// True when the server's single identity-key slot holds ANOTHER device's key — this device is
    /// a secondary (ADR-0048 Stage 0, #880). Reset on sign-out so it cannot bleed across accounts.
    ///
    /// Published because it changes what the user must be TOLD. Every Click looks orphaned on a
    /// secondary device, which otherwise trips the ADR-0019 Option D banner — and that banner's
    /// advice ("ask an admin of that Click to re-send your key") is the SEQUENTIAL remedy.
    /// Following it on a second device accomplishes nothing: the admin re-wraps to the ACCOUNT's
    /// registered identity key, which is the other device's, so this one still cannot open it.
    /// Sending a user round that loop is worse than saying nothing, so the copy has to branch on
    /// this. See `ViewfinderModel.secondaryDeviceBanner`.
    ///
    /// A separate flag rather than a new `ProvisioningState` case, deliberately: this is orthogonal
    /// to whether provisioning succeeded (it did), and adding a case would force every exhaustive
    /// switch over that enum to handle a state that is not about progress.
    @Published private(set) var isSecondaryDevice = false

    /// The outcome of the local-roster → family-Click reconciliation (item 7), published so the
    /// account screen can show it. This used to be discarded outright (`_ = await importer.run(...)`),
    /// which is why the founder's family never reaching the cloud was invisible for so long: a roster
    /// that failed to migrate looked exactly like one that had nothing to migrate. Reset on sign-out so
    /// a prior account's line can't linger.
    @Published private(set) var rosterBackfill: RosterCloudBackfill.State = .idle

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
    ///     is gone and the main scene is live. Dismissal is one-way for every SIGN-IN seam — a
    ///     later sign-in from Settings never re-raises the app-level gate — but it is NOT
    ///     permanent for the app's lifetime: **sign-out re-arms it** via `raiseGate()`. That is
    ///     the whole point of the gate (the login-gate design): there is no signed-out state
    ///     behind it to be stranded in. `beginLaunchGate()` keeps its `.dismissed` early return,
    ///     so the one-way property still holds for the launch path it guards.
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
    /// Pushes locally-enrolled people UP into the family Click (item 7) — the idempotent
    /// reconciliation that migrates anyone enrolled before cloud storage of Clicks shipped, or while
    /// signed out. Owns its own roster source, writer, guard, and loud surfacing; see
    /// `RosterCloudBackfill`.
    ///
    /// `nil` means NOT WIRED, and that is a defect, not a mode. It exists only so the DEBUG rigs
    /// (which build a bare `AuthSessionModel()`, never sign in, and never reach the back-fill step)
    /// don't each have to hand in a store. A real provision that reaches the back-fill step with this
    /// nil publishes `.notWired` and logs at `.fault` — loud, because the previous shape of this seam
    /// (a `localRoster` closure defaulting to a FRESH `RosterStore.production()`) is exactly how the
    /// founder's family silently never reached the cloud: the default read a different store from the
    /// one the app enrols into, found it empty, and no-op'd in silence. There is deliberately no
    /// default that can invent a roster.
    private let backfill: RosterCloudBackfill?
    /// Heal the LOCAL roster from the server on sign-in (Phase 1 RosterAuthority, #473) — the seam the app
    /// root wires to `RosterAuthority.rehydrateFromServerIfNeeded(accountID:)`. Fired ONCE on sign-in,
    /// account-scoped, right next to the `backfill` above (after `.clickReady`) — that one pushes local →
    /// server, this one pulls server → local, and the app root points both at the same one store. Defaults
    /// to a no-op so a test / preview without an authority is unaffected, and so this stays additive: it
    /// never throws into the provisioning flow and never blocks sign-in.
    private let rehydrateRoster: @MainActor (UUID) async -> Void

    /// Offline-mode entry seam (Feature K14). When a cold-launch restore has a SAVED session but the
    /// provision/restore fails (offline), we call this INSTEAD of trapping the user behind the blocking
    /// `.timedOut` gate. It engages offline mode (which dismisses the gate) so the camera runs on the
    /// last-known Click data cache. Returns `true` when offline mode was engaged — in which case this
    /// model dismisses its gate rather than raising the loud tap-to-retry card. Defaults to a no-op that
    /// returns `false`, so a test / preview without an offline coordinator keeps the original gate
    /// behaviour (this is purely additive). See docs/engineering/offline-mode-design.md.
    private let engageOfflineIfPossible: @MainActor () -> Bool

    /// True when the device already holds a usable recognition cache (non-empty local roster).
    /// Drives the cold-launch restore fast path: dismiss the "Signing you in" gate as soon as
    /// local keys are bootstrapped, then finish `create_account` / recovery without blocking the
    /// camera. Read-only — unlike `engageOfflineIfPossible` it does NOT flip connectivity state.
    /// Defaults to `false` so tests / previews keep waiting for full provision.
    private let hasLocalCaptureCache: @MainActor () -> Bool

    /// Offline-mode EXIT seam — the symmetric counterpart to `engageOfflineIfPossible`, called by
    /// `raiseGate()` on sign-out.
    ///
    /// WHY SIGN-OUT MUST DISENGAGE. Offline mode means "we hold a saved session but the server is
    /// unreachable, so run the camera on the last-known Click data". Sign-out destroys the first half
    /// of that premise: there is no session, the gate is up, and `setSuspendedByAuthGate` has stopped
    /// the camera — so there is nothing for offline mode to be running on. Leaving it engaged strands
    /// the app in a contradictory state: the offline indicator on the My Clicks button and the
    /// publish/stream `OfflineActionGate` stay armed behind a gate that has no user, and a "Try to
    /// reconnect" tap runs `performReconnect` against a nil account.
    ///
    /// It also matters for the gate itself. `refreshAndProvision()` treats offline mode as a REASON TO
    /// DISMISS (it sets `.dismissed` rather than raising the loud tap-to-retry card when a cache
    /// exists), so an offline mode left engaged across a sign-out is a standing instruction to
    /// un-raise the gate we just raised, the moment anything re-enters that path.
    ///
    /// Defaults to a no-op so a test / preview / DEBUG rig without a connectivity model is unaffected —
    /// exactly as `engageOfflineIfPossible` does. See docs/engineering/offline-mode-design.md.
    private let disengageOffline: @MainActor () -> Void

    /// Build the model over the app's shared `AuthService` + `AccountProvisioner` (+ the roster back-fill,
    /// item 7). Defaults to the `Backend` singletons so call sites stay terse; explicit collaborators are
    /// injectable for tests. `backfill` has NO production default on purpose — see its property doc.
    init(auth: AuthService = Backend.auth,
         provisioner: AccountProvisioner = Backend.provisioner,
         backfill: RosterCloudBackfill? = nil,
         rehydrateRoster: @escaping @MainActor (UUID) async -> Void = { _ in },
         engageOfflineIfPossible: @escaping @MainActor () -> Bool = { false },
         hasLocalCaptureCache: @escaping @MainActor () -> Bool = { false },
         disengageOffline: @escaping @MainActor () -> Void = {}) {
        self.auth = auth
        self.provisioner = provisioner
        self.backfill = backfill
        self.rehydrateRoster = rehydrateRoster
        self.engageOfflineIfPossible = engageOfflineIfPossible
        self.hasLocalCaptureCache = hasLocalCaptureCache
        self.disengageOffline = disengageOffline
    }

    /// Run the local-roster → family-Click reconciliation and PUBLISH its outcome (item 7).
    ///
    /// Idempotent and cheap to repeat: `RosterCloudBackfill` short-circuits when the same account's
    /// same set of people already landed, so this is safe on every "signed in and online" seam. Never
    /// throws — a back-fill blip must not block sign-in — but nothing is swallowed either: the outcome
    /// lands in `rosterBackfill` for the UI and is logged loudly by the back-fill itself.
    private func reconcileRoster(accountID: UUID, trigger: RosterCloudBackfill.Trigger) async {
        guard let backfill else {
            // A WIRING DEFECT, surfaced rather than silently skipped — the entire point of this fix.
            // A real provision reached the back-fill step with no shared roster store injected, so
            // nobody's local roster can ever migrate. See the `backfill` property doc.
            rosterBackfill = .notWired
            AuthDiagnostics.log.fault("roster back-fill: no RosterCloudBackfill wired into AuthSessionModel — locally-enrolled people can never reach the cloud on this build")
            return
        }
        rosterBackfill = await backfill.run(accountID: accountID, trigger: trigger)
    }

    /// Re-run the roster reconciliation on a "we are signed in and online" seam — app foreground, or a
    /// reconnect that came back fresh (item 3).
    ///
    /// The reconciliation used to fire ONLY inside the sign-in provision, so a roster that had not
    /// migrated (because the source was wrong, or because the write failed) stayed un-migrated until
    /// the user happened to sign in again. Cloud storage of Clicks is RECENT: anyone enrolled before it
    /// shipped exists only in the local store, and this is the seam that heals them without asking the
    /// user to do anything. A no-op when signed out, and free when nothing has changed (the back-fill's
    /// own settle-stamp short-circuits it without touching the network).
    func reconcileRosterIfNeeded() async {
        guard let accountID else { return }
        await reconcileRoster(accountID: accountID, trigger: .reconcile)
    }

    /// ADR-0048 §10 — tell the server this device still holds the account's registered identity key.
    ///
    /// The clock that a reclaim has to out-wait. `reclaim_identity_key` can only take the single
    /// identity-key slot once the registered key has been silent for the dormancy window, so a device
    /// that is genuinely in use must keep saying so — otherwise the gate protecting it decays into a
    /// gate that eventually opens on its own.
    ///
    /// Deliberately does nothing on a SECONDARY device: the server stamps only for a byte-equal key, so
    /// the call would be a no-op anyway, but skipping it locally keeps the intent legible — a device
    /// that lost the slot must never be the one holding its window open.
    ///
    /// Best-effort and silent about ordinary failure. A liveness stamp is not load-bearing for anything
    /// the user is doing right now, and a missed one costs nothing while the window is measured in weeks.
    func stampIdentityKeyLiveness() async {
        guard accountID != nil, !isSecondaryDevice else { return }
        guard let pubkey = try? Backend.crypto.bootstrap() else { return }
        _ = try? await Backend.api.assertIdentityKey(pubkeyBase64: pubkey.base64EncodedString())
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
        if accountID == nil {
            provisioning = .idle
            // Drop the back-fill's settle-stamp too, so the NEXT account genuinely re-reads the roster
            // rather than inheriting a previous account's "already migrated" verdict.
            rosterBackfill = .idle
            backfill?.reset()
            // ADR-0048 Stage 0: the secondary verdict belongs to the account that was signed in, not
            // to this device. Leaving it set would tell the NEXT account it was secondary before its
            // own provisioning had run.
            isSecondaryDevice = false
        }
    }

    // MARK: - Root sign-in gate (#14)

    /// Open the app-level sign-in gate on COLD LAUNCH, before the launch provision runs.
    ///
    /// This reads the LOCALLY-stored session blob (`AuthService.currentSession` — Keychain only,
    /// no JWT refresh) to decide the gate's opening state:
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

    /// RE-ARM the app-level gate on SIGN-OUT — the counterpart to `dismissGate()`.
    ///
    /// Before this existed the gate was one-way in the strict sense: `dismissGate()` was the only
    /// writer of `.dismissed` and nothing ever wrote back. Sign-out called `signOut()` then
    /// `refresh()`, and `refresh()` publishes `accountID` / `provisioning` / `rosterBackfill` but has
    /// never touched `gate` — so a signed-out user stayed pushed inside the Settings navigation stack,
    /// standing on `SignInView` with the nav title still reading "Account". That husk is the bug the
    /// login-gate design deletes rather than patches: sign out and you are back at the gate, because
    /// the gate is what the app IS until you are through it.
    ///
    /// Deliberately SELF-SUFFICIENT rather than assuming a call order. The production caller runs
    /// `signOut()` → `refresh()` → `raiseGate()`, and that `refresh()` already clears the per-account
    /// state on its `accountID == nil` branch — but this method resets it again anyway so that raising
    /// the gate is correct from ANY caller, in any order, without a comment telling the next person
    /// which call has to come first. Cheap (they are plain `@Published` writes that no-op when already
    /// equal) and it removes an ordering trap.
    ///
    /// Three things it must do beyond flipping the state, each one a way the gate would otherwise come
    /// straight back down or come up dirty:
    ///
    ///   1. **Cancel the restore watchdog.** A watchdog armed by a previous `.restoring` would still be
    ///      asleep; `restoreTimedOut()` guards on `gate == .restoring` so it could not corrupt this
    ///      state today, but leaving a live timer behind a freshly-raised gate is a trap for whoever
    ///      next widens that guard.
    ///   2. **Reset the per-account published state**, so the next account never inherits the previous
    ///      one's provisioning line, back-fill verdict, or ADR-0048 secondary-device verdict.
    ///   3. **Disengage offline mode** — see `disengageOffline` for why an offline mode surviving a
    ///      sign-out is a standing instruction to undo this gate.
    ///
    /// It is also where a held Click invite is dropped (`PendingInviteStore.clear()`). Hooked HERE
    /// rather than at the sign-out button because this is the one funnel every "the user is now out"
    /// path has to pass through, so the invariant is structural instead of depending on whoever adds
    /// the next sign-out call site remembering to clear it. See `PendingInviteStore.clear()` for why
    /// leaving it behind is a cross-account leak rather than untidiness.
    ///
    /// Idempotent: raising an already-raised gate re-lands the same `.signedOut` state.
    func raiseGate() {
        restoreWatchdog?.cancel()
        restoreWatchdog = nil

        // A pending invite is a per-ACCOUNT bearer capability, not per-device state. It must not
        // outlive the session that captured it. A20: Organisation invitations too.
        PendingInviteStore.clear()
        PendingOrganisationInviteStore.clear()

        // Before the flip, not after: offline mode is the one piece of state here that can UNDO the
        // gate, so dropping it first means there is no window in which the gate is up while offline
        // mode still stands as an instruction to dismiss it.
        disengageOffline()

        provisioning = .idle
        rosterBackfill = .idle
        backfill?.reset()
        isSecondaryDevice = false

        gate = .signedOut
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
        // Cold-restore fast path: when a prior session left a recognition cache on disk, open the
        // camera as soon as local identity keys are loaded — don't hold the "Signing you in" gate
        // across `create_account` + durability recovery (Simulator → remote Supabase often multi-second).
        // First-ever sign-in / empty cache still waits for full provision below.
        var openedFromLocalCache = false
        if gate == .restoring && hasLocalCaptureCache() {
            do {
                try await provisioner.ensureBootstrapped()
                dismissGate()
                openedFromLocalCache = true
                AuthDiagnostics.log.info("sign-in gate: dismissed from local cache; finishing provision in background of launch task")
            } catch {
                // Bootstrap failed — keep the gate up and fall through to the normal provision path,
                // which will surface the same failure loud.
                AuthDiagnostics.log.error("sign-in gate: local bootstrap before early dismiss failed: \(error.localizedDescription, privacy: .private)")
            }
        }
        do {
            let outcome = try await provisioner.ensureProvisioned(accountID: accountID, authRef: authRef)
            // ADR-0048 Stage 0 (#880). Not an error — sign-in succeeded; the device simply is not the
            // one holding the account's identity-key slot, so it deliberately skipped the recovery
            // pass rather than overwrite the registered device's wraps.
            isSecondaryDevice = (outcome == .secondaryDevice)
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
            // (Cold restore with a local cache may already have dismissed above.)
            dismissGate()
            // ADR-0019 Option B — after the gate is down so `list_my_clicks` cannot hold the camera.
            // Skipped on secondary devices (would overwrite the registered device's wraps).
            if outcome == .provisioned {
                await provisioner.recoverDurableGroupKeys(accountID: accountID)
            }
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

            // Item 7: idempotent local-roster back-fill. The gap it closes is anyone enrolled while
            // SIGNED OUT (no account to opt under at the time) or BEFORE cloud storage of Clicks
            // shipped — a recent feature, so a long-standing local roster can predate it entirely.
            // Now that the home (family) Click is ensured, opt any locally-enrolled person not yet on
            // the family Click into it. FAIL-SOFT: this runs AFTER the terminal `.clickReady` and never
            // throws into the provisioning flow, so a back-fill blip can't block sign-in; the idempotent
            // writer makes a retry cheap. The local roster is NOT retired — it stays the source the
            // camera-side recognition reads names from.
            //
            // NOT the only seam any more (item 3): `reconcileRosterIfNeeded()` re-runs this whenever we
            // are signed in and online, so a roster that didn't migrate here self-heals on a later
            // foreground instead of waiting for the next sign-in.
            await reconcileRoster(accountID: accountID, trigger: .provision)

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
            } else if openedFromLocalCache {
                // We already let the user into the camera from cache; network provision then failed.
                // Engage offline mode so the UI reflects that we're on last-known data (publish/stream
                // stay blocked). Do not re-raise the gate.
                _ = engageOfflineIfPossible()
            }
            throw error
        }
    }
}
