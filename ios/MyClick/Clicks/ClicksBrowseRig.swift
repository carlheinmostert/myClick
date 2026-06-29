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
    // A Click the rig account has only ASKED to join (state `pending`) — renders in the new
    // "Awaiting approval" section as a non-openable row. No group key, so its name stays the id-stub.
    private static let pendingID = UUID()
    // Stable person ids so the rig can map them to names via a local-name closure (names are E2EE
    // at rest — migration 0020 — so the seeded rows carry no plaintext; the model resolves names
    // from the local-name seam, which the rig fills directly with no backend).
    private static let miaID = UUID()
    private static let leoID = UUID()

    // Click names are E2EE at rest (migration 0023) — the rig has no crypto, so it injects decrypt
    // closures that resolve a Click name from a fixed local map keyed by Click id.
    private static let clickNames: [UUID: String] = [schoolID: "Greenfield 3B", peerID: "Saturday football"]

    @StateObject private var model = ClicksListModel(
        api: FakeBrowseApi(schoolID: schoolID, peerID: peerID, pendingID: pendingID),
        decryptName: { row in clickNames[row.clickID] })
    @StateObject private var exposure = PeopleExposureModel(
        api: FakeExposureApi(schoolID: schoolID, peerID: peerID, miaID: miaID, leoID: leoID),
        decryptClickName: { row in clickNames[row.clickID] },
        localName: { id in [miaID: "Mia", leoID: "Leo"][id] })
    /// `ClickDetailView` (pushed from the list) reads `@EnvironmentObject AuthSessionModel` for the
    /// opt-in sheet's account id, so the rig provides one (its account id stays nil — the rig only
    /// screenshots the browse + detail chrome, not the live opt-in).
    @StateObject private var session = AuthSessionModel()
    /// `ClicksListView` now reads `@EnvironmentObject RosterAuthority` (Phase 1) for the opt-in picker's
    /// people, so the rig provides one over an empty in-memory store (no server seam fired — the rig only
    /// screenshots the browse + detail chrome, not the live opt-in picker).
    @StateObject private var roster = RosterAuthority(store: RosterStore(fileURL:
        FileManager.default.temporaryDirectory.appendingPathComponent("clicks-browse-rig-roster.json")))

    var body: some View {
        NavigationStack {
            ClicksListView(model: model, exposure: exposure)
                .tint(.white)
        }
        .environmentObject(session)
        .environmentObject(roster)
    }
}

/// A deterministic fake read returning a family Click + a school + a peer cohort, mirroring the
/// shape `list_my_clicks` emits. The family Click is INCLUDED here on purpose — the list view is what
/// filters it out (Clicks UX pass item 2), so the rig proves the filter, not the read.
private final class FakeBrowseApi: ClicksReadApi, @unchecked Sendable {
    let schoolID: UUID
    let peerID: UUID
    let pendingID: UUID
    init(schoolID: UUID, peerID: UUID, pendingID: UUID) {
        self.schoolID = schoolID; self.peerID = peerID; self.pendingID = pendingID
    }

    func listMyClicks() async throws -> [MyClickRow] {
        // Click names are E2EE at rest (migration 0023); the read carries no plaintext. The family
        // Click resolves to its fixed local "My Family" string; the rig injects a decrypt closure for
        // the others. nameNeedsBackfill is irrelevant once the rig's closure resolves a name.
        [
            MyClickRow(clickID: UUID(), nameCiphertextBase64: nil, nameNeedsBackfill: true, category: .family,
                       canCapture: true, isAdmin: true, state: .active, memberCount: 4),
            MyClickRow(clickID: schoolID, nameCiphertextBase64: "Y2lwaGVy", nameNeedsBackfill: false, category: .school,
                       canCapture: false, isAdmin: true, state: .active, memberCount: 27),
            MyClickRow(clickID: peerID, nameCiphertextBase64: "Y2lwaGVy", nameNeedsBackfill: false, category: .peer,
                       canCapture: true, isAdmin: false, state: .active, memberCount: 9),
            // A PENDING request: the rig account asked to join but isn't admitted, so it holds no group
            // key. There is no decrypt closure entry for it — the model serves the neutral id-stub and
            // the view renders it under "Awaiting approval" as a non-openable row.
            MyClickRow(clickID: pendingID, nameCiphertextBase64: nil, nameNeedsBackfill: true, category: .school,
                       canCapture: false, isAdmin: false, state: .pending, memberCount: 12),
        ]
    }
}

/// A deterministic fake exposure read so the rig renders the "my people" pills (item 5): one person
/// approved into the school (I admin it) + one pending into the peer cohort (I don't).
private final class FakeExposureApi: PeopleExposureReadApi, @unchecked Sendable {
    let schoolID: UUID
    let peerID: UUID
    let miaID: UUID
    let leoID: UUID
    init(schoolID: UUID, peerID: UUID, miaID: UUID, leoID: UUID) {
        self.schoolID = schoolID; self.peerID = peerID; self.miaID = miaID; self.leoID = leoID
    }

    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] {
        // Names are E2EE at rest (migration 0020); the read carries no plaintext. The rig marks the
        // rows nameNeedsBackfill so the model resolves names from the rig's injected local-name seam.
        [
            PersonClickExposureRow(personID: miaID, personNameCiphertextBase64: nil, nameNeedsBackfill: true,
                                   clickID: schoolID, clickNamePlaceholder: "Click 0001",
                                   clickNameCiphertextBase64: "Y2lwaGVy", clickNameNeedsBackfill: false,
                                   clickCategory: .school, optinState: .approved, iAdmin: true),
            PersonClickExposureRow(personID: leoID, personNameCiphertextBase64: nil, nameNeedsBackfill: true,
                                   clickID: peerID, clickNamePlaceholder: "Click 0002",
                                   clickNameCiphertextBase64: "Y2lwaGVy", clickNameNeedsBackfill: false,
                                   clickCategory: .peer, optinState: .pending, iAdmin: false),
        ]
    }
}
#endif
