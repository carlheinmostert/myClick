import SwiftUI
import RecognitionKit

/// **Recognised people** through the shared List-Item Pattern. The PERSONS opted into this Click's
/// recognition roster (Clicks UX wave-2 #6) — deliberately distinct from "Members" (the accounts): a
/// member is a human with an account; a recognised person is someone a guardian opted IN (often a child).
///
///   * `ClickRecognisedPeopleRow` — the call-site row ("Recognised people [n]", description in the card,
///     a chevron). Owns the recognised-people model AND (for an admin) the pending-approvals model,
///     loading both on appear so the count is live and the pending count drives the attention badge.
///   * `ClickRecognisedPeopleSubscreen` — the subscreen: "Bring someone in" (the cross-Click opt-in) at
///     the TOP, then any opt-ins WAITING for approval (each a row with Approve / Reject — the old
///     "Pending approvals" queue folded in here), then the approved people. Each approved row swipes left
///     to remove-from-recognition (the existing guardian-gated `opt_out_person`), behind a confirmation.
///
/// Names are E2EE at rest (migration 0020/0028); the model decrypts on-device and fails closed to a
/// neutral placeholder (never a leaked or wrong name). Monochrome; both orientations.

// MARK: - Call-site row

struct ClickRecognisedPeopleRow: View {
    let clickID: UUID
    /// The Click's decrypted name — for the opt-in sheet's copy.
    let clickName: String
    /// The signed-in account id — the opt-in's owner. `nil` (no session) hides the add affordance.
    let accountID: UUID?
    /// The guardian's enrolled people — the "Bring someone in" pick list.
    let enrolledChildren: () -> [EnrolledPerson]
    /// Whether the viewer is an ACTIVE member — gates "Bring someone in" (a pending/left membership holds
    /// no group key, so it can't run a cross-Click opt-in).
    let isActiveMember: Bool
    /// Whether the viewer is an admin — gates the inline approval queue + its attention badge. A non-admin
    /// sees the recognised people but not the pending opt-ins (only an admin can approve them).
    let isAdmin: Bool
    /// Called after a successful approve / reject of an opt-in so the host (`ClickDetailView`) can refresh
    /// the HUB's server-blind owed-action counts (`ActionableCountsModel`) — the single source the My Clicks
    /// per-row badge, the My Clicks button badge, and the top pill total all read. Without this, approving
    /// an opt-in cleared only this screen's local attention badge and left a stale count up the hierarchy
    /// until a full reload. Mirrors how `ClickMembersRow` already propagates its admit/reject.
    var onChanged: () -> Void = {}

    @StateObject private var model: ClickRecognisedPeopleModel
    /// The approval queue for this Click — owned here so the pending count drives the row's attention
    /// badge (the old standalone "Pending approvals" queue folded into Recognised people). Loaded on
    /// appear for an admin viewer; a non-admin gets an empty list server-side (the badge stays 0).
    @StateObject private var pendingModel: PendingApprovalsModel

    init(clickID: UUID, clickName: String, accountID: UUID?,
         enrolledChildren: @escaping () -> [EnrolledPerson], isActiveMember: Bool, isAdmin: Bool,
         onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.accountID = accountID
        self.enrolledChildren = enrolledChildren
        self.isActiveMember = isActiveMember
        self.isAdmin = isAdmin
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: ClickRecognisedPeopleModel(clickID: clickID))
        _pendingModel = StateObject(wrappedValue: PendingApprovalsModel(clickID: clickID))
    }

    #if DEBUG
    /// DEBUG seam: inject a recognised-people model (and optionally a pending-approvals model) already
    /// seeded by a fake so a camera-less rig can render the row + drill-in, including the inline pending rows.
    init(clickID: UUID, clickName: String, accountID: UUID?,
         enrolledChildren: @escaping () -> [EnrolledPerson], isActiveMember: Bool, isAdmin: Bool,
         model: ClickRecognisedPeopleModel, pendingModel: PendingApprovalsModel? = nil,
         onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.accountID = accountID
        self.enrolledChildren = enrolledChildren
        self.isActiveMember = isActiveMember
        self.isAdmin = isAdmin
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: model)
        _pendingModel = StateObject(wrappedValue: pendingModel ?? PendingApprovalsModel(clickID: clickID))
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
            description: "The people your camera recognises in this Click — not the same as its members. Only members can see this, and the server can't read any of it.",
            // The pending-approvals count surfaces as the attention badge — an opt-in waiting for approval
            // is an action the admin owes. They approve it inside the Recognised-people subscreen.
            attentionCount: isAdmin ? pendingModel.count : 0
        ) {
            ClickRecognisedPeopleSubscreen(
                clickID: clickID, clickName: clickName, accountID: accountID,
                enrolledChildren: enrolledChildren, isActiveMember: isActiveMember, isAdmin: isAdmin,
                model: model, pendingModel: pendingModel, onChanged: onChanged)
        }
        .task { await model.load() }
        // Load the approval queue too (admin-only — a non-admin gets an empty list), so the badge is live.
        .task { if isAdmin { await pendingModel.load() } }
    }
}

// MARK: - Subscreen

struct ClickRecognisedPeopleSubscreen: View {
    let clickID: UUID
    let clickName: String
    let accountID: UUID?
    let enrolledChildren: () -> [EnrolledPerson]
    let isActiveMember: Bool
    /// Whether the viewer is an admin — gates the inline approval queue (only an admin can approve opt-ins).
    var isAdmin: Bool = false
    /// Called after a successful approve / reject so the host (`ClickDetailView`) can refresh the hub's
    /// server-blind owed-action counts — clearing the per-Click row badge, the My Clicks button badge, and
    /// the top pill total all the way up the hierarchy, not just this screen's local attention badge.
    var onChanged: () -> Void = {}

    @ObservedObject var model: ClickRecognisedPeopleModel
    /// The approval queue — opt-ins waiting for approval, rendered at the TOP of the list (the old
    /// standalone "Pending approvals" queue folded in). Admin-only data; a non-admin gets an empty list.
    @ObservedObject var pendingModel: PendingApprovalsModel

    /// A pending remove-from-recognition awaiting confirmation.
    @State private var pendingRevoke: RecognisedPersonRow?
    /// Drives the "Bring someone in" sheet (the cross-Click opt-in).
    @State private var showOptInChild = false

    init(clickID: UUID, clickName: String, accountID: UUID?,
         enrolledChildren: @escaping () -> [EnrolledPerson], isActiveMember: Bool, isAdmin: Bool = false,
         model: ClickRecognisedPeopleModel, pendingModel: PendingApprovalsModel? = nil,
         onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.accountID = accountID
        self.enrolledChildren = enrolledChildren
        self.isActiveMember = isActiveMember
        self.isAdmin = isAdmin
        self.onChanged = onChanged
        self._model = ObservedObject(wrappedValue: model)
        self._pendingModel = ObservedObject(wrappedValue: pendingModel ?? PendingApprovalsModel(clickID: clickID))
    }

    var body: some View {
        CollectionSubscreen(
            title: "Recognised people",
            // ADD-AT-TOP = "Bring someone in" (the existing cross-Click opt-in). Only an active member
            // with a session can opt one of their people in; otherwise no add affordance.
            addLabel: (isActiveMember && accountID != nil) ? "Bring someone in" : nil,
            addSystemImage: "person.crop.circle.badge.plus",
            addAction: (isActiveMember && accountID != nil) ? { showOptInChild = true } : nil
        ) {
            // WAITING FOR APPROVAL — the opt-in approval queue, folded in from the old standalone "Pending
            // approvals" queue. Admin-only, and shown only when someone's actually waiting (an empty queue
            // is noise here — the count already lives as the call-site attention badge). Each row is
            // Approve / Reject; Approve adds the person to this Click's recognition.
            if isAdmin {
                if let confirmation = pendingModel.actionConfirmation {
                    Section {
                        Text(confirmation)
                            .font(.callout).foregroundStyle(.secondary)
                            .task(id: confirmation) {
                                try? await Task.sleep(nanoseconds: 3_000_000_000)
                                pendingModel.actionConfirmation = nil
                            }
                    }
                    .cardSurface()
                }
                if case .loaded(let pendingRows) = pendingModel.state, !pendingRows.isEmpty {
                    Section {
                        ForEach(pendingRows, id: \.optinID) { row in
                            // After Approve/Reject, reload BOTH local lists so the person moves immediately:
                            // `model` (the recognised list) picks the newly-approved person up, and
                            // `pendingModel` drops the row + updates the shared attention-badge count. Then
                            // propagate `onChanged` so the HUB's owed-action count refreshes too — without it
                            // the per-Click row badge, the My Clicks button badge, and the top pill stay stale
                            // until a full reload.
                            PendingApprovalApprovalRow(model: pendingModel, row: row,
                                onChanged: {
                                    Task { await model.load(); await pendingModel.load() }
                                    onChanged()
                                })
                        }
                    } header: {
                        Text("Waiting for approval")
                    } footer: {
                        Text("Approving adds this person to the Click's recognition — only members can recognise them, and the server can't read any of it.")
                            .font(.caption)
                    }
                    .cardSurface()
                }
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
                case .loaded(let rows):
                    if rows.isEmpty {
                        Text("No one's recognised here yet.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        ForEach(rows) { row in
                            recognisedRow(row)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        pendingRevoke = row
                                    } label: {
                                        Label("Remove", systemImage: "person.crop.circle.badge.minus")
                                    }
                                }
                        }
                    }
                }
            }
            .cardSurface()
        }
        .task { await model.load() }
        // Load the approval queue too (admin-only — a non-admin gets an empty list), so the inline rows
        // and the call-site badge are live.
        .task { if isAdmin { await pendingModel.load() } }
        // A failed approve / reject fails loud (no silent fallback): the opt-in stays pending and we say so.
        .alert("Couldn't update that",
               isPresented: Binding(get: { pendingModel.actionFailure != nil },
                                    set: { if !$0 { pendingModel.actionFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(pendingModel.actionFailure ?? "")
        }
        // REMOVE-FROM-RECOGNITION confirm — honest about the one-Click scope: it opts this person out of
        // THIS Click only; their other Clicks and your family recognition are untouched.
        .confirmationDialog("Remove from recognition?",
                            isPresented: Binding(get: { pendingRevoke != nil },
                                                 set: { if !$0 { pendingRevoke = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let row = pendingRevoke { Task { await model.revoke(row.personID) } }
                pendingRevoke = nil
            }
            Button("Keep them", role: .cancel) { pendingRevoke = nil }
        } message: {
            Text("They'll stop being recognised in this Click. It doesn't reach photos already taken, and it leaves your other Clicks alone.")
        }
        // A failed remove fails loud; the person stays in the list so it can be retried.
        .alert("Couldn't do that",
               isPresented: Binding(get: { model.removeFailure != nil },
                                    set: { if !$0 { model.removeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.removeFailure ?? "")
        }
        // A failed distribute toggle fails loud; the optimistic row was already reverted, so the shown state
        // matches the server (never an over-claimed "shared"). The guardian can retry.
        .alert("Couldn't change sharing",
               isPresented: Binding(get: { model.distributeFailure != nil },
                                    set: { if !$0 { model.distributeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.distributeFailure ?? "")
        }
        // THE CROSS-CLICK OPT-IN sheet — bring one of your enrolled people into this Click. Reloads this
        // list on dismiss so an approved opt-in shows up (it lands in the approval queue first, but a
        // re-fetch keeps the list honest). `onOptedIn` fires the MOMENT the opt-in lands (a PENDING
        // approval is minted), so it reloads THIS subscreen's approval queue right here — the new opt-in
        // appears at the top of this same screen without leaving and re-entering. (When the opter is also
        // the admin, this is the common path: opt one of your people in, then approve them inline.)
        .sheet(isPresented: $showOptInChild, onDismiss: { Task { await model.load() } }) {
            if let accountID {
                OptInChildView(
                    model: OptInChildModel(
                        targetClickID: clickID,
                        targetClickName: clickName,
                        accountID: accountID,
                        children: enrolledChildren()),
                    onOptedIn: { if isAdmin { Task { await pendingModel.load() } } })
            }
        }
    }

    /// One recognised person: their real name (decrypted on-device) or a neutral fail-closed placeholder,
    /// a spinner while its own remove is in flight, and the per-child DISTRIBUTE control. A GUARDIAN of this
    /// child gets an interactive "Appear in shared photos" toggle (sharing-on/off); anyone else (an admin
    /// viewing another's child) sees a READ-ONLY word indicator. Distribution-off blurs the child in every
    /// published copy while keeping them recognised + clear in the photographer's own My Photos copy.
    @ViewBuilder private func recognisedRow(_ row: RecognisedPersonRow) -> some View {
        // Guardian-of-THIS-child via SERVER truth FIRST (`fetch_my_persons`, guardianship-gated): a person
        // this account guards is in `model.guardedPersonIDs`. This SURVIVES A REINSTALL, unlike the local
        // roster (which a reinstall wipes — leaving a guardian shown the read-only "Not shared" with no way
        // to edit their own child). Union with the local check for the offline / just-enrolled case. The
        // server re-checks `is_guardian` on the write, so this only gates which control we SHOW — never trust.
        let isGuardianOfThisChild = model.guardedPersonIDs.contains(row.personID)
            || enrolledChildren().contains { $0.id == row.personID }
        HStack(spacing: 12) {
            // FAIL-CLOSED: a name that didn't resolve shows a neutral placeholder — never a leaked stub,
            // plaintext, or another person's name. Reads as a KNOWN face whose name hasn't synced yet, NOT
            // an anonymous stranger.
            Text(model.displayName(forPerson: row.personID) ?? "Recognised · name not set yet").font(.body)
            Spacer(minLength: 12)
            if model.removing == row.personID {
                ProgressView()
            } else if isGuardianOfThisChild {
                // BUTTON-STYLE toggle, NOT a SwiftUI `Toggle`: a Button consumes only a TAP, never a drag, so
                // it can't starve the row's trailing swipe-to-remove (the descendant-gesture starvation gotcha
                // — can't device-test here, so the least-gesture-greedy control is the safe default). Monochrome
                // single-accent: the accent-tinted filled glyph reads as ON, the outline + secondary as OFF.
                Button {
                    Task { await model.setDistribution(row.personID, to: !row.distribute) }
                } label: {
                    Label(row.distribute ? "Appears in shared photos" : "Hidden from shared photos",
                          systemImage: row.distribute ? "checkmark.circle.fill" : "eye.slash.circle")
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .foregroundStyle(row.distribute ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Appear in shared photos")
                .accessibilityValue(row.distribute ? "On" : "Off")
            } else {
                // READ-ONLY indicator for a non-guardian (e.g. an admin viewing another guardian's child): the
                // word-state only, no affordance — only the child's guardian can change it (server-gated).
                Text(row.distribute ? "Shared" : "Not shared")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
