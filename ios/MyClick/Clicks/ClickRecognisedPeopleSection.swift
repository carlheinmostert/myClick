import SwiftUI
import RecognitionKit

/// **Recognised people** — the dependents screen for a NON-FAMILY Click (peer / school).
/// Restructured from the old tall two-toggle CARDS into a COMPACT LIST: one short row per dependent
/// (avatar + name + read-only state pills + chevron) that drills into the dependent's own SUB-PAGE, where
/// the two switches and their full guidance copy live. The consent model, the model wiring, and every RPC
/// are unchanged (ADR-0018 / migration 0053): a guardian's opt-in is IMMEDIATE and authoritative (no admin
/// pre-approval), and an admin curates the roster by REMOVAL. Only the VIEW changed.
///
///   * `ClickRecognisedPeopleRow` — the call-site row ("Recognised people [n]", description, chevron).
///     Owns the recognised-people model and loads it on appear so the count is live.
///   * `ClickRecognisedPeopleSubscreen` — the subscreen: a compact LIST of dependent rows (own dependents
///     for everyone; for an ADMIN, ALL recognised dependents in the Click — yours + others — in ONE list,
///     no separate "Others recognised here" section), then an "Enrol someone new" link that NAVIGATES in-
///     app to the My Family enrol flow.
///   * `ClickDependentDetailView` — the per-dependent sub-page: the two switches (`faceid` Recognise +
///     `eye` Streamed) with the full category-aware guidance copy. YOUR OWN dependent is editable; an
///     ADMIN viewing ANOTHER guardian's dependent sees the switches READ-ONLY plus a "Remove from [Click]"
///     destructive action.
///
/// THE TWO SWITCHES per dependent (NO pending state anywhere; switch 1 is instant):
///   * SWITCH 1 — "Recognise [dependent] in/at [Click]" = the opt-in association. ON (from off) presents the
///     EXISTING cross-Click opt-in (`OptInChildView` / `OptInChildModel`), seeded to that ONE dependent, so
///     the consent read-back gate + the recover→wrap→opt-in crypto are reused VERBATIM (never duplicated).
///     The opt-in lands APPROVED immediately. OFF (from on) is the guardian-gated `opt_out_person` revoke,
///     behind a confirmation.
///   * SWITCH 2 — "Appear in the streamed photos" = `set_distribution`. ENABLED only when switch 1 is ON;
///     defaults OFF when newly recognised (fail-closed); disabled when switch 1 is OFF.
///
/// Names are E2EE at rest (migration 0020/0028); the model decrypts on-device and fails closed to a
/// neutral placeholder (never a leaked or wrong name). The guardian's own-dependent names read from the
/// LOCAL roster (`enrolledChildren`), the same name source the opt-in picker uses.
///
/// **Copy discipline (CLAUDE.md):** user-facing copy says "dependent", never "child"/"children"; "shared"
/// never appears without "streamed" (the compact pills read "Streamed"/"Hidden", never "Shared").
///
/// Monochrome single-accent: pills + switch tint use the one accent; state reads via fill + words, never a
/// colour scale. Both orientations (plain `List` rows).

// MARK: - In-app enrol navigation action (environment)

/// An app-level action that routes the user to the My Family enrol flow, READY TO ENROL. The Clicks
/// screens can't enrol themselves (enrolment needs the `RecognitionPipeline`, which only the viewfinder /
/// My Family screen holds), so instead of dead-ending in guidance text the "Enrol someone new" link calls
/// this. The host (`MyClicksHubView`) installs a closure that pops to the hub root and pushes My Family
/// with enrolment armed; if no host installs one (a rig, a preview), the default is a no-op so the link is
/// inert rather than crashing. Read with `@Environment(\.enrolNewDependent)`.
struct EnrolNewDependentAction {
    fileprivate let handler: (() -> Void)?
    /// True when a host installed a real route — the view shows the navigating affordance; false (the
    /// default) shows the honest fallback guidance, never a dead button that looks live.
    var isAvailable: Bool { handler != nil }
    func callAsFunction() { handler?() }
}

private struct EnrolNewDependentKey: EnvironmentKey {
    static let defaultValue = EnrolNewDependentAction(handler: nil)
}

extension EnvironmentValues {
    /// The in-app "go to My Family and start enrolling" action (see `EnrolNewDependentAction`).
    var enrolNewDependent: EnrolNewDependentAction {
        get { self[EnrolNewDependentKey.self] }
        set { self[EnrolNewDependentKey.self] = newValue }
    }
}

extension View {
    /// Install the in-app enrol route for everything below — the hub wires this to its `.family` push with
    /// enrolment armed. A `nil` handler clears it (the inert fallback).
    func enrolNewDependentAction(_ handler: (() -> Void)?) -> some View {
        environment(\.enrolNewDependent, EnrolNewDependentAction(handler: handler))
    }
}

// MARK: - Call-site row

struct ClickRecognisedPeopleRow: View {
    let clickID: UUID
    /// The Click's decrypted name — for the per-dependent copy + the opt-in sheet.
    let clickName: String
    /// The Click's category (peer / school) — drives the category-aware switch copy. NON-FAMILY only
    /// (the `!isFamily` guard at the call site keeps this screen off the family Click).
    let category: ClickCategory
    /// The signed-in account id — the opt-in's owner. `nil` (no session) hides the per-dependent controls.
    let accountID: UUID?
    /// The guardian's enrolled people — the list source (their OWN dependents) + the opt-in pick list.
    let enrolledChildren: () -> [EnrolledPerson]
    /// Whether the viewer is an ACTIVE member — gates switch-1-ON (a pending/left membership holds no
    /// group key, so it can't run a cross-Click opt-in).
    let isActiveMember: Bool
    /// Whether the viewer is an admin — when true, the list shows ALL recognised dependents (yours +
    /// others) in ONE list, and the others' sub-pages carry the admin remove lever.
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

// MARK: - Subscreen (the compact dependents list)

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

    /// The in-app route to My Family enrol — installed by the hub, inert otherwise (an honest fallback).
    @Environment(\.enrolNewDependent) private var enrolNewDependent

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

    /// One dependent in the compact list. `isOwn` true = the viewer guards them (editable sub-page +
    /// optional "yours" marker); false = an admin's view of another guardian's dependent (read-only +
    /// removable). The id is the person id either way (the recognition gate's key).
    private struct Dependent: Identifiable {
        let id: UUID
        let name: String
        let isOwn: Bool
    }

    /// The viewer's OWN dependents — from the local roster (`enrolledChildren`), the same source the opt-in
    /// picker reads, so names are present without a separate decrypt. When the server-truth guard set
    /// (`fetch_my_persons`) is non-empty, intersect with it so a stale local entry the server no longer says
    /// you guard never shows an unactionable row; when it's empty (a fetch blip or not-signed-in), fall back
    /// to the local roster so the guardian isn't left with no rows.
    private var myDependents: [EnrolledPerson] {
        let local = enrolledChildren()
        guard !model.guardedPersonIDs.isEmpty else { return local }
        return local.filter { model.guardedPersonIDs.contains($0.id) }
    }

    /// The ONE compact list (admin-aware). For a non-admin: only the dependents the viewer guards. For an
    /// ADMIN: ALL recognised dependents in the Click — the viewer's own first (editable), then everyone
    /// else's (`othersRecognisedHere`, read-only + removable) — in one list. Each carries `isOwn` so the
    /// row's "yours" marker and the sub-page's editability are decided per dependent.
    private var dependents: [Dependent] {
        let mine = myDependents.map { Dependent(id: $0.id, name: $0.name, isOwn: true) }
        guard isAdmin else { return mine }
        let others = model.othersRecognisedHere.map {
            Dependent(id: $0.personID,
                      name: model.displayName(forPerson: $0.personID) ?? "Recognised · name not set yet",
                      isOwn: false)
        }
        return mine + others
    }

    /// Show the "yours" marker ONLY when the list is mixed — an admin who also guards others. For a normal
    /// parent whose list is entirely their own it's redundant, so it's hidden.
    private var showsYoursMarker: Bool {
        dependents.contains { $0.isOwn } && dependents.contains { !$0.isOwn }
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
        // A failed distribute toggle fails loud; the optimistic row was already reverted, so the shown
        // state matches the server (never an over-claimed "streamed"). The guardian can retry. The detail
        // page drives the toggle; this alert lives on the list so it shows whether or not the page is open.
        .alert("Couldn't change sharing (streaming)",
               isPresented: Binding(get: { model.distributeFailure != nil },
                                    set: { if !$0 { model.distributeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.distributeFailure ?? "")
        }
        // A failed remove (revoke OR admin-remove) fails loud; the person stays so it can be retried.
        .alert("Couldn't do that",
               isPresented: Binding(get: { model.removeFailure != nil },
                                    set: { if !$0 { model.removeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.removeFailure ?? "")
        }
    }

    /// The loaded list: the compact dependent rows (own + — for an admin — others, in ONE list), then the
    /// "Enrol someone new" link.
    @ViewBuilder private var loadedBody: some View {
        // THE DEPENDENTS LIST — one compact row each. Only shown to a member with a session (the controls
        // act under the viewer's identity); an empty list shows the honest hint.
        if accountID != nil {
            Section {
                if dependents.isEmpty {
                    Text("No one's recognised here yet. Enrol a face below, then switch a dependent on.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(dependents) { dependent in
                        dependentRow(dependent)
                    }
                }
            } header: {
                Text("Dependents")
            } footer: {
                Text("Tap a dependent to switch recognition on or off and choose whether they appear in this Click's streamed photos. Only members can recognise them, and the server can't read any of it.")
                    .font(.caption)
            }
            .cardSurface()
        }

        // ENROL SOMEONE NEW — navigates IN-APP to the My Family enrol flow when a host installed the route
        // (the hub), or falls back to honest guidance when one isn't available (a rig / preview). Enrolment
        // lives on My Family because it needs the camera pipeline, which this Click screen doesn't hold.
        Section {
            if enrolNewDependent.isAvailable {
                Button {
                    enrolNewDependent()
                } label: {
                    Label("Enrol someone new", systemImage: "person.crop.circle.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("enrol-someone-new")
            } else {
                Text("To recognise someone who isn't enrolled yet, enrol their face on the My Family screen first. They'll then appear here to switch on.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text("Enrol someone new")
        }
        .cardSurface()
    }

    // MARK: - The compact dependent row

    /// One dependent: avatar/initial + name + (when the list is mixed) a small "yours" marker + the two
    /// read-only STATE PILLS + a chevron. The whole row pushes the dependent's sub-page, where the actual
    /// switches live. State (recognised / streamed) reads via the pills' fill + icon, never a colour scale.
    @ViewBuilder private func dependentRow(_ dependent: Dependent) -> some View {
        let recognised = model.isRecognisedHere(dependent.id)
        let distributes = model.distributes(dependent.id)
        let working = model.removing == dependent.id

        NavigationLink {
            ClickDependentDetailView(
                clickID: clickID, clickName: clickName, category: category, accountID: accountID,
                personID: dependent.id, name: dependent.name, isOwn: dependent.isOwn,
                isActiveMember: isActiveMember, model: model, onChanged: onChanged,
                ownDependent: dependent.isOwn ? myDependents.first(where: { $0.id == dependent.id }) : nil)
        } label: {
            HStack(spacing: 12) {
                DependentAvatar(name: dependent.name)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(dependent.name)
                            .font(.body)
                            .lineLimit(1)
                        if showsYoursMarker && dependent.isOwn { yoursMarker }
                    }
                    // The two read-only state pills. The Streamed pill only shows once recognised (it's
                    // meaningless before that); the Recognise pill always shows.
                    HStack(spacing: 6) {
                        StatePill(systemImage: "faceid",
                                  text: recognised ? "Recognised" : "Not recognised",
                                  filled: recognised)
                        if recognised {
                            StatePill(systemImage: distributes ? "eye" : "eye.slash",
                                      text: distributes ? "Streamed" : "Hidden",
                                      filled: distributes)
                        }
                    }
                }
                Spacer(minLength: 8)
                if working { ProgressView() }
            }
            .padding(.vertical, 2)
        }
        .accessibilityIdentifier("dependent-row-\(dependent.id.uuidString)")
    }

    /// The "yours" marker — text/weight, not colour (matches the Admin marker's house style). Shown only on
    /// the viewer's own dependents, and only when the list is mixed (an admin who also guards others).
    private var yoursMarker: some View {
        Text("yours")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(Capsule().stroke(.secondary, lineWidth: 1))
    }
}

// MARK: - Per-dependent sub-page

/// The per-dependent sub-page: the two switches with their full category-aware guidance copy + the icons
/// reinforcing each (`faceid` for Recognise, `eye` for Streamed). The model + its actions are unchanged —
/// this screen is the new home of the verbose copy the list rows no longer carry.
///
///   * YOUR OWN dependent (`isOwn`): both switches editable. Switch 1 ON presents the existing opt-in
///     (`OptInChildView`, immediate); OFF confirms then revokes (`opt_out_person`). Switch 2 = `set_
///     distribution`, enabled only when recognised.
///   * ADMIN viewing ANOTHER guardian's dependent (`!isOwn`): the same two switches READ-ONLY (their
///     consent isn't yours to change), PLUS a "Remove from [Click]" destructive action (`admin_remove_
///     person`) with a confirm.
struct ClickDependentDetailView: View {
    let clickID: UUID
    let clickName: String
    let category: ClickCategory
    let accountID: UUID?
    let personID: UUID
    let name: String
    /// True = the viewer guards this dependent (editable). False = an admin's view of another's dependent.
    let isOwn: Bool
    let isActiveMember: Bool

    @ObservedObject var model: ClickRecognisedPeopleModel
    var onChanged: () -> Void = {}
    /// The local `EnrolledPerson` (own dependents only) — what switch-1-ON's opt-in sheet is seeded with,
    /// the same value the old card passed. `nil` for a non-own dependent (the switches are read-only then).
    let ownDependent: EnrolledPerson?

    @Environment(\.dismiss) private var dismiss

    /// Switch-1-ON sheet (the cross-Click opt-in), or `nil`. Drives `.sheet(item:)`.
    @State private var optingIn: EnrolledPerson?
    /// A pending switch-1-OFF (own dependent) awaiting confirmation.
    @State private var pendingRevoke = false
    /// A pending admin removal (a non-own dependent) awaiting confirmation.
    @State private var pendingAdminRemove = false

    private var isSchool: Bool { category == .school }
    private var recognised: Bool { model.isRecognisedHere(personID) }
    private var distributes: Bool { model.distributes(personID) }
    private var working: Bool { model.removing == personID }

    var body: some View {
        List {
            // SWITCH 1 — Recognise. A leading `faceid` icon (accent) reinforces it; the full category-aware
            // description sits under the title. Own dependent = editable; admin-on-another = read-only.
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "faceid")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 26)
                    Toggle(isOn: switch1Binding) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(switch1Title).font(.callout.weight(.medium))
                            Text(switch1Detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!isOwn || working || (!recognised && !isActiveMember))
                }
            }
            .cardSurface()

            // SWITCH 2 — Appear in the streamed photos. A leading `eye` icon (accent) reinforces it.
            // Enabled only when switch 1 is ON (and the dependent is the viewer's own); disabled otherwise.
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "eye")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 26)
                    Toggle(isOn: switch2Binding) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(switch2Title).font(.callout.weight(.medium))
                                .foregroundStyle(recognised ? .primary : .secondary)
                            Text(recognised ? switch2Detail : switch2DisabledHint)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!isOwn || !recognised || working)
                }
            } footer: {
                if isOwn {
                    Text("Sharing (streaming) only affects new streamed photos — it can't reach copies already streamed out. Neither switch ever changes your own saved photos.")
                        .font(.caption)
                }
            }
            .cardSurface()

            if working {
                Section {
                    HStack(spacing: 8) { ProgressView(); Text("Updating…").font(.caption).foregroundStyle(.secondary) }
                }
                .cardSurface()
            }

            // ADMIN REMOVE — only on a non-own dependent (the admin's curation lever). Read-only switches
            // above, then this destructive action with an honest confirm. No separate section/screen — this
            // IS the non-own dependent's sub-page.
            if !isOwn {
                Section {
                    Button(role: .destructive) {
                        pendingAdminRemove = true
                    } label: {
                        Label("Remove from \(clickName)", systemImage: "person.crop.circle.badge.minus")
                    }
                    .disabled(working)
                } footer: {
                    Text("Another guardian brought \(name) into \(clickName). Removing them stops this Click recognising them — it's forward-only and doesn't reach photos already taken.")
                        .font(.caption)
                }
                .cardSurface()
            }
        }
        .translucentCardList()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        // SWITCH-1-ON sheet: present the EXISTING cross-Click opt-in for this dependent, seeded to that ONE
        // person so the consent read-back gate + the recover→wrap→opt-in crypto are reused verbatim. On
        // dismiss, reload so the now-recognised dependent reads switch-1 ON (no duplicated crypto, no approve).
        .sheet(item: $optingIn, onDismiss: { Task { await model.load(); onChanged() } }) { person in
            if let accountID {
                OptInChildView(
                    model: OptInChildModel(
                        targetClickID: clickID,
                        targetClickName: clickName,
                        accountID: accountID,
                        children: [person]),
                    onOptedIn: { Task { await model.load(); onChanged() } })
            }
        }
        // SWITCH-1-OFF confirm (the guardian opts their OWN dependent back out) — honest about the one-Click,
        // forward-only scope.
        .confirmationDialog("Stop recognising \(name)?",
                            isPresented: $pendingRevoke, titleVisibility: .visible) {
            Button("Stop recognising", role: .destructive) {
                Task { await model.revoke(personID); onChanged() }
            }
            Button("Keep recognising", role: .cancel) {}
        } message: {
            Text("They'll be blurred like a stranger in \(clickName) from now on. It doesn't reach photos already taken, and it leaves your other Clicks alone.")
        }
        // ADMIN-REMOVE confirm (curate a dependent you don't guard out of the roster).
        .confirmationDialog("Remove \(name) from \(clickName)?",
                            isPresented: $pendingAdminRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task {
                    await model.adminRemove(personID)
                    onChanged()
                    // The dependent is gone from the roster — close the sub-page back to the list.
                    if model.removeFailure == nil { dismiss() }
                }
            }
            Button("Keep them", role: .cancel) {}
        } message: {
            Text("They'll stop being recognised here. It's forward-only — it doesn't reach photos already taken.")
        }
    }

    // MARK: - Switch bindings

    /// Switch 1: ON presents the opt-in sheet (own dependent only); OFF confirms then revokes. A read-only
    /// (non-own) dependent's binding never fires the setter (the Toggle is `.disabled`), but the get still
    /// reflects the server-truth recognition state so the admin sees the real value.
    private var switch1Binding: Binding<Bool> {
        Binding(
            get: { recognised },
            set: { wantOn in
                guard isOwn, let person = ownDependent else { return }
                if wantOn {
                    if isActiveMember { optingIn = person }
                } else {
                    pendingRevoke = true
                }
            })
    }

    /// Switch 2: set whether this recognised dependent appears in the streamed photos (`set_distribution`).
    /// Read reflects the server row; the setter is a no-op for a non-own or not-recognised dependent.
    private var switch2Binding: Binding<Bool> {
        Binding(
            get: { recognised && distributes },
            set: { wantOn in
                guard isOwn, recognised else { return }
                Task { await model.setDistribution(personID, to: wantOn) }
            })
    }

    // MARK: - Category-aware copy (peer / school) — NON-FAMILY only

    /// Switch-1 title: "Recognise [dependent] at [Click]" (school) / "Recognise [dependent] in [Click]" (peer).
    private var switch1Title: String {
        isSchool ? "Recognise \(name) at \(clickName)" : "Recognise \(name) in \(clickName)"
    }

    /// Switch-1 detail — the honest consequence, category-aware.
    private var switch1Detail: String {
        isSchool
            ? "On, the school's camera recognises \(name) and can keep clear photos of them. Off, they're blurred like a stranger in every school photo — no one sees them."
            : "On, the group recognises \(name) and whoever takes a photo keeps them clear in their own copy. Off, they're blurred like a stranger in every photo taken for the group — no one sees them."
    }

    /// Switch-2 title — category-aware.
    private var switch2Title: String {
        isSchool ? "Appear in the school's streamed photos" : "Appear in the group's streamed photos"
    }

    /// Switch-2 detail when switch 1 is ON — the honest consequence, category-aware.
    private var switch2Detail: String {
        isSchool
            ? "On, \(name) is clear in the photos the school streams — every parent sees them. Off, only the school sees them; they're blurred for the parents."
            : "On, \(name) is clear in the streamed photos — everyone in the group sees them. Off, only the person who took each photo sees them; they're blurred for everyone else."
    }

    /// Switch-2 hint when it's DISABLED (switch 1 off): point at switch 1 first.
    private var switch2DisabledHint: String {
        "Turn on 'Recognise \(name)' first."
    }
}

// MARK: - Row pieces

/// A small avatar disc carrying the dependent's first initial — a calm monochrome stand-in (enrolment
/// frames are zeroed after embedding, so there's no photo to show). State is never carried here; it's the
/// pills' job. Falls back to a neutral person glyph when there's no usable initial.
private struct DependentAvatar: View {
    let name: String

    private var initial: String? {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(.white.opacity(0.12))
                .overlay(Circle().stroke(.white.opacity(0.22), lineWidth: 1))
            if let initial {
                Text(initial)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
            } else {
                Image(systemName: "person.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 34, height: 34)
        .accessibilityHidden(true)
    }
}

/// A compact read-only STATE PILL: an icon + a one-word state, accent-filled when ON / hairline-outline +
/// muted when OFF. Monochrome single-accent (no colour scale) — the accent fill and the icon carry state.
/// Used for the Recognise (`faceid`) and Streamed (`eye`/`eye.slash`) pills on the dependent row.
private struct StatePill: View {
    let systemImage: String
    let text: String
    /// ON (recognised / streamed) → accent-filled; OFF → hairline-outline, muted.
    let filled: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption2)
            Text(text)
                .font(.caption2.weight(.medium))
                // Each pill sizes to its natural width and never wraps/hyphenates ("Recog-nised",
                // "Streame d"). A constrained row scrolls/truncates the NAME area instead — the pill text
                // stays whole. `fixedSize` keeps the pill at its intrinsic width under any row pressure.
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(filled ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        .background {
            if filled {
                Capsule().fill(Color.accentColor)
            } else {
                Capsule().stroke(.secondary.opacity(0.5), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}
