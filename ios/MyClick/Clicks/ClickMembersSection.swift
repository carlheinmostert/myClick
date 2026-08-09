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
///     active members. An admin viewer sees each other member's "Make / Remove admin" toggle inline.
///
/// Each row shows the member's decrypted name (E2EE at rest, migration 0027 — fail-closed to a neutral
/// "Member <id-stub>"); compact monochrome rights tags (Admin / Photographer). Monochrome (blue = the
/// invite action; never colour for state); both orientations.
///
/// **The VIEWER's own photographer role is not here.** It moved out to the Photography section on Click
/// detail (`ClickDetailPhotographySection`), as a three-state toggle beside their other personal dials —
/// being a photographer is a fact about you, not about the member list, and in here it was two taps down.
/// What stays is everything about OTHER members: the admin's approve/decline queue, and the "Photographer"
/// rights tag.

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

    @Environment(\.scenePhase) private var scenePhase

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
        // RETURN-TO-FOREGROUND RELOAD. Installed HERE, on the call-site row, not on the subscreen —
        // this row stays mounted for as long as the Click's detail screen is on screen, including
        // while the subscreen is pushed on top of it, and the two models are SHARED by both. So one
        // observer covers both surfaces and cannot double-fire. Same `scenePhase` idiom as
        // `MyClicksHubView`; there is no `willEnterForeground` / `NotificationCenter` use anywhere in
        // this app, and `scenePhase` is what all seven existing lifecycle observers use.
        //
        // This is also what makes the attention badge honest after a spell in the background: without
        // it, an admin who backgrounded the app while a request arrived came back to a stale count.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await refreshQueues() }
        }
    }

    /// The two admin queues, re-read without disturbing anything on screen. Deliberately NOT
    /// `model.load()`: that one shows a spinner, re-runs a Secure-Enclave name write, and decrypts every
    /// member — on an 800-parent school Click that is the wrong instrument entirely, and the reported
    /// defect is only ever about REQUESTS arriving. The full member list changes when an admin acts, and
    /// every one of those paths already reloads it.
    private func refreshQueues() async {
        guard viewerIsAdmin else { return }
        guard !model.isBusy, !pendingModel.isBusy else { return }
        await pendingModel.refresh()
        await model.loadCaptureRequests()
    }
}

// MARK: - Subscreen

struct ClickMembersSubscreen: View {

    /// How often an admin's two request queues are re-read while this screen is open, in seconds.
    ///
    /// Ten, and the number is a judgement rather than a default. A tick is two RPCs that return nothing
    /// in the steady state, zero Secure-Enclave decrypts, and — because both assignments are
    /// change-guarded — zero SwiftUI invalidations when nothing has changed. Against the heat finding
    /// that put a ~1/second ceiling on the frosted backdrop (test C13), this is an order of magnitude
    /// clear, and it is network-idle rather than GPU work. Faster buys nothing on a queue whose real
    /// events are minutes apart; much slower and an admin standing next to the person who just asked
    /// gives up and backs out, which is the behaviour this exists to remove.
    static let queuePollInterval = 10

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
    @Environment(\.scenePhase) private var scenePhase

    @State private var inviteToken: String?
    @State private var inviteFailure: String?
    // X45 — the invite REVOKE arm-then-confirms inline (no modal dialog), so its old `confirmRevoke` flag
    // is gone; `runRevoke()` is called directly from the inline confirm row.
    @State private var isCreatingInvite = false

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
                    // X45 — arm-then-confirm INLINE (no modal popup): first tap arms, second tap revokes.
                    InlineConfirmButton(
                        title: "Revoke this invite",
                        confirmVerb: "revoke",
                        message: "The link stops working, so no one new can join with it. It doesn't remove anyone who already joined.",
                        accessibilityID: "revoke-invite",
                        action: { runRevoke() })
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
                        // Opaque blue fill + white label: a tint-following style would inherit the
                        // `.tint(CardSurfacePalette.panel)` that `translucentCardList()` puts in the
                        // environment for the nav bar and render this near-black on the near-black card
                        // plate. Content-width — an inline recovery, not the screen's main action.
                        Button("Try again") { Task { await model.load() } }
                            .buttonStyle(StableProminentButtonStyle(expandsToFullWidth: false))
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
        // PULL TO REFRESH — the manual answer, for everyone. `.refreshable` reaches the `List` inside
        // `CollectionSubscreen` through the environment, so it attaches here without touching the shared
        // scaffold that Recognised people and Places also use.
        .refreshable {
            await model.refresh()
            await refreshQueues()
        }
        // THE POLL — the automatic answer, for an admin watching the screen. The reported defect is that
        // a request arriving while the admin sits here is invisible until they back out and re-enter.
        //
        // `.task(id:)` rather than a `Timer`: SwiftUI cancels it on disappearance AND on every id
        // change, so there is no `invalidate()` anyone can forget — the three `Timer.scheduledTimer`
        // uses elsewhere in this app all carry that burden by hand. Keying the id on `scenePhase` is
        // load-bearing and not cosmetic: `@Environment` values captured inside a long-lived task closure
        // are SNAPSHOTS and never update, so a loop that read `scenePhase` from inside itself would
        // happily keep polling through backgrounding. Keyed this way, backgrounding cancels the loop and
        // returning restarts it — which also delivers an immediate first read on return.
        .task(id: scenePhase) {
            guard viewerIsAdmin, scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.queuePollInterval))
                if Task.isCancelled { return }
                await refreshQueues()
            }
        }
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
        // A failed approve/decline of a photographer request fails loud; the request stays in the queue so
        // the admin can retry.
        .alert("Couldn't do that",
               isPresented: Binding(get: { model.decisionFailure != nil },
                                    set: { if !$0 { model.decisionFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.decisionFailure ?? "")
        }
        // RESTORE ACCESS (#495) — both outcomes are alerted, and the SUCCESS one is not decoration.
        // Re-keying changes nothing the admin can see: the member is on another phone, and this screen
        // looks identical afterwards. Without a confirmation the admin cannot tell a working fix from a
        // silent no-op, and would keep tapping.
        .alert("Couldn't send their key",
               isPresented: Binding(get: { model.reKeyFailure != nil },
                                    set: { if !$0 { model.reKeyFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.reKeyFailure ?? "")
        }
        .alert("Key sent",
               isPresented: Binding(get: { model.reKeyDone != nil },
                                    set: { if !$0 { model.reKeyDone = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.reKeyDone ?? "")
        }
        // X45 — REVOKE INVITE confirms INLINE now (the arm-then-confirm row above), so there is no modal
        // confirmation dialog here.
        //
        // The PHOTOGRAPHER EMAIL DISCLOSURE moved out with the affordance it gated — it now lives on
        // `ClickDetailPhotographySection`, where the viewer's own role does, and it appears BOTH ways
        // there: as this same consent gate on the way in, and as a permanent line while the role is held.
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
    /// row) the admin toggle with a spinner while its own change is in flight. Personal streaming prefs
    /// live on Click detail's Streaming section.
    /// The two admin queues, re-read without disturbing anything on screen — the body of both
    /// pull-to-refresh and the poll. Skips entirely while a write is in flight: `approveRequest` and
    /// `admit` both drop the decided row LOCALLY and then re-read, so a refresh landing between those
    /// two reads the server before the change is visible and re-adds a row the admin has just cleared.
    /// It would vanish again a moment later, which reads as an approval that failed.
    private func refreshQueues() async {
        guard viewerIsAdmin else { return }
        guard !model.isBusy, !pendingModel.isBusy else { return }
        await pendingModel.refresh()
        await model.loadCaptureRequests()
    }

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
                Button {
                    Task { await model.setAdmin(member.accountID, to: !member.isAdmin) }
                } label: {
                    // Explicit `.primary` so the label renders white on the dark card plate under the
                    // forced dark colorScheme.
                    //
                    // This is scoped to the label purely as a style choice — NOT because button-scoped
                    // would fail. An earlier note here claimed `.foregroundStyle` on the `Button` is
                    // "ignored by `.plain`" and that the text inherits the `CardSurfacePalette.panel`
                    // tint; both halves are wrong. `.plain` is precisely the style that does NOT consult
                    // `.tint` (that is `.automatic` / `.borderless`), and button-scoped `.foregroundStyle`
                    // does reach a `.plain` label — the "Approve" button in `captureRequestRow(_:)` below
                    // relies on exactly that and renders correctly. Either placement works here.
                    Text(member.isAdmin ? "Remove admin" : "Make admin")
                        .font(.callout)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .disabled(model.changing != nil)

                // RE-SEND THEIR KEY (#495) — the remedy the app never had. (An earlier note here claimed
                // the fail-loud orphan banner "has always promised" this; it did not — until the banner
                // was re-pointed alongside this relabel it sent members to "re-join, or have an admin
                // re-admit you", which is the full-rotation path this button exists to REPLACE. See
                // `ViewfinderModel.orphanedClickBanner`.)
                //
                // A member who reinstalled or moved phone minted a fresh Enclave key, so
                // every wrap sealed to their old one is dead and this Click silently stops recognising
                // anyone for them. Until now the only route was remove-then-re-invite, which rotates
                // the key for everybody. This re-wraps the CURRENT key to their CURRENT key: one wrap,
                // no rotation, nobody else touched.
                //
                // Always shown rather than gated on a "looks broken" signal, deliberately: the admin's
                // phone cannot see whether another phone can open its wraps — that is only knowable on
                // the member's device. Offering it conditionally would mean guessing, and guessing
                // wrong hides the only fix. It is idempotent, so an unnecessary tap costs nothing.
                Button {
                    Task { await model.reKeyMember(member.accountID) }
                } label: {
                    HStack(spacing: 6) {
                        Text("Re-send their key")
                            .font(.callout)
                            .foregroundStyle(.primary)
                        if model.reKeying == member.accountID { ProgressView() }
                    }
                }
                .buttonStyle(.plain)
                .disabled(model.reKeying != nil)
                .accessibilityIdentifier("restore-member-access")
            }

            // The viewer's OWN photographer role is NOT here any more. It moved out to the **Photography**
            // section on Click detail (`ClickDetailPhotographySection`), as a three-state toggle beside
            // the viewer's other personal dials — being a photographer is a fact about you, not about the
            // member list, and it was two taps down in here. The admin's approve/decline QUEUE and the
            // "Photographer" rights tag stay: those are facts about OTHER members, which is what this
            // surface is for.

            // RECEIVE SCOPE — read-only on another member's row for an admin viewer only.
            // The viewer's own receive scope + notifications live under Streaming on Click detail.
            if !member.isSelf && model.viewerIsAdmin {
                HStack(spacing: 6) {
                    Text("Receives").font(.caption).foregroundStyle(.secondary)
                    Text(ClickMembersModel.receiveScopeLabel(member.receiveScope))
                        .font(.caption.weight(.medium))
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// One member asking to be a photographer, in the admin's approve/decline queue (ADR-0025): their name
    /// (decrypted on-device, fail-closed to the id-stub), and **Decline** / **Approve**. While a decision
    /// is in flight every request row's buttons disable (one at a time). Plain text buttons — Approve in
    /// the ordinary white row text, Decline in destructive red — matching the other two pending queues.
    ///
    /// Wears the shared `PendingApprovalRowLayout`: the actions sit on the SAME row as the name and
    /// vertically centred against it, re-flowing beneath it (and finally to one action per line) only where
    /// the name would collapse to a bare ellipsis or the labels would hyphen-break. This is the TIGHTEST of
    /// the three queues — "Decline"/"Approve" is a wider pair than the other two's "Reject"/"Approve" — so
    /// it hands off to the stacked shapes a step earlier than they do.
    @ViewBuilder private func captureRequestRow(_ request: ClickMembersModel.CaptureRequest) -> some View {
        let isDecidingThis = model.decidingRequest == request.accountID
        let busy = model.decidingRequest != nil
        PendingApprovalRowLayout(
            title: request.displayName,
            subtitle: "Wants to take photos here",
            isBusy: isDecidingThis
        ) {
            Button("Decline", role: .destructive) {
                Task { await model.declineRequest(request.accountID) }
            }
            .buttonStyle(.borderless)
            .disabled(busy)
        } approve: {
            Button("Approve") {
                Task { await model.approveRequest(request.accountID) }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .disabled(busy)
        }
        .padding(.vertical, 2)
    }

    /// The member's rights as short text tags, in a stable order. "Enrolled" is out of scope for now.
    /// The capture right reads "Photographer" to the user (the canCapture identifier is unchanged) —
    /// it's the plainer, warmer word for "this person takes the photos under this Click".
    private func rightsTags(_ member: ClickMembersModel.Member) -> [String] {
        var tags: [String] = []
        if member.isAdmin { tags.append("Admin") }
        if member.canCapture { tags.append("Photographer") }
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
