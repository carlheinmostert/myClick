// MyClick/Settings/SignInView.swift
import SwiftUI

/// The passwordless sign-in / account screen (ADR-0017).
///
/// Signed out, two ways in — passkey primary, magic-link as the secondary recover/bootstrap:
///
/// - **Passkey** (primary): "Sign in" runs `PasskeyService.signInWithPasskey(email:)` — the OS
///   presents Face ID, the Secure Enclave signs the server's challenge, the edge function
///   verifies it and mints a real session, which provisions the account. This is the phishing-
///   resistant default.
/// - **Email magic link** (secondary, "Use email instead / recover"): emails a one-time link;
///   tapping it reopens the app on `myclick://login-callback`, and `MyClickApp.onOpenURL`
///   exchanges the URL for a session. This is the bootstrap path (first account, or a device
///   with no passkey) and the recovery rail.
///
/// **There is no password** — it was removed entirely (not even a hidden path). The only ways in
/// are a passkey or the email magic link.
///
/// Signed in, the screen shows the account, the end-to-end-encryption status, a **"Set up a
/// passkey"** action (`PasskeyService.registerPasskey(email:)`) so the next sign-in is one
/// glance, and sign-out. This view binds to the shared `AuthSessionModel`, so it flips between
/// signed-out and signed-in automatically.
///
/// Deliberately minimal: no onboarding, no email-format validation beyond non-empty.
///
/// **The camera flow IS gated now.** This used to end "the camera flow is never gated behind this —
/// it's a reachable entry point in Settings, nothing more", and that stopped being true when the
/// login gate became a gate: `SignInGateView` covers the whole app while signed out, and Settings
/// (and therefore this screen) sits behind it. So in practice this is the SIGNED-IN account screen.
///
/// Its signed-out branch below is no longer the app's front door — `SignInGateContent` is — and is
/// now reachable only through `JoinView`'s `.needsSignIn` state, which the gate itself makes
/// unreachable for real users (a signed-out user never gets a join sheet presented; the gate shows
/// the invite variant instead). It is kept rather than deleted because that is a live compile-time
/// call site, and removing it belongs with the work that removes the seam, not here.
struct SignInView: View {
    @ObservedObject var session: AuthSessionModel

    /// The camera-measured true glass width, so the UIKit-backed `Form` can clamp itself to the real
    /// screen width when it is mounted inside a composited, over-wide container. A `Form` inflates to
    /// its host container, so the clamp is applied to the `Form` itself here — the only placement that
    /// actually constrains the content. 0 (the default, and what every current call site passes) means
    /// "no clamp".
    ///
    /// The root gate used to be the one caller that passed a real value; it no longer mounts this view
    /// at all. The parameter stays because the constraint it solves is a property of `Form`-in-a-
    /// composited-container, not of the gate — any future caller in that position needs it.
    var screenWidth: CGFloat = 0

    /// The email the user is signing in with. Email keyboard, no autocapitalisation.
    @State private var email = ""

    /// A request is in flight (passkey sign-in, magic-link send, passkey registration, or
    /// sign-out). Disables the controls and shows a spinner so a double-tap can't fire twice.
    @State private var isWorking = false

    /// The outcome line under the **signed-out** form. Set only by signed-out actions
    /// (passkey sign-in / magic link) and rendered only in that section, so a stale message can
    /// never bleed onto the signed-in screen.
    @State private var signInStatus: StatusLine?

    /// The outcome line under the **signed-in** passkey-setup control. Set only by passkey
    /// registration (and sign-out errors) and rendered only in that section. Keeping the two
    /// status lines separate is what stops a signed-out message persisting onto the signed-in
    /// screen: each message lives only in its own context.
    @State private var accountStatus: StatusLine?

    /// A status line plus whether it's an error, so the colour can differ without
    /// stringly-typing the outcome.
    private struct StatusLine: Equatable {
        var text: String
        var isError: Bool
    }

    /// When set, the account is in recovery cooldown (spec §5.4): a new passkey can only be
    /// added after `availableAt`. Drives a calm banner with a Cancel-recovery button. Set when
    /// `registerPasskey` reports the cooldown; cleared on a successful cancel.
    @State private var recoveryCooldownUntil: Date?

    /// True while the cancel-recovery call is in flight.
    @State private var isCancelingRecovery = false

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Passkey sign-in and magic link both need only a non-empty email.
    private var canSubmit: Bool {
        !trimmedEmail.isEmpty && !isWorking
    }

    var body: some View {
        Form {
            if session.isSignedIn {
                signedInSection
                passkeySetupSection
            } else {
                signInSection
            }
        }
        // Clamp the UIKit-backed Form to the camera-measured true glass width. Guarded so a
        // not-yet-measured (0/non-positive) width stays unconstrained. Centre is correct.
        .frame(width: screenWidth > 0 ? screenWidth : nil)
        .translucentCardList()
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        // Re-read the session whenever the view appears. Covers the case where the
        // magic-link callback landed while this view was already on screen (the
        // onOpenURL handler also calls refresh, so this is belt-and-braces) and the
        // case where sign-in happened in a previous app run.
        .task { await session.refresh() }
    }

    // MARK: - signed out

    @ViewBuilder private var signInSection: some View {
        Section {
            TextField("you@example.com", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isWorking)

            // Primary: passkey sign-in (Face ID). The phishing-resistant default.
            Button {
                Task { await signInWithPasskey() }
            } label: {
                actionLabel("Sign in")
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        } header: {
            Text("Sign in")
                .onFrostedBackdrop(.header)
        } footer: {
            statusFooter(
                signInStatus,
                default: "Sign in with a passkey — your face or device passcode unlocks it. No password to remember."
            )
        }
        .cardSurface()

        // Secondary: email magic link, the recover / bootstrap path (needs only the email above).
        Section {
            Button {
                Task { await sendMagicLink() }
            } label: {
                actionLabel("Use email instead")
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        } footer: {
            Text("New here, or no passkey on this device? We'll email a one-time sign-in link. Tap it on this device to finish — then you can set up a passkey for next time.")
                .onFrostedBackdrop()
        }
        .cardSurface()
    }

    // MARK: - signed in

    @ViewBuilder private var signedInSection: some View {
        Section {
            // The human-readable identity: the signed-in email. The raw account UUID is a
            // developer detail — it moves behind MYCLICK_DEVELOPER below rather than greeting the
            // user on their own account screen.
            LabeledContent("Account") {
                Text(session.email ?? "—")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }

            #if MYCLICK_DEVELOPER
            // The raw account id (the JWT `sub` / `auth.uid()` every backend call resolves to) —
            // a developer readout; gated on MYCLICK_DEVELOPER, which ships in Release (ADR-0047), so it is
            // present in the public build but hidden at runtime behind the triple-tap reveal — not compiled out.
            LabeledContent("Account id") {
                Text(session.accountID?.uuidString ?? "—")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }
            #endif

            // The end-to-end-encryption setup status (Slice 0 + Slice 1 under the hood). Calm in a
            // release build — a spinner while it's in flight, a plain "set up" line on success — and
            // fail-loud in red if it doesn't complete. The technical Slice-0/Slice-1 breakdown is
            // developer-only (see encryptionRow / clickReadyRow).
            encryptionRow
            #if MYCLICK_DEVELOPER
            clickReadyRow
            #endif
            rosterBackfillRow

            Button(role: .destructive) {
                Task { await signOut() }
            } label: {
                actionLabel("Sign out")
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
        } header: {
            Text("Signed in")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Signing out clears the session on this device.")
                .onFrostedBackdrop()
        }
        .cardSurface()
    }

    /// The end-to-end-encryption status row (Slice-0 provisioning under the hood). Calm,
    /// user-facing copy: a spinner while the identity key is being set up, a plain
    /// "End-to-end encryption is set up" once it has, and a fail-loud error in red if it
    /// doesn't complete (failures stay visible — nothing is swallowed). The success line stays
    /// shown once provisioning has happened, including after Slice 1's first-Click step advances
    /// the state to `.clickReady`. The engineering wording ("identity key published") is now a
    /// developer-only detail (see `clickReadyRow`, MYCLICK_DEVELOPER).
    @ViewBuilder private var encryptionRow: some View {
        switch session.provisioning {
        case .idle:
            EmptyView()
        case .provisioning:
            LabeledContent("Encryption") {
                HStack(spacing: 6) {
                    ProgressView()
                    Text("Setting up…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        case .provisioned, .clickReady:
            LabeledContent("Encryption") {
                Text("End-to-end encryption is set up")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        case .failed(let message):
            LabeledContent("Encryption") {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    /// The local-roster → family-Click reconciliation status (item 7). SILENT on the happy path: a
    /// clean run (including "nothing to migrate") says nothing, because there is nothing the user needs
    /// to act on. It speaks only when people are stranded on this phone and did NOT reach the Click —
    /// which is the state that used to be completely invisible, because the importer's summary was
    /// discarded at the call site (`_ = await importer.run(...)`). Fail-loud in red, matching the
    /// encryption row's precedent, and honest about the limit: the camera still recognises them HERE,
    /// they are just not backed up to the Click yet.
    @ViewBuilder private var rosterBackfillRow: some View {
        if let message = session.rosterBackfill.userFacingMessage {
            LabeledContent("Your people") {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    #if MYCLICK_DEVELOPER
    /// The Slice-1 first-Click status row (developer-only). Sits under the encryption line. Shows
    /// the family-Click step in flight after provisioning, then the "Your family Click is ready"
    /// line once the Click exists with its group-key v1 held by self. Hidden until provisioning has
    /// at least reached `.provisioned`; failures surface in the encryption row above. This is an
    /// engineering readout; the user-facing screen shows only the calm encryption line.
    @ViewBuilder private var clickReadyRow: some View {
        switch session.provisioning {
        case .provisioned:
            LabeledContent("Your Click") {
                HStack(spacing: 6) {
                    ProgressView()
                    Text("Setting up your family Click…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        case .clickReady:
            LabeledContent("Your Click") {
                Text("Your family Click is ready")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        case .idle, .provisioning, .failed:
            EmptyView()
        }
    }
    #endif

    /// Register a passkey for the signed-in account (spec §5.2) so the next sign-in is one glance.
    /// Optional and idempotent — a user can sign in by magic link and never add a passkey, or add
    /// several (one per device / ecosystem).
    @ViewBuilder private var passkeySetupSection: some View {
        Section {
            Button {
                Task { await setUpPasskey() }
            } label: {
                actionLabel("Set up a passkey")
            }
            .buttonStyle(.plain)
            .disabled(isWorking)

            // Manage existing passkeys (spec §5.5): list / add / remove, with the last-passkey
            // guardrail. Pushes the dedicated management screen.
            NavigationLink {
                PasskeyManagementView(session: session)
            } label: {
                Text("Passkeys")
                    .foregroundStyle(.primary)
            }

            // Recovery cooldown banner (spec §5.4). Only appears after register-begin refused
            // with a cooldown — the account lost all its passkeys and is in the protective wait.
            if let until = recoveryCooldownUntil {
                recoveryCooldownBanner(until: until)
            }
        } header: {
            Text("Passkey")
                .onFrostedBackdrop(.header)
        } footer: {
            statusFooter(
                accountStatus,
                default: "Add a passkey so you can sign in next time with just your face or device passcode — no email link needed."
            )
        }
        .cardSurface()
    }

    /// The recovery-cooldown banner (spec §5.4). Honest and calm: explains the wait is a security
    /// measure, when it lifts, and offers the one-tap cancel for the owner who didn't start it.
    @ViewBuilder private func recoveryCooldownBanner(until: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("For your security, you can add a passkey after \(Self.formatAvailableAt(until)). Didn't start this? Cancel it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(role: .destructive) {
                Task { await cancelRecovery() }
            } label: {
                HStack {
                    Text("Cancel recovery")
                    if isCancelingRecovery {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isCancelingRecovery)
        }
        .padding(.vertical, 2)
    }

    /// Format a cooldown-end instant for the banner — short date + time, the user's locale.
    private static func formatAvailableAt(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    // MARK: - shared bits

    /// A button label that shows a trailing spinner while a request is in flight.
    @ViewBuilder private func actionLabel(_ title: String) -> some View {
        HStack {
            Text(title)
            if isWorking {
                Spacer()
                ProgressView()
            }
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The footer shows the given outcome line if there is one, otherwise the default
    /// explainer. Errors render in red so a failure is unmistakable. Each section passes its
    /// OWN status, so a message only ever appears in the context that produced it.
    @ViewBuilder private func statusFooter(_ status: StatusLine?, default defaultText: String) -> some View {
        if let status {
            if status.isError {
                Text(status.text)
                    .foregroundStyle(.red)
            } else {
                Text(status.text)
                    .onFrostedBackdrop()
            }
        } else {
            Text(defaultText)
                .onFrostedBackdrop()
        }
    }

    // MARK: - actions (signed out)

    /// Passkey sign-in — the primary path. Runs the OS passkey UI (Face ID), the server verifies
    /// the assertion and mints a session, then we provision. On success the shared session model
    /// flips this view to the signed-in state; on failure (cancelled, no passkey for this email,
    /// server rejection) the error message is shown, never swallowed.
    private func signInWithPasskey() async {
        let address = trimmedEmail
        guard !address.isEmpty else { return }
        isWorking = true
        signInStatus = nil
        defer { isWorking = false }
        do {
            try await Backend.passkey.signInWithPasskey(email: address)
            // Provision the backend account (mint keys + create_account) on every sign-in.
            // Idempotent and fail-loud: an error here surfaces in this same status line.
            try await session.refreshAndProvision()
        } catch {
            // Fail loud, public-facing: a curated message in the UI; the full technical error
            // is logged privately (never the raw text, which can name backend internals).
            signInStatus = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .signIn),
                isError: true
            )
        }
    }

    /// Ask Supabase to email a magic link to the entered address (secondary / recover path). On
    /// success the user is told to check their email; sign-in completes later when they tap the
    /// link (handled in `MyClickApp.onOpenURL`). On failure the error message is shown.
    private func sendMagicLink() async {
        let address = trimmedEmail
        guard !address.isEmpty else { return }
        isWorking = true
        signInStatus = nil
        defer { isWorking = false }
        do {
            try await Backend.auth.signIn(email: address)
            signInStatus = StatusLine(text: "Check your email for a sign-in link.", isError: false)
        } catch {
            signInStatus = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .signIn),
                isError: true
            )
        }
    }

    // MARK: - actions (signed in)

    /// Register a passkey for the signed-in account. On success a brief confirmation is shown; on
    /// failure (cancelled Face ID, server rejection) the error message is surfaced.
    private func setUpPasskey() async {
        let address = session.email ?? trimmedEmail
        guard !address.isEmpty else {
            accountStatus = StatusLine(text: "No email on this account to name the passkey.", isError: true)
            return
        }
        isWorking = true
        accountStatus = nil
        recoveryCooldownUntil = nil
        defer { isWorking = false }
        do {
            try await Backend.passkey.registerPasskey(email: address)
            accountStatus = StatusLine(text: "Passkey set up. You can sign in with it next time.", isError: false)
        } catch PasskeyService.PasskeyError.recoveryCooldown(let availableAt) {
            // Lost all passkeys: the protective cooldown is running. Show the banner (with its
            // cancel), not a generic failure. availableAt may be nil if the server omitted it.
            recoveryCooldownUntil = availableAt ?? Date()
            accountStatus = nil
        } catch PasskeyService.PasskeyError.recoveryCanceled {
            // The owner already canceled this recovery; a new passkey is blocked until it expires.
            accountStatus = StatusLine(
                text: "This recovery was canceled. You can try again once it expires.",
                isError: true)
        } catch {
            accountStatus = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .registerPasskey),
                isError: true
            )
        }
    }

    /// Cancel an armed recovery (spec §5.4) — the owner saw the cooldown and didn't start it.
    /// On success the banner clears; the cooldown row is marked canceled server-side.
    private func cancelRecovery() async {
        isCancelingRecovery = true
        defer { isCancelingRecovery = false }
        do {
            try await Backend.passkey.cancelRecovery()
            recoveryCooldownUntil = nil
            accountStatus = StatusLine(
                text: "Recovery canceled. Your account is safe — no new passkey was added.",
                isError: false)
        } catch {
            accountStatus = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .registerPasskey),
                isError: true)
        }
    }

    /// Clear the local session, refresh the published state, and RE-ARM the app-level gate so the
    /// user lands back at the gate rather than on the husk of this screen.
    ///
    /// That last step is the login-gate fix. Sign-out used to stop at `refresh()`, which publishes
    /// `accountID` but has never touched `gate` — so the gate stayed `.dismissed`, this view simply
    /// swapped its signed-in section for its signed-out one in place, and the user was left standing
    /// inside the Settings navigation stack under a nav title still reading "Account". `raiseGate()`
    /// is the counterpart to `dismissGate()`; it also disengages offline mode and clears the
    /// per-account published state, so nothing bleeds into the next account.
    ///
    /// Ordered after `refresh()` deliberately — the session must genuinely be gone before the gate
    /// goes up — though `raiseGate()` is written to be correct from any call order.
    /// Errors surface in the signed-in section's status line, and the gate is NOT raised on a failed
    /// sign-out: a session that is still live must not be hidden behind a gate that implies it isn't.
    private func signOut() async {
        isWorking = true
        accountStatus = nil
        defer { isWorking = false }
        do {
            try await Backend.auth.signOut()
            await session.refresh()
            session.raiseGate()
        } catch {
            accountStatus = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .signOut),
                isError: true
            )
        }
    }
}

/// The ROOT-LEVEL sign-in gate (#14) — what the app IS until the user is through it. Distinct from
/// `SignInView`, which is the reachable Settings account screen that now sits BEHIND this. The
/// app-wide branch on `AuthSessionModel.gate`:
///
///   * `.restoring`  — a saved session is being restored on cold launch: a calm "Signing you in"
///     PROGRESS card with an activity indicator and NO button (read-only).
///   * `.timedOut`   — the restore took too long (or failed loud): a "Sign-in timed out — tap to
///     retry" card with a single Retry action, never a perpetual spinner.
///   * `.signedOut`  — no saved session: `SignInGateContent`, the dominating gate surface (see that
///     type for the reframe, and for the invited-newcomer variant). Its own `isWorking` / `canSubmit`
///     keep the "Sign in" tap idempotent, so a double-tap can't fire two requests.
///   * `.dismissed` / `nil` — nothing (the app shows the main scene). The app root only mounts
///     this gate while `session.isGateUp`, so these cases never actually render here.
///
/// The ground is a FLAT near-black, not the frosted live viewfinder this used to draw — see the body.
/// The camera is stopped outright while the gate is up (`ViewfinderModel.isSuspendedByAuthGate`), so
/// there is no live frame to frost and nothing to keep fail-closed here: there is no feed at all.
///
/// Copy is plain founder voice, white-on-dark throughout. No new accent.
struct SignInGateView: View {
    @ObservedObject var session: AuthSessionModel

    /// The camera-measured true glass width (`viewfinder.deviceScreenSize.width`). This `.overlay`-
    /// mounted gate inherits RingNavShell's composited, ~1.6x-inflated width, so its content has to be
    /// clamped to the real glass or it over-runs it. 0 until the first root layout; treated as
    /// unconstrained until measured. Threaded on to `SignInGateContent`, which applies it — the clamp
    /// no longer has to dodge a UIKit-backed `NavigationStack`, because the gate no longer mounts one.
    var screenWidth: CGFloat = 0

    /// The invite this user arrived on, if any — threaded from the app root's durable
    /// `PendingInviteStore` mirror. Non-nil switches `SignInGateContent` to its invited-newcomer
    /// variant, so someone who tapped an invite link while signed out is told who invited them and
    /// what a Click is, rather than meeting a bare sign-in prompt with no explanation of why they are
    /// here. Only the signed-out state uses it; the restoring / timed-out cards are unaffected.
    var invite: PendingInviteStore.PendingInvite?

    /// A39 — an ORGANISATION invitation this user is part-way through, threaded from the app root's
    /// one-shot handover slot. Non-nil switches `SignInGateContent` to its Organisation variant, so
    /// somebody who deliberately signed out to come back on the invited address is met by the gate
    /// naming what they are finishing rather than by a bare prompt. The Click invite above takes
    /// precedence when both are somehow held. Only the signed-out state uses it.
    var organisationInvite: PendingOrganisationInviteStore.Pending?

    var body: some View {
        ZStack {
            // FLAT NEAR-BLACK, deliberately — not the live frosted viewfinder this used to draw
            // (`FrostedViewfinderBackdrop(frame: liveFrame, treatment: .viewfinder)`, a 34pt blur with a
            // 0.45 darken over the live feed). Carl's decision in the login-gate design: the gate is a
            // THRESHOLD, not a card screen, and should not pretend to be one. So this is a REMOVAL.
            //
            // Nothing is lost on the privacy side. The frosted feed was only ever the already-obscured
            // display frame, and since the camera is stopped outright while the gate is up
            // (`ViewfinderModel.isSuspendedByAuthGate`) there is no live feed to show here anyway — the
            // old call was resolving to a frozen last frame or to plain black depending on timing. A
            // fixed colour makes the ground deterministic instead of a function of camera teardown order.
            //
            // `CardSurfacePalette.page` is the app's existing near-black page ground, so the gate sits on
            // the same value every card list does rather than introducing a bespoke one.
            CardSurfacePalette.page
                .ignoresSafeArea()

            switch session.gate {
            case .restoring:
                restoringCard
            case .timedOut:
                timedOutCard
            case .signedOut:
                // The GATE proper — dedicated content that dominates the screen (`SignInGateContent`),
                // not the Settings account form in a NavigationStack, which is what this used to mount
                // and what left a user standing on a half-drawn "Account" page after signing out.
                // `screenWidth` is still threaded through and still load-bearing: this overlay inherits
                // RingNavShell's composited ~1.6x width and has to be clamped to the real glass. It now
                // clamps directly, because there is no UIKit-backed NavigationStack in the chain to
                // swallow the proposal.
                SignInGateContent(session: session, screenWidth: screenWidth,
                                  invite: invite, organisationInvite: organisationInvite)
            case .dismissed, .none:
                // The app root unmounts the gate once dismissed; nothing to draw.
                EmptyView()
            }
        }
    }

    /// The calm "Signing you in" progress state — read-only, no button (#14). Just the activity
    /// indicator and a plain line, so a saved-session restore never looks like it stalled or asks
    /// the user to do anything.
    @ViewBuilder private var restoringCard: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
            Text("Signing you in")
                .font(.headline)
                .foregroundStyle(.white)
            // Was: "Everyone in view stays blurred until we know who's in your Clicks." That stopped
            // being true when the camera started being stopped outright behind the gate — there is no
            // view, so nobody is in it — and the flat near-black ground makes the absence visible.
            Text("Picking up where you left off. The camera opens once we know who's in your Clicks.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: 320)
    }

    /// The loud "timed out — tap to retry" state (#14) — never a perpetual spinner. One plain
    /// action that re-runs the idempotent restore; `retryRestore()` ignores a stray second tap.
    @ViewBuilder private var timedOutCard: some View {
        VStack(spacing: 16) {
            Text("Sign-in timed out")
                .font(.headline)
                .foregroundStyle(.white)
            Text("We couldn't finish signing you in. Check your connection and try again.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            Button {
                Task { await session.retryRestore() }
            } label: {
                Text("Try again")
            }
            .buttonStyle(StableProminentButtonStyle())
        }
        .padding(28)
        .frame(maxWidth: 320)
    }
}
