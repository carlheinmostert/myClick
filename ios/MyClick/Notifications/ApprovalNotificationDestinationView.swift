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
            viewerIsAdmin: true))
        _pendingMembers = StateObject(wrappedValue: PendingMembersModel(clickID: route.clickID))
    }

    var body: some View {
        NavigationStack {
            Group {
                if clicks.isLoading && !clicks.hasLoaded {
                    ProgressView("Opening approvals...")
                } else if let click = clicks.clicks.first(where: { $0.clickID == route.clickID }) {
                    if click.isAdmin && click.state == .active {
                        ClickMembersSubscreen(
                            clickID: click.clickID,
                            category: click.category,
                            viewerIsAdmin: true,
                            clickName: clicks.displayName(forClick: click.clickID) ?? "Click",
                            inviterDisplayName: nil,
                            sealInviterName: { nil },
                            model: members,
                            pendingModel: pendingMembers,
                            onChanged: { Task { await clicks.load() } })
                    } else {
                        unavailable("This approval needs an admin of this Click.")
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

    private func unavailable(_ message: String) -> some View {
        List {
            Section {
                Text(message)
                    .foregroundStyle(.secondary)
                Button("Refresh") {
                    Task {
                        await clicks.load()
                        await members.load()
                        await pendingMembers.load()
                        await members.loadCaptureRequests()
                    }
                }
            }
            .cardSurface()
        }
        .translucentCardList()
    }
}
