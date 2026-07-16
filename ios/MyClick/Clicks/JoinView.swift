import SwiftUI

/// The invite-join sheet (Plan 3). Driven by an invite token, it peeks the invite, shows what
/// you'd be joining, and sends a join REQUEST. Since migration 0017 a join is PENDING: it mints a
/// pending membership and an admin admits you later (PROTOCOL.md §6.2). It is deliberately honest:
/// asking to join does NOT make you a member yet, does NOT opt any child in, and does NOT change
/// what the camera recognises (that's Plan 4) — and the copy never implies otherwise.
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
                title: "You've been invited to join a Click on myClick.",
                body: "Sign in to see what it is and join."
            ) {
                primaryButton("Sign in") { showSignIn = true }
            }

        case .preview(let row):
            // The Click name is E2EE at rest (migration 0023) and you're not a member yet, so the
            // SERVER can't tell you what it is. But the invite LINK can carry the Click name + who
            // invited you (server-blind — the inviter chose to tell you out-of-band; see InviteLinks).
            // When the link carried them, name both in plain English; otherwise fall back to the
            // honest, name-free, kind-framed copy ("a school Click", "a peer Click").
            messageStack(
                title: Self.previewTitle(clickName: model.linkClickName,
                                         inviterName: model.linkInviterName,
                                         category: row.clickCategory),
                body: "\(ClickDetailView.categoryLabel(row.clickCategory)) · \(Self.memberCountPhrase(row.memberCount)). Asking to join sends a request — an admin lets you in. It doesn't bring your people in or change what your camera recognises."
            ) {
                primaryButton("Ask to join") { Task { await model.join() } }
            }

        case .joining:
            ProgressView("Sending your request…")

        case .joined:
            messageStack(
                title: "You've asked to join.",
                body: "An admin will let you in — you're not in yet. Once they admit you, you'll be a member and you'll see the Click's name. Opting someone in comes after that, as a separate step."
            ) {
                primaryButton("Done") { dismiss() }
            }

        case .invalid:
            messageStack(
                title: "This invite is no longer valid.",
                body: "It may have expired or been revoked. Ask whoever invited you for a fresh link."
            ) {
                secondaryButton("Close") { dismiss() }
            }

        case .error(let msg):
            messageStack(title: "Something went wrong.", body: msg) {
                primaryButton("Try again") { Task { await model.load() } }
                secondaryButton("Close") { dismiss() }
            }
        }
    }

    /// The one prominent action per state. On the frosted invite sheet the system
    /// `.borderedProminent` + `.tint(.primary)` renders white label on white fill — invisible.
    /// Use a steady white capsule with panel-grey label (same legibility rule as on-backdrop copy).
    @ViewBuilder
    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(CardSurfacePalette.panel)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white)
                )
        }
        .buttonStyle(.plain)
    }

    /// A quieter action (Close). Outlined panel-grey on the frosted backdrop — accent-independent.
    @ViewBuilder
    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(CardSurfacePalette.panel)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(CardSurfacePalette.panel, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    /// Plain pluralisation for the member count. (A `^[…](inflect:)` markdown token only inflects
    /// inside a `LocalizedStringKey` literal, not an interpolated String — so we render it directly.)
    static func memberCountPhrase(_ count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    /// An honest, name-free description of the Click by KIND — used only when the invite LINK carried
    /// no Click name (an old token-only link). The Click name is E2EE at rest (migration 0023) and the
    /// previewer isn't a member, so the SERVER can't supply it; without a link-carried name we frame
    /// the invite by category until an admin admits them.
    static func kindPhrase(_ category: ClickCategory) -> String {
        switch category {
        case .family: return "a family Click"
        case .school: return "an organization Click"
        case .peer:   return "a peer Click"
        }
    }

    /// The preview title. When the invite link carried the Click name (server-blind — the inviter told
    /// the invitee out-of-band) we name it in plain English, and name who invited them when that came
    /// too. With no link-carried name we fall back to the honest, name-free, kind-framed copy. Trimmed +
    /// emptiness-guarded so a blank link value can never render "join ." or "invited by ." — it fails
    /// closed to the name-free form (never a crash, never a stray placeholder).
    static func previewTitle(clickName: String?, inviterName: String?, category: ClickCategory) -> String {
        let click = clickName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let inviter = inviterName?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let click, !click.isEmpty else {
            // No name in the link — frame by kind, and say the name appears once they're in.
            return "You've been invited to \(kindPhrase(category)). You'll see its name once you're in."
        }
        if let inviter, !inviter.isEmpty {
            return "You've been invited to join \(click), invited by \(inviter)."
        }
        return "You've been invited to join \(click)."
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
                .foregroundStyle(CardSurfacePalette.panel)
                .multilineTextAlignment(.center)
            Text(body)
                .font(.body)
                .onFrostedBackdrop()
                .multilineTextAlignment(.center)
            VStack(spacing: 8) { actions() }
                .padding(.top, 8)
                .frame(maxWidth: 360)
        }
    }
}
