#if DEBUG
import SwiftUI

/// THE CLICKS-BROWSE VISUAL RIG. Mounts the REAL `ClicksListView` on the camera-less Simulator
/// with its model seeded by a fake `ClicksReadApi` returning a few sample Clicks — so the list,
/// its rows, the "New Click" affordance, and a push into `ClickDetailView` can be screenshotted
/// without a backend.
///
/// Why a rig: the app points at PRODUCTION, but `list_my_clicks` (migration 0016) is only on the
/// Supabase *staging* branch, so the live list can't fetch real data on the sim. This rig seeds
/// the read so the real SwiftUI views render with real-shaped data. Gated by `-ClicksBrowseRig`;
/// DEBUG-only, never in a release build; changes nothing on a normal launch.
struct ClicksBrowseRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-ClicksBrowseRig")
    }

    @StateObject private var model = ClicksListModel(api: FakeBrowseApi())
    /// `ClickDetailView` (pushed from the list) reads `@EnvironmentObject AuthSessionModel` for the
    /// opt-in sheet's account id, so the rig provides one (its account id stays nil — the rig only
    /// screenshots the browse + detail chrome, not the live opt-in).
    @StateObject private var session = AuthSessionModel()

    var body: some View {
        NavigationStack {
            ClicksListView(model: model)
                .tint(.white)
        }
        .environmentObject(session)
    }
}

/// A deterministic fake read returning a family Click + a school + a peer cohort, mirroring the
/// shape `list_my_clicks` emits (the family read naturally as "My family").
private final class FakeBrowseApi: ClicksReadApi, @unchecked Sendable {
    func listMyClicks() async throws -> [MyClickRow] {
        [
            MyClickRow(clickID: UUID(), name: "My family", category: .family,
                       canCapture: true, isAdmin: true, state: .active, memberCount: 4),
            MyClickRow(clickID: UUID(), name: "Greenfield 3B", category: .school,
                       canCapture: false, isAdmin: true, state: .active, memberCount: 27),
            MyClickRow(clickID: UUID(), name: "Saturday football", category: .peer,
                       canCapture: true, isAdmin: false, state: .active, memberCount: 9),
        ]
    }
}
#endif
