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
        // Seed the link-carried names so the rig shows the new plain-English preview ("join <Click>,
        // invited by <inviter>") — these arrive from the invite LINK (server-blind), not the fake API.
        JoinView(model: JoinViewModel(token: "rig-token",
                                      clickName: "Greenfield 3B",
                                      inviterName: "Cat",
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
        // The Click name is E2EE at rest (migration 0023) and the previewer is not a member, so the
        // preview NEVER shows the real name — only the DERIVED non-PII id-stub placeholder (migration
        // 0024 closes the legacy-plaintext leak). The join screen frames the invite by KIND, so the
        // placeholder isn't shown directly anyway.
        PeekInviteRow(clickID: UUID(), clickNamePlaceholder: "Click 0001",
                      clickCategory: .school, memberCount: 12)
    }
    func joinClick(inviteToken: String) async throws -> UUID { UUID() }
    func setPendingName(inviteToken: String, nameCiphertextBase64: String) async throws {}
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
        // ClickDetailView reads @EnvironmentObject AuthSessionModel (the opt-in sheet's account id).
        .environmentObject(AuthSessionModel())
    }
}

/// THE PENDING-MEMBERS VISUAL RIG. Mounts the REAL `PendingMembersSection` (the admin admit queue)
/// for a school Click with two pending accounts already seeded, so the "Pending members" list +
/// per-row "Admit" renders camera-less — without the live `list_pending_members` / `admit_member`
/// (migration 0017 lives on the Supabase *staging* branch; production lacks it). Tapping "Admit"
/// runs the REAL distribute-then-admit orchestration against in-memory fakes that succeed, so the
/// row drops out. Gated by `-PendingMembersRig`; DEBUG-only.
struct PendingMembersRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-PendingMembersRig")
    }

    private static let clickID = UUID()

    var body: some View {
        NavigationStack {
            List {
                Section("About") {
                    LabeledContent("Type") { Text("School").font(.subheadline.weight(.medium)) }
                    LabeledContent("Members") { Text("27 members").foregroundStyle(.secondary) }
                }
                PendingMembersSection(
                    clickID: Self.clickID,
                    model: PendingMembersModel(
                        clickID: Self.clickID,
                        api: FakePendingAdminApi(),
                        distributor: FakeOkDistributor()))
            }
            .navigationTitle("Click")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// A deterministic fake returning two pending accounts and a successful admit, mirroring the shape
/// `list_pending_members` / `admit_member` emit.
private final class FakePendingAdminApi: MembershipAdminApi, @unchecked Sendable {
    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow] {
        [PendingMemberRow(accountID: UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!,
                          joinedAt: Date(timeIntervalSince1970: 1_718_000_000)),
         PendingMemberRow(accountID: UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!,
                          joinedAt: Date(timeIntervalSince1970: 1_718_100_000))]
    }
    func admitMember(clickID: UUID, accountID: UUID) async throws {}
}

/// A no-op distributor that always succeeds — the rig exercises the orchestration UI, not the crypto.
private final class FakeOkDistributor: GroupKeyDistributing, @unchecked Sendable {
    func distributeCurrentGroupKey(toNewMember newMemberID: UUID, inClick clickID: UUID) async throws {}
}
#endif
