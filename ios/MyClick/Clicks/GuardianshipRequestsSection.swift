import SwiftUI

/// The CANONICAL GUARDIAN'S ACCEPT INBOX section (#339), shown on the Clicks hub: the pending requests
/// from second guardians asking to co-guardian a child the caller already guards. Each row is one
/// request; Accept grants co-guardianship of the EXISTING record (no duplicate Person is minted),
/// Decline closes it. A visible confirmation on success (mirrors `PendingApprovalsSection`).
///
/// Owns its own `@StateObject` model so the hosting list stays untouched; loads on appear and fails
/// loud. The section renders ONLY when there's something to show (a pending request, or a load that's
/// in flight / failed) — zero requests adds no noise to the hub. **Identity gap:** there's no requester
/// display name yet (the cross-account name gap, same as the pending-members queue), so each row shows
/// an honest short id stub, never a fabricated name.
///
/// Monochrome throughout (state via words/weight, never colour); works in both orientations (a plain
/// List section). Not `private` so the DEBUG rig can mount it with a seeded model.
struct GuardianshipRequestsSection: View {
    /// Called after a successful accept / decline so the host can refresh anything that depends on
    /// guardianship (e.g. the people list). Optional.
    var onChanged: () -> Void = {}

    @StateObject private var model: GuardianshipRequestsModel

    init(onChanged: @escaping () -> Void = {}) {
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: GuardianshipRequestsModel())
    }

    #if DEBUG
    /// DEBUG seam: inject a model already seeded by a fake so the camera-less rig can render the inbox
    /// (production lacks the #339 RPCs on the live project — they're on the Supabase staging branch).
    init(model: GuardianshipRequestsModel, onChanged: @escaping () -> Void = {}) {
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
    }

    /// One pending request: an honest short label for the requester + the child (no names yet — the
    /// cross-account name gap), with Accept / Decline. While ANY action is in flight every row's buttons
    /// disable (one at a time), so a double-tap can't race the backend.
    @ViewBuilder private func requestRow(_ request: GuardianshipRequestRow) -> some View {
        let isWorkingThis = model.working == request.requestID
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Someone wants to co-guardian your child").font(.body)
                // The only honest handle until named accounts land: short id stubs for the requester
                // and the child record, so two requests are still tellable apart.
                Text("From \(Self.shortID(request.requesterAccountID)) · child \(Self.shortID(request.personID))")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if isWorkingThis {
                ProgressView()
            } else {
                Button("Decline", role: .destructive) {
                    Task { await model.decline(request.requestID); if model.actionFailure == nil { onChanged() } }
                }
                .lineLimit(1)
                .fixedSize()
                .buttonStyle(.bordered)
                .disabled(model.working != nil)
                Button("Accept") {
                    Task { await model.accept(request.requestID); if model.actionFailure == nil { onChanged() } }
                }
                .lineLimit(1)
                .fixedSize()
                .buttonStyle(.borderedProminent)
                .tint(.primary)
                .disabled(model.working != nil)
            }
        }
    }

    /// A short, honest stand-in for an id until named accounts land: the first block of the UUID.
    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}
