import SwiftUI

/// Tap destination for request-outcome APNs notifications. Opens the requester's Click detail when
/// they are an active member, or a calm status screen when the Click is no longer available.
struct RequestOutcomeNotificationDestinationView: View {
    let route: ApprovalDeepLink

    @StateObject private var clicks = ClicksListModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if clicks.isLoading && !clicks.hasLoaded {
                    ProgressView("Opening your request...")
                } else if let click = clicks.clicks.first(where: { $0.clickID == route.clickID }) {
                    if click.state == .active {
                        ClickDetailView(
                            click: click,
                            decryptedName: clicks.displayName(forClick: click.clickID),
                            onChange: { Task { await clicks.load() } },
                            enrolledChildren: { [] })
                    } else {
                        statusMessage(pendingMessage(for: route.kind))
                    }
                } else if clicks.hasLoaded {
                    statusMessage(unavailableMessage(for: route.kind))
                } else {
                    ProgressView("Opening your request...")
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
        }
    }

    private var title: String {
        switch route.kind {
        case .memberRequestApproved: return "Membership approved"
        case .memberRequestRejected: return "Membership declined"
        case .captureRequestApproved: return "Photographer role approved"
        case .captureRequestRejected: return "Photographer role declined"
        default: return "Request update"
        }
    }

    private func pendingMessage(for kind: ApprovalDeepLink.Kind) -> String {
        switch kind {
        case .memberRequestApproved:
            return "Your membership is still waiting to finish loading. Pull to refresh in Clicks."
        default:
            return "Your request status is still updating. Pull to refresh in Clicks."
        }
    }

    private func unavailableMessage(for kind: ApprovalDeepLink.Kind) -> String {
        switch kind {
        case .memberRequestRejected:
            return "This join request was turned down. You can ask for a new invite if you still want to join."
        case .memberRequestApproved:
            return "We couldn't find this Click yet. Try refreshing Clicks — your membership may still be syncing."
        case .captureRequestApproved:
            return "Your photographer request was approved. Refresh Clicks to open this Click."
        case .captureRequestRejected:
            return "Your photographer request was turned down. Open Clicks to see this Click's members."
        default:
            return "We couldn't find that Click for this account."
        }
    }

    private func statusMessage(_ message: String) -> some View {
        List {
            Section {
                Text(message)
                    .foregroundStyle(.secondary)
                // Full width: this whole screen is the message plus this one control, so Refresh IS the
                // screen's main action. Opaque blue fill + white label — a tint-following style would
                // inherit the `.tint(CardSurfacePalette.panel)` that `translucentCardList()` puts in the
                // environment for the nav bar and render this near-black on the near-black card plate.
                Button("Refresh") {
                    Task { await clicks.load() }
                }
                .buttonStyle(StableProminentButtonStyle())
            }
            .cardSurface()
        }
        .translucentCardList()
    }
}
