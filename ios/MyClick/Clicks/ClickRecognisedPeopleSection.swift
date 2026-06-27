import SwiftUI
import RecognitionKit

/// **Recognised people** — the two-toggle per-child screen for a NON-FAMILY Click (peer / school).
/// Rebuilt from the old "bring someone in + lone distribute toggle" list into a per-child card with two
/// switches, under the FINAL consent model (migration 0053 / ADR-0018): a guardian's opt-in is
/// IMMEDIATE and authoritative (no admin pre-approval), and an admin curates the roster by REMOVAL.
///
///   * `ClickRecognisedPeopleRow` — the call-site row ("Recognised people [n]", description, chevron).
///     Owns the recognised-people model and loads it on appear so the count is live.
///   * `ClickRecognisedPeopleSubscreen` — the subscreen: "Your children" (a two-toggle card per child
///     the viewer guards), then — for an ADMIN — "Others recognised here" (the recognised people the
///     viewer does NOT guard, each removable), then an "Enrol someone new" link.
///
/// THE TWO SWITCHES per child (NO pending state anywhere; switch 1 is instant):
///   * SWITCH 1 — "Recognise [child] in/at [Click]" = the opt-in association. ON (from off) presents the
///     EXISTING cross-Click opt-in (`OptInChildView` / `OptInChildModel`), seeded to that ONE child, so
///     the consent read-back gate + the recover→wrap→opt-in crypto are reused VERBATIM (never
///     duplicated). The opt-in lands APPROVED immediately, so the child is recognised the moment the
///     sheet's confirmation shows; on dismiss the roster reloads and switch 1 reads ON. OFF (from on) is
///     the guardian-gated `opt_out_person` revoke, behind a confirmation.
///   * SWITCH 2 — "Appear in the streamed photos" = `set_distribution`. ENABLED only when switch 1 is
///     ON; defaults OFF when newly recognised (fail-closed); greyed/disabled when switch 1 is OFF.
///
/// Names are E2EE at rest (migration 0020/0028); the model decrypts on-device and fails closed to a
/// neutral placeholder (never a leaked or wrong name). The guardian's own-child cards read their names
/// from the LOCAL roster (`enrolledChildren`), which is the same name source the opt-in picker uses.
/// Monochrome single-accent (the switch tint is the one accent); both orientations.

// MARK: - Call-site row

struct ClickRecognisedPeopleRow: View {
    let clickID: UUID
    /// The Click's decrypted name — for the per-child copy + the opt-in sheet.
    let clickName: String
    /// The Click's category (peer / school) — drives the category-aware switch copy. NON-FAMILY only
    /// (the `!isFamily` guard at the call site keeps this screen off the family Click).
    let category: ClickCategory
    /// The signed-in account id — the opt-in's owner. `nil` (no session) hides the per-child controls.
    let accountID: UUID?
    /// The guardian's enrolled people — the card source (their OWN children) + the opt-in pick list.
    let enrolledChildren: () -> [EnrolledPerson]
    /// Whether the viewer is an ACTIVE member — gates switch-1-ON (a pending/left membership holds no
    /// group key, so it can't run a cross-Click opt-in).
    let isActiveMember: Bool
    /// Whether the viewer is an admin — gates the "Others recognised here" curation section. A non-admin
    /// never sees the people they don't guard.
    let isAdmin: Bool
    /// Called after a successful change so the host (`ClickDetailView`) can refresh the hub's owed-action
    /// counts. Retained from the previous design for parity with `ClickMembersRow`.
    var onChanged: () -> Void = {}

    @StateObject private var model: ClickRecognisedPeopleModel

    init(clickID: UUID, clickName: String, category: ClickCategory, accountID: UUID?,
         enrolledChildren: @escaping () -> [EnrolledPerson], isActiveMember: Bool, isAdmin: Bool,
         onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.category = category
        self.accountID = accountID
        self.enrolledChildren = enrolledChildren
        self.isActiveMember = isActiveMember
        self.isAdmin = isAdmin
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: ClickRecognisedPeopleModel(clickID: clickID))
    }

    #if DEBUG
    /// DEBUG seam: inject a recognised-people model already seeded by a fake so a camera-less rig can
    /// render the row + drill-in without a live backend.
    init(clickID: UUID, clickName: String, category: ClickCategory, accountID: UUID?,
         enrolledChildren: @escaping () -> [EnrolledPerson], isActiveMember: Bool, isAdmin: Bool,
         model: ClickRecognisedPeopleModel, onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.category = category
        self.accountID = accountID
        self.enrolledChildren = enrolledChildren
        self.isActiveMember = isActiveMember
        self.isAdmin = isAdmin
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: model)
    }
    #endif

    private var count: Int? {
        if case .loaded(let rows) = model.state { return rows.count }
        return nil
    }

    var body: some View {
        CollectionRow(
            systemImage: "person.2",
            pluralName: "Recognised people",
            count: count,
            description: "The people your camera recognises in this Click — not the same as its members. Only members can see this, and the server can't read any of it."
        ) {
            ClickRecognisedPeopleSubscreen(
                clickID: clickID, clickName: clickName, category: category, accountID: accountID,
                enrolledChildren: enrolledChildren, isActiveMember: isActiveMember, isAdmin: isAdmin,
                model: model, onChanged: onChanged)
        }
        .task { await model.load() }
    }
}

// MARK: - Subscreen

struct ClickRecognisedPeopleSubscreen: View {
    let clickID: UUID
    let clickName: String
    let category: ClickCategory
    let accountID: UUID?
    let enrolledChildren: () -> [EnrolledPerson]
    let isActiveMember: Bool
    var isAdmin: Bool = false
    var onChanged: () -> Void = {}

    @ObservedObject var model: ClickRecognisedPeopleModel

    /// The child whose switch-1-ON sheet (the cross-Click opt-in) is open, or `nil` when none is.
    @State private var optingInChild: EnrolledPerson?
    /// A pending switch-1-OFF (the guardian opts their OWN child back out) awaiting confirmation.
    @State private var pendingRevoke: EnrolledPerson?
    /// A pending admin removal (of someone the viewer does NOT guard) awaiting confirmation.
    @State private var pendingAdminRemove: RecognisedPersonRow?

    init(clickID: UUID, clickName: String, category: ClickCategory, accountID: UUID?,
         enrolledChildren: @escaping () -> [EnrolledPerson], isActiveMember: Bool, isAdmin: Bool = false,
         model: ClickRecognisedPeopleModel, onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.category = category
        self.accountID = accountID
        self.enrolledChildren = enrolledChildren
        self.isActiveMember = isActiveMember
        self.isAdmin = isAdmin
        self.onChanged = onChanged
        self._model = ObservedObject(wrappedValue: model)
    }

    /// The viewer's OWN children — the card source. From the local roster (`enrolledChildren`), the same
    /// source the opt-in picker reads, so names are present without a separate decrypt. When the server-
    /// truth guard set (`fetch_my_persons`) is non-empty, intersect with it so a stale local entry the
    /// server no longer says you guard never shows an unactionable card; when it's empty (a fetch blip or
    /// not-signed-in), fall back to the local roster so the guardian isn't left with no cards.
    private var myChildren: [EnrolledPerson] {
        let local = enrolledChildren()
        guard !model.guardedPersonIDs.isEmpty else { return local }
        return local.filter { model.guardedPersonIDs.contains($0.id) }
    }

    var body: some View {
        CollectionSubscreen(title: "Recognised people") {
            switch model.state {
            case .loading:
                Section {
                    HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
                }
                .cardSurface()
            case .failed(let message):
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                        Button("Try again") { Task { await model.load() } }
                    }
                }
                .cardSurface()
            case .loaded:
                loadedBody
            }
        }
        // SWITCH-1-ON sheet: present the EXISTING cross-Click opt-in for the tapped child, seeded to that
        // ONE child so the consent read-back gate + the recover→wrap→opt-in crypto are reused verbatim. On
        // dismiss, reload so the now-recognised child reads switch-1 ON (no duplicated crypto, no approve).
        .sheet(item: $optingInChild, onDismiss: { Task { await model.load(); onChanged() } }) { child in
            if let accountID {
                OptInChildView(
                    model: OptInChildModel(
                        targetClickID: clickID,
                        targetClickName: clickName,
                        accountID: accountID,
                        children: [child]),
                    onOptedIn: { Task { await model.load(); onChanged() } })
            }
        }
        // SWITCH-1-OFF confirm (the guardian opts their OWN child back out) — honest about the one-Click,
        // forward-only scope.
        .confirmationDialog("Stop recognising \(pendingRevoke?.name ?? "them")?",
                            isPresented: Binding(get: { pendingRevoke != nil },
                                                 set: { if !$0 { pendingRevoke = nil } }),
                            titleVisibility: .visible) {
            Button("Stop recognising", role: .destructive) {
                if let child = pendingRevoke { Task { await model.revoke(child.id); onChanged() } }
                pendingRevoke = nil
            }
            Button("Keep recognising", role: .cancel) { pendingRevoke = nil }
        } message: {
            Text("They'll be blurred like a stranger in \(clickName) from now on. It doesn't reach photos already taken, and it leaves your other Clicks alone.")
        }
        // ADMIN-REMOVE confirm (curate someone you don't guard out of the roster).
        .confirmationDialog("Remove \(adminRemoveName) from \(clickName)?",
                            isPresented: Binding(get: { pendingAdminRemove != nil },
                                                 set: { if !$0 { pendingAdminRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let row = pendingAdminRemove { Task { await model.adminRemove(row.personID); onChanged() } }
                pendingAdminRemove = nil
            }
            Button("Keep them", role: .cancel) { pendingAdminRemove = nil }
        } message: {
            Text("They'll stop being recognised here. It's forward-only — it doesn't reach photos already taken.")
        }
        // A failed remove (revoke OR admin-remove) fails loud; the person stays so it can be retried.
        .alert("Couldn't do that",
               isPresented: Binding(get: { model.removeFailure != nil },
                                    set: { if !$0 { model.removeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.removeFailure ?? "")
        }
        // A failed distribute toggle fails loud; the optimistic row was already reverted, so the shown
        // state matches the server (never an over-claimed "shared"). The guardian can retry.
        .alert("Couldn't change sharing",
               isPresented: Binding(get: { model.distributeFailure != nil },
                                    set: { if !$0 { model.distributeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.distributeFailure ?? "")
        }
    }

    /// The loaded list: "Your children" (two-toggle cards), the admin "Others recognised here" section,
    /// and the "Enrol someone new" link.
    @ViewBuilder private var loadedBody: some View {
        // YOUR CHILDREN — a two-toggle card each. Only shown to a member with a session (the controls act
        // under the viewer's identity); a viewer with no enrolled children sees the empty hint.
        if accountID != nil {
            Section {
                if myChildren.isEmpty {
                    Text("You haven't enrolled anyone yet. Enrol a face below, then switch them on here.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(myChildren) { child in
                        childCard(child)
                    }
                }
            } header: {
                Text("Your children")
            } footer: {
                Text("Switch a child on to have this Click's camera recognise them. Only members can recognise them, and the server can't read any of it.")
                    .font(.caption)
            }
            .cardSurface()
        }

        // OTHERS RECOGNISED HERE — admin-only roster curation: the recognised people the viewer does NOT
        // guard. Hidden for a non-admin, and hidden when there are none (the viewer guards everyone, or no
        // one's recognised). Each row is read-only name + a REMOVE action (`admin_remove_person`).
        if isAdmin {
            let others = model.othersRecognisedHere
            if !others.isEmpty {
                Section {
                    ForEach(others) { row in
                        adminOtherRow(row)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingAdminRemove = row
                                } label: {
                                    Label("Remove", systemImage: "person.crop.circle.badge.minus")
                                }
                            }
                    }
                } header: {
                    Text("Others recognised here")
                } footer: {
                    Text("People other guardians brought into \(clickName). You can remove anyone here — it's the admin's way to curate who this Click recognises. It's forward-only.")
                        .font(.caption)
                }
                .cardSurface()
            }
        }

        // ENROL SOMEONE NEW — the link to enrolment for a face not enrolled anywhere yet. Enrolment lives
        // on the My Family screen (it needs the camera pipeline, which this Click screen doesn't hold), so
        // this points the way honestly rather than dead-ending.
        Section {
            Text("To recognise someone who isn't enrolled yet, enrol their face on the My Family screen first. They'll then appear under \"Your children\" to switch on here.")
                .font(.callout).foregroundStyle(.secondary)
        } header: {
            Text("Enrol someone new")
        }
        .cardSurface()
    }

    // MARK: - The two-toggle child card

    /// One of the viewer's own children: the name + two switches. Cards (not swipe rows) so there's no
    /// swipe-starvation on the guardian section. Switch 1 = recognise (opt-in); switch 2 = appear in the
    /// streamed photos (`set_distribution`), enabled only when switch 1 is ON.
    @ViewBuilder private func childCard(_ child: EnrolledPerson) -> some View {
        let recognised = model.isRecognisedHere(child.id)
        let distributes = model.distributes(child.id)
        let working = model.removing == child.id

        VStack(alignment: .leading, spacing: 14) {
            Text(child.name).font(.headline)

            // SWITCH 1 — recognise the child in/at this Click. ON presents the opt-in sheet; OFF confirms
            // then revokes. A Binding routes the flip through the right action so the switch reflects the
            // server-truth roster, never an over-claimed local flip.
            Toggle(isOn: Binding(
                get: { recognised },
                set: { wantOn in
                    if wantOn {
                        if isActiveMember { optingInChild = child }
                    } else {
                        pendingRevoke = child
                    }
                })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(switch1Title(child.name)).font(.callout.weight(.medium))
                    Text(switch1Detail(child.name)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(working || (!recognised && !isActiveMember))

            Divider()

            // SWITCH 2 — appear in the Click's streamed photos. Enabled only when switch 1 is ON; defaults
            // OFF when newly recognised (fail-closed). Disabled + greyed when switch 1 is OFF.
            Toggle(isOn: Binding(
                get: { recognised && distributes },
                set: { wantOn in
                    guard recognised else { return }
                    Task { await model.setDistribution(child.id, to: wantOn) }
                })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(switch2Title).font(.callout.weight(.medium))
                        .foregroundStyle(recognised ? .primary : .secondary)
                    Text(recognised ? switch2Detail(child.name) : switch2DisabledHint(child.name))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!recognised || working)

            if working {
                HStack(spacing: 8) { ProgressView(); Text("Updating…").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - The admin "Others recognised here" row

    /// One recognised person the viewer does NOT guard: their decrypted name (read-only, fail-closed to a
    /// neutral placeholder) + (via the row's swipe action) the admin REMOVE lever.
    @ViewBuilder private func adminOtherRow(_ row: RecognisedPersonRow) -> some View {
        HStack(spacing: 12) {
            Text(model.displayName(forPerson: row.personID) ?? "Recognised · name not set yet").font(.body)
            Spacer(minLength: 12)
            if model.removing == row.personID {
                ProgressView()
            }
        }
        .padding(.vertical, 2)
    }

    /// The name for the admin-remove confirmation (decrypted, or a neutral fallback).
    private var adminRemoveName: String {
        guard let row = pendingAdminRemove else { return "them" }
        return model.displayName(forPerson: row.personID) ?? "this person"
    }

    // MARK: - Category-aware copy (peer / school) — NON-FAMILY only

    private var isSchool: Bool { category == .school }

    /// Switch-1 title: "Recognise [child] at [Click]" (school) / "Recognise [child] in [Click]" (peer).
    private func switch1Title(_ name: String) -> String {
        isSchool ? "Recognise \(name) at \(clickName)" : "Recognise \(name) in \(clickName)"
    }

    /// Switch-1 detail — the honest consequence, category-aware.
    private func switch1Detail(_ name: String) -> String {
        isSchool
            ? "On, the school's camera recognises \(name) and can keep clear photos of them. Off, they're blurred like a stranger in every school photo — no one sees them."
            : "On, the group recognises \(name) and whoever takes a photo keeps them clear in their own copy. Off, they're blurred like a stranger in every photo taken for the group — no one sees them."
    }

    /// Switch-2 title — category-aware.
    private var switch2Title: String {
        isSchool ? "Appear in the school's streamed photos" : "Appear in the group's streamed photos"
    }

    /// Switch-2 detail when switch 1 is ON — the honest consequence, category-aware.
    private func switch2Detail(_ name: String) -> String {
        isSchool
            ? "On, \(name) is clear in the photos the school streams — every parent sees them. Off, only the school sees them; they're blurred for the parents."
            : "On, \(name) is clear in the streamed photos — everyone in the group sees them. Off, only the person who took each photo sees them; they're blurred for everyone else."
    }

    /// Switch-2 hint when it's DISABLED (switch 1 off): point at switch 1 first.
    private func switch2DisabledHint(_ name: String) -> String {
        "Turn on 'Recognise \(name)' first."
    }
}
