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

            // Plan 3: Invite section here.
            // (createInvite → two-link share via myclick://join?code=<token>, plus revoke. The
            //  wrappers already exist; this slice intentionally ships browse + rename only.)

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

    // MARK: - Copy

    static func categoryLabel(_ category: ClickCategory) -> String {
        switch category {
        case .family: return "Family"
        case .school: return "School"
        case .peer:   return "Peer cohort"
        }
    }
}
