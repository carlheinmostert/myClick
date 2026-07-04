import SwiftUI

/// **Members** through the shared List-Item Pattern — WHO is in this Click and what each is allowed to do
/// (Clicks UX wave-2 #4). A member is an ACCOUNT with a relationship to the Click; deliberately distinct
/// from "Recognised people" (the opted-in persons) so the two nouns are never conflated.
///
///   * `ClickMembersRow` — the call-site row ("Members [n]", description in the card, a chevron). Owns the
///     members model AND (for an admin) the pending-members model, loading both on appear so the count is
///     live and the pending count drives the row's attention badge.
///   * `ClickMembersSubscreen` — the subscreen: "Create an Invite" at the TOP (that IS how you add a
///     member — the old standalone Invite section folds in here), then any accounts WAITING to be let in
///     (each a row with Approve / Reject — the old "Pending members" queue folded in here), then the
///     active members. An admin viewer sees each other member's role pills with inline revoke (X on
///     Admin / Photographer), a plain "Make admin" grant when absent, and "Remove from Click" below.
///
/// Each row shows the member's decrypted name (E2EE at rest, migration 0027 — fail-closed to a neutral
/// "Member <id-stub>"); compact monochrome rights tags (Admin / Capturer). Monochrome (blue = the invite
/// action; never colour for state); both orientations.

// MARK: - Call-site row

struct ClickMembersRow: View {
    let clickID: UUID
    /// The Click's category — threaded down so the receive-scope picker can gate the "Everything" segment
    /// (it's staff/admin-only for a school Click; mirrors `StreamClick.allowsEverythingScope`).
    let category: ClickCategory
    let viewerAccountID: UUID?
    let viewerIsAdmin: Bool
    /// The Click's decrypted name — for the invite share message.
    let clickName: String
    /// The viewer's own display name for the invite (server-blind, travels in the link).
    let inviterDisplayName: String?
    /// Seal the inviter's display name under the Click group key for the invite (best-effort). Injected so
    /// the call site keeps owning the crypto seam; the subscreen just calls it.
    let sealInviterName: () async -> String?
    /// Called after a successful admit / reject so the host list can reload its member count.
    var onChanged: () -> Void = {}

    @StateObject private var model: ClickMembersModel
    /// The admit queue for this Click — owned here so the pending count drives the row's attention badge
    /// (the old standalone "Pending members" queue folded into Members). Loaded on appear for an admin
    /// viewer; a non-admin gets an empty list server-side (the badge stays 0) so it's harmless to load.
    @StateObject private var pendingModel: PendingMembersModel

    init(clickID: UUID, category: ClickCategory, viewerAccountID: UUID?, viewerIsAdmin: Bool,
         clickName: String, inviterDisplayName: String?, sealInviterName: @escaping () async -> String?,
         onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.category = category
        self.viewerAccountID = viewerAccountID
        self.viewerIsAdmin = viewerIsAdmin
        self.clickName = clickName
        self.inviterDisplayName = inviterDisplayName
        self.sealInviterName = sealInviterName
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: ClickMembersModel(
            clickID: clickID, selfAccountID: viewerAccountID, viewerIsAdmin: viewerIsAdmin))
        _pendingModel = StateObject(wrappedValue: PendingMembersModel(clickID: clickID))
    }

    #if DEBUG
    /// DEBUG seam: inject a members model (and optionally a pending-members model) already seeded by a fake
    /// so a camera-less rig can render the row + drill-in, including the inline pending-member rows.
    init(clickID: UUID, category: ClickCategory = .peer, viewerIsAdmin: Bool, clickName: String,
         model: ClickMembersModel, pendingModel: PendingMembersModel? = nil) {
        self.clickID = clickID
        self.category = category
        self.viewerAccountID = nil
        self.viewerIsAdmin = viewerIsAdmin
        self.clickName = clickName
        self.inviterDisplayName = nil
        self.sealInviterName = { nil }
        _model = StateObject(wrappedValue: model)
        _pendingModel = StateObject(wrappedValue: pendingModel ?? PendingMembersModel(clickID: clickID))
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
            description: "The people with an account in this Click, and what each can do. A member isn't the same as someone recognised here.",
            // The attention badge counts what the admin owes inside Members: members waiting to be let in
            // PLUS members waiting to be approved as photographers (ADR-0025). Both are approved inside the
            // Members subscreen.
            attentionCount: viewerIsAdmin ? (pendingModel.count + model.captureRequestCount) : 0
        ) {
            ClickMembersSubscreen(
                clickID: clickID, category: category, viewerIsAdmin: viewerIsAdmin, clickName: clickName,
                inviterDisplayName: inviterDisplayName, sealInviterName: sealInviterName,
                model: model, pendingModel: pendingModel, onChanged: onChanged)
        }
        .task { await model.load() }
        // Load the admit queue too (admin-only — a non-admin gets an empty list), so the badge is live.
        .task { if viewerIsAdmin { await pendingModel.load() } }
        // Load the photographer-request queue too (admin-only — a non-admin gets an empty list), so the
        // members badge also counts members waiting to be approved as photographers (ADR-0025).
        .task { if viewerIsAdmin { await model.loadCaptureRequests() } }
    }
}

// MARK: - Subscreen

struct ClickMembersSubscreen: View {
    let clickID: UUID
    /// The Click's category — gates the receive-scope picker's "Everything" segment (staff/admin-only
    /// for a school Click).
    let category: ClickCategory
    let viewerIsAdmin: Bool
    let clickName: String
    let inviterDisplayName: String?
    let sealInviterName: () async -> String?
    /// Called after a successful admit / reject so the host list can reload its member count.
    var onChanged: () -> Void = {}

    @ObservedObject var model: ClickMembersModel
    /// The admit queue — pending accounts waiting to be let in, rendered at the TOP of the list (the old
    /// standalone "Pending members" queue folded in). Admin-only data; a non-admin gets an empty list.
    @ObservedObject var pendingModel: PendingMembersModel

    /// The current invite token, once an admin has minted one (nil = none outstanding). Held locally so
    /// the row flips between "Create an Invite" → the share/revoke controls without a refetch. The Invite
    /// section folded IN here: minting is the Members "Add" action (#5).
    @State private var inviteToken: String?
    @State private var inviteFailure: String?
    @State private var confirmRevoke = false
    @State private var isCreatingInvite = false
    /// Which member governance action is awaiting confirmation (admin revoke, photographer revoke,
    /// or remove from Click). Nil when no sheet is open.
    @State private var pendingMemberAction: PendingMemberAction?

    init(clickID: UUID, category: ClickCategory, viewerIsAdmin: Bool, clickName: String,
         inviterDisplayName: String?, sealInviterName: @escaping () async -> String?,
         model: ClickMembersModel, pendingModel: PendingMembersModel? = nil,
         onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.category = category
        self.viewerIsAdmin = viewerIsAdmin
        self.clickName = clickName
        self.inviterDisplayName = inviterDisplayName
        self.sealInviterName = sealInviterName
        self.onChanged = onChanged
        self._model = ObservedObject(wrappedValue: model)
        self._pendingModel = ObservedObject(wrappedValue: pendingModel ?? PendingMembersModel(clickID: clickID))
    }

    #if DEBUG
    /// DEBUG seam: seed an outstanding invite token so a camera-less rig can render the "Share invite +
    /// Revoke" state without a live `createInvite` (production lacks the durable-invite migration).
    init(clickID: UUID, category: ClickCategory = .peer, viewerIsAdmin: Bool, clickName: String,
         inviterDisplayName: String?, sealInviterName: @escaping () async -> String?,
         model: ClickMembersModel, seededInviteToken: String) {
        self.clickID = clickID
        self.category = category
        self.viewerIsAdmin = viewerIsAdmin
        self.clickName = clickName
        self.inviterDisplayName = inviterDisplayName
        self.sealInviterName = sealInviterName
        self._model = ObservedObject(wrappedValue: model)
        self._pendingModel = ObservedObject(wrappedValue: PendingMembersModel(clickID: clickID))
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
                        .onFrostedBackdrop()
                }
                .cardSurface()
            }

            // WAITING TO BE LET IN — the admit queue, folded in from the old standalone "Pending members"
            // queue. Admin-only, and shown only when someone's actually waiting (an empty queue is noise
            // here — the count already lives as the call-site attention badge). Each row is Approve / Reject;
            // Approve runs the distribute-then-admit orchestration under the hood (PROTOCOL.md §6.2).
            if viewerIsAdmin, case .loaded(let pendingRows) = pendingModel.state, !pendingRows.isEmpty {
                Section {
                    ForEach(pendingRows) { member in
                        // After Approve/Reject, reload BOTH local lists so the member moves immediately:
                        // `model` (the active members list) picks the newly-admitted member up, and
                        // `pendingModel` drops the row + updates the shared attention-badge count. Then
                        // propagate `onChanged` so the Click-detail count refreshes too.
                        PendingMemberApprovalRow(model: pendingModel, member: member,
                            onChanged: {
                                Task { await model.load(); await pendingModel.load() }
                                onChanged()
                            })
                    }
                } header: {
                    Text("Waiting to be let in")
                        .onFrostedBackdrop(.header)
                } footer: {
                    Text("Approving hands them the key so they can take part. Until then they're waiting — they can't see this Click's roster.")
                        .onFrostedBackdrop()
                }
                .cardSurface()
            }

            // WANTS TO BE A PHOTOGRAPHER — the photographer-request queue (ADR-0025). Admin-only, shown
            // only when someone's actually asking. The photographer role is request-and-approve: a member
            // asks to take photos under this Click, and an admin approves or declines here. Each row is
            // Approve / Decline.
            if viewerIsAdmin, !model.captureRequests.isEmpty {
                Section {
                    ForEach(model.captureRequests) { request in
                        captureRequestRow(request)
                    }
                } header: {
                    Text("Wants to be a photographer")
                        .onFrostedBackdrop(.header)
                } footer: {
                    Text("Approving lets them take photos under this Click — their camera recognises this Click's people. It's their choice to ask, and yours to approve.")
                        .onFrostedBackdrop()
                }
                .cardSurface()
            }

            // FAIL LOUD (no silent fallback): if the photographer-request queue FAILED to load, an admin sees
            // an explicit error + Retry rather than a silently-empty queue they'd misread as "no one's asking"
            // — which could leave a real request waiting forever. Admin-only (the queue is admin-gated).
            if viewerIsAdmin, let failure = model.requestsLoadFailure {
                Section {
                    Button {
                        Task { await model.loadCaptureRequests() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle")
                            Text(failure)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("members.photographer-requests.load-failed")
                    .accessibilityHint("Tap to try loading the photographer-request queue again.")
                } header: {
                    Text("Wants to be a photographer")
                        .onFrostedBackdrop(.header)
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
        // Keep the admit queue live in the subscreen too (admin-only — a non-admin gets an empty list).
        .task { if viewerIsAdmin { await pendingModel.load() } }
        // Keep the photographer-request queue live too (admin-only — a non-admin gets an empty list).
        .task { if viewerIsAdmin { await model.loadCaptureRequests() } }
        // A failed admit / reject fails loud (no silent fallback): the member stays pending and we say so.
        .alert("Couldn't do that",
               isPresented: Binding(get: { pendingModel.admitFailure != nil },
                                    set: { if !$0 { pendingModel.admitFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(pendingModel.admitFailure ?? "")
        }
        // A failed admin change fails loud; the member's flag is unchanged so the admin can retry.
        .alert("Couldn't update that",
               isPresented: Binding(get: { model.changeFailure != nil },
                                    set: { if !$0 { model.changeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.changeFailure ?? "")
        }
        // A failed receive-scope change fails loud; the picker reverts to the prior value (the model did
        // that already) and we say so — e.g. the server rejected "Everything" for an ordinary member.
        .alert("Couldn't change that",
               isPresented: Binding(get: { model.scopeFailure != nil },
                                    set: { if !$0 { model.scopeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.scopeFailure ?? "")
        }
        // A failed "request to be a photographer" fails loud; the viewer's own row reverts (the model did
        // that already) and we say so.
        .alert("Couldn't do that",
               isPresented: Binding(get: { model.requestFailure != nil },
                                    set: { if !$0 { model.requestFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.requestFailure ?? "")
        }
        // A failed approve/decline of a photographer request fails loud; the request stays in the queue so
        // the admin can retry.
        .alert("Couldn't do that",
               isPresented: Binding(get: { model.decisionFailure != nil },
                                    set: { if !$0 { model.decisionFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.decisionFailure ?? "")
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
        // A failed member removal fails loud; the row stays and the admin can retry.
        .alert("Couldn't remove them",
               isPresented: Binding(get: { model.removeFailure != nil },
                                    set: { if !$0 { model.removeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.removeFailure ?? "")
        }
        // Member governance confirmations — admin revoke, photographer revoke, remove from Click.
        .confirmationDialog(
            pendingMemberAction?.title ?? "",
            isPresented: Binding(get: { pendingMemberAction != nil },
                                 set: { if !$0 { pendingMemberAction = nil } }),
            titleVisibility: .visible
        ) {
            if let action = pendingMemberAction {
                Button(action.confirmLabel, role: action.isDestructive ? .destructive : nil) {
                    runConfirmedMemberAction(action)
                }
                Button("Cancel", role: .cancel) { pendingMemberAction = nil }
            }
        } message: {
            if let action = pendingMemberAction {
                Text(action.message)
            }
        }
    }

    /// One member: name + "(you)" marker, the rights tags (revocable by an admin on another member's
    /// row), governance actions, and receive-scope controls.
    @ViewBuilder private func memberRow(_ member: ClickMembersModel.Member) -> some View {
        let isBusy = model.changing == member.accountID || model.removing == member.accountID
        let canGovern = model.viewerIsAdmin && !member.isSelf
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(member.displayName).font(.body)
                if member.isSelf {
                    Text("(you)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if isBusy { ProgressView() }
            }
            HStack(spacing: 6) {
                if member.isAdmin {
                    RightsTag(text: "Admin", revocable: canGovern) {
                        pendingMemberAction = .revokeAdmin(member)
                    }
                }
                if member.canCapture {
                    RightsTag(text: "Photographer", revocable: canGovern) {
                        pendingMemberAction = .revokePhotographer(member)
                    }
                }
                if !member.isAdmin && !member.canCapture {
                    Text("Member").font(.caption2).foregroundStyle(.secondary)
                }
            }
<<<<<<< HEAD
            // The one governance control: an admin can grant/revoke another member's admin (never their
            // own — a self-revoke could lock the only admin out). A non-admin viewer sees no control.
            if model.viewerIsAdmin && !member.isSelf {
                Button {
                    Task { await model.setAdmin(member.accountID, to: !member.isAdmin) }
                } label: {
                    // Label-scoped `.primary`: `.foregroundStyle` on the `Button` itself is ignored by
                    // `.plain` on dark card plates — the text inherits `CardSurfacePalette.panel` tint.
                    Text(member.isAdmin ? "Remove admin" : "Make admin")
                        .font(.callout)
                        .foregroundStyle(.primary)
||||||| parent of da19b873 (feat(clicks): admin revoke photographer, admin role, and remove member)
            // The one governance control: an admin can grant/revoke another member's admin (never their
            // own — a self-revoke could lock the only admin out). A non-admin viewer sees no control.
            if model.viewerIsAdmin && !member.isSelf {
                Button(member.isAdmin ? "Remove admin" : "Make admin") {
                    Task { await model.setAdmin(member.accountID, to: !member.isAdmin) }
=======
            // Grant admin when absent — explicit text action (revoke stays on the pill X).
            if canGovern && !member.isAdmin {
                Button("Make admin") {
                    Task { await model.setAdmin(member.accountID, to: true) }
>>>>>>> da19b873 (feat(clicks): admin revoke photographer, admin role, and remove member)
                }
<<<<<<< HEAD
                .buttonStyle(.plain)
                .disabled(model.changing != nil)
||||||| parent of da19b873 (feat(clicks): admin revoke photographer, admin role, and remove member)
                .font(.callout)
                .buttonStyle(.bordered)
                .disabled(model.changing != nil)
=======
                .font(.callout)
                .buttonStyle(.borderless)
                .disabled(model.changing != nil || model.removing != nil)
            }
            // Remove from Click — destructive text action below the tags, not on the pills.
            if canGovern {
                Button("Remove from Click", role: .destructive) {
                    pendingMemberAction = .removeFromClick(member)
                }
                .font(.callout)
                .buttonStyle(.borderless)
                .disabled(model.changing != nil || model.removing != nil)
>>>>>>> da19b873 (feat(clicks): admin revoke photographer, admin role, and remove member)
            }

            // PHOTOGRAPHER ROLE — request-and-approve (ADR-0025). On the viewer's OWN row, when they're not
            // already a photographer: ask to become one (an admin then approves it in the queue above). A
            // request never grants the role itself — so once asked, the row shows a plain "waiting" note.
            if member.isSelf && !member.canCapture {
                captureRequestAffordance(member)
            }

            // RECEIVE SCOPE (migration 0052). The viewer's OWN row gets an editable segmented picker —
            // what they want to receive from this Click's stream. Another member's row, to an admin viewer,
            // shows their scope read-only (no control — receive scope is a self-only choice, set_receive_scope
            // is caller-scoped). A non-admin viewer sees only their own row's picker.
            if member.isSelf {
                receiveScopeControl(member)
            } else if model.viewerIsAdmin {
                HStack(spacing: 6) {
                    Text("Receives").font(.caption).foregroundStyle(.secondary)
                    Text(Self.receiveScopeLabel(member.receiveScope))
                        .font(.caption.weight(.medium))
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// The viewer's own editable receive-scope picker. A segmented control over Off / MyFamily /
    /// Everything; the "Everything" segment appears only when this viewer may pick it (`allowsEverything`),
    /// mirroring `StreamClick.allowsEverythingScope` — a non-staff member of a school Click never sees it
    /// (the server also rejects it). The binding writes through `model.setReceiveScope` (optimistic +
    /// fail-loud revert); the picker disables while a write is in flight.
    @ViewBuilder private func receiveScopeControl(_ member: ClickMembersModel.Member) -> some View {
        // The "Everything" segment shows when this viewer may pick it (mirrors `allowsEverythingScope`):
        // any non-school Click, or — in a school Click — a staff/admin or a capturer. It also stays shown
        // when the current scope IS already `.all` (a stale grant after a demotion), so the segmented
        // picker always has a tag matching the selection rather than rendering nothing-selected.
        let allowsEverything = (category != .school) || viewerIsAdmin || member.canCapture
        let showsEverything = allowsEverything || member.receiveScope == .all
        let binding = Binding<ReceiveScope>(
            get: { member.receiveScope },
            set: { newScope in Task { await model.setReceiveScope(newScope) } }
        )
        VStack(alignment: .leading, spacing: 4) {
            Text("What you receive here").font(.caption).foregroundStyle(.secondary)
            Picker("What you receive here", selection: binding) {
                Text("Off").tag(ReceiveScope.off)
                Text("My family").tag(ReceiveScope.mine)
                if showsEverything {
                    Text("Everything").tag(ReceiveScope.all)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(model.changingScope)
        }
        .padding(.top, 2)
    }

    /// A receive scope as a short read-only label (the other-member admin view).
    private static func receiveScopeLabel(_ scope: ReceiveScope) -> String {
        switch scope {
        case .off:  return "Off"
        case .mine: return "My family"
        case .all:  return "Everything"
        }
    }

    /// The viewer's OWN photographer-role affordance (ADR-0025). When they haven't asked yet, a plain text
    /// button to request it; once asked, a quiet "waiting for an admin" note (a request never grants the
    /// role — only an admin's approval does). A declined request shows the button again so they can re-ask.
    /// Plain "photographer" language; the blue action accent for the request button.
    @ViewBuilder private func captureRequestAffordance(_ member: ClickMembersModel.Member) -> some View {
        switch member.captureRequestState {
        case .requested:
            HStack(spacing: 6) {
                if model.requestingRole { ProgressView() }
                Text("Asked to be a photographer — waiting for an admin")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        case .none, .declined, .approved:
            // `.approved` shouldn't reach here (an approved member has canCapture = true, so the affordance
            // is hidden), but if it ever does we still offer the button rather than render nothing.
            Button("Request to be a photographer") {
                Task { await model.requestCapture() }
            }
            .font(.callout)
            .buttonStyle(.borderless)
            .disabled(model.requestingRole)
            .padding(.top, 2)
        }
    }

    /// One member asking to be a photographer, in the admin's approve/decline queue (ADR-0025): their name
    /// (decrypted on-device, fail-closed to the id-stub), and **Decline** / **Approve**. While a decision
    /// is in flight every request row's buttons disable (one at a time). Plain text buttons — Approve in
    /// the blue action accent, Decline in destructive red — matching the pending-member row.
    @ViewBuilder private func captureRequestRow(_ request: ClickMembersModel.CaptureRequest) -> some View {
        let isDecidingThis = model.decidingRequest == request.accountID
        let busy = model.decidingRequest != nil
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(request.displayName).font(.body).foregroundStyle(.primary)
                Text("Wants to take photos here").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 24) {
                Spacer()
                if isDecidingThis {
                    ProgressView()
                } else {
                    Button("Decline", role: .destructive) {
                        Task { await model.declineRequest(request.accountID) }
                    }
                    .buttonStyle(.borderless)
                    .disabled(busy)
                    Button("Approve") {
                        Task { await model.approveRequest(request.accountID) }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .disabled(busy)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// Run the confirmed member governance action after the admin confirms in the sheet.
    private func runConfirmedMemberAction(_ action: PendingMemberAction) {
        pendingMemberAction = nil
        switch action {
        case .revokeAdmin(let member):
            Task { await model.setAdmin(member.accountID, to: false) }
        case .revokePhotographer(let member):
            Task { await model.revokeCapture(member.accountID) }
        case .removeFromClick(let member):
            Task {
                await model.removeMember(member.accountID)
                onChanged()
            }
        }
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

/// A member governance action awaiting admin confirmation before it runs.
private enum PendingMemberAction {
    case revokeAdmin(ClickMembersModel.Member)
    case revokePhotographer(ClickMembersModel.Member)
    case removeFromClick(ClickMembersModel.Member)

    var title: String {
        switch self {
        case .revokeAdmin:       return "Remove admin rights?"
        case .revokePhotographer: return "Remove photographer role?"
        case .removeFromClick:   return "Remove from Click?"
        }
    }

    var message: String {
        let name = member.displayName
        switch self {
        case .revokeAdmin:
            return "\(name) will no longer be able to manage this Click. They stay a member unless you remove them."
        case .revokePhotographer:
            return "\(name) won't be able to take photos under this Click anymore. Photos they already took stay where they are."
        case .removeFromClick:
            return "\(name) will lose access to this Click's roster and future photos. Revocation is forward-only — we can't reach into photos already in their library."
        }
    }

    var confirmLabel: String {
        switch self {
        case .revokeAdmin:       return "Remove admin"
        case .revokePhotographer: return "Remove photographer"
        case .removeFromClick:   return "Remove from Click"
        }
    }

    var isDestructive: Bool {
        if case .removeFromClick = self { return true }
        return false
    }

    private var member: ClickMembersModel.Member {
        switch self {
        case .revokeAdmin(let m), .revokePhotographer(let m), .removeFromClick(let m): return m
        }
    }
}

/// A small monochrome rights tag — a stroked capsule around short text, optionally with an inline X for
/// admin revoke. No colour (house rule: state via shape + weight, never hue). Mirrors the `ExposurePill`
/// "admin" marker so the surfaces read as one family.
struct RightsTag: View {
    let text: String
    var revocable: Bool = false
    var onRevoke: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
            if revocable, let onRevoke {
                Button(action: onRevoke) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color(.systemGray5)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(text.lowercased()) role")
            }
        }
        .font(.caption2.weight(.semibold))
        .padding(.leading, 8)
        .padding(.trailing, revocable ? 4 : 8)
        .padding(.vertical, 3)
        .overlay(Capsule().stroke(.secondary, lineWidth: 0.75))
    }
}
