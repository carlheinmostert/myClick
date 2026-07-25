import SwiftUI

/// The CANONICAL GUARDIAN'S ACCEPT INBOX section (#339), mounted at the TOP OF MY FAMILY
/// (`RosterListView`): the pending requests from second guardians asking to co-guardian a child the
/// caller already guards. Each row is one request; Accept grants co-guardianship of the EXISTING record
/// (no duplicate Person is minted), Decline closes it. A visible confirmation on success (mirrors
/// `PendingApprovalsSection`).
///
/// **Why My Family and not a screen of its own.** This follows the inline-queue doctrine the pending
/// queues already wear (see `PendingQueuesSection` — an approval queue renders INLINE at the top of the
/// list where its records live, and the pending count becomes the attention badge on the call-site row).
/// The records here are the caller's own children, which live in My Family — so the queue sits above the
/// enrolled-people list, and the hub's My Family row carries the count as its badge
/// (`ActionableCountsModel.coGuardianRequests`). It used to hang off `ClicksListView`, the standalone
/// manage-Clicks screen that `MyClicksHubView` retired, which left the accept side of a two-sided consent
/// flow with no route to it in the shipping app.
///
/// Owns its own `@StateObject` model so the hosting list stays untouched; loads on appear and fails
/// loud. The section renders ONLY when there's something to show (a pending request, or a load that's
/// in flight / failed) — zero requests adds no noise to My Family. **Identity gap:** there is no
/// REQUESTER display name yet (the cross-account name gap, same as the pending-members queue), so the
/// row shows an honest short id stub for them, never a fabricated name. The CHILD is resolvable — the
/// caller guards them, so their name is in the host's own roster and is threaded in via `childName`.
///
/// Monochrome throughout (state via words/weight, never colour); works in both orientations (a plain
/// List section). Not `private` so the DEBUG rig can mount it with a seeded model.
struct GuardianshipRequestsSection: View {
    /// Resolves one of the caller's OWN children to their display name, or `nil` when the host can't
    /// place them. The host (My Family) already holds this roster, so the row can name the child the
    /// request is about instead of showing only an id stub. Fail-closed: `nil` falls back to the stub,
    /// never to a fabricated name.
    var childName: (UUID) -> String? = { _ in nil }
    /// Called after a successful accept / decline so the host can refresh anything that depends on
    /// guardianship (e.g. the people list). Optional.
    var onChanged: () -> Void = {}

    @StateObject private var model: GuardianshipRequestsModel

    init(childName: @escaping (UUID) -> String? = { _ in nil },
         onChanged: @escaping () -> Void = {}) {
        self.childName = childName
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: GuardianshipRequestsModel())
    }

    #if DEBUG
    /// DEBUG seam: inject a model already seeded by a fake so the camera-less rig can render the inbox
    /// (production lacks the #339 RPCs on the live project — they're on the Supabase staging branch).
    init(model: GuardianshipRequestsModel,
         childName: @escaping (UUID) -> String? = { _ in nil },
         onChanged: @escaping () -> Void = {}) {
        self.childName = childName
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: model)
    }
    #endif

    var body: some View {
        // Render nothing for the common zero-requests case (keeps the hub clean); the `.task` still runs
        // on the EmptyView so a request that arrives later surfaces on the next load.
        Group {
            if model.hasContent {
                section
            } else {
                EmptyView()
            }
        }
        .task { await model.load() }
        .alert("Couldn't update that",
               isPresented: Binding(get: { model.actionFailure != nil },
                                    set: { if !$0 { model.actionFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.actionFailure ?? "")
        }
    }

    @ViewBuilder private var section: some View {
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
            case .loaded(let rows):
                if let confirmation = model.actionConfirmation {
                    Text(confirmation)
                        .font(.callout).foregroundStyle(.secondary)
                        .task(id: confirmation) {
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                            model.actionConfirmation = nil
                        }
                }
                ForEach(rows) { request in
                    requestRow(request)
                }
            }
        } header: {
            Text("Co-guardian requests")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Someone asked to co-guardian one of your children. Accepting shares that one record with them — no second copy is made. Only you can see this, and the server can't read any of it.")
                .onFrostedBackdrop()
        }
        // Self-plating, like every other section in the lists this mounts into: `translucentCardList()`
        // only reaches cells through a Section-level `.listRowBackground`. It also pins `.tint` to
        // `CardSurfacePalette.panel`, which is exactly why the buttons below are `.plain` + `.primary`
        // and `.borderless` + `.destructive` rather than filled pills.
        .cardSurface()
    }

    /// One pending request, wearing the shared `PendingApprovalRowLayout` — the same fit-driven shape the
    /// admit queue, the opt-in approval queue and the photographer-request queue wear. The actions sit on
    /// the SAME row as the title and vertically centred against it, re-flowing beneath it (and finally to
    /// one action per line) only where the title would collapse to a bare ellipsis or the labels would
    /// hyphen-break. The bespoke `.bordered` / `.borderedProminent` pair this replaced had no such
    /// fallback: at large Dynamic Type sizes "De-/cline" hyphen-broke and overlapped the title.
    ///
    /// Title is the CHILD the request is about (their name when the host can resolve it — the caller
    /// guards them, so it is in the host's roster — else an honest id stub). Subtitle carries the ask plus
    /// the REQUESTER's stub, which is still the only honest handle we have for another account until
    /// named accounts land. While ANY action is in flight every row's buttons disable (one at a time), so
    /// a double-tap can't race the backend.
    @ViewBuilder private func requestRow(_ request: GuardianshipRequestRow) -> some View {
        let isWorkingThis = model.working == request.requestID
        PendingApprovalRowLayout(
            title: childName(request.personID) ?? "Your child · \(Self.shortID(request.personID))",
            subtitle: "Asked to co-guardian · from \(Self.shortID(request.requesterAccountID))",
            isBusy: isWorkingThis
        ) {
            Button("Decline", role: .destructive) {
                Task { await model.decline(request.requestID); if model.actionFailure == nil { onChanged() } }
            }
            .buttonStyle(.borderless)
            .disabled(model.working != nil)
        } approve: {
            Button("Accept") {
                Task { await model.accept(request.requestID); if model.actionFailure == nil { onChanged() } }
            }
            // `.plain` + `.primary`: `.borderless` inherits `CardSurfacePalette.panel` tint and
            // renders dark-on-dark on the card plate.
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .disabled(model.working != nil)
        }
    }

    /// A short, honest stand-in for an id until named accounts land: the first block of the UUID.
    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}
