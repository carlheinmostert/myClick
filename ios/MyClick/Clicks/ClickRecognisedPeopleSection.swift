import SwiftUI
import RecognitionKit

/// **Recognised people** — the dependents screens for a NON-FAMILY Click (peer / school). The consent
/// model, the model wiring, and every RPC are unchanged (ADR-0018 / migration 0053): a guardian's opt-in is
/// IMMEDIATE and authoritative (no admin pre-approval), and an admin curates the roster by REMOVAL. Only
/// the VIEW changed.
///
/// **TWO root entries, not one.** The single "Recognised people [n]" card used to drill into a screen that
/// then re-split itself into "Your People" and "Shared With You" — a split the viewer had to walk past a
/// card to discover, with the shared half hidden behind a collapsed count row and a pager. They are two
/// different KINDS of fact ("people I switched on" vs "people someone else switched on"), so they are two
/// cards on the Click root, each with its own count and its own screen. No expander, no paging.
///
///   * `ClickRecognisedPeopleRows` — the call-site pair ("Your people [n]" + "Shared with you [n]"). Owns
///     the ONE recognised-people model both cards and both screens read, and loads it once. Both counts
///     stay `nil` until `.loaded` so neither card flashes a number it is about to correct.
///   * `ClickYourPeopleSubscreen` — the people the viewer guards who are switched on here: the summary
///     line, one short row per dependent (avatar + name + read-only state pills + chevron) drilling into
///     the sub-page, then the "Enrol someone new" link that NAVIGATES in-app to the My Family enrol flow.
///   * `ClickSharedWithYouSubscreen` — the people OTHER guardians switched on here, view-only. A plain
///     list, every name shown. An admin's rows drill into the read-only sub-page (which carries the
///     "Remove from [Click]" lever); a non-admin's rows are inert.
///   * `ClickDependentDetailView` — the per-dependent sub-page both lists push: the two switches (`faceid`
///     Recognise + `eye` Streamed) with the full category-aware guidance copy, and — for your own dependent
///     — the STOP beneath them ("Photos already streamed"). YOUR OWN dependent is editable; an ADMIN viewing
///     ANOTHER guardian's dependent sees the switches READ-ONLY plus a "Remove from [Click]" destructive
///     action, and no stop (it is not their consent to withdraw).
///
/// THE TWO SWITCHES per dependent (NO pending state anywhere; switch 1 is instant):
///   * SWITCH 1 — "Recognise [dependent] in/at [Click]" = the opt-in association. ITEM 3 — ON (from off)
///     runs the cross-Click opt-in INLINE, behind a gated-consent checklist (four checkboxes + an armed
///     flip), reusing `OptInChildModel`'s recover→wrap→opt-in crypto + #339 duplicate check VERBATIM (never
///     duplicated; the old `OptInChildView` modal is no longer presented). It is ONE-TIME per (person ×
///     Click): once recognised, the toggle is a free off/on switch with no re-consent. The opt-in lands
///     APPROVED immediately. OFF (from on) is the guardian-gated `opt_out_person` revoke, behind a confirmation.
///   * SWITCH 2 — "Appear in the streamed photos" = `set_distribution`. LIGHTER (no checklist gate):
///     enabled only when switch 1 is ON; defaults OFF when newly recognised (fail-closed); disabled when off.
///
/// AND, BENEATH THEM, THE STOP (own dependent only) — "Stop sending out photos of [dependent]" =
/// `withdraw_distribution`. Both switches govern the NEXT photo; this is the only control that reaches the
/// copies this Click has ALREADY streamed. It is a separate act on purpose and must stay one: switch 2 is
/// forward-only by explicit design (`set_distribution` never touches the revoked marker), so it cannot be
/// quietly repurposed to do this job without breaking one promise or the other. Immediate, waits on nobody,
/// and DENIES the photos rather than destroying them — they keep their bytes and expire on their own clock.
/// The photographer correction loop (a pending state, a notification, re-blur, republish) is deliberately
/// NOT here.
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

// MARK: - Shared derivations

/// The two derivations BOTH the call-site card and its subscreen need, defined once so the number on the
/// card and the list behind it can never disagree. They live here (an extension in the view's own file)
/// rather than in the model, which stays untouched.
fileprivate extension ClickRecognisedPeopleModel {
    /// The viewer's OWN dependents — from the local roster, the same source the opt-in picker reads, so
    /// names are present without a separate decrypt. When the server-truth guard set (`fetch_my_persons`)
    /// is non-empty, intersect with it so a stale local entry the server no longer says you guard never
    /// shows an unactionable row; when it's empty (a fetch blip or not-signed-in), fall back to the local
    /// roster so the guardian isn't left with no rows.
    func ownDependents(from local: [EnrolledPerson]) -> [EnrolledPerson] {
        guard !guardedPersonIDs.isEmpty else { return local }
        return local.filter { guardedPersonIDs.contains($0.id) }
    }

    /// The count behind "Your people [n]" — the people you guard who are switched ON in THIS Click. NOT
    /// every dependent you guard: `ownDependents` alone would count children you've enrolled but never
    /// opted into this Click, so the card would promise faces this Click's camera does not actually keep
    /// clear.
    func ownRecognisedCount(from local: [EnrolledPerson]) -> Int {
        ownDependents(from: local).filter { isRecognisedHere($0.id) }.count
    }
}

// MARK: - Call-site rows

/// The PAIR of call-site cards on the Click root — "Your people [n]" and "Shared with you [n]" — and the
/// single owner of the model behind both of them and both their screens.
///
/// **The model is owned here on purpose.** Two independent cards each holding their own `@StateObject`
/// would mean two `fetch_my_persons` calls, two `list_click_recognised_people` calls, and a full duplicate
/// on-device decrypt of every name in the Click — on a 400-person school roster, a doubled decrypt loop for
/// a screen that shows two numbers. One `@StateObject`, one `load()`, passed to both destinations as an
/// `@ObservedObject`.
struct ClickRecognisedPeopleRows: View {
    let clickID: UUID
    /// The Click's decrypted name — for the per-dependent copy + the opt-in sheet.
    let clickName: String
    /// The Click's category (peer / school) — drives the category-aware switch copy. NON-FAMILY only
    /// (the `!isFamily` guard at the call site keeps these screens off the family Click).
    let category: ClickCategory
    /// The signed-in account id — the opt-in's owner. `nil` (no session) hides the per-dependent controls.
    let accountID: UUID?
    /// The guardian's enrolled people — the list source (their OWN dependents) + the opt-in pick list.
    let enrolledChildren: () -> [EnrolledPerson]
    /// Whether the viewer is an ACTIVE member — gates switch-1-ON (a pending/left membership holds no
    /// group key, so it can't run a cross-Click opt-in).
    let isActiveMember: Bool
    /// Whether the viewer is an admin — when true, the "Shared with you" rows drill into the read-only
    /// sub-page carrying the admin remove lever (a non-admin's are inert).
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
    /// render the rows + drill-in without a live backend.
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

    /// "Your people [n]" — `nil` until the roster has LOADED. Before that, `guardedPersonIDs` is still
    /// empty, so `ownDependents` falls back to the whole local roster and the card would show that number
    /// and then visibly shrink. `CollectionRow` omits the brackets for a `nil` count, which is the right
    /// loading appearance.
    private var yourPeopleCount: Int? {
        guard case .loaded = model.state else { return nil }
        return model.ownRecognisedCount(from: enrolledChildren())
    }

    /// "Shared with you [n]" — the recognised people here the viewer does NOT guard. Gated on `.loaded`
    /// for the same reason, though this one reads empty rather than wrong before the load.
    private var sharedWithYouCount: Int? {
        guard case .loaded = model.state else { return nil }
        return model.othersRecognisedHere.count
    }

    var body: some View {
        Group {
            CollectionRow(
                systemImage: "person.2",
                pluralName: "Your people",
                count: yourPeopleCount,
                description: "The people you've switched on for this Click — your camera keeps them clear here. Only members can see this, and the server can't read any of it."
            ) {
                ClickYourPeopleSubscreen(
                    clickID: clickID, clickName: clickName, category: category, accountID: accountID,
                    enrolledChildren: enrolledChildren, isActiveMember: isActiveMember,
                    model: model, onChanged: onChanged)
            }
            // The load rides the FIRST card, not the enclosing `Group`: a modifier on a Group is applied to
            // EACH of its children, so a `.task` there would attach to both cards and run the whole load —
            // roster read, guard-set read, and every name decrypt — twice. One card, one load.
            .task { await model.load() }

            CollectionRow(
                systemImage: "person.line.dotted.person",
                pluralName: "Shared with you",
                count: sharedWithYouCount,
                description: "People other guardians switched on here. Your camera keeps them clear too — only their own guardian can change their settings."
            ) {
                ClickSharedWithYouSubscreen(
                    clickID: clickID, clickName: clickName, category: category, accountID: accountID,
                    isActiveMember: isActiveMember, isAdmin: isAdmin,
                    model: model, onChanged: onChanged)
            }
        }
    }
}

// MARK: - Shared subscreen pieces

/// One person in either list. `isOwn` true = the viewer guards them (editable sub-page); false = someone
/// else's dependent (read-only, and removable by an admin). The id is the person id either way (the
/// recognition gate's key).
private struct Dependent: Identifiable {
    let id: UUID
    let name: String
    let isOwn: Bool
}

/// The two fail-loud alerts BOTH lists carry. They live on the list rather than the per-dependent page so
/// they surface whether or not that page is open — and either list can reach either failure (a guardian
/// revoking from "Your people", an admin removing from "Shared with you"), so the pair is factored here
/// instead of duplicated across the two screens.
private struct RecognisedPeopleFailureAlerts: ViewModifier {
    @ObservedObject var model: ClickRecognisedPeopleModel

    func body(content: Content) -> some View {
        content
            // A failed distribute toggle fails loud; the optimistic row was already reverted, so the shown
            // state matches the server (never an over-claimed "streamed"). The guardian can retry.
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
            // A failed WITHDRAWAL fails loud, and louder than the others in what it says: the guardian
            // asked us to stop handing photos out and we did not. Nothing local moved, so a retry is clean.
            .alert("Couldn't stop those photos",
                   isPresented: Binding(get: { model.withdrawFailure != nil },
                                        set: { if !$0 { model.withdrawFailure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.withdrawFailure ?? "")
            }
    }
}

private extension View {
    func recognisedPeopleFailureAlerts(_ model: ClickRecognisedPeopleModel) -> some View {
        modifier(RecognisedPeopleFailureAlerts(model: model))
    }
}

/// The load-state gate both lists share while the ONE model resolves: the loading card, the failed card,
/// or the caller's loaded content. Fail-loud (CLAUDE.md): a failed roster read says so and offers a retry,
/// never an empty list that reads as "no one is here".
@MainActor @ViewBuilder
private func recognisedPeopleList<Loaded: View>(
    _ model: ClickRecognisedPeopleModel,
    @ViewBuilder loaded: () -> Loaded
) -> some View {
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
                // Opaque blue fill + white label: a tint-following style would inherit the
                // `.tint(CardSurfacePalette.panel)` that `translucentCardList()` puts in the environment
                // for the nav bar and render this near-black on the near-black card plate. Content-width
                // — an inline recovery, not the screen's main action.
                Button("Try again") { Task { await model.load() } }
                    .buttonStyle(StableProminentButtonStyle(expandsToFullWidth: false))
            }
        }
        .cardSurface()
    case .loaded:
        loaded()
    }
}

// MARK: - "Your people" subscreen

/// The people the VIEWER guards, each an editable row: the summary line, the dependent list, and the
/// "Enrol someone new" link at the bottom. Everything here is the viewer's to change — the other
/// guardians' half of the roster is its own screen now (`ClickSharedWithYouSubscreen`).
struct ClickYourPeopleSubscreen: View {
    let clickID: UUID
    let clickName: String
    let category: ClickCategory
    let accountID: UUID?
    let enrolledChildren: () -> [EnrolledPerson]
    let isActiveMember: Bool
    var onChanged: () -> Void = {}

    @ObservedObject var model: ClickRecognisedPeopleModel

    /// The in-app route to My Family enrol — installed by the hub, inert otherwise (an honest fallback).
    @Environment(\.enrolNewDependent) private var enrolNewDependent

    // NOTE: no `isAdmin` here, unlike the shared list. Everyone on this screen is someone the viewer
    // guards, and a guardian's rights over their own dependent don't vary with Click admin rights.
    init(clickID: UUID, clickName: String, category: ClickCategory, accountID: UUID?,
         enrolledChildren: @escaping () -> [EnrolledPerson], isActiveMember: Bool,
         model: ClickRecognisedPeopleModel, onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.category = category
        self.accountID = accountID
        self.enrolledChildren = enrolledChildren
        self.isActiveMember = isActiveMember
        self.onChanged = onChanged
        self._model = ObservedObject(wrappedValue: model)
    }

    /// The viewer's OWN dependents (see `ownDependents` for the local-roster / server-truth reconciliation).
    private var myDependents: [EnrolledPerson] { model.ownDependents(from: enrolledChildren()) }

    /// The list — every dependent the viewer guards, carrying `isOwn: true` so the sub-page stays editable.
    /// A dependent who is enrolled but not yet switched on here still shows: their row is how you switch
    /// them on, and its pills say "Not recognised" until you do.
    private var dependents: [Dependent] {
        myDependents.map { Dependent(id: $0.id, name: $0.name, isOwn: true) }
    }

    var body: some View {
        CollectionSubscreen(title: "Your people") {
            recognisedPeopleList(model) { loadedBody }
        }
        .recognisedPeopleFailureAlerts(model)
    }

    /// The loaded screen: the summary line, the dependent list with its own empty state, then the enrol
    /// link.
    @ViewBuilder private var loadedBody: some View {
        // Only shown to a member with a session (the controls act under the viewer's identity).
        if accountID != nil {
            // TOP-LINE SUMMARY. Shown only once someone is recognised here at all (no "keeps 0 clear" noise
            // on an empty Click). The count is the WHOLE clear set, yours and shared — that is the fact the
            // sentence states, and it's what the camera actually does. The old "— X yours, Y shared" tail is
            // gone: the two root cards each carry their own count now, so the breakdown reads there.
            if clearTotal > 0 {
                Section {
                    Text(summaryLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("recognised-summary")
                }
                .cardSurface()
            }

            Section {
                if dependents.isEmpty {
                    Text("No one of yours is recognised here yet. Enrol a face below, then switch a dependent on.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(dependents) { dependent in
                        dependentRow(dependent)
                    }
                }
            } footer: {
                Text("Tap a dependent to switch recognition on or off and choose whether they appear in this Click's streamed photos. Only members can recognise them, and the server can't read any of it.")
                    .onFrostedBackdrop()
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
                .onFrostedBackdrop(.header)
        }
        .cardSurface()
    }

    // MARK: - The compact dependent row

    /// One dependent: avatar/initial + name + the two read-only STATE PILLS + a chevron. The whole row
    /// pushes the dependent's sub-page, where the actual switches live. State (recognised / streamed) reads
    /// via the pills' fill + icon, never a colour scale.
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
                    Text(dependent.name)
                        .font(.body)
                        .lineLimit(1)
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

    // MARK: - The top-line summary

    /// The count of YOUR dependents recognised here (switch-1 ON among the people you guard).
    private var yoursClearCount: Int {
        dependents.filter { model.isRecognisedHere($0.id) }.count
    }

    /// The count of OTHER guardians' children recognised here (the "Shared with you" set).
    private var sharedClearCount: Int { model.othersRecognisedHere.count }

    /// The total faces this Click's camera keeps clear for the viewer — yours + shared.
    private var clearTotal: Int { yoursClearCount + sharedClearCount }

    /// "Your camera keeps N people clear here." Plain pluralisation (markdown `inflect:` only works inside
    /// a `LocalizedStringKey` literal, not an interpolation).
    private var summaryLine: String {
        let n = clearTotal
        let people = n == 1 ? "person" : "people"
        return "Your camera keeps \(n) \(people) clear here."
    }
}

// MARK: - "Shared with you" subscreen

/// The people OTHER guardians switched on in this Click — view-only, and shown to EVERY member, not just
/// admins. A plain list with every name in it: the collapsed count row and the 25-at-a-time pager this
/// used to hide behind are gone, because the list is now a whole screen of its own rather than a section
/// competing for room with the viewer's own people.
///
/// An ADMIN's rows drill into the read-only sub-page (which carries the "Remove from [Click]" curation
/// lever); a non-admin's rows are inert, with no chevron — unchanged behaviour on both counts.
struct ClickSharedWithYouSubscreen: View {
    let clickID: UUID
    let clickName: String
    let category: ClickCategory
    let accountID: UUID?
    let isActiveMember: Bool
    var isAdmin: Bool = false
    var onChanged: () -> Void = {}

    @ObservedObject var model: ClickRecognisedPeopleModel

    init(clickID: UUID, clickName: String, category: ClickCategory, accountID: UUID?,
         isActiveMember: Bool, isAdmin: Bool = false,
         model: ClickRecognisedPeopleModel, onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.category = category
        self.accountID = accountID
        self.isActiveMember = isActiveMember
        self.isAdmin = isAdmin
        self.onChanged = onChanged
        self._model = ObservedObject(wrappedValue: model)
    }

    /// The recognised people here the viewer does NOT guard. Names come from `model.displayName`
    /// (decrypted on-device, fail-closed to a neutral placeholder — never a leaked or wrong name).
    private var sharedWithYou: [Dependent] {
        model.othersRecognisedHere.map {
            Dependent(id: $0.personID,
                      name: model.displayName(forPerson: $0.personID) ?? "Recognised · name not set yet",
                      isOwn: false)
        }
    }

    var body: some View {
        CollectionSubscreen(title: "Shared with you") {
            recognisedPeopleList(model) { loadedBody }
        }
        .recognisedPeopleFailureAlerts(model)
    }

    @ViewBuilder private var loadedBody: some View {
        let people = sharedWithYou
        Section {
            if people.isEmpty {
                // The card on the Click root shows "[0]" rather than hiding, so this screen is reachable
                // empty and needs to say something true about why.
                Text("No one else has shared a person into this Click yet. When another guardian switches someone on here, they'll appear in this list.")
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("shared-with-you-empty")
            } else {
                ForEach(people) { dependent in
                    sharedRow(dependent)
                }
            }
        } footer: {
            // Only alongside actual names — the empty state above already explains the empty case, and this
            // footer would describe people who aren't there.
            if !people.isEmpty {
                Text("Other guardians brought these people into \(clickName) — your camera keeps them clear too. You can't change their settings; only their own guardian can.")
                    .onFrostedBackdrop()
            }
        }
        .cardSurface()
    }

    /// One view-only row. For an ADMIN it drills into the read-only detail (which carries the admin
    /// "Remove from [Click]" lever); for a non-admin it's a plain inert row (no navigation, no toggles).
    @ViewBuilder private func sharedRow(_ dependent: Dependent) -> some View {
        if isAdmin {
            NavigationLink {
                ClickDependentDetailView(
                    clickID: clickID, clickName: clickName, category: category, accountID: accountID,
                    personID: dependent.id, name: dependent.name, isOwn: false,
                    isActiveMember: isActiveMember, model: model, onChanged: onChanged,
                    ownDependent: nil)
            } label: {
                sharedRowLabel(dependent)
            }
            .accessibilityIdentifier("shared-row-\(dependent.id.uuidString)")
        } else {
            sharedRowLabel(dependent)
                .accessibilityIdentifier("shared-row-\(dependent.id.uuidString)")
        }
    }

    /// The shared row's content: avatar + name + the read-only recognised/streamed pills. No toggles —
    /// these are never the viewer's to change.
    @ViewBuilder private func sharedRowLabel(_ dependent: Dependent) -> some View {
        let recognised = model.isRecognisedHere(dependent.id)
        let distributes = model.distributes(dependent.id)
        HStack(spacing: 12) {
            DependentAvatar(name: dependent.name)
            VStack(alignment: .leading, spacing: 5) {
                Text(dependent.name)
                    .font(.body)
                    .lineLimit(1)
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
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Per-dependent sub-page

/// The per-dependent sub-page: the two switches with their full category-aware guidance copy + the icons
/// reinforcing each (`faceid` for Recognise, `eye` for Streamed).
///
///   * YOUR OWN dependent (`isOwn`): both switches editable. ITEM 3 — Switch 1 ON now runs the opt-in
///     INLINE behind a gated-consent checklist (four checkboxes + an armed flip), reusing
///     `OptInChildModel`'s crypto + duplicate check VERBATIM (no modal). OFF confirms then revokes
///     (`opt_out_person`). Switch 2 = `set_distribution`, lighter (no checklist), enabled only when
///     recognised.
///   * ADMIN viewing ANOTHER guardian's dependent (`!isOwn`): the same two switches READ-ONLY (their
///     consent isn't yours to change), PLUS a "Remove from [Click]" destructive action (`admin_remove_
///     person`) with a confirm.
///
/// ## ITEM 3 — inline gated consent (no modal, no timers)
///
/// The old "Bring someone in" modal (`OptInChildView`) is gone. For an OWN, NOT-yet-recognised dependent
/// this screen shows the FOUR consent statements as inline CHECKBOXES under a quiet "Confirm these to
/// enable" header. The Recognise toggle is DIMMED and ARMS only once all four are checked; the guardian
/// then makes the FINAL FLIP themselves (consent = "I understand"; flip = "do it"). The flip runs the opt-
/// in inline via `OptInChildModel.optInSelectedChild(consentRef:)`, stamping an on-device consent marker.
/// It is ONE-TIME per (person × Click): once recognised the checklist disappears and the toggle is a free
/// off/on switch with no re-consent; a DIFFERENT Click re-asks (a fresh screen instance, not recognised
/// there). The duplicate-child nudge (#339) surfaces inline as a confirmation dialog.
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
    /// The local `EnrolledPerson` (own dependents only) — what the inline opt-in is seeded with. `nil` for a
    /// non-own dependent (the switches are read-only then).
    let ownDependent: EnrolledPerson?

    /// ITEM 3: the inline opt-in engine (own dependents only) — reuses `OptInChildModel`'s crypto +
    /// duplicate check verbatim, seeded to THIS one dependent. `nil` when there's nothing to opt in (no
    /// account, or a non-own / model-less dependent), in which case the consent block + the inline flip
    /// are inert. Held as `@StateObject` so its `@Published` duplicate / failure / working state drives the
    /// view. Built in `init` from the passed-in data.
    @StateObject private var optIn: InlineOptInController

    init(clickID: UUID, clickName: String, category: ClickCategory, accountID: UUID?,
         personID: UUID, name: String, isOwn: Bool, isActiveMember: Bool,
         model: ClickRecognisedPeopleModel, onChanged: @escaping () -> Void = {},
         ownDependent: EnrolledPerson?) {
        self.clickID = clickID
        self.clickName = clickName
        self.category = category
        self.accountID = accountID
        self.personID = personID
        self.name = name
        self.isOwn = isOwn
        self.isActiveMember = isActiveMember
        self._model = ObservedObject(wrappedValue: model)
        self.onChanged = onChanged
        self.ownDependent = ownDependent
        // Build the inline opt-in engine only when there's a real own-dependent + account to act under.
        let engine: OptInChildModel?
        if isOwn, let accountID, let person = ownDependent {
            engine = OptInChildModel(targetClickID: clickID, targetClickName: clickName,
                                     accountID: accountID, children: [person])
        } else {
            engine = nil
        }
        _optIn = StateObject(wrappedValue: InlineOptInController(model: engine))
    }

    @Environment(\.dismiss) private var dismiss

    /// A pending switch-1-OFF (own dependent) awaiting the INLINE confirm (X45): true once the guardian
    /// flips Recognise off, which reveals the in-place "Stop recognising" banner; the banner's confirm /
    /// cancel (or its window expiring) clears it. Replaces the old modal confirmation dialog.
    @State private var pendingRevoke = false
    /// ITEM 3: the inline RECOGNISE consent checkboxes (no timers). The recognise toggle arms only once all
    /// are `true`. One bool per statement in `recogniseConfirmations`.
    @State private var recogniseConsent = [false, false, false, false]
    /// The STREAMING consent checkboxes — the same gated pattern for switch 2. The streaming toggle arms
    /// (for the first turn-on) only once all are `true`. One bool per statement in `streamingConfirmations`.
    @State private var streamingConsent = [false, false, false, false]

    private var isSchool: Bool { category == .school }
    private var recognised: Bool { model.isRecognisedHere(personID) }
    private var distributes: Bool { model.distributes(personID) }
    /// Any write for THIS dependent is in flight — a remove, an inline opt-in, or the streaming withdrawal.
    /// Everything editable on the page goes quiet while one runs.
    private var working: Bool { model.removing == personID || model.withdrawing == personID || optIn.isWorking }
    /// This session has already stopped the already-streamed photos for this dependent. SESSION state only —
    /// see `ClickRecognisedPeopleModel.withdrawn`. False means "we have no note of it", never "photos are
    /// definitely still going out", which is why its false branch offers the control rather than asserting
    /// anything; re-running the stop is harmless.
    private var withdrawnThisSession: Bool { model.withdrawn.contains(personID) }

    /// ITEM 3: all RECOGNISE consent statements checked — the recognise toggle ARMS.
    private var allRecogniseConsented: Bool { recogniseConsent.allSatisfy { $0 } }
    /// All STREAMING consent statements checked — the streaming toggle ARMS (for the first turn-on).
    private var allStreamingConsented: Bool { streamingConsent.allSatisfy { $0 } }
    /// ITEM 3: show the inline RECOGNISE consent checklist — an OWN dependent the viewer can opt in (active
    /// member), who is NOT yet recognised here. Once recognised it disappears (one-time per person × Click).
    private var showsConsentChecklist: Bool {
        isOwn && !recognised && isActiveMember && optIn.canOptIn
    }
    /// Show the STREAMING consent checklist — an OWN, RECOGNISED dependent who is NOT yet streamed. Streaming
    /// requires recognition first (switch 1 ON), then this honest confirmation before the first turn-on. Once
    /// streamed it disappears and the toggle is a free off/on switch (one-time, like recognise).
    private var showsStreamingChecklist: Bool {
        isOwn && recognised && !distributes && !working
    }

    var body: some View {
        List {
            // SWITCH 1 — Recognise. The shared gated opt-in card (`GatedOptInCard`): title + description at
            // the TOP, then — only while not-yet-opted-in — the consent checkboxes that ARM the flip, then
            // the switch at the BOTTOM with a simple "Opt-In" label. Once opted in (recognised) the checklist
            // COLLAPSES, leaving just the description + the bottom toggle (a free off/on switch). A leading
            // `faceid` icon (accent) heads the card. Own dependent = editable; admin-on-another = read-only.
            Section {
                GatedOptInCard(
                    icon: "faceid",
                    title: switch1Title,
                    detail: switch1Detail,
                    confirmations: showsConsentChecklist ? recogniseConfirmations : nil,
                    consent: $recogniseConsent,
                    consentIdentifierPrefix: "consent",
                    toggleLabel: "Opt-In",
                    isOn: switch1Binding,
                    toggleEnabled: switch1Enabled,
                    titleActive: switch1Armed || recognised || !isOwn,
                    armedHint: "flip the switch below to switch \(name) on.")
            }
            .cardSurface()

            // SWITCH-1-OFF confirm, INLINE (X45 — no modal popup): flipping Recognise OFF is the ARM; this
            // in-place banner is the deliberate second confirm. Tapping it stops recognising; Cancel / the
            // window keeps them (the toggle stays on until confirmed, since its `get` reads server-truth).
            if pendingRevoke {
                Section {
                    InlineConfirmBanner(
                        message: "They'll be blurred like a stranger in \(clickName) from now on. It doesn't reach photos already taken, and it leaves your other Clicks alone.",
                        confirmTitle: "Stop recognising \(name)",
                        confirmSystemImage: "eye.slash",
                        cancelTitle: "Keep recognising",
                        accessibilityID: "stop-recognising",
                        onConfirm: {
                            pendingRevoke = false
                            Task { await model.revoke(personID); onChanged() }
                        },
                        onCancel: { pendingRevoke = false })
                }
                .cardSurface()
            }

            // SWITCH 2 — Appear in the streamed photos. The SAME shared gated opt-in card: turning it ON the
            // first time is gated behind an honest confirmation checklist (shared with everyone in this Click,
            // forward-only revocation), with the switch moved to the BOTTOM. Once it's on, the checklist
            // collapses and it's a free off/on switch. Disabled until switch 1 is ON (recognised).
            //
            // F10 — the bottom switch's label is the consent verb ("Opt in"), not the feature name ("Stream"):
            // "Stream" hides the consent act behind a feature word; "Opt in" says plainly what flipping it
            // does. Recognition and streaming are SEPARATE opt-ins — recognising a dependent never silently
            // enables streaming (see the stale-`distribute` reset on `optIn.didOptIn` below).
            Section {
                GatedOptInCard(
                    icon: "eye",
                    title: switch2Title,
                    detail: recognised ? switch2Detail : switch2DisabledHint,
                    confirmations: showsStreamingChecklist ? streamingConfirmations : nil,
                    consent: $streamingConsent,
                    consentIdentifierPrefix: "streaming-consent",
                    toggleLabel: "Opt-in",
                    isOn: switch2Binding,
                    toggleEnabled: switch2Enabled,
                    titleActive: recognised,
                    armedHint: "flip the switch below to put \(name) in the streamed photos.")
            } footer: {
                if isOwn {
                    Text("Sharing (streaming) only affects new streamed photos — it can't reach copies already streamed out. Neither switch ever changes your own saved photos. To stop the ones already streamed, use the control below.")
                        .onFrostedBackdrop()
                }
            }
            .cardSurface()

            // THE STOP — `withdraw_distribution`. The one control on this page that reaches BACKWARD, to the
            // copies this Click has already streamed. It is deliberately NOT switch 2 with a different label:
            // switch 2 is forward-only by design and stays that way, and folding the two together would
            // either quietly break that promise or quietly fail to keep this one. Own dependent only (the
            // server re-checks `is_guardian` regardless); not gated on membership or on recognition, because
            // a guardian who has already pulled their dependent out of the Click is exactly the person most
            // likely to want this, and the RPC works for them.
            if isOwn {
                Section {
                    if withdrawnThisSession {
                        // Hand-built rather than a `Label`: this confirmation runs to five lines, and a
                        // Label centres its glyph against the whole block, which parks the tick halfway
                        // down the paragraph. Aligned to the first line it reads as a tick on a sentence.
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "checkmark.circle")
                            Text(withdrawnConfirmation)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("withdraw-distribution-done")
                    } else {
                        Text(withdrawExplainer)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        // Two-tap arm-then-confirm, like every other consequential row (X45) — but NOT in
                        // the destructive red. Red is the app's functional signal for "this destroys
                        // something", and this destroys nothing: the photos stay where they are and expire
                        // on their own. Painting it red would tell a parent we deleted their dependent's
                        // photos, which is the one thing this control must never be mistaken for.
                        InlineConfirmButton(
                            title: "Stop sending out photos of \(name)",
                            systemImage: "hand.raised",
                            confirmVerb: "stop sending them out",
                            message: withdrawArmedConsequence,
                            isDestructive: false,
                            accessibilityID: "withdraw-distribution",
                            action: {
                                Task { await model.withdrawDistribution(personID); onChanged() }
                            })
                        .disabled(working)
                    }
                } header: {
                    Text("Photos already streamed")
                        .onFrostedBackdrop(.header)
                } footer: {
                    Text(withdrawLimit)
                        .onFrostedBackdrop()
                }
                .cardSurface()
            }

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
                    // X45 — arm-then-confirm INLINE (no modal popup): first tap arms, second tap removes.
                    InlineConfirmButton(
                        title: "Remove from \(clickName)",
                        systemImage: "person.crop.circle.badge.minus",
                        confirmVerb: "remove",
                        message: "They'll stop being recognised here. It's forward-only — it doesn't reach photos already taken.",
                        accessibilityID: "admin-remove-person",
                        action: {
                            Task {
                                await model.adminRemove(personID)
                                onChanged()
                                // The dependent is gone from the roster — close the sub-page back to the list.
                                if model.removeFailure == nil { dismiss() }
                            }
                        })
                    .disabled(working)
                } footer: {
                    Text("Another guardian brought \(name) into \(clickName). Removing them stops this Click recognising them — it's forward-only and doesn't reach photos already taken.")
                        .onFrostedBackdrop()
                }
                .cardSurface()
            }
        }
        .translucentCardList()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        // DONE-TO-ROOT (#4): the deepest Click screen (hub → Click → Recognised people → this dependent) —
        // the express "Done" pops the whole stack back to the flow root in one tap. Self-hides in a rig.
        .doneToFlowRoot()
        // ITEM 3 — the inline opt-in landed (the guardian flipped after consenting): reload so the now-
        // recognised dependent reads switch-1 ON, and tell the host to refresh its counts. `didOptIn` only
        // ever goes false→true, so this fires once on success.
        //
        // F10 — STALE-`distribute` CLIENT RESET. `opt_out_person` (migration 0007) stamps `state='opted_out'`
        // + drops the group wraps but does NOT clear `optin.distribute`; `opt_in_person` (migration 0053)
        // upserts the SAME row back to `state='approved'` on a revive, preserving a stale `distribute=true`
        // from a PRIOR streaming consent. Without a reset here, re-recognising a dependent would silently re-
        // enable streaming — violating "recognition and streaming are separate opt-ins". We force
        // `setDistribution(false)` after the reload so the streaming opt-in checklist EXPANDS honestly for
        // re-consent (and so `distributes` reads false). The RPC is a no-op for a fresh opt-in (the row's
        // `distribute` is already false → the model's `previous != distribute` guard short-circuits before
        // the wire call), so this costs nothing on the first-time path; it only writes when a stale true is
        // being cleared. Guardian-gated server-side, same as a manual flip.
        .onChange(of: optIn.didOptIn) { _, didOptIn in
            if didOptIn {
                Task {
                    await model.load()
                    await model.setDistribution(personID, to: false)
                    onChanged()
                }
            }
        }
        // F10 — CLIENT RESET of the consent arrays. The recognise / streaming consent checkboxes are `@State`
        // that PERSIST across an opt-in → opt-out → opt-in cycle on the same view instance. Without a reset,
        // a guardian who consents + flips ON, then toggles OFF (revoke / streaming-off), would see the
        // checklist re-appear with every box STILL ticked — the toggle would arm without re-consent. Reset
        // the corresponding array to all-false when the opted-in state reverts, so the gate re-arms honestly.
        .onChange(of: recognised) { old, new in
            if old && !new { recogniseConsent = [false, false, false, false] }
        }
        .onChange(of: distributes) { old, new in
            if old && !new { streamingConsent = [false, false, false, false] }
        }
        // ITEM 3 — a failed inline opt-in fails loud (the crypto/RPC threw): nothing changed.
        .alert("Couldn't switch \(name) on",
               isPresented: Binding(get: { optIn.failure != nil },
                                    set: { if !$0 { optIn.clearFailure() } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(optIn.failure ?? "")
        }
        // ITEM 3 — the duplicate-child nudge (#339), surfaced INLINE as a dialog instead of the modal's own
        // screen. "Join as co-guardian" sends the request; "Different child" proceeds with a fresh opt-in.
        .confirmationDialog("\(name) looks already enrolled in \(clickName)",
                            isPresented: Binding(get: { optIn.hasDuplicate },
                                                 set: { if !$0 { optIn.dismissDuplicate() } }),
                            titleVisibility: .visible) {
            Button("Join as co-guardian") { Task { await optIn.requestCoGuardian() } }
            Button("This is a different child") { Task { await optIn.proceedAsDifferentChild(consentRef: inlineConsentRef()) } }
            Button("Cancel", role: .cancel) { optIn.dismissDuplicate() }
        } message: {
            Text("Someone else in \(clickName) seems to have already brought this child in. Join their record as a co-guardian to keep a single record, or say it's a different child to add a new one.")
        }
        // X45 — SWITCH-1-OFF ("Stop recognising") and ADMIN-REMOVE both confirm INLINE now (the in-place
        // banner above / the arm-then-confirm row below), so there are no modal confirmation dialogs here.
    }

    // MARK: - ITEM 3 — switch-1 gating + inline consent

    /// ITEM 3: whether the Recognise toggle is interactive at all. A RECOGNISED own dependent's toggle is a
    /// free off/on switch (turn back off). A NOT-yet-recognised own dependent's toggle ARMS only once all
    /// four consent boxes are checked (the gated flip). A non-own / inactive / busy / model-less case is
    /// disabled. (A recognised dependent never needs re-consent — the one-time-per-(person × Click) rule.)
    private var switch1Enabled: Bool {
        guard isOwn, !working else { return false }
        if recognised { return true }                 // free toggle once recognised (turn off)
        guard isActiveMember, optIn.canOptIn else { return false }
        return allRecogniseConsented                   // arms only after the four boxes are ticked
    }

    /// ITEM 3: the toggle is ARMED (ready for the deliberate flip) — own, not-yet-recognised, all consented.
    private var switch1Armed: Bool {
        isOwn && !recognised && isActiveMember && optIn.canOptIn && allRecogniseConsented
    }

    /// Whether the STREAMING toggle is interactive. An already-streamed dependent's toggle is a free off/on
    /// switch (turn back off). A recognised-but-not-yet-streamed dependent's toggle ARMS only once both
    /// streaming consent boxes are checked (the gated first turn-on). A non-own / not-recognised / busy case
    /// is disabled.
    private var switch2Enabled: Bool {
        guard isOwn, recognised, !working else { return false }
        if distributes { return true }                 // free toggle once streamed (turn off)
        return allStreamingConsented                   // arms only after the streaming boxes are ticked
    }

    /// Switch 1. ON (from off) runs the INLINE opt-in (own dependent, after consent) — the deliberate flip.
    /// OFF (from on) confirms then revokes. A read-only (non-own) dependent's binding never fires the setter
    /// (the Toggle is `.disabled`), but the get still reflects server-truth recognition so the admin sees
    /// the real value.
    private var switch1Binding: Binding<Bool> {
        Binding(
            get: { recognised },
            set: { wantOn in
                guard isOwn else { return }
                if wantOn {
                    // The deliberate flip — only reachable when the toggle is armed (all four consented).
                    guard switch1Armed else { return }
                    Task { await optIn.optIn(consentRef: inlineConsentRef()) }
                } else {
                    pendingRevoke = true
                }
            })
    }

    /// ITEM 3: the on-device consent marker stamped into the opt-in (`p_consent_ref`) when the guardian
    /// flips after checking the four statements. Identity-free and on-device — it records THAT consent was
    /// given inline (and when), never who or any PII.
    private func inlineConsentRef() -> String {
        "inline-consent-v1:\(ISO8601DateFormatter().string(from: Date()))"
    }

    /// ITEM 3 — the inline RECOGNISE consent statements (no timers). Lifted from the old modal's consent copy
    /// (`OptInChildView.consentLine` headlines), category-neutralised to "this Click".
    private var recogniseConfirmations: [String] {
        [
            "\(name)'s face becomes recognisable to everyone in \(clickName).",
            "Only this Click's members can recognise them — the server never sees their face.",
            "You can switch this back off later, but it's forward-only.",
            "You stay \(name)'s steward — this doesn't hand them over."
        ]
    }

    /// The STREAMING consent statements (F10) — the four Carl signed off, honest about what streaming means:
    /// the clear photo reaches everyone in this Click for the retention window, it stays end-to-end encrypted
    /// (the relay never sees a face), switching off is forward-only (it can't pull back copies already
    /// streamed out), and it never touches the guardian's own saved photos. The person's name + the Click
    /// name are substituted in.
    private var streamingConfirmations: [String] {
        [
            "\(name)'s clear photos reach everyone in \(clickName) for the retention window.",
            "It's end-to-end encrypted — the relay that carries the photos never sees a face.",
            "Switching this off is forward-only — it can't pull back copies already streamed out.",
            "You stay \(name)'s steward, and this never touches your own saved photos."
        ]
    }

    /// Switch 2: set whether this recognised dependent appears in the streamed photos (`set_distribution`).
    /// Read reflects the server row; the setter is a no-op for a non-own or not-recognised dependent. Turning
    /// it ON the FIRST time is gated behind the streaming consent checklist (the switch arms only once both
    /// boxes are ticked, matching the recognise gate); once streamed it's a free off/on switch.
    private var switch2Binding: Binding<Bool> {
        Binding(
            get: { recognised && distributes },
            set: { wantOn in
                guard isOwn, recognised else { return }
                if wantOn && !distributes {
                    // The deliberate first turn-on — only reachable when the streaming checklist is consented.
                    guard allStreamingConsented else { return }
                }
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
            ? "On, the organization's camera recognises \(name) and can keep clear photos of them. Off, they're blurred like a stranger in every organization photo — no one sees them."
            : "On, the group recognises \(name) and whoever takes a photo keeps them clear in their own copy. Off, they're blurred like a stranger in every photo taken for the group — no one sees them."
    }

    /// Switch-2 title — category-aware.
    private var switch2Title: String {
        isSchool ? "Appear in the organization's streamed photos" : "Appear in the group's streamed photos"
    }

    /// Switch-2 detail when switch 1 is ON — the honest consequence, category-aware.
    private var switch2Detail: String {
        isSchool
            ? "On, \(name) is clear in the photos the organization streams — every parent sees them. Off, only the organization sees them; they're blurred for the parents."
            : "On, \(name) is clear in the streamed photos — everyone in the group sees them. Off, only the person who took each photo sees them; they're blurred for everyone else."
    }

    /// Switch-2 hint when it's DISABLED (switch 1 off): point at switch 1 first.
    private var switch2DisabledHint: String {
        "Turn on 'Recognise \(name)' first."
    }

    // MARK: - The stop — copy for `withdraw_distribution`

    // EVERY LINE BELOW IS LOAD-BEARING. The act is "stop handing out further copies of something we still
    // hold"; the misreading to avoid at all costs is "we deleted your dependent's photos". So the copy says
    // what stops, says plainly that nothing is deleted, and states the limit we have always stated — a copy
    // already in another family's library is beyond our reach. Do not shorten these into a promise the
    // product cannot keep.

    /// The standing line ABOVE the control — what makes this different from switch 2, in one breath. Switch
    /// 2 governs the next photo; this governs the ones already out on the relay.
    private var withdrawExplainer: String {
        "The switch above only changes new photos. This one reaches back: it stops us handing out any more copies of the photos of \(name) already streamed to \(clickName), and turns streaming off so nothing new goes out either."
    }

    /// Shown WHILE ARMED — the consequence, once, plainly. Honest that the stop is permanent for those
    /// copies (turning streaming back on is forward-only and never lifts it) and, in the same breath, that
    /// nothing is destroyed.
    private var withdrawArmedConsequence: String {
        "No one in \(clickName) will be able to open those photos again, and that part can't be undone. We don't delete them — they stay where they are and expire on their own."
    }

    /// The standing footer — the limit. A copy someone already opened or saved is on their phone, outside
    /// anything we control, and saying so here is the whole point.
    private var withdrawLimit: String {
        let recognitionNote = recognised
            ? "\(name) stays recognised either way, so the photographer still sees them clearly in their own photos, and your own photos don't change."
            : "This doesn't change recognition, and your own photos don't change."
        return "What we can't do is reach a copy someone has already opened or saved — that one lives on their phone now, and we've never pretended otherwise. \(recognitionNote) If nothing of \(name)'s has been streamed here, this simply has nothing to stop."
    }

    /// Shown in place of the control once this session's stop has landed. Says what happened, and repeats
    /// the limit rather than letting the moment of relief imply more than we did.
    private var withdrawnConfirmation: String {
        "Stopped. We're not handing out any more copies of the photos of \(name) already streamed to \(clickName), and streaming is off. Anyone who already had a copy still has it."
    }
}

// MARK: - Shared gated opt-in card (ITEM 8)

/// THE SHARED GATED OPT-IN CARD — the one founder layout both opt-in switches use (recognition AND
/// streaming): a leading accent icon + title + description at the TOP, an optional honest confirmation
/// CHECKBOX LIST in the middle (fully readable, multi-line — never truncated to one line), and the opt-in
/// SWITCH at the BOTTOM. While the checklist is present the switch is dimmed and ARMS only once every box is
/// ticked; the host owns the gate (`toggleEnabled`) and the crypto/RPC the flip runs. Pass `confirmations:
/// nil` for the free off/on state (already opted in) — the checklist collapses, leaving just the description
/// and the bottom toggle. Monochrome single-accent: the check is the accent fill, state reads via fill +
/// words, never colour. Wrapping text + a plain `VStack` work in both orientations.
private struct GatedOptInCard: View {
    /// The leading SF Symbol (accent) heading the card — `faceid` for recognise, `eye` for streaming.
    let icon: String
    /// The card title (the On/Off explanation headline).
    let title: String
    /// The one-line description under the title.
    let detail: String
    /// The confirmation statements to show as a checkbox list, or `nil` to collapse the checklist (the free
    /// off/on state once already opted in).
    let confirmations: [String]?
    /// The per-statement checked state — one bool per `confirmations` entry. The host arms its toggle off
    /// `allSatisfy`.
    @Binding var consent: [Bool]
    /// The accessibility-identifier prefix for the checklist, so the two cards' boxes are distinguishable in
    /// tests ("consent" for recognise, "streaming-consent" for streaming) — the recognise prefix keeps the
    /// existing `consent-checkbox-N` / `consent-checklist-header` identifiers.
    let consentIdentifierPrefix: String
    /// The bottom switch's label (e.g. "Opt-In" / "Appear in streamed photos").
    let toggleLabel: String
    /// The bottom switch binding — the host's gated flip (recognise opt-in / set-distribution).
    let isOn: Binding<Bool>
    /// Whether the bottom switch is interactive (the host's armed/free/disabled gate).
    let toggleEnabled: Bool
    /// Whether the title + label render at full strength (vs dimmed "confirm first"): true once armed /
    /// already opted in / read-only.
    let titleActive: Bool
    /// The tail line shown once every box is ticked — "All set — <armedHint>".
    let armedHint: String

    private var allConsented: Bool { consent.allSatisfy { $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1 — TITLE + DESCRIPTION at the top of the card (the On/Off explanation).
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.callout.weight(.medium))
                        // Dim the title while the toggle is still gated (not-yet-consented), so the disabled
                        // switch below reads as "confirm first", not broken.
                        .foregroundStyle(titleActive ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // 2 — the confirmation checkboxes, INSIDE the card, below the description. Shown ONLY while the
            // host passes statements (not-yet-opted-in); COLLAPSES to nothing once opted in.
            if let confirmations {
                confirmationChecklist(confirmations)
            }

            // 3 — the switch at the BOTTOM of the card.
            Divider().opacity(0.4)
            Toggle(isOn: isOn) {
                Text(toggleLabel)
                    .font(.callout.weight(.medium))
                    // Match the gated/dimmed treatment so a disabled control reads as "confirm first".
                    .foregroundStyle(titleActive ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!toggleEnabled)
        }
    }

    /// The confirmation checklist: a quiet "Confirm these to enable" header, then each statement as a
    /// tappable checkbox row. Shown UNDER the dimmed switch (not hidden behind a dead control), so the
    /// guardian sees exactly what arms it. The statement text is fully readable — multi-line, never
    /// truncated to one line (`fixedSize` + leading alignment) (ITEM 8). The check is the accent fill.
    @ViewBuilder private func confirmationChecklist(_ statements: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Confirm these to enable")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("\(consentIdentifierPrefix)-checklist-header")
            ForEach(Array(statements.enumerated()), id: \.offset) { index, statement in
                Button {
                    guard consent.indices.contains(index) else { return }
                    consent[index].toggle()
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: isChecked(index) ? "checkmark.circle.fill" : "circle")
                            .font(.body)
                            .foregroundStyle(isChecked(index) ? Color.accentColor : Color.secondary)
                        Text(statement)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            // Wrap to as many lines as the statement needs — never clipped to one line.
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(consentIdentifierPrefix)-checkbox-\(index)")
                .accessibilityAddTraits(isChecked(index) ? [.isSelected] : [])
            }
            Text(allConsented
                 ? "All set — \(armedHint)"
                 : "Tick each statement, then the switch below turns on.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(.top, 6)
    }

    /// A bounds-safe read of a checkbox state (defends against a `consent` array shorter than `statements`).
    private func isChecked(_ index: Int) -> Bool {
        consent.indices.contains(index) ? consent[index] : false
    }
}

// MARK: - ITEM 3 — inline opt-in controller

/// A thin `ObservableObject` wrapper around an OPTIONAL `OptInChildModel`, so `ClickDependentDetailView`
/// can drive the inline opt-in from a `@StateObject` even when there is nothing to opt in (a non-own /
/// no-account / model-less dependent → `model == nil`, every action a no-op, `canOptIn == false`). It
/// re-publishes the few `OptInChildModel` signals the detail view reacts to (working / failure / duplicate
/// / didOptIn) by forwarding the wrapped model's `objectWillChange`, and exposes the same crypto path
/// VERBATIM — the opt-in logic itself is never duplicated, only routed through here.
@MainActor
final class InlineOptInController: ObservableObject {
    /// The wrapped opt-in model, or `nil` when there's nothing to opt in. Private — the view reads only
    /// the derived flags below.
    private let model: OptInChildModel?
    private var forwarder: Task<Void, Never>?

    init(model: OptInChildModel?) {
        self.model = model
        // Forward the wrapped model's change notifications so SwiftUI re-renders the detail view when the
        // opt-in's working / failure / duplicate / didOptIn state changes. A `nil` model never changes.
        if let model {
            forwarder = Task { [weak self] in
                for await _ in model.objectWillChange.values {
                    self?.objectWillChange.send()
                }
            }
        }
    }

    deinit { forwarder?.cancel() }

    /// True when there is a real opt-in engine (own dependent + account) — gates whether the inline consent
    /// + flip are live at all.
    var canOptIn: Bool { model != nil }
    /// The wrapped model's in-flight flag (drives the detail view's "Updating…" + the disabled toggle).
    var isWorking: Bool { model?.isWorking ?? false }
    /// The wrapped model's fail-loud message, or `nil`.
    var failure: String? { model?.failure }
    /// True while the duplicate-child nudge (#339) is up.
    var hasDuplicate: Bool { model?.duplicateMatch != nil }
    /// True once the opt-in landed (the dependent is now recognised). Drives the detail view's reload.
    var didOptIn: Bool { model?.didOptIn ?? false }

    /// Run the inline opt-in, stamping the on-device consent marker (`p_consent_ref`). A no-op when there's
    /// no engine. Reuses `OptInChildModel.optInSelectedChild` verbatim — including its #339 duplicate check.
    func optIn(consentRef: String) async {
        await model?.optInSelectedChild(consentRef: consentRef)
    }

    /// "Join as co-guardian" — forward to the wrapped model's request path (#339).
    func requestCoGuardian() async { await model?.requestCoGuardian() }

    /// "Different child" — proceed with a fresh opt-in. The consent marker captured by the first
    /// `optIn(consentRef:)` call is preserved across the override inside `OptInChildModel`, so the eventual
    /// write still records it (`consentRef` here is accepted for call-site symmetry; the model owns the
    /// preserved value).
    func proceedAsDifferentChild(consentRef _: String) async {
        await model?.proceedAsDifferentChild()
    }

    /// Dismiss the duplicate nudge without acting (the model clears it on the next selection/override; here
    /// we just let the dialog close — re-tapping the armed flip re-runs the check).
    func dismissDuplicate() {}

    /// Clear a surfaced failure so the alert can be re-shown on a later failure.
    func clearFailure() { model?.failure = nil }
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
