import SwiftUI
import RecognitionKit

/// One Click's detail screen (Plan 2): the name as an inline-rename field (dashed underline,
/// auto-commit on focus-out, no Save button — the house rule), a read-only type badge, the
/// member **count**, and a danger zone (Leave / Archive). Monochrome throughout — state reads
/// via words and weight, never colour.
///
/// **Member names are deferred.** This shows the count from `list_my_clicks`; a *named* roster
/// waits on the account-identity decision (recorded for Carl). The Invite section is Plan 3 —
/// see the marker below.
struct ClickDetailView: View {
    let clickID: UUID
    let category: ClickCategory
    let isAdmin: Bool
    let memberCount: Int
    /// Whether this is the account's own family Click. A family Click can't be "left" in a way
    /// that makes sense yet (it is the recognition home), so Leave is hidden for it; Archive
    /// stays admin-only as everywhere.
    let isFamily: Bool
    /// Whether the account is an ACTIVE member of this Click (membership state == active). Gates the
    /// "Bring someone in" entry: a pending / left / removed membership holds no group key, so it can't
    /// run a cross-Click opt-in. A just-created Click (the creator) is active by construction.
    let isActiveMember: Bool

    /// Called after a successful rename / leave / archive so the parent list reloads its data.
    var onChange: () -> Void = {}

    /// The guardian's enrolled children — the pick list for "Bring someone in". Defaults to the live
    /// local roster; injectable so a rig / test can seed it. A non-family Click the member belongs to
    /// is where this matters (their family Click already recognises their kids).
    var enrolledChildren: () -> [EnrolledPerson] = { RosterStore.production().all() }

    @EnvironmentObject private var session: AuthSessionModel

    /// Convenience init from a browse-list row. `enrolledChildren` is threaded so the opt-in picker
    /// reads the ACTIVE account's roster (the viewfinder hands in the shared `RosterStore`); it
    /// defaults to the live local roster, matching the property default for the single-account case.
    ///
    /// `decryptedName` is the Click name the list model already decrypted on-device (the Click name is
    /// E2EE at rest, migration 0023 — `MyClickRow.name` is gone; the wire carries ciphertext). The
    /// rename field shows this real name, never a placeholder. `nil` (a name that failed to decrypt)
    /// falls back to an empty field rather than a leaked stub.
    init(click: MyClickRow, decryptedName: String?, onChange: @escaping () -> Void = {},
         enrolledChildren: @escaping () -> [EnrolledPerson] = { RosterStore.production().all() }) {
        self.clickID = click.clickID
        self.category = click.category
        self.isAdmin = click.isAdmin
        self.memberCount = click.memberCount
        self.isFamily = click.category == .family
        self.isActiveMember = click.state == .active
        self.onChange = onChange
        self.enrolledChildren = enrolledChildren
        let name = decryptedName ?? ""
        _editedName = State(initialValue: name)
        _committedName = State(initialValue: name)
    }

    /// Convenience init for the just-created Click (we know the scalars, not a row yet). The
    /// creator is always the admin and the only member at mint time.
    init(clickID: UUID, name: String, category: ClickCategory,
         isAdmin: Bool = true, memberCount: Int = 1, onChange: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.category = category
        self.isAdmin = isAdmin
        self.memberCount = memberCount
        self.isFamily = category == .family
        self.isActiveMember = true   // the creator is an active member by construction
        self.onChange = onChange
        _editedName = State(initialValue: name)
        _committedName = State(initialValue: name)
    }

    #if DEBUG
    /// Seed the screen with an already-generated invite token so the camera-less invite rig can
    /// render the "Share invite + Revoke" state without a live `createInvite` (production lacks the
    /// durable-invite migration). DEBUG-only; the production inits are untouched.
    init(clickID: UUID, name: String, category: ClickCategory, isAdmin: Bool,
         memberCount: Int, seededInviteToken: String) {
        self.clickID = clickID
        self.category = category
        self.isAdmin = isAdmin
        self.memberCount = memberCount
        self.isFamily = category == .family
        self.isActiveMember = true
        _editedName = State(initialValue: name)
        _committedName = State(initialValue: name)
        _inviteToken = State(initialValue: seededInviteToken)
    }

    /// DEBUG seam: full control over the membership/admin flags + a seeded child list, so a rig can
    /// render the "Bring someone in" entry (and its sheet) camera-less without a live roster.
    init(clickID: UUID, name: String, category: ClickCategory, isAdmin: Bool,
         memberCount: Int, isActiveMember: Bool,
         enrolledChildren: @escaping () -> [EnrolledPerson], onChange: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.category = category
        self.isAdmin = isAdmin
        self.memberCount = memberCount
        self.isFamily = category == .family
        self.isActiveMember = isActiveMember
        self.enrolledChildren = enrolledChildren
        self.onChange = onChange
        _editedName = State(initialValue: name)
        _committedName = State(initialValue: name)
    }
    #endif

    @Environment(\.dismiss) private var dismiss

    /// The live text in the rename field, and the last value we successfully persisted (the one
    /// we revert to on a blank / unchanged / failed edit).
    @State private var editedName: String
    @State private var committedName: String
    @FocusState private var nameFocused: Bool
    @State private var renameFailure: String?

    @State private var confirmLeave = false
    @State private var confirmArchive = false
    @State private var dangerFailure: String?

    /// The current invite token for this Click, once an admin has generated one (nil = none
    /// outstanding). Holding it locally lets us flip the Section between "Create" and
    /// "Share + Revoke" without a refetch. A short-lived, per-screen value — not persisted.
    @State private var inviteToken: String?
    /// A failed create / revoke fails loud here (surfaced via the same alert as the danger zone).
    @State private var inviteFailure: String?
    @State private var confirmRevoke = false

    /// Drives the "Bring someone in" sheet (the cross-Click opt-in). Presented over the detail screen.
    @State private var showOptInChild = false

    var body: some View {
        List {
            // INLINE RENAME (house rule): tap the dashed-underlined name to edit in place, no Save
            // button, auto-persists when focus leaves. Mirrors RosterListView's name block.
            Section("Name") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Name", text: $editedName)
                        .font(.title3)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit { commitName() }
                    DashedUnderline().frame(width: 200)
                    if let renameFailure {
                        Text(renameFailure)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { nameFocused = true }
            }
            // Commit when focus leaves the field (no explicit Save step).
            .onChange(of: nameFocused) { _, focused in
                if !focused { commitName() }
            }

            Section("About") {
                // Type badge — text + weight, never colour (house rule).
                LabeledContent("Type") {
                    Text(Self.categoryLabel(category))
                        .font(.subheadline.weight(.medium))
                }
                LabeledContent("Members") {
                    Text("^[\(memberCount) member](inflect: true)")
                        .foregroundStyle(.secondary)
                }
                if isAdmin {
                    Text("You're an admin of this Click.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }

            // The family Click is implicit plumbing (Clicks UX pass item 2): it's just the account's
            // crypto recognition home, not a shared circle to govern. So a family Click shows ONLY its
            // name + the read-only About — NONE of the management actions below (invite, bring someone
            // in, member admission, approvals, leave, archive). Those are meaningless or harmful for the
            // family Click and the list already filters it out; this guard is the belt-and-braces for
            // any path that still lands here (e.g. a deep link).
            if !isFamily {
                inviteSection

                // MEMBER-only: bring one of your people into this Click (the cross-Click opt-in).
                // Gated on being an ACTIVE member — a pending/left/removed membership can't opt anyone in.
                if isActiveMember {
                    bringSomeoneInSection
                }

                // Admin-only: the queue of accounts who joined by invite and are waiting to be let in.
                // Admitting one hands them the Click's group key (the crypto) and flips them active.
                if isAdmin {
                    PendingMembersSection(clickID: clickID, onAdmitted: onChange)
                }

                // Admin-only: the queue of people a guardian has asked to bring into this Click. Approving
                // adds them to the Click's recognition roster; rejecting declines the request.
                if isAdmin {
                    PendingApprovalsSection(clickID: clickID, onChanged: onChange)
                }

                dangerZone
            }
        }
        .navigationTitle("Click")
        .navigationBarTitleDisplayMode(.inline)
        // LEAVE — self-scoped, for a non-family Click. Honest about the one-way consequence.
        .confirmationDialog("Leave this Click?",
                            isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { runLeave() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll stop sharing and seeing this Click's roster. Photos already taken stay where they are — leaving can't reach into anyone's library.")
        }
        // ARCHIVE — admin-only, reversible. Plain about what it does.
        .confirmationDialog("Archive this Click?",
                            isPresented: $confirmArchive, titleVisibility: .visible) {
            Button("Archive", role: .destructive) { runArchive() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Archiving hides the Click and stops new captures under it. It's reversible — nothing is deleted.")
        }
        // A failed leave / archive fails loud (no silent fallback): the Click is unchanged and we say so.
        .alert("Couldn't do that",
               isPresented: Binding(get: { dangerFailure != nil },
                                    set: { if !$0 { dangerFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(dangerFailure ?? "")
        }
        // REVOKE INVITE confirm — honest about the one-sided effect: it stops NEW joins, it does
        // not remove anyone already in (revocation is forward-only).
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
        // THE CROSS-CLICK OPT-IN sheet — bring one of your enrolled children into this Click.
        .sheet(isPresented: $showOptInChild) {
            if let accountID = session.accountID {
                OptInChildView(model: OptInChildModel(
                    targetClickID: clickID,
                    targetClickName: committedName,
                    accountID: accountID,
                    children: enrolledChildren()))
            }
        }
    }

    /// MEMBER-only: the entry point to bring one of your enrolled people into THIS Click (the
    /// cross-Click opt-in). Honest about what it is — it asks; an admin approves before they're
    /// recognised. The caller already guards this against the family Click (your family Click already
    /// recognises your people — there's nothing to opt them INTO). A single row that opens the consent
    /// sheet; no blank form.
    @ViewBuilder private var bringSomeoneInSection: some View {
        Section {
            Button {
                showOptInChild = true
            } label: {
                Label("Bring someone in", systemImage: "person.crop.circle.badge.plus")
            }
        } header: {
            Text("Your people")
        } footer: {
            Text("Opt one of your people into \(committedName). You'll read what it means first, and an admin approves before they're recognised.")
                .font(.caption)
        }
    }

    /// The Invite block — admin-only. Before an invite exists: a single "Create an invite link"
    /// button. After: a `ShareLink` carrying the two-link message (install placeholder + the
    /// `myclick://join?code=<token>` app-link) and a "Revoke this invite" button. Founder-voice,
    /// honest — the link lets someone join this Click *as a member*; it does not opt anyone's
    /// child in (that's a later, deliberate step). Nothing here for a non-admin.
    @ViewBuilder private var inviteSection: some View {
        if isAdmin {
            Section {
                if let token = inviteToken {
                    ShareLink(item: InviteLinks.shareMessage(token: token, clickName: committedName,
                                                             inviterName: myDisplayName)) {
                        Label("Share invite", systemImage: "square.and.arrow.up")
                    }
                    Button("Revoke this invite", role: .destructive) { confirmRevoke = true }
                } else {
                    Button("Create an invite link") { runCreateInvite() }
                }
            } header: {
                Text("Invite")
            } footer: {
                Text("Anyone with the link can join this Click as a member. It doesn't bring their people in — opting someone in is a separate step they take themselves.")
                    .font(.caption)
            }
        }
    }

    /// The Leave / Archive block. Leave is offered for a non-family Click; Archive is admin-only.
    /// An admin-only family Click with neither action shows nothing (no empty Section).
    @ViewBuilder private var dangerZone: some View {
        let showsLeave = !isFamily
        let showsArchive = isAdmin
        if showsLeave || showsArchive {
            Section {
                if showsLeave {
                    Button("Leave this Click", role: .destructive) { confirmLeave = true }
                }
                if showsArchive {
                    Button("Archive this Click", role: .destructive) { confirmArchive = true }
                }
            } header: {
                Text("Danger zone")
            } footer: {
                Text("Revocation is forward-only — we can't reach into photos that are already in someone's library.")
                    .font(.caption)
            }
        }
    }

    // MARK: - Actions

    /// Persist an edited name if it is non-empty and changed; revert otherwise. A failed write
    /// fails loud (a visible message) and reverts the field — never throws into the UI. Mirrors
    /// RosterListView.commitLookName.
    private func commitName() {
        let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != committedName else {
            editedName = committedName   // revert blank / unchanged edits
            renameFailure = nil
            return
        }
        Task {
            do {
                // The Click name is E2EE at rest (migration 0023): re-seal the new name under the
                // Click's group key (recovered from the held wraps) and send CIPHERTEXT. Fail-loud —
                // a seal failure (not a member / no held key) throws and the rename aborts; we never
                // fall back to sending a plaintext Click name.
                let ciphertext = try await Backend.crypto.sealClickName(trimmed, forClick: clickID)
                try await Backend.api.updateClick(
                    clickID: clickID, nameCiphertextBase64: ciphertext.base64EncodedString())
                committedName = trimmed
                editedName = trimmed
                renameFailure = nil
                onChange()
            } catch {
                renameFailure = "Couldn't save that name. Check your connection and try again."
                editedName = committedName
            }
        }
    }

    private func runLeave() {
        Task {
            do {
                try await Backend.api.leaveClick(clickID: clickID)
                onChange()
                dismiss()
            } catch {
                dangerFailure = "Couldn't leave this Click right now. Try again in a moment."
            }
        }
    }

    private func runArchive() {
        Task {
            do {
                try await Backend.api.archiveClick(clickID: clickID)
                onChange()
                dismiss()
            } catch {
                dangerFailure = "Couldn't archive this Click right now. Try again in a moment."
            }
        }
    }

    /// Mint an invite token (admin-gated RPC) and reveal the Share + Revoke controls. Fails loud —
    /// a failed create leaves the section on "Create an invite link" and shows a message.
    ///
    /// Server-blind inviter name (migration 0027 / design §3.4): seal the inviter's OWN display name
    /// under this Click's group key and attach it to the invite, so the invitee can see who invited
    /// them in the preview (they hold the group key from the link, ADR-0011). BEST-EFFORT — a
    /// seal/encode failure just omits the inviter name (the preview shows no inviter); a plaintext
    /// name is never sent (the seal fails loud on a crypto error, which is caught here and skipped).
    private func runCreateInvite() {
        Task {
            do {
                let inviterNameCiphertextBase64 = await sealInviterNameBase64()
                inviteToken = try await Backend.api.createInvite(
                    clickID: clickID,
                    inviterNameCiphertextBase64: inviterNameCiphertextBase64)
                Haptics.tap()
            } catch {
                inviteFailure = "Couldn't create an invite. Check your connection and try again."
            }
        }
    }

    /// The admin's own display name, in cleartext, for the share link's `&i=` param (server-blind —
    /// it travels in the link, never to our server). Resolves the same way as the sealed-name path:
    /// the account's stored "Your name", or the "You" default — never a blank. `nil` only when there's
    /// no signed-in account, in which case the link simply omits the inviter name (fail-soft).
    private var myDisplayName: String? {
        guard let accountID = session.accountID else { return nil }
        return AppSettings.storedDisplayName(forAccount: accountID) ?? AccountProvisioner.defaultDisplayName
    }

    /// Seal the inviter's own display name under this Click's group key, returned as base64 for the
    /// invite. Returns `nil` (fail-soft) if the name can't be sealed (e.g. the group key isn't held);
    /// the invite is still created, just without an inviter name.
    private func sealInviterNameBase64() async -> String? {
        guard let accountID = session.accountID else { return nil }
        let myName = AppSettings.storedDisplayName(forAccount: accountID) ?? AccountProvisioner.defaultDisplayName
        guard let sealed = try? await Backend.crypto.sealInviterName(myName, forClick: clickID) else { return nil }
        return sealed.base64EncodedString()
    }

    /// Revoke the outstanding invite token (admin-gated). On success the section returns to
    /// "Create an invite link". Fails loud — a failed revoke leaves the token in place and says so.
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

    // MARK: - Copy

    static func categoryLabel(_ category: ClickCategory) -> String {
        switch category {
        case .family: return "Family"
        case .school: return "School"
        case .peer:   return "Peer cohort"
        }
    }
}

/// The admin-only "Pending members" Section: the queue of accounts who joined by invite and are
/// waiting to be let in (migration 0017 / PROTOCOL.md §6.2). Each row is a freshly-joined account;
/// admitting one **distributes the Click's group key to them, then flips them active** — that order
/// is the model's invariant, so a member is never activated without a key (no keyless member).
///
/// Owns its own `@StateObject` model so the rest of `ClickDetailView` (which has several inits and
/// no model of its own) stays untouched; it loads on appear and fails loud. **Identity gap:** there
/// is no member display-name yet (deferred — the account-identity decision), so each row shows an
/// honest short label — "New member" + a truncated account id — never a fake name. Monochrome
/// throughout (state via words/weight, never colour); works in both orientations (a plain List).
///
/// Not `private` so the DEBUG `PendingMembersRig` (in JoinRig.swift) can mount it directly with a
/// seeded model; the production caller (`ClickDetailView`) and the rig are its only references.
struct PendingMembersSection: View {
    let clickID: UUID
    /// Called after a successful admit so the parent list can reload its member count.
    var onAdmitted: () -> Void = {}

    @StateObject private var model: PendingMembersModel

    init(clickID: UUID, onAdmitted: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.onAdmitted = onAdmitted
        _model = StateObject(wrappedValue: PendingMembersModel(clickID: clickID))
    }

    #if DEBUG
    /// DEBUG seam: inject a model already seeded by a fake so the camera-less rig can render the
    /// pending list (production lacks migration 0017 — it's on the Supabase staging branch).
    init(clickID: UUID, model: PendingMembersModel, onAdmitted: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.onAdmitted = onAdmitted
        _model = StateObject(wrappedValue: model)
    }
    #endif

    var body: some View {
        Section {
            switch model.state {
            case .loading:
                HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                    Button("Try again") { Task { await model.load() } }
                }
            case .loaded(let rows):
                if rows.isEmpty {
                    Text("No one's waiting to join right now.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(rows) { member in
                        pendingRow(member)
                    }
                }
            }
        } header: {
            Text("Pending members")
        } footer: {
            Text("Admitting hands them the key so they can take part. Until then they're waiting — they can't see this Click's roster.")
                .font(.caption)
        }
        .task { await model.load() }
        // A failed admit fails loud; the member stays in the list so the admin can retry.
        .alert("Couldn't admit them",
               isPresented: Binding(get: { model.admitFailure != nil },
                                    set: { if !$0 { model.admitFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.admitFailure ?? "")
        }
    }

    /// One pending account: the honest label (no name yet) + an Admit button (a spinner while its
    /// own admit is in flight). The button disables for every row while ANY admit runs (one at a
    /// time), so a double-tap can't race the crypto.
    @ViewBuilder private func pendingRow(_ member: PendingMemberRow) -> some View {
        let isAdmittingThis = model.admitting == member.accountID
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("New member").font(.body)
                Text("ID \(Self.shortID(member.accountID))")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if isAdmittingThis {
                ProgressView()
            } else {
                Button("Admit") {
                    Task {
                        await model.admit(member.accountID)
                        if model.admitFailure == nil { onAdmitted() }
                    }
                }
                .buttonStyle(.bordered)
                // Disable EVERY row's button while any admit is in flight (one at a time).
                .disabled(model.admitting != nil)
            }
        }
    }

    /// A short, honest stand-in for a member's name until named members land: the first block of
    /// the account UUID. Enough to tell two pending rows apart without inventing a name.
    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}

/// The admin-only "Pending approvals" Section: the queue of children a guardian has asked to bring
/// into this Click and is waiting for the admin to approve (data-model.md §7.5 / §7.9). Each row is a
/// pending opt-in; the child's name is E2EE at rest (migration 0020/0022) and the model decrypts it
/// on-device (via the Click group key → content key), so the row shows the REAL name — fail-closed to
/// no name rather than a leaked stub. Approve / Reject actions, with a visible confirmation on success
/// so the admin sees it took (#338).
///
/// Approving adds the child to the Click's recognition roster (the guardian already wrote the child's
/// `.group` content-key wrap at opt-in, so approval is just the admin-domain flip that lets the roster
/// fetch return the already-wrapped child — no client crypto here). Rejecting declines the request.
///
/// Owns its own `@StateObject` model so the rest of `ClickDetailView` stays untouched; it loads on
/// appear and fails loud. Monochrome throughout (state via words/weight, never colour); works in both
/// orientations (a plain List).
///
/// Not `private` so the DEBUG `PendingApprovalsRig` can mount it with a seeded model; the production
/// caller (`ClickDetailView`) and the rig are its only references.
struct PendingApprovalsSection: View {
    let clickID: UUID
    /// Called after a successful approve / reject so the parent list can reload its member count.
    var onChanged: () -> Void = {}

    @StateObject private var model: PendingApprovalsModel

    init(clickID: UUID, onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: PendingApprovalsModel(clickID: clickID))
    }

    #if DEBUG
    /// DEBUG seam: inject a model already seeded by a fake so the camera-less rig can render the
    /// approvals list (production has the RPCs, but the cross-Click flow's pending rows need seeding).
    init(clickID: UUID, model: PendingApprovalsModel, onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: model)
    }
    #endif

    var body: some View {
        Section {
            switch model.state {
            case .loading:
                HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                    Button("Try again") { Task { await model.load() } }
                }
            case .loaded(let rows):
                // #338: a brief, visible confirmation that the last approve/reject took — the row also
                // drops, but the banner makes the success unmistakable (it previously felt like nothing
                // happened). Auto-clears after a moment.
                if let confirmation = model.actionConfirmation {
                    Text(confirmation)
                        .font(.callout).foregroundStyle(.secondary)
                        .task(id: confirmation) {
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                            model.actionConfirmation = nil
                        }
                }
                if rows.isEmpty {
                    Text("No one's waiting for approval right now.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(rows, id: \.optinID) { row in
                        approvalRow(row)
                    }
                }
            }
        } header: {
            Text("Pending approvals")
        } footer: {
            Text("Approving adds this person to the Click's recognition — only members can recognise them, and the server can't read any of it.")
                .font(.caption)
        }
        .task { await model.load() }
        // A failed approve / reject fails loud; the row stays so the admin can retry.
        .alert("Couldn't update that",
               isPresented: Binding(get: { model.actionFailure != nil },
                                    set: { if !$0 { model.actionFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.actionFailure ?? "")
        }
    }

    /// One pending opt-in: the child's real name + Approve / Reject. While ANY action is in flight every
    /// row's buttons disable (one at a time), so a double-tap can't race the backend.
    @ViewBuilder private func approvalRow(_ row: PendingApprovalRow) -> some View {
        let isWorkingThis = model.working == row.optinID
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                // The child's name is E2EE at rest (migration 0020/0022); the model decrypts it on-device
                // via the Click group key. A name that didn't resolve (fail-closed) shows a neutral
                // "Someone's child" rather than a leaked placeholder — the admin still approves the row.
                Text(model.displayName(forOptin: row.optinID) ?? "Someone's child").font(.body)
                Text("Asked to join").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if isWorkingThis {
                ProgressView()
            } else {
                Button("Reject", role: .destructive) {
                    Task { await model.reject(row.optinID); if model.actionFailure == nil { onChanged() } }
                }
                .buttonStyle(.bordered)
                .disabled(model.working != nil)
                Button("Approve") {
                    Task { await model.approve(row.optinID); if model.actionFailure == nil { onChanged() } }
                }
                .buttonStyle(.borderedProminent)
                .tint(.primary)
                .disabled(model.working != nil)
            }
        }
    }
}
