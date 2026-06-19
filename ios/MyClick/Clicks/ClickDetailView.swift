import SwiftUI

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

    /// Called after a successful rename / leave / archive so the parent list reloads its data.
    var onChange: () -> Void = {}

    /// Convenience init from a browse-list row.
    init(click: MyClickRow, onChange: @escaping () -> Void = {}) {
        self.clickID = click.clickID
        self.category = click.category
        self.isAdmin = click.isAdmin
        self.memberCount = click.memberCount
        self.isFamily = click.category == .family
        self.onChange = onChange
        _editedName = State(initialValue: click.name)
        _committedName = State(initialValue: click.name)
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
        _editedName = State(initialValue: name)
        _committedName = State(initialValue: name)
        _inviteToken = State(initialValue: seededInviteToken)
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

            inviteSection

            // Admin-only: the queue of accounts who joined by invite and are waiting to be let in.
            // Admitting one hands them the Click's group key (the crypto) and flips them active.
            if isAdmin {
                PendingMembersSection(clickID: clickID, onAdmitted: onChange)
            }

            dangerZone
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
                    ShareLink(item: InviteLinks.shareMessage(token: token, clickName: committedName)) {
                        Label("Share invite", systemImage: "square.and.arrow.up")
                    }
                    Button("Revoke this invite", role: .destructive) { confirmRevoke = true }
                } else {
                    Button("Create an invite link") { runCreateInvite() }
                }
            } header: {
                Text("Invite")
            } footer: {
                Text("Anyone with the link can join this Click as a member. It doesn't bring their children in — opting a child in is a separate step they take themselves.")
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
                try await Backend.api.updateClick(clickID: clickID, name: trimmed)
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
    private func runCreateInvite() {
        Task {
            do {
                inviteToken = try await Backend.api.createInvite(clickID: clickID)
                Haptics.tap()
            } catch {
                inviteFailure = "Couldn't create an invite. Check your connection and try again."
            }
        }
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
