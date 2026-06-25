// MyClick/Settings/SignInView.swift
import SwiftUI

/// The email sign-in / account screen.
///
/// Two ways in, both real:
///
/// - **Email + password** (the reliable primary path): enter email + password and tap
///   "Sign in" (`signInPassword`), or "Create account" (`signUpPassword`) for a new one.
///   No email round-trip is needed to sign in — this is the dependable path because the
///   magic-link sender is Supabase's rate-limited built-in email service.
/// - **Magic link** (secondary): "Send magic link" emails a one-time link; you tap it, the
///   OS reopens the app on `myclick://login-callback`, and `MyClickApp.onOpenURL` exchanges
///   the URL for a session and refreshes the shared `AuthSessionModel`.
///
/// Once signed in (either way), a magic-link user can set a password here ("Set / change
/// password" → `setPassword`) so they can sign in with it next time. This view binds to the
/// shared `AuthSessionModel`, so it flips between signed-out and signed-in automatically.
///
/// Deliberately minimal: no onboarding, no email-format validation beyond non-empty. The
/// camera flow is never gated behind this — it's a reachable entry point in Settings, nothing
/// more.
struct SignInView: View {
    @ObservedObject var session: AuthSessionModel

    /// The email the user is signing in with. Email keyboard, no autocapitalisation.
    @State private var email = ""

    /// The password for sign-in / create-account (signed-out form).
    @State private var password = ""

    /// The new password for the signed-in "set / change password" control. Kept separate
    /// from `password` so the two contexts never share a field.
    @State private var newPassword = ""

    /// A request is in flight (sign-in, sign-up, magic-link send, set-password, or sign-out).
    /// Disables the controls and shows a spinner so a double-tap can't fire two requests.
    @State private var isWorking = false

    /// The outcome line under the **signed-out** form. Set only by signed-out actions
    /// (`signInPassword` / `signUpPassword` / magic link) and rendered only in that section,
    /// so a stale message can never bleed onto the signed-in screen.
    @State private var signInStatus: StatusLine?

    /// The outcome line under the **signed-in** set-password control. Set only by
    /// `setPassword` (and sign-out errors) and rendered only in that section. Keeping the two
    /// status lines separate is what fixes the old bug where the magic-link "check your email"
    /// message persisted onto the signed-in screen: each message lives only in its own context.
    @State private var accountStatus: StatusLine?

    /// A status line plus whether it's an error, so the colour can differ without
    /// stringly-typing the outcome.
    private struct StatusLine: Equatable {
        var text: String
        var isError: Bool
    }

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Sign-in / create-account need a non-empty email and a non-empty password. (We don't
    /// enforce a password policy client-side — Supabase is the authority and surfaces its own
    /// rejection message.)
    private var canSubmitCredentials: Bool {
        !trimmedEmail.isEmpty && !password.isEmpty && !isWorking
    }

    var body: some View {
        Form {
            if session.isSignedIn {
                signedInSection
                setPasswordSection
            } else {
                signInSection
            }
        }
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

            SecureField("Password", text: $password)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isWorking)

            // Primary: email + password sign-in. The reliable path — no email needed.
            Button {
                Task { await signInWithPassword() }
            } label: {
                actionLabel("Sign in")
            }
            .disabled(!canSubmitCredentials)

            // Create a new account with the same email + password.
            Button {
                Task { await createAccount() }
            } label: {
                Text("Create account")
            }
            .disabled(!canSubmitCredentials)
        } header: {
            Text("Sign in")
        } footer: {
            statusFooter(
                signInStatus,
                default: "Sign in with your email and password. New here? Create account — depending on settings you may need to confirm via an email link before signing in."
            )
        }
        .cardSurface()

        // Magic link, kept as a secondary option (needs only the email above).
        Section {
            Button {
                Task { await sendMagicLink() }
            } label: {
                actionLabel("Send magic link")
            }
            .disabled(trimmedEmail.isEmpty || isWorking)
        } footer: {
            Text("Prefer no password? We'll email a one-time sign-in link instead. Tap it on this device to finish signing in.")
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
            // a developer readout, compiled out of the public build.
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

            Button(role: .destructive) {
                Task { await signOut() }
            } label: {
                actionLabel("Sign out")
            }
            .disabled(isWorking)
        } header: {
            Text("Signed in")
        } footer: {
            Text("Signing out clears the session on this device.")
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

    /// Set or change the password for the signed-in account. This is the path a magic-link
    /// user takes to gain a password they can sign in with next time.
    @ViewBuilder private var setPasswordSection: some View {
        Section {
            SecureField("New password", text: $newPassword)
                .textContentType(.newPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isWorking)

            Button {
                Task { await savePassword() }
            } label: {
                actionLabel("Save password")
            }
            .disabled(newPassword.isEmpty || isWorking)
        } header: {
            Text("Password")
        } footer: {
            statusFooter(
                accountStatus,
                default: "Set a password so you can sign in without waiting for an email link next time."
            )
        }
        .cardSurface()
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
    }

    /// The footer shows the given outcome line if there is one, otherwise the default
    /// explainer. Errors render in red so a failure is unmistakable. Each section passes its
    /// OWN status, so a message only ever appears in the context that produced it.
    @ViewBuilder private func statusFooter(_ status: StatusLine?, default defaultText: String) -> some View {
        if let status {
            Text(status.text)
                .foregroundStyle(status.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        } else {
            Text(defaultText)
        }
    }

    // MARK: - actions (signed out)

    /// Email + password sign-in — the reliable primary path. On success the shared session
    /// model flips this view to the signed-in state; on failure (wrong password, unknown
    /// account, unconfirmed email) the error message is shown, never swallowed.
    private func signInWithPassword() async {
        let address = trimmedEmail
        guard !address.isEmpty, !password.isEmpty else { return }
        isWorking = true
        signInStatus = nil
        defer { isWorking = false }
        do {
            try await Backend.auth.signInPassword(email: address, password: password)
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

    /// Create a new account with the entered email + password. Honestly distinguishes the two
    /// outcomes: signed in immediately, or a confirmation email was sent (per the dashboard's
    /// "Confirm email" setting). Errors are surfaced, never swallowed.
    private func createAccount() async {
        let address = trimmedEmail
        guard !address.isEmpty, !password.isEmpty else { return }
        isWorking = true
        signInStatus = nil
        defer { isWorking = false }
        do {
            switch try await Backend.auth.signUpPassword(email: address, password: password) {
            case .signedIn:
                // A session exists immediately — provision now (same idempotent, fail-loud
                // step as password sign-in). An error surfaces in this status line.
                try await session.refreshAndProvision()
            case .confirmationEmailSent:
                signInStatus = StatusLine(
                    text: "Account created. Check your email to confirm it, then sign in.",
                    isError: false
                )
            }
        } catch {
            signInStatus = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .createAccount),
                isError: true
            )
        }
    }

    /// Ask Supabase to email a magic link to the entered address (secondary path). On success
    /// the user is told to check their email; sign-in completes later when they tap the link
    /// (handled in `MyClickApp.onOpenURL`). On failure the error message is shown.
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

    /// Set / change the password for the signed-in account. On success a brief confirmation is
    /// shown and the field is cleared; on failure the error message is surfaced.
    private func savePassword() async {
        guard !newPassword.isEmpty else { return }
        isWorking = true
        accountStatus = nil
        defer { isWorking = false }
        do {
            try await Backend.auth.setPassword(newPassword)
            newPassword = ""
            accountStatus = StatusLine(text: "Password saved. You can use it to sign in next time.", isError: false)
        } catch where AuthDiagnostics.isSamePassword(error) {
            // Re-saving the same password is GoTrue's `same_password` 422 — not a failure. The user
            // asked for a password they already have, so treat it as a calm success: clear the field
            // and reassure, rather than dead-ending on a red error.
            newPassword = ""
            accountStatus = StatusLine(text: "That's already your password — you're all set.", isError: false)
        } catch {
            accountStatus = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .setPassword),
                isError: true
            )
        }
    }

    /// Clear the local session and refresh the published state so the view returns to the
    /// signed-out form. Errors surface in the signed-in section's status line.
    private func signOut() async {
        isWorking = true
        accountStatus = nil
        defer { isWorking = false }
        do {
            try await Backend.auth.signOut()
            await session.refresh()
        } catch {
            accountStatus = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .signOut),
                isError: true
            )
        }
    }
}
