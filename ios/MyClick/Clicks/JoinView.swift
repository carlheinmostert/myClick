import SwiftUI

/// The invite-join sheet (Plan 3). Driven by an invite token, it peeks the invite, shows what
/// you'd be joining, and joins you — as a MEMBER. It is deliberately honest: joining puts you in
/// the Click; it does NOT opt any child in or change what the camera recognises (that's Plan 4),
/// and the copy never implies otherwise.
///
/// Auth-gated: both the peek and the join are authenticated calls, so a signed-out invitee lands
/// on `.needsSignIn` with a Sign in control (presented as a sheet over this one). Completing
/// sign-in flips `session.accountID`, and the `onChange` below re-loads — the gate clears with no
/// re-tap of the link. Monochrome throughout (state via words/weight, never colour); fail-loud
/// (a failed peek/join shows a message + Try again, never a silent fallback).
struct JoinView: View {
    @StateObject var model: JoinViewModel
    @EnvironmentObject private var session: AuthSessionModel
    @Environment(\.dismiss) private var dismiss

    /// Presents the sign-in sheet for the `.needsSignIn` gate. On its dismissal the
    /// `onChange(session.accountID)` below re-loads if sign-in landed.
    @State private var showSignIn = false

    var body: some View {
        NavigationStack {
            content
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("Join a Click")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
        }
        .task { await model.load() }
        // Completing sign-in (in the presented SignInView) flips the published account id; re-load
        // so the gate clears and the peek runs. Holds the token across the round-trip.
        .onChange(of: session.accountID) { _, id in
            if id != nil { Task { await model.load() } }
        }
        .sheet(isPresented: $showSignIn) {
            NavigationStack {
                SignInView(session: session)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView("Opening invite…")

        case .needsSignIn:
            messageStack(
                title: "You've been invited to a myClick circle.",
                body: "Sign in to see what it is and join."
            ) {
                Button("Sign in") { showSignIn = true }
                    .buttonStyle(.borderedProminent)
            }

        case .preview(let row):
            messageStack(
                title: "You've been invited to join \(row.clickName).",
                body: "\(ClickDetailView.categoryLabel(row.clickCategory)) · ^[\(row.memberCount) member](inflect: true). Joining adds you as a member — it doesn't bring your children in or change what your camera recognises."
            ) {
                Button("Join") { Task { await model.join() } }
                    .buttonStyle(.borderedProminent)
            }

        case .joining:
            ProgressView("Joining…")

        case .joined(let name):
            messageStack(
                title: "You've joined \(name).",
                body: "You're a member now. Opting a child in comes next — that's a separate, deliberate step."
            ) {
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }

        case .invalid:
            messageStack(
                title: "This invite is no longer valid.",
                body: "It may have expired or been revoked. Ask whoever invited you for a fresh link."
            ) {
                Button("Close") { dismiss() }
            }

        case .error(let msg):
            messageStack(title: "Something went wrong.", body: msg) {
                Button("Try again") { Task { await model.load() } }
                    .buttonStyle(.borderedProminent)
                Button("Close") { dismiss() }
            }
        }
    }

    /// A centred title + body + actions stack — the one layout every state reuses, so spacing and
    /// alignment stay consistent. Monochrome: emphasis is weight, not colour.
    @ViewBuilder
    private func messageStack(
        title: String,
        body: String,
        @ViewBuilder actions: () -> some View
    ) -> some View {
        VStack(spacing: 16) {
            Text(title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(body)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 8) { actions() }
                .padding(.top, 8)
        }
    }
}
