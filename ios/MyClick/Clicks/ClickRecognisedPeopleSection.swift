import SwiftUI
import RecognitionKit

/// **Recognised people** through the shared List-Item Pattern. The PERSONS opted into this Click's
/// recognition roster (Clicks UX wave-2 #6) — deliberately distinct from "Members" (the accounts): a
/// member is a human with an account; a recognised person is someone a guardian opted IN (often a child).
///
///   * `ClickRecognisedPeopleRow` — the call-site row ("Recognised people [n]", description in the card,
///     a chevron). Owns the model, loads on appear so the count is live.
///   * `ClickRecognisedPeopleSubscreen` — the subscreen: "Bring someone in" (the cross-Click opt-in) at
///     the TOP, then the people. Each person row swipes left to remove-from-recognition (the existing
///     guardian-gated `opt_out_person`), behind a confirmation.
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
    /// Fired when a cross-Click opt-in succeeds (a PENDING approval was minted). The host wires this to
    /// reload the sibling "Pending approvals" queue, so the new approval shows immediately instead of
    /// staying hidden until the Click detail screen is left and re-entered (the refresh-miss fix).
    var onOptedIn: () -> Void = {}

    @StateObject private var model: ClickRecognisedPeopleModel

    init(clickID: UUID, clickName: String, accountID: UUID?,
         enrolledChildren: @escaping () -> [EnrolledPerson], isActiveMember: Bool,
         onOptedIn: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.accountID = accountID
        self.enrolledChildren = enrolledChildren
        self.isActiveMember = isActiveMember
        self.onOptedIn = onOptedIn
        _model = StateObject(wrappedValue: ClickRecognisedPeopleModel(clickID: clickID))
    }

    #if DEBUG
    /// DEBUG seam: inject a model already seeded by a fake so a camera-less rig can render the row + drill-in.
    init(clickID: UUID, clickName: String, accountID: UUID?,
         enrolledChildren: @escaping () -> [EnrolledPerson], isActiveMember: Bool,
         model: ClickRecognisedPeopleModel, onOptedIn: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.clickName = clickName
        self.accountID = accountID
        self.enrolledChildren = enrolledChildren
        self.isActiveMember = isActiveMember
        self.onOptedIn = onOptedIn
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
                clickID: clickID, clickName: clickName, accountID: accountID,
                enrolledChildren: enrolledChildren, isActiveMember: isActiveMember, model: model,
                onOptedIn: onOptedIn)
        }
        .task { await model.load() }
    }
}

// MARK: - Subscreen

struct ClickRecognisedPeopleSubscreen: View {
    let clickID: UUID
    let clickName: String
    let accountID: UUID?
    let enrolledChildren: () -> [EnrolledPerson]
    let isActiveMember: Bool
    /// Fired when the cross-Click opt-in succeeds (a PENDING approval was minted), so the host can reload
    /// the sibling "Pending approvals" queue immediately. Defaults to a no-op (rigs/previews).
    var onOptedIn: () -> Void = {}

    @ObservedObject var model: ClickRecognisedPeopleModel

    /// A pending remove-from-recognition awaiting confirmation.
    @State private var pendingRevoke: RecognisedPersonRow?
    /// Drives the "Bring someone in" sheet (the cross-Click opt-in).
    @State private var showOptInChild = false

    var body: some View {
        CollectionSubscreen(
            title: "Recognised people",
            // ADD-AT-TOP = "Bring someone in" (the existing cross-Click opt-in). Only an active member
            // with a session can opt one of their people in; otherwise no add affordance.
            addLabel: (isActiveMember && accountID != nil) ? "Bring someone in" : nil,
            addSystemImage: "person.crop.circle.badge.plus",
            addAction: (isActiveMember && accountID != nil) ? { showOptInChild = true } : nil
        ) {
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
        // THE CROSS-CLICK OPT-IN sheet — bring one of your enrolled people into this Click. Reloads this
        // list on dismiss so an approved opt-in shows up (it lands in Pending approvals first, but a
        // re-fetch keeps the list honest). `onOptedIn` fires the MOMENT the opt-in lands (a PENDING
        // approval is minted) so the host reloads the sibling "Pending approvals" queue immediately — the
        // refresh-miss fix; it's a separate concern from this list's own on-dismiss reload.
        .sheet(isPresented: $showOptInChild, onDismiss: { Task { await model.load() } }) {
            if let accountID {
                OptInChildView(
                    model: OptInChildModel(
                        targetClickID: clickID,
                        targetClickName: clickName,
                        accountID: accountID,
                        children: enrolledChildren()),
                    onOptedIn: onOptedIn)
            }
        }
    }

    /// One recognised person: their real name (decrypted on-device) or a neutral fail-closed placeholder,
    /// plus a spinner while its own remove is in flight.
    @ViewBuilder private func recognisedRow(_ row: RecognisedPersonRow) -> some View {
        HStack(spacing: 12) {
            // FAIL-CLOSED: a name that didn't resolve shows a neutral placeholder — never a leaked stub,
            // plaintext, or another person's name. Reads as a KNOWN face whose name hasn't synced yet, NOT
            // an anonymous stranger.
            Text(model.displayName(forPerson: row.personID) ?? "Recognised · name not set yet").font(.body)
            Spacer(minLength: 12)
            if model.removing == row.personID { ProgressView() }
        }
        .padding(.vertical, 2)
    }
}
