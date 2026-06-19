#if DEBUG
import SwiftUI

/// THE JOIN VISUAL RIG. Mounts the REAL `JoinView` on the camera-less Simulator with its
/// `JoinViewModel` seeded by a fake `InvitesApi` returning a sample `PeekInviteRow` and
/// `isSignedIn: { true }` — so the invite **preview** and (after tapping Join) the **joined**
/// confirmation render without a backend.
///
/// Why a rig: the app points at PRODUCTION, but `peek_invite` / `join_click` (migration 0016)
/// are only on the Supabase *staging* branch, so the live peek/join can't run on the sim. This
/// rig seeds the read + write so the real SwiftUI view renders with real-shaped data. Gated by
/// `-JoinRig`; DEBUG-only, never in a release build; changes nothing on a normal launch.
///
/// Mirrors `ClicksBrowseRig`.
struct JoinRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-JoinRig")
    }

    /// A session for the `@EnvironmentObject` JoinView reads. Its `accountID` stays nil, but the
    /// model's own `isSignedIn: { true }` is what opens the gate, so the preview renders straight
    /// away; the `onChange(accountID)` reload never fires (nothing changes it).
    @StateObject private var session = AuthSessionModel()

    var body: some View {
        JoinView(model: JoinViewModel(token: "rig-token",
                                      api: FakeJoinApi(),
                                      isSignedIn: { true }))
            .environmentObject(session)
            .tint(.white)
    }
}

/// A deterministic fake returning one school-Click preview and a successful join, mirroring the
/// shape `peek_invite` / `join_click` emit.
private final class FakeJoinApi: InvitesApi, @unchecked Sendable {
    func peekInvite(token: String) async throws -> PeekInviteRow? {
        PeekInviteRow(clickID: UUID(), clickName: "Greenfield 3B", clickCategory: .school, memberCount: 12)
    }
    func joinClick(inviteToken: String) async throws -> UUID { UUID() }
}

/// THE INVITE-SECTION VISUAL RIG. Mounts the REAL `ClickDetailView` for an admin Click with an
/// invite token already seeded, so the "Share invite" + "Revoke this invite" state renders
/// camera-less — without calling the live `createInvite` (production lacks the durable-invite
/// migration, which lives on the Supabase *staging* branch). Tapping "Share invite" opens the
/// real share sheet carrying the two-link message. Gated by `-InviteSectionRig`; DEBUG-only.
struct InviteSectionRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-InviteSectionRig")
    }

    var body: some View {
        // No forced white tint here: this rig screenshots a List on a light background, where a
        // white-tinted "Share invite" label would be invisible. The real ClickDetailView inherits
        // the app-wide tint in situ; the rig just needs the controls legible for the proof shot.
        NavigationStack {
            ClickDetailView(clickID: UUID(), name: "Greenfield 3B", category: .school,
                            isAdmin: true, memberCount: 27,
                            seededInviteToken: "11111111-1111-1111-1111-111111111111")
        }
    }
}
#endif
