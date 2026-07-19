import SwiftUI

/// Tap destination for approval-required APNs notifications. It fetches the Click row through the normal
/// RPC path, resolves the Click name in-app, and then mounts the existing Members approval surface.
struct ApprovalNotificationDestinationView: View {
    let route: ApprovalDeepLink

    @StateObject private var clicks = ClicksListModel()
    @StateObject private var members: ClickMembersModel
    @StateObject private var pendingMembers: PendingMembersModel
    @Environment(\.dismiss) private var dismiss

    init(route: ApprovalDeepLink) {
        self.route = route
        _members = StateObject(wrappedValue: ClickMembersModel(
            clickID: route.clickID,
            selfAccountID: nil,
            viewerIsAdmin: false))
        _pendingMembers = StateObject(wrappedValue: PendingMembersModel(clickID: route.clickID))
    }

    var body: some View {
        NavigationStack {
            Group {
                if clicks.isLoading && !clicks.hasLoaded {
                    ProgressView("Opening approvals...")
                } else if let click = clicks.clicks.first(where: { $0.clickID == route.clickID }) {
                    if canOpenApprovalSurface(for: click) {
                        ClickMembersSubscreen(
                            clickID: click.clickID,
                            category: click.category,
                            viewerIsAdmin: click.isAdmin,
                            clickName: clicks.displayName(forClick: click.clickID) ?? "Click",
                            inviterDisplayName: nil,
                            sealInviterName: { nil },
                            model: members,
                            pendingModel: pendingMembers,
                            onChanged: { Task { await clicks.load() } })
                    } else {
                        unavailable(unavailableMessage(for: click))
                    }
                } else if clicks.hasLoaded {
                    unavailable("We couldn't find that Click for this account.")
                } else {
                    ProgressView("Opening approvals...")
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            await clicks.load()
            await members.load()
            await pendingMembers.load()
            await members.loadCaptureRequests()
        }
    }

    private var title: String {
        switch route.kind {
        case .captureRequest: return "Photographer request"
        case .memberRequest: return "Member request"
        case .captureRequestApproved, .captureRequestRejected,
             .memberRequestApproved, .memberRequestRejected:
            return "Request update"
        }
    }

    /// Admins can open every approval route; member-request also opens for active members (e.g. the
    /// hub inviter who shared the link but is not an admin).
    private func canOpenApprovalSurface(for click: MyClickRow) -> Bool {
        guard click.state == .active else { return false }
        switch route.kind {
        case .memberRequest:
            return true
        case .captureRequest:
            return click.isAdmin
        case .captureRequestApproved, .captureRequestRejected,
             .memberRequestApproved, .memberRequestRejected:
            return true
        }
    }

    private func unavailableMessage(for click: MyClickRow) -> String {
        switch route.kind {
        case .captureRequest:
            return "This approval needs an admin of this Click."
        case .memberRequest:
            return click.state == .active
                ? "We couldn't open this join request right now."
                : "This join request isn't active for this account anymore."
        case .captureRequestApproved, .captureRequestRejected,
             .memberRequestApproved, .memberRequestRejected:
            return "We couldn't find that request update for this account."
        }
    }

    private func unavailable(_ message: String) -> some View {
        List {
            Section {
                Text(message)
                    .foregroundStyle(.secondary)
                // Full width: this whole screen is the message plus this one control, so Refresh IS the
                // screen's main action. Opaque blue fill + white label — a tint-following style would
                // inherit the `.tint(CardSurfacePalette.panel)` that `translucentCardList()` puts in the
                // environment for the nav bar and render this near-black on the near-black card plate.
                Button("Refresh") {
                    Task {
                        await clicks.load()
                        await members.load()
                        await pendingMembers.load()
                        await members.loadCaptureRequests()
                    }
                }
                .buttonStyle(StableProminentButtonStyle())
            }
            .cardSurface()
        }
        .translucentCardList()
    }
}
