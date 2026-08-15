#if DEBUG
import SwiftUI

/// THE ORGANISATION-INVITATION SHEET RIG. Mounts the REAL `OrganisationInviteView` as a REAL sheet
/// over a camera-less Simulator, driven by a stub `OrganisationInviteApi`, so the card's LAYOUT can be
/// settled by looking at it rather than by reasoning about SwiftUI's detent machinery.
///
/// ## What it was built to prove
///
/// The sheet drives `presentationDetents([.height(contentHeight)])` from a `contentHeight` that a
/// `GeometryReader` in `.background` measures and feeds back. That loop only converges DOWNWARD. Seeded
/// at 240, the sheet presents at 240, SwiftUI compresses the two `Text` views to one truncated line each
/// to fit, and the GeometryReader then measures the COMPRESSED height — so 240 confirms itself and the
/// copy stays ellipsised forever. Re-seeding at 600 makes the same content render in full, which is the
/// experiment that separates "the copy is too long" from "the detent never grew".
///
/// It stays in the tree as the regression probe for that fix (`.fixedSize(horizontal:vertical:)` on the
/// card body, so the content reports its TRUE multi-line height whatever height the sheet proposes).
/// Every state the sheet can reach is reachable here, because the states differ in exactly the thing
/// under test — how many lines of copy they carry.
///
/// Gated by `-OrganisationInviteRig`, with the state chosen by a second argument:
///
///   * `-OrgInviteReady`        — the READY state: two paragraphs plus the two actions (the defect case)
///   * `-OrgInviteWrongAccount` — A39's wrong-account refusal, the longest copy on the card
///   * `-OrgInviteAccepted`     — the accepted state
///   * `-OrgInviteUnavailable`  — the dead-token state
///   * (none)                   — READY
///
/// DEBUG-only; never in a release build.
struct OrganisationInviteRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-OrganisationInviteRig")
    }

    @StateObject private var session = AuthSessionModel()
    @State private var showing = true

    private static var seededPhase: OrganisationInviteViewModel.Phase {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-OrgInviteWrongAccount") {
            return .wrongAccount(organisationName: "Bellwood Preparatory School")
        }
        if args.contains("-OrgInviteAccepted") {
            return .accepted(organisationName: "Bellwood Preparatory School")
        }
        if args.contains("-OrgInviteUnavailable") { return .unavailable }
        return .ready(organisationName: "Bellwood Preparatory School", role: "member")
    }

    var body: some View {
        ZStack {
            CardSurfacePalette.page.ignoresSafeArea()
            VStack(spacing: 12) {
                Text("Organisation invitation rig")
                    .font(.headline)
                    .foregroundStyle(.white)
                Button("Present the sheet") { showing = true }
                    .buttonStyle(StableProminentButtonStyle())
                    .padding(.horizontal, 40)
            }
        }
        .sheet(isPresented: $showing) {
            OrganisationInviteView(
                model: OrganisationInviteViewModel(token: UUID().uuidString,
                                                  isSignedIn: { true },
                                                  api: StubOrganisationInviteApi(),
                                                  seededPhase: Self.seededPhase),
                // Wired to a no-op so the A39 offer RENDERS here. The card hides it when the closure is
                // nil, which is right in the app (never present an action that dead-ends) and wrong in a
                // rig whose whole job is to show the state.
                onSwitchAccount: { _ in })
                .environmentObject(session)
        }
    }
}

/// A stub that never resolves, so the seeded phase is what stays on screen. `load()` is short-circuited
/// by the seeded phase, so neither call is ever actually made; they exist to satisfy the protocol.
private struct StubOrganisationInviteApi: OrganisationInviteApi {
    func peekOrganisationInvitation(token: String) async throws -> OrganisationInvitationPeek? { nil }
    func acceptOrganisationInvitation(token: String) async throws -> UUID { UUID() }
}
#endif
