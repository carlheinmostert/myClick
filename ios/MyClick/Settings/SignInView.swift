// MyClick/Settings/SignInView.swift
import SwiftUI

/// The minimal email magic-link sign-in / account screen.
///
/// v1 auth is **email magic link only** (data-model.md §8.4): you enter an email,
/// we ask Supabase to send a one-time link, you tap it, the OS reopens the app on
/// `myclick://login-callback`, and `MyClickApp.onOpenURL` exchanges the URL for a
/// session and refreshes the shared `AuthSessionModel`. This view binds to that
/// model, so it flips to the signed-in state automatically once the round-trip
/// completes — even though the round-trip happens outside this view.
///
/// Deliberately minimal: no onboarding, no email-format validation beyond
/// non-empty. The camera flow is never gated behind this — it's a reachable entry
/// point in Settings, nothing more.
struct SignInView: View {
    @ObservedObject var session: AuthSessionModel

    /// The email the user is signing in with. Email keyboard, no autocapitalisation
    /// (`project.yml` registers the `myclick` scheme the link returns to).
    @State private var email = ""

    /// A request is in flight (the magic-link send, or sign-out). Disables the
    /// controls and shows a spinner so a double-tap can't fire two requests.
    @State private var isWorking = false

    /// The outcome line under the form. Success: "Check your email…". Failure: the
    /// error's message — surfaced plainly, never swallowed (no silent fallback).
    @State private var status: StatusLine?

    /// A status line plus whether it's an error, so the colour can differ without
    /// stringly-typing the outcome.
    private struct StatusLine: Equatable {
        var text: String
        var isError: Bool
    }

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            if session.isSignedIn {
                signedInSection
            } else {
                signInSection
            }
        }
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

            Button {
                Task { await sendMagicLink() }
            } label: {
                HStack {
                    Text("Send magic link")
                    if isWorking {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(trimmedEmail.isEmpty || isWorking)
        } header: {
            Text("Sign in")
        } footer: {
            statusFooter(default: "We'll email you a one-time sign-in link. Tap it on this device to finish signing in.")
        }
    }

    // MARK: - signed in

    @ViewBuilder private var signedInSection: some View {
        Section {
            LabeledContent("Account") {
                Text(session.accountID?.uuidString ?? "—")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
            }

            Button(role: .destructive) {
                Task { await signOut() }
            } label: {
                HStack {
                    Text("Sign out")
                    if isWorking {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isWorking)
        } header: {
            Text("Signed in")
        } footer: {
            statusFooter(default: "This is your account id — the same id every backend call resolves to. Signing out clears the session on this device.")
        }
    }

    // MARK: - status footer

    /// The footer shows the latest outcome line if there is one, otherwise the given
    /// default explainer. Errors render in red so a failed send is unmistakable.
    @ViewBuilder private func statusFooter(default defaultText: String) -> some View {
        if let status {
            Text(status.text)
                .foregroundStyle(status.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        } else {
            Text(defaultText)
        }
    }

    // MARK: - actions

    /// Ask Supabase to email a magic link to the entered address. On success the
    /// user is told to check their email; the actual sign-in completes later when
    /// they tap the link (handled in `MyClickApp.onOpenURL`). On failure the error
    /// message is shown — never swallowed.
    private func sendMagicLink() async {
        let address = trimmedEmail
        guard !address.isEmpty else { return }
        isWorking = true
        status = nil
        defer { isWorking = false }
        do {
            try await Backend.auth.signIn(email: address)
            status = StatusLine(text: "Check your email for a sign-in link.", isError: false)
        } catch {
            status = StatusLine(text: error.localizedDescription, isError: true)
        }
    }

    /// Clear the local session and refresh the published state so the view returns
    /// to the signed-out form.
    private func signOut() async {
        isWorking = true
        status = nil
        defer { isWorking = false }
        do {
            try await Backend.auth.signOut()
            await session.refresh()
        } catch {
            status = StatusLine(text: error.localizedDescription, isError: true)
        }
    }
}
