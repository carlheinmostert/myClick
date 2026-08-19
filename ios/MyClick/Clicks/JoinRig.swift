#if DEBUG
import SwiftUI
import RecognitionKit

/// THE JOIN VISUAL RIG. Mounts the REAL `JoinView` on the camera-less Simulator with its
/// `JoinViewModel` seeded by a fake `InvitesApi` (by default a sample `PeekInviteRow`; see the
/// outcome flags below for the expired / failing peeks) and `isSignedIn: { true }` — so the invite
/// **preview** and (after tapping Join) the **joined** confirmation render without a backend.
///
/// Why a rig: the app points at PRODUCTION, but `peek_invite` / `join_click` (migration 0016)
/// are only on the Supabase *staging* branch, so the live peek/join can't run on the sim. This
/// rig seeds the read + write so the real SwiftUI view renders with real-shaped data. Gated by
/// `-JoinRig`; DEBUG-only, never in a release build; changes nothing on a normal launch.
///
/// Mirrors `ClicksBrowseRig`.
///
/// **The rig renders the PRODUCTION appearance, deliberately.** It used to force `.tint(.white)`,
/// which no production ancestor applies — a root white tint was removed app-wide precisely because it
/// poisoned every pushed / sheet-presented card screen (see `MyClickApp`). Combined with the
/// Simulator's default LIGHT appearance, that made the rig's proof shot the one configuration in
/// which this screen looked fine, and a real readability failure shipped behind it. Anything the rig
/// adds that production does not is a place a bug can hide, so it now adds nothing.
///
/// Pass `-JoinRigExpired` or `-JoinRigError` to drive the two states that carry the secondary Close
/// button; the default renders the invite preview. Each drives the REAL state machine through the seam
/// `JoinViewModel` already gates on (a nil peek = expired, a throwing peek = error), so the rig never
/// pokes at view state directly. Bare flags, like every other rig here — a `-key value` pair read
/// through `UserDefaults` does NOT work alongside these, because the argument domain pairs the bare
/// `-JoinRig` flag with whatever token follows it and swallows the key.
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
                                      api: FakeJoinApi(outcome: .fromLaunchArguments),
                                      isSignedIn: { true }))
            .environmentObject(session)
    }
}

/// A deterministic fake returning one school-Click preview and a successful join, mirroring the
/// shape `peek_invite` / `join_click` emit. `outcome` selects which of the three peek results the
/// real state machine then resolves into `.preview` / `.invalid` / `.error`.
private final class FakeJoinApi: InvitesApi, @unchecked Sendable {
    enum Outcome {
        case preview
        /// `peek_invite` resolving to nil — expired, revoked, used up, or not found.
        case expired
        /// A failing peek (no connection, RPC error). Fail-loud: the view shows the error state.
        case error

        /// Reads the bare `-JoinRigExpired` / `-JoinRigError` flags, defaulting to the invite preview.
        static var fromLaunchArguments: Outcome {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-JoinRigExpired") { return .expired }
            if args.contains("-JoinRigError")   { return .error }
            return .preview
        }
    }

    struct PeekFailed: Error {}

    private let outcome: Outcome
    init(outcome: Outcome) { self.outcome = outcome }

    func peekInvite(token: String) async throws -> PeekInviteRow? {
        switch outcome {
        case .expired: return nil
        case .error:   throw PeekFailed()
        case .preview:
            // The Click name is E2EE at rest (migration 0023) and the previewer is not a member, so the
            // preview NEVER shows the real name — only the DERIVED non-PII id-stub placeholder (migration
            // 0024 closes the legacy-plaintext leak). The join screen frames the invite by KIND, so the
            // placeholder isn't shown directly anyway.
            return PeekInviteRow(clickID: UUID(), clickNamePlaceholder: "Click 0001",
                                 clickCategory: .school, memberCount: 12)
        }
    }
    func joinClick(inviteToken: String) async throws -> UUID { UUID() }
    func setPendingName(inviteToken: String, nameCiphertextBase64: String) async throws {}
}

/// THE INVITE-SECTION VISUAL RIG. The invite flow now lives in the Members subscreen (the "Create an
/// Invite" Add action folded in, List-Item Pattern #5), so this rig mounts the REAL
/// `ClickMembersSubscreen` with an invite token already seeded — the "Share invite" + "Revoke this
/// invite" state renders camera-less without calling the live `createInvite` (production lacks the
/// durable-invite migration, which lives on the Supabase *staging* branch). Tapping "Share invite" opens
/// the real share sheet carrying the two-link message. Gated by `-InviteSectionRig`; DEBUG-only.
struct InviteSectionRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-InviteSectionRig")
    }

    private static let clickID = UUID()
    private static let selfID = UUID(uuidString: "AAAAAAAA-0000-0000-0000-0000000000AA")!

    var body: some View {
        // No forced white tint here: this rig screenshots a List on a light background, where a
        // white-tinted "Share invite" label would be invisible. The real subscreen inherits the app-wide
        // tint in situ; the rig just needs the controls legible for the proof shot.
        NavigationStack {
            ClickMembersSubscreen(
                clickID: Self.clickID, category: .school, viewerIsAdmin: true, clickName: "Greenfield 3B",
                inviterDisplayName: "Cat", sealInviterName: { nil },
                model: ClickMembersModel(
                    clickID: Self.clickID,
                    selfAccountID: Self.selfID,
                    viewerIsAdmin: true,
                    api: FakeWhoIsInApi(selfID: Self.selfID),
                    decryptName: { row in
                        row.memberNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
                    }),
                seededInviteToken: "11111111-1111-1111-1111-111111111111")
        }
        .environmentObject(AuthSessionModel())
    }
}

/// THE PENDING-MEMBERS VISUAL RIG. Mounts the REAL `PendingMembersSubscreen` (the admin admit queue,
/// which in the app renders inline at the top of the Members list) for a school Click with two pending
/// accounts already seeded, so the per-row "Approve" / "Reject" renders camera-less — without the live
/// `list_pending_members` / `admit_member` (migration 0017 lives on the Supabase *staging* branch;
/// production lacks it). Tapping "Approve" runs the REAL distribute-then-admit orchestration against
/// in-memory fakes that succeed, so the row drops out. Gated by `-PendingMembersRig`; DEBUG-only.
struct PendingMembersRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-PendingMembersRig")
    }

    private static let clickID = UUID()

    var body: some View {
        NavigationStack {
            PendingMembersSubscreen(
                clickID: Self.clickID,
                model: PendingMembersModel(
                    clickID: Self.clickID,
                    api: FakePendingAdminApi(),
                    distributor: FakeOkDistributor()))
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
    func removeMember(clickID: UUID, accountID: UUID) async throws {}
}

/// A no-op distributor that always succeeds — the rig exercises the orchestration UI, not the crypto.
private final class FakeOkDistributor: GroupKeyDistributing, @unchecked Sendable {
    func distributeCurrentGroupKey(toNewMember newMemberID: UUID, inClick clickID: UUID) async throws {}
}

/// THE "WHO'S IN" VISUAL RIG. Mounts the REAL `ClickMembersSubscreen` + `ClickSharedWithYouSubscreen`
/// (the two distinct member-list surfaces, Clicks UX wave-2 #4/#6) for an admin viewer, seeded by
/// fakes so the "Members" list (with rights tags + the admin toggle) and the separate recognised-people
/// list render camera-less — without the live `list_click_members` / `list_click_recognised_
/// people` (migrations 0027/0028 live on the Supabase staging branch; production lacks them). The two
/// sections being side by side is the point: it proves members (accounts) and recognised people
/// (opted-in persons) read as DISTINCT lists.
///
/// The recognised half is the "Shared with you" screen because this rig injects no guard set — the
/// default `fetch_my_persons` seam has no backend here, so `guardedPersonIDs` lands empty and BOTH seeded
/// people (Mila, Theo) are other guardians' children. That is the screen with names on it; "Your people"
/// would render its empty state and prove nothing. Gated by `-WhoIsInRig`; DEBUG-only.
struct WhoIsInRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-WhoIsInRig")
    }

    private static let clickID = UUID()
    private static let selfID = UUID(uuidString: "AAAAAAAA-0000-0000-0000-0000000000AA")!

    var body: some View {
        // The two distinct subscreens stacked, so the proof shot shows members (accounts) and recognised
        // people (opted-in persons) read as DISTINCT lists — now via the List-Item Pattern subscreens.
        NavigationStack {
            VStack(spacing: 0) {
                ClickMembersSubscreen(
                    clickID: Self.clickID, category: .school, viewerIsAdmin: true, clickName: "Greenfield 3B",
                    inviterDisplayName: "Cat", sealInviterName: { nil },
                    model: ClickMembersModel(
                        clickID: Self.clickID,
                        selfAccountID: Self.selfID,
                        viewerIsAdmin: true,
                        api: FakeWhoIsInApi(selfID: Self.selfID),
                        decryptName: { row in
                            // Decode the base64 the fake seeded as the "ciphertext" — stand-in for the
                            // on-device group-key decrypt. The third member has no ciphertext → fail-closed.
                            row.memberNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
                        }))
                ClickSharedWithYouSubscreen(
                    clickID: Self.clickID, clickName: "Greenfield 3B", category: .school,
                    accountID: Self.selfID,
                    isActiveMember: true, isAdmin: true,
                    model: ClickRecognisedPeopleModel(
                        clickID: Self.clickID,
                        api: FakeWhoIsInApi(selfID: Self.selfID),
                        decryptName: { row in
                            row.displayNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
                        }))
            }
        }
        .environmentObject(AuthSessionModel())
    }
}

/// A deterministic fake for the "who's in" rig: three members (one admin = self, one photographer, one
/// plain with no decryptable name) and two recognised people, mirroring the shapes
/// `list_click_members` / `list_click_recognised_people` emit (names as base64 "ciphertext").
private final class FakeWhoIsInApi: ClickMembersApi, RecognisedPeopleApi, @unchecked Sendable {
    let selfID: UUID
    init(selfID: UUID) { self.selfID = selfID }

    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow] {
        [ClickMemberRow(accountID: selfID, isAdmin: true, canCapture: true,
                        memberNameCiphertextBase64: Data("Carl".utf8).base64EncodedString(), memberNameVersion: 1),
         ClickMemberRow(accountID: UUID(uuidString: "BBBBBBBB-0000-0000-0000-0000000000BB")!,
                        isAdmin: false, canCapture: true,
                        memberNameCiphertextBase64: Data("Lauren".utf8).base64EncodedString(), memberNameVersion: 1),
         // No ciphertext → the row fails closed to the neutral "Member <id-stub>" placeholder.
         ClickMemberRow(accountID: UUID(uuidString: "CCCCCCCC-0000-0000-0000-0000000000CC")!,
                        isAdmin: false, canCapture: false,
                        memberNameCiphertextBase64: nil, memberNameVersion: nil)]
    }
    func setAdmin(clickID: UUID, accountID: UUID, isAdmin: Bool) async throws {}
    func removeMember(clickID: UUID, accountID: UUID) async throws {}
    func setReceiveScope(clickID: UUID, scope: ReceiveScope) async throws {}
    func setStreamNotificationsEnabled(clickID: UUID, enabled: Bool) async throws {}
    func requestCapture(clickID: UUID) async throws {}
    func relinquishCapture(clickID: UUID) async throws {}
    func cancelCaptureRequest(clickID: UUID) async throws {}
    func selfGrantCapture(clickID: UUID) async throws {}
    func approveCapture(clickID: UUID, accountID: UUID) async throws {}
    func declineCapture(clickID: UUID, accountID: UUID) async throws {}
    func revokeCapture(clickID: UUID, accountID: UUID) async throws {}
    func listPendingCaptureRequests(clickID: UUID) async throws -> [CaptureRequestRow] { [] }

    func listClickRecognisedPeople(clickID: UUID) async throws -> [RecognisedPersonRow] {
        [RecognisedPersonRow(personID: UUID(uuidString: "DDDDDDDD-0000-0000-0000-0000000000D1")!,
                             displayNameCiphertextBase64: Data("Mila".utf8).base64EncodedString(),
                             nameNeedsBackfill: false, groupKeyVersionID: UUID(),
                             wrappedContentKeyBase64: "d3JhcA==", optedInAt: Date(timeIntervalSince1970: 1_718_000_000)),
         RecognisedPersonRow(personID: UUID(uuidString: "DDDDDDDD-0000-0000-0000-0000000000D2")!,
                             displayNameCiphertextBase64: Data("Theo".utf8).base64EncodedString(),
                             nameNeedsBackfill: false, groupKeyVersionID: UUID(),
                             wrappedContentKeyBase64: "d3JhcA==", optedInAt: Date(timeIntervalSince1970: 1_718_100_000))]
    }
    func optOutPerson(clickID: UUID, personID: UUID) async throws {}
    func setDistribution(clickID: UUID, personID: UUID, distribute: Bool) async throws {}
    func withdrawDistribution(clickID: UUID, personID: UUID) async throws {}
    func adminRemovePerson(clickID: UUID, personID: UUID) async throws {}
}

/// THE PHOTOGRAPHY VISUAL RIG. Mounts the REAL `ClickDetailPhotographySection` over eight seeded
/// memberships, so a camera-less sim shows every shape of the photographer control in one scroll and the
/// two branches can be judged side by side rather than described.
///
/// **Both branches are seeded, and that is the point.** The control is no longer one thing: a MEMBER
/// gets an action row (state on the left, one button on the right), an ADMIN keeps the toggle. Every
/// seed here used to be `viewerIsAdmin: false`, which after the split would have rendered the toggle in
/// ZERO shots — the admin path would have gone unlooked-at on the one cheap surface that looks at it.
///
/// The member seeds (1-5):
///   1. **on** — `canCapture` true. "Photographer" + Relinquish, permanent email-disclosure line.
///   2. **awaiting** — asked, no grant. "Waiting for an admin" + Cancel request. NOT disabled.
///   3. **off, declined** — an admin turned them down. Ask again, and the decline is SAID.
///   4. **off, never asked** — the plain starting state. Ask, no line.
///   5. **off, stale granted stamp** — no grant, but a stamp asserting one. Renders EXACTLY like 4, on
///      purpose: the row stays live so the member can tap and be TOLD, rather than being handed a dead
///      control with nothing to explain it. What the tap produces is an alert, not a state change — see
///      `ClickMembersModel.requestCapture`'s reconcile. The shot exists so the identical rendering is a
///      judged decision rather than an accident nobody looked at.
///
/// The admin seeds (6-8), all rendering today's unchanged toggle:
///   6. **admin, on** — toggle on.
///   7. **admin, off** — toggle off, enabled; an admin self-grants atomically and waits for nobody.
///   8. **admin, awaiting** — the reachable promote-after-request shape (a member asks, an admin then
///      promotes them). Toggle off and DISABLED plus a Cancel request line — the one place a second
///      line survives, deliberately, because the admin path is untouched. This is the branch most
///      likely to rot unseen, which is exactly why it has a shot.
///
/// **The named risks this rig exists to judge**, both new: does the member row still FIT at 375pt once
/// "Relinquish photographer access" wraps inside its pill, and does the awaiting row convey "we are
/// waiting on someone else" now that nothing is greyed out to imply it. Gated by `-PhotographyRig`.
struct PhotographyRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-PhotographyRig")
    }

    private static let selfID = UUID(uuidString: "AAAAAAAA-0000-0000-0000-0000000000AA")!

    /// One seeded case: the label the shot is read by, and the three fields the derivation consumes.
    private struct Case: Identifiable {
        let id = UUID()
        let label: String
        let canCapture: Bool
        let requestState: CaptureRequestState
        let isAdmin: Bool
    }

    private static let cases: [Case] = [
        Case(label: "1 — member, on", canCapture: true, requestState: .approved, isAdmin: false),
        Case(label: "2 — member, awaiting", canCapture: false, requestState: .requested, isAdmin: false),
        Case(label: "3 — member, declined", canCapture: false, requestState: .declined, isAdmin: false),
        Case(label: "4 — member, never asked", canCapture: false, requestState: .none, isAdmin: false),
        Case(label: "5 — member, stale granted stamp", canCapture: false, requestState: .approved, isAdmin: false),
        Case(label: "6 — ADMIN, on (toggle)", canCapture: true, requestState: .selfGranted, isAdmin: true),
        Case(label: "7 — ADMIN, off (toggle)", canCapture: false, requestState: .none, isAdmin: true),
        Case(label: "8 — ADMIN, awaiting (toggle disabled + Cancel)", canCapture: false, requestState: .requested, isAdmin: true)
    ]

    /// The models are built ONCE and held, not minted inside `body`.
    ///
    /// They used to be created by a `Self.model(for:)` call inline in the `ForEach`, so any body
    /// re-evaluation minted fresh models and discarded whatever the last tap had done. That was
    /// survivable while the rig was purely for LOOKING at five static shapes. It is a landmine now that
    /// half the point is tapping four different buttons and watching both confirmation dialogs.
    @State private var models: [UUID: ClickMembersModel] = [:]

    var body: some View {
        NavigationStack {
            List {
                ForEach(Self.cases) { seed in
                    Section {
                        Text(seed.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if let model = models[seed.id] {
                        ClickDetailPhotographySection(model: model)
                    }
                }
            }
            .translucentCardList()
            .navigationTitle("Photography states")
            .navigationBarTitleDisplayMode(.inline)
        }
        .environmentObject(AuthSessionModel())
        .task {
            guard models.isEmpty else { return }
            var built: [UUID: ClickMembersModel] = [:]
            for seed in Self.cases { built[seed.id] = Self.model(for: seed) }
            models = built
        }
    }

    /// A model already `.loaded` with one member — the viewer — in the seeded state. Loading is driven
    /// here rather than by a `.task` so the shot never catches a spinner.
    private static func model(for seed: Case) -> ClickMembersModel {
        let m = ClickMembersModel(
            clickID: UUID(),
            selfAccountID: selfID,
            viewerIsAdmin: seed.isAdmin,
            api: FakePhotographyApi(selfID: selfID,
                                    canCapture: seed.canCapture,
                                    requestState: seed.requestState,
                                    isAdmin: seed.isAdmin),
            decryptName: { _ in "Carl" })
        Task { await m.load() }
        return m
    }
}

/// A deterministic fake for the photography rig: exactly one member — the viewer — in whichever
/// `(canCapture, captureRequestState)` pair the case seeds. Every write is a no-op, and that is the
/// point: the rig is for READING the five seeded shapes as they render, never for driving a transition.
/// Case 5's tap is answered by an alert rather than a state change (see `ClickMembersModel.requestCapture`),
/// and that alert comes from a re-read this fake deliberately cannot move.
private final class FakePhotographyApi: ClickMembersApi, @unchecked Sendable {
    let selfID: UUID
    let canCapture: Bool
    let requestState: CaptureRequestState
    /// Seeded, not hard-coded false. `ClickMembersModel.viewerIsAdmin` decides WHICH CONTROL renders,
    /// and `viewerIsOnlyPhotographer` reads the row's own flags — so a row that said `isAdmin: false`
    /// under an admin-seeded model would have the two disagreeing about the same person.
    let isAdmin: Bool
    init(selfID: UUID, canCapture: Bool, requestState: CaptureRequestState, isAdmin: Bool) {
        self.selfID = selfID
        self.canCapture = canCapture
        self.requestState = requestState
        self.isAdmin = isAdmin
    }

    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow] {
        [ClickMemberRow(accountID: selfID, isAdmin: isAdmin, canCapture: canCapture,
                        memberNameCiphertextBase64: Data("Carl".utf8).base64EncodedString(),
                        memberNameVersion: 1,
                        captureRequestState: requestState)]
    }
    func setAdmin(clickID: UUID, accountID: UUID, isAdmin: Bool) async throws {}
    func removeMember(clickID: UUID, accountID: UUID) async throws {}
    func setReceiveScope(clickID: UUID, scope: ReceiveScope) async throws {}
    func setStreamNotificationsEnabled(clickID: UUID, enabled: Bool) async throws {}
    func requestCapture(clickID: UUID) async throws {}
    func relinquishCapture(clickID: UUID) async throws {}
    func cancelCaptureRequest(clickID: UUID) async throws {}
    func selfGrantCapture(clickID: UUID) async throws {}
    func approveCapture(clickID: UUID, accountID: UUID) async throws {}
    func declineCapture(clickID: UUID, accountID: UUID) async throws {}
    func revokeCapture(clickID: UUID, accountID: UUID) async throws {}
    func listPendingCaptureRequests(clickID: UUID) async throws -> [CaptureRequestRow] { [] }
}

/// THE DEPENDENTS-LIST VISUAL RIG. Mounts the REAL `ClickYourPeopleSubscreen` (the compact dependents
/// LIST) for an ADMIN viewer who BOTH guards a dependent of their own AND has another guardian's dependent
/// recognised here — so the proof shot shows the viewer's own row (Mila) with its read-only state pills
/// (Recognised / Streamed / Hidden) and the summary line counting the WHOLE clear set (Mila + the other
/// guardian's Theo, who now lists on the separate "Shared with you" screen), plus the "Enrol someone new"
/// link rendered as a live in-app button (a real route is installed so the affordance shows without
/// leaving the rig). Tapping a row pushes the real `ClickDependentDetailView` sub-page (the two switches +
/// guidance copy). Gated by `-DependentsListRig`; DEBUG-only, never in a release build.
struct DependentsListRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-DependentsListRig")
    }

    private static let clickID = UUID()
    private static let selfID = UUID(uuidString: "AAAAAAAA-0000-0000-0000-0000000000AA")!
    /// The viewer's OWN dependent (in the local roster + guarded server-side) — id D1, matching the fake.
    private static let ownID = UUID(uuidString: "DDDDDDDD-0000-0000-0000-0000000000D1")!
    private static let ownPerson = EnrolledPerson(id: ownID, name: "Mila", captures: [])

    /// The seeded model — held by the rig so its `load()` can be kicked on appear (the production
    /// `ClickRecognisedPeopleRows` does this via its own `.task`; the rig mounts the subscreen directly).
    @StateObject private var model = ClickRecognisedPeopleModel(
        clickID: clickID,
        api: FakeWhoIsInApi(selfID: selfID),
        decryptName: { row in
            row.displayNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        },
        // Guard ONLY the own dependent (D1); the other recognised person (D2, "Theo") is then an admin's
        // view of someone else's dependent — exercising the mixed list + the "yours" marker.
        myGuardedPersonIDs: { [ownID] })

    /// The rig's navigation route — mirrors the hub's `HubRoute` so the rig reproduces the EXACT failing
    /// topology of BUG 1: the "Enrol someone new" link fires from DEEP in the stack, and the fix must pop
    /// that deep stack AND push the family screen in one path assignment.
    private enum RigRoute: Hashable {
        /// A stand-in for the hub's `ClickDetailView` push — the intermediate parent screen.
        case clickDetail
        /// The real Your-people subscreen host — pushed ON TOP of `clickDetail`, so the "Enrol
        /// someone new" link fires TWO levels below the root (the exact depth BUG 1 silently no-op'd from).
        case recognised
        /// The family / enrol destination the link must reliably land on.
        case family
    }

    /// The navigation PATH — the rig drives a DEEP push (root → clickDetail → recognised people) so the
    /// enrol link fires from depth, then asserts `path = [.family]` clears it and lands on the family marker.
    @State private var path: [RigRoute] = []

    var body: some View {
        // A path-based stack mirroring the hub, pre-pushed to the DEEP position (the Your-people
        // subscreen sits two levels in) so the "Enrol someone new" link fires from depth — the exact place
        // BUG 1's single-item route silently no-op'd. The fix replaces the whole path with `[.family]`.
        NavigationStack(path: $path) {
            // Root — one tap drives the rig down to the deep Your-people position (root → clickDetail
            // → recognised), so a human or a UI driver reaches the failing depth immediately.
            Button("Open Your people (deep)") { path = [.clickDetail, .recognised] }
                .accessibilityIdentifier("rig-open-deep")
                .navigationDestination(for: RigRoute.self) { route in
                    switch route {
                    case .clickDetail:
                        // The intermediate stand-in — an inert spacer screen; the real subscreen sits one
                        // push deeper (`.recognised`), so the link genuinely fires two levels below the root.
                        Text("Click detail (stand-in)")
                            .accessibilityIdentifier("rig-clickdetail")
                    case .recognised:
                        ClickYourPeopleSubscreen(
                            clickID: Self.clickID, clickName: "Greenfield 3B", category: .school,
                            accountID: Self.selfID,
                            enrolledChildren: { [Self.ownPerson] }, isActiveMember: true,
                            model: model)
                    case .family:
                        // The family / enrol landing — a recognisable marker the verification asserts on.
                        Text("MY FAMILY ENROL")
                            .accessibilityIdentifier("rig-family-landed")
                            .navigationTitle("My Family")
                    }
                }
        }
        .environmentObject(AuthSessionModel())
        // The REAL enrol route, wired exactly like the hub: replace the whole path with `[.family]` so the
        // link pops the deep stack AND pushes the family screen in one assignment. (The old rig installed a
        // NO-OP here, which is why it never caught BUG 1.)
        .enrolNewDependentAction { path = [.family] }
        .task { await model.load() }
    }
}
#endif
