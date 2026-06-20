#if DEBUG
import SwiftUI
import CryptoKit
import RecognitionKit

/// THE CROSS-CLICK OPT-IN (CONSENT) VISUAL RIG. Mounts the REAL `OptInChildView` on the camera-less
/// Simulator with its `OptInChildModel` seeded by FAKE crypto + opt-in collaborators that succeed — so
/// the child picker, the honest consent copy, the read-back gate, and the Accept button render (and the
/// real recover → opt-in → wrap orchestration runs against in-memory fakes on Accept). Gated by
/// `-OptInChildRig`; DEBUG-only, never in a release build.
///
/// Why a rig: the app points at PRODUCTION, where the live crypto round-trip can't be exercised (the
/// roster RPCs needed are staging-branch only). The fakes let the REAL SwiftUI view render with
/// real-shaped data and let Accept complete to the "waiting for approval" confirmation.
struct OptInChildRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-OptInChildRig")
    }

    var body: some View {
        OptInChildView(model: OptInChildModel(
            targetClickID: UUID(),
            targetClickName: "Greenfield 3B",
            accountID: UUID(),
            children: [
                EnrolledPerson(id: UUID(), name: "Mila", captures: []),
                EnrolledPerson(id: UUID(), name: "Theo", captures: []),
            ],
            crypto: RigCrossClickCrypto(),
            optInApi: RigGuardianOptInApi(),
            homeClick: RigHomeClick()))
    }
}

/// A fake `CrossClickOptInCrypto` that holds a target key and recovers a fixed content key — the rig
/// exercises the consent UI + orchestration, not the real Secure-Enclave crypto.
private final class RigCrossClickCrypto: CrossClickOptInCrypto, @unchecked Sendable {
    func heldGroupKeyVersion(forClick clickID: UUID) async throws -> GroupKeyVersionRef? {
        GroupKeyVersionRef(versionID: UUID(), key: GroupKey.generate(), version: 1)
    }
    func recoverOwnedContentKey(personID: UUID, fromFamilyClick familyClickID: UUID) async throws -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }
    func wrapRecoveredContentKey(personID: UUID, contentKey: SymmetricKey, intoGroupKeyVersion groupKeyVersion: GroupKeyVersionRef) async throws {}
}

private final class RigGuardianOptInApi: GuardianOptInApi, @unchecked Sendable {
    func optInPerson(clickID: UUID, personID: UUID, consentRef: String?) async throws -> UUID { UUID() }
}

private struct RigHomeClick: HomeClickStore {
    func homeClickID(forAccount accountID: UUID) -> UUID? { UUID() }
    func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) {}
}

/// THE ADMIN APPROVALS VISUAL RIG. Mounts the REAL `PendingApprovalsSection` (the admin opt-in approval
/// queue) for a school Click with two pending opt-ins seeded — so the named "Pending approvals" list +
/// per-row Approve / Reject renders camera-less, and tapping one runs the real approve/reject against
/// in-memory fakes that succeed (the row drops out). Gated by `-OptInApprovalsRig`; DEBUG-only.
struct OptInApprovalsRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-OptInApprovalsRig")
    }

    private static let clickID = UUID()

    var body: some View {
        NavigationStack {
            List {
                Section("About") {
                    LabeledContent("Type") { Text("School").font(.subheadline.weight(.medium)) }
                    LabeledContent("Members") { Text("27 members").foregroundStyle(.secondary) }
                }
                PendingApprovalsSection(
                    clickID: Self.clickID,
                    // Child names are E2EE at rest (migration 0020/0022); the rig has no crypto, so it
                    // injects a decrypt closure resolving the name from a fixed map keyed by opt-in id.
                    model: PendingApprovalsModel(
                        clickID: Self.clickID, api: RigApprovalApi(),
                        decryptName: { row in RigApprovalApi.names[row.optinID] }))
            }
            .navigationTitle("Click")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// A deterministic fake returning two pending opt-ins (with real child names) and a successful
/// approve / reject, mirroring the shape `get_pending_approvals` / `approve_optin` / `reject_optin`
/// emit.
private final class RigApprovalApi: OptInApprovalApi, @unchecked Sendable {
    static let milaOptin = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    static let theoOptin = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
    /// The rig's decrypt-name map (child names are E2EE at rest; the seeded rows carry no plaintext).
    static let names: [UUID: String] = [milaOptin: "Mila", theoOptin: "Theo"]

    func getPendingApprovals(clickID: UUID) async throws -> [PendingApprovalRow] {
        // Names are E2EE at rest (migration 0020/0022): the read carries name ciphertext + the `.group`
        // wrap, never plaintext. The rig seeds nil ciphertext and resolves names via the injected
        // decrypt closure above (keyed by opt-in id).
        [
            PendingApprovalRow(optinID: Self.milaOptin,
                               personID: UUID(), displayNameCiphertextBase64: nil, nameNeedsBackfill: true,
                               groupKeyVersionID: nil, wrappedContentKeyBase64: nil,
                               optedInAt: Date(timeIntervalSince1970: 1_718_000_000),
                               consentRef: nil, outlierFlag: false),
            PendingApprovalRow(optinID: Self.theoOptin,
                               personID: UUID(), displayNameCiphertextBase64: nil, nameNeedsBackfill: true,
                               groupKeyVersionID: nil, wrappedContentKeyBase64: nil,
                               optedInAt: Date(timeIntervalSince1970: 1_718_100_000),
                               consentRef: nil, outlierFlag: false),
        ]
    }
    func approveOptin(optinID: UUID) async throws {}
    func rejectOptin(optinID: UUID, reason: String?) async throws {}
}
#endif
