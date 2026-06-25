import SwiftUI

/// **Members** through the shared List-Item Pattern — WHO is in this Click and what each is allowed to do
/// (Clicks UX wave-2 #4). A member is an ACCOUNT with a relationship to the Click; deliberately distinct
/// from "Recognised people" (the opted-in persons) so the two nouns are never conflated.
///
///   * `ClickMembersRow` — the call-site row ("Members [n]", description in the card, a chevron). Owns the
///     model, loads on appear so the count is live.
///   * `ClickMembersSubscreen` — the subscreen: "Create an Invite" at the TOP (that IS how you add a
///     member — the old standalone Invite section folds in here), then the members. An admin viewer sees
///     each other member's "Make / Remove admin" toggle inline.
///
/// Each row shows the member's decrypted name (E2EE at rest, migration 0027 — fail-closed to a neutral
/// "Member <id-stub>"); compact monochrome rights tags (Admin / Capturer). Monochrome (blue = the invite
/// action; never colour for state); both orientations.

// MARK: - Call-site row

struct ClickMembersRow: View {
    let clickID: UUID
    let viewerAccountID: UUID?
    let viewerIsAdmin: Bool
    /// The Click's decrypted name — for the invite share message.
    let clickName: String
    /// The viewer's own display name for the invite (server-blind, travels in the link).
    let inviterDisplayName: String?
    /// Seal the inviter's display name under the Click group key for the invite (best-effort). Injected so
    /// the call site keeps owning the crypto seam; the subscreen just calls it.
    let sealInviterName: () async -> String?

    @StateObject private var model: ClickMembersModel

    init(clickID: UUID, viewerAccountID: UUID?, viewerIsAdmin: Bool, clickName: String,
         inviterDisplayName: String?, sealInviterName: @escaping () async -> String?) {
        self.clickID = clickID
        self.viewerAccountID = viewerAccountID
        self.viewerIsAdmin = viewerIsAdmin
        self.clickName = clickName
        self.inviterDisplayName = inviterDisplayName
        self.sealInviterName = sealInviterName
        _model = StateObject(wrappedValue: ClickMembersModel(
            clickID: clickID, selfAccountID: viewerAccountID, viewerIsAdmin: viewerIsAdmin))
    }

    #if DEBUG
    /// DEBUG seam: inject a model already seeded by a fake so a camera-less rig can render the row + drill-in.
    init(clickID: UUID, viewerIsAdmin: Bool, clickName: String, model: ClickMembersModel) {
        self.clickID = clickID
        self.viewerAccountID = nil
        self.viewerIsAdmin = viewerIsAdmin
        self.clickName = clickName
        self.inviterDisplayName = nil
        self.sealInviterName = { nil }
        _model = StateObject(wrappedValue: model)
    }
    #endif

    private var count: Int? {
        if case .loaded(let rows) = model.state { return rows.count }
        return nil
    }

    var body: some View {
        CollectionRow(
            systemImage: "person.3",
            pluralName: "Members",
            count: count,
            description: "The people with an account in this Click, and what each can do. A member isn't the same as someone recognised here."
        ) {
            ClickMembersSubscreen(
                clickID: clickID, viewerIsAdmin: viewerIsAdmin, clickName: clickName,
                inviterDisplayName: inviterDisplayName, sealInviterName: sealInviterName, model: model)
        }
        .task { await model.load() }
    }
}

// MARK: - Subscreen

struct ClickMembersSubscreen: View {
    let clickID: UUID
    let viewerIsAdmin: Bool
    let clickName: String
    let inviterDisplayName: String?
    let sealInviterName: () async -> String?

    @ObservedObject var model: ClickMembersModel

    /// The current invite token, once an admin has minted one (nil = none outstanding). Held locally so
    /// the row flips between "Create an Invite" → the share/revoke controls without a refetch. The Invite
    /// section folded IN here: minting is the Members "Add" action (#5).
    @State private var inviteToken: String?
    @State private var inviteFailure: String?
    @State private var confirmRevoke = false
    @State private var isCreatingInvite = false

    init(clickID: UUID, viewerIsAdmin: Bool, clickName: String,
         inviterDisplayName: String?, sealInviterName: @escaping () async -> String?,
         model: ClickMembersModel) {
        self.clickID = clickID
        self.viewerIsAdmin = viewerIsAdmin
        self.clickName = clickName
        self.inviterDisplayName = inviterDisplayName
        self.sealInviterName = sealInviterName
        self._model = ObservedObject(wrappedValue: model)
    }

    #if DEBUG
    /// DEBUG seam: seed an outstanding invite token so a camera-less rig can render the "Share invite +
    /// Revoke" state without a live `createInvite` (production lacks the durable-invite migration).
    init(clickID: UUID, viewerIsAdmin: Bool, clickName: String,
         inviterDisplayName: String?, sealInviterName: @escaping () async -> String?,
         model: ClickMembersModel, seededInviteToken: String) {
        self.clickID = clickID
        self.viewerIsAdmin = viewerIsAdmin
        self.clickName = clickName
        self.inviterDisplayName = inviterDisplayName
        self.sealInviterName = sealInviterName
        self._model = ObservedObject(wrappedValue: model)
        self._inviteToken = State(initialValue: seededInviteToken)
    }
    #endif

    var body: some View {
        CollectionSubscreen(
            title: "Members",
            // ADD-AT-TOP = "Create an Invite" — that IS how you add a member (#5, the old standalone
            // Invite section's action folded in). Admin-only. Once minted, the controls below replace the
            // single button with Share + Revoke.
            addLabel: (viewerIsAdmin && inviteToken == nil) ? "Create an Invite" : nil,
            addSystemImage: "envelope",
            addAction: (viewerIsAdmin && inviteToken == nil) ? { runCreateInvite() } : nil,
            addDisabled: isCreatingInvite
        ) {
            // Once an invite exists, its Share + Revoke controls sit at the top (where the create button
            // was) — still the member-adding affordance, just in its "outstanding" state.
            if viewerIsAdmin, let token = inviteToken {
                Section {
                    ShareLink(item: InviteLinks.shareMessage(token: token, clickName: clickName,
                                                             inviterName: inviterDisplayName)) {
                        Label("Share invite", systemImage: "square.and.arrow.up")
                    }
                    Button("Revoke this invite", role: .destructive) { confirmRevoke = true }
                } footer: {
                    Text("Anyone with the link can join this Click as a member. It doesn't bring their people in — opting someone in is a separate step they take themselves.")
                        .font(.caption)
                }
                .cardSurface()
            }

            Section {
                switch model.state {
                case .loading:
                    HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                        Button("Try again") { Task { await model.load() } }
                    }
                case .loaded(let members):
                    if members.isEmpty {
                        Text("No one's in this Click yet.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        ForEach(members) { member in
                            memberRow(member)
                        }
                    }
                }
            }
            .cardSurface()
        }
        .task { await model.load() }
        // A failed admin change fails loud; the member's flag is unchanged so the admin can retry.
        .alert("Couldn't update that",
               isPresented: Binding(get: { model.changeFailure != nil },
                                    set: { if !$0 { model.changeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.changeFailure ?? "")
        }
        // REVOKE INVITE confirm — honest about the one-sided effect: it stops NEW joins, it does not
        // remove anyone already in (revocation is forward-only).
        .confirmationDialog("Revoke this invite?",
                            isPresented: $confirmRevoke, titleVisibility: .visible) {
            Button("Revoke", role: .destructive) { runRevoke() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The link stops working, so no one new can join with it. It doesn't remove anyone who already joined.")
        }
        // A failed create / revoke fails loud, on its own alert so the message is exact.
        .alert("Couldn't do that",
               isPresented: Binding(get: { inviteFailure != nil },
                                    set: { if !$0 { inviteFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(inviteFailure ?? "")
        }
    }

    /// One member: name + "(you)" marker, the rights tags, and (for an admin viewer, on another member's
    /// row) the admin toggle with a spinner while its own change is in flight.
    @ViewBuilder private func memberRow(_ member: ClickMembersModel.Member) -> some View {
        let isChangingThis = model.changing == member.accountID
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(member.displayName).font(.body)
                if member.isSelf {
                    Text("(you)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if isChangingThis { ProgressView() }
            }
            HStack(spacing: 6) {
                ForEach(rightsTags(member), id: \.self) { tag in
                    RightsTag(text: tag)
                }
                if rightsTags(member).isEmpty {
                    Text("Member").font(.caption2).foregroundStyle(.secondary)
                }
            }
            // The one governance control: an admin can grant/revoke another member's admin (never their
            // own — a self-revoke could lock the only admin out). A non-admin viewer sees no control.
            if model.viewerIsAdmin && !member.isSelf {
                Button(member.isAdmin ? "Remove admin" : "Make admin") {
                    Task { await model.setAdmin(member.accountID, to: !member.isAdmin) }
                }
                .font(.callout)
                .buttonStyle(.bordered)
                .disabled(model.changing != nil)
            }
        }
        .padding(.vertical, 2)
    }

    /// The member's rights as short text tags, in a stable order. "Enrolled" is out of scope for now.
    private func rightsTags(_ member: ClickMembersModel.Member) -> [String] {
        var tags: [String] = []
        if member.isAdmin { tags.append("Admin") }
        if member.canCapture { tags.append("Capturer") }
        return tags
    }

    // MARK: - Invite actions (folded in from the old standalone Invite section)

    /// Mint an invite token (admin-gated RPC) and reveal the Share + Revoke controls. Fails loud. Best-
    /// effort server-blind inviter name (migration 0027 / design §3.4): seal the inviter's OWN name under
    /// this Click's group key so the invitee sees who invited them; a seal failure just omits it.
    private func runCreateInvite() {
        guard !isCreatingInvite else { return }
        isCreatingInvite = true
        Task {
            defer { isCreatingInvite = false }
            do {
                let inviterNameCiphertextBase64 = await sealInviterName()
                inviteToken = try await Backend.api.createInvite(
                    clickID: clickID,
                    inviterNameCiphertextBase64: inviterNameCiphertextBase64)
                Haptics.tap()
            } catch {
                inviteFailure = "Couldn't create an invite. Check your connection and try again."
            }
        }
    }

    /// Revoke the outstanding invite token (admin-gated). On success the affordance returns to "Create an
    /// Invite". Fails loud — a failed revoke leaves the token in place and says so.
    private func runRevoke() {
        guard let token = inviteToken else { return }
        Task {
            do {
                try await Backend.api.revokeInvite(token: token)
                inviteToken = nil
            } catch {
                inviteFailure = "Couldn't revoke that invite right now. Try again in a moment."
            }
        }
    }
}

/// A small monochrome rights tag — a stroked capsule around short text, no colour (house rule: state via
/// shape + weight, never hue). Mirrors the `ExposurePill` "admin" marker so the surfaces read as one family.
struct RightsTag: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(Capsule().stroke(.secondary, lineWidth: 0.75))
    }
}
