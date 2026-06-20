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

    // Stable ids so the seeded exposure rows reference the SAME Clicks the list renders.
    private static let schoolID = UUID()
    private static let peerID = UUID()

    @StateObject private var model = ClicksListModel(api: FakeBrowseApi(schoolID: schoolID, peerID: peerID))
    @StateObject private var exposure = PeopleExposureModel(api: FakeExposureApi(schoolID: schoolID, peerID: peerID))
    /// `ClickDetailView` (pushed from the list) reads `@EnvironmentObject AuthSessionModel` for the
    /// opt-in sheet's account id, so the rig provides one (its account id stays nil — the rig only
    /// screenshots the browse + detail chrome, not the live opt-in).
    @StateObject private var session = AuthSessionModel()

    var body: some View {
        NavigationStack {
            ClicksListView(model: model, exposure: exposure)
                .tint(.white)
        }
        .environmentObject(session)
    }
}

/// A deterministic fake read returning a family Click + a school + a peer cohort, mirroring the
/// shape `list_my_clicks` emits. The family Click is INCLUDED here on purpose — the list view is what
/// filters it out (Clicks UX pass item 2), so the rig proves the filter, not the read.
private final class FakeBrowseApi: ClicksReadApi, @unchecked Sendable {
    let schoolID: UUID
    let peerID: UUID
    init(schoolID: UUID, peerID: UUID) { self.schoolID = schoolID; self.peerID = peerID }

    func listMyClicks() async throws -> [MyClickRow] {
        [
            MyClickRow(clickID: UUID(), name: "My family", category: .family,
                       canCapture: true, isAdmin: true, state: .active, memberCount: 4),
            MyClickRow(clickID: schoolID, name: "Greenfield 3B", category: .school,
                       canCapture: false, isAdmin: true, state: .active, memberCount: 27),
            MyClickRow(clickID: peerID, name: "Saturday football", category: .peer,
                       canCapture: true, isAdmin: false, state: .active, memberCount: 9),
        ]
    }
}

/// A deterministic fake exposure read so the rig renders the "my people" pills (item 5): one person
/// approved into the school (I admin it) + one pending into the peer cohort (I don't).
private final class FakeExposureApi: PeopleExposureReadApi, @unchecked Sendable {
    let schoolID: UUID
    let peerID: UUID
    init(schoolID: UUID, peerID: UUID) { self.schoolID = schoolID; self.peerID = peerID }

    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] {
        let mia = UUID()
        let leo = UUID()
        return [
            PersonClickExposureRow(personID: mia, personName: "Mia", clickID: schoolID,
                                   clickName: "Greenfield 3B", clickCategory: .school,
                                   optinState: .approved, iAdmin: true),
            PersonClickExposureRow(personID: leo, personName: "Leo", clickID: peerID,
                                   clickName: "Saturday football", clickCategory: .peer,
                                   optinState: .pending, iAdmin: false),
        ]
    }
}
#endif
