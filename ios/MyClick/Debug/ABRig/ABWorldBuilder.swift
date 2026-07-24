import Foundation
import CoreGraphics
import RecognitionKit
import os

/// The narrow membership-admin surface the admin reconcile drives (all four methods already exist on
/// `ApiClient`). Named so the reconcile is unit-testable with a fake.
protocol ABMembershipSeam: Sendable {
    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow]
    func admitMember(clickID: UUID, accountID: UUID) async throws
    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow]
    func approveCapture(clickID: UUID, accountID: UUID) async throws
}
extension ApiClient: ABMembershipSeam {}

/// The crypto-free, convergent admin membership reconcile — the idempotency-critical core, unit-tested.
enum ABMembershipReconcile {
    /// Admit every pending member KEY-FIRST (distribute the current group key, then flip active — the
    /// PROTOCOL §6.2 order `PendingMembersModel.admit` enforces), then approve every member whose
    /// capture request is still outstanding. Idempotent: a settled world lists nobody pending and no
    /// `.requested` member, so nothing is called. Convergent across the two-sided grant — the
    /// orchestrator re-runs the sim's world build (relaunch with `-ABBuildWorld`) after the peer acts.
    static func admin(clickID: UUID, seam: ABMembershipSeam, distributor: GroupKeyDistributing) async throws {
        for pending in try await seam.listPendingMembers(clickID: clickID) {
            try await distributor.distributeCurrentGroupKey(toNewMember: pending.accountID, inClick: clickID)
            try await seam.admitMember(clickID: clickID, accountID: pending.accountID)
        }
        for member in try await seam.listClickMembers(clickID: clickID)
        where member.captureRequestState == .requested && !member.canCapture {
            try await seam.approveCapture(clickID: clickID, accountID: member.accountID)
        }
    }
}

/// Detect + align the single largest face in an image, reusing the existing RecognitionKit
/// detect+align helpers the enrolment/shutter path already uses — no re-implemented detection.
/// Returns `nil` when no face is detected or the crop cannot be rendered (caller fails loud).
enum ABFaceExtract {
    static func largestAlignedFace(in image: CGImage) throws -> CGImage? {
        let boxes = try FaceDetector().detectFaces(in: image)
        guard let largest = boxes.max(by: {
            ($0.rect.width * $0.rect.height) < ($1.rect.width * $1.rect.height)
        }) else { return nil }
        return FaceAlignment.alignedCrop(image, largest)
    }
}

/// Builds the shared-Click + enrolled-P + granted-capture world ON DEVICE, idempotently and
/// convergently, role-scoped by `-ABRole`. It runs the REAL RPCs / crypto (that is WHY the world
/// builds on device — `enrol_person` and the group-key distribution need this account's identity key,
/// which on the sim is the runtime-gated software fallback). DEBUG + simulator only.
@MainActor
struct ABWorldBuilder {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABWorldBuilder")
    private let staging = ABRigStaging()

    func run(_ config: ABTestConfig, accountID: UUID) async {
        do {
            switch config.role {
            case .admin:  try await buildAdminWorld(config, accountID: accountID)
            case .member: try await buildMemberWorld(config, accountID: accountID)
            }
        } catch {
            Self.log.fault("ABWorldBuilder failed (role=\(config.role.rawValue, privacy: .public)): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: admin

    private func buildAdminWorld(_ config: ABTestConfig, accountID: UUID) async throws {
        let clickName = config.clickName ?? "AB Shared"
        // 1. Ensure the shared PEER Click (family Clicks cannot stream/share; a peer target is what
        //    lets P's content key be group-wrapped for the member to inherit). Idempotent via a local
        //    stamp keyed by (account, name); the per-run world reset keeps the create path clean.
        let clickID = try await ensureSharedClick(name: clickName, accountID: accountID)

        // 2. Enrol person P (from the staged enrol image) into the FAMILY Click, then opt P into the
        //    shared Click (real cross-Click content-key re-wrap). Idempotent: enrol_person is
        //    idempotent on the client-owned person id; the opt-in wrap + optInPerson both upsert.
        if let personName = config.personName {
            try await ensureEnrolledAndShared(personName: personName, sharedClickID: clickID, accountID: accountID)
        }

        // 3. Ensure a durable invite for the shared Click and publish it for the orchestrator to relay
        //    to Sim B (there is no invite-token launch arg — see the group NOTE).
        let token = try await Backend.api.createInvite(clickID: clickID, expiry: nil, inviterNameCiphertextBase64: nil)
        try staging.writeHandoff(.init(inviteToken: token, clickID: clickID))

        // 4. Reconcile memberships: admit anyone the peer sim has queued, then approve any outstanding
        //    capture request. No-op on the first run (nobody pending yet); converges on re-run.
        try await ABMembershipReconcile.admin(clickID: clickID, seam: Backend.api, distributor: Backend.crypto)
    }

    /// Create-or-reuse the shared peer Click. The stamp (UserDefaults, DEBUG rig key) is the idempotency
    /// bridge within a run; `createClickEstablishingGroupKey` mints the Click + group-key v1 held by self
    /// AND (non-family) enables streaming for the publish flow.
    private func ensureSharedClick(name: String, accountID: UUID) async throws -> UUID {
        let key = "ab-rig.sharedClick.\(accountID.uuidString).\(name)"
        if let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw),
           try await Backend.api.listMyClicks().contains(where: { $0.clickID == id && $0.isAdmin }) {
            return id
        }
        let id = try await Backend.provisioner.createClickEstablishingGroupKey(
            name: name, category: .peer, accountID: accountID, purposes: [])
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    /// Enrol P from the staged image (real detect→align→embed on device), write via the real
    /// `EnrolmentBackendWriter` (opts P into the family Click), then re-wrap P's content key under the
    /// shared Click's group key and opt in — the same steps `OptInChildModel.optInSelectedChild` runs.
    private func ensureEnrolledAndShared(personName: String, sharedClickID: UUID, accountID: UUID) async throws {
        let personID = stampedPersonID(personName: personName, accountID: accountID)
        // Embed P on device (fail-loud if the staged image has no usable face).
        try MobileFaceNetEmbedder.shared.prepare()
        let cg = try ImageCodec.decode(try Data(contentsOf: staging.enrolImageURL(personName: personName)))
        guard let faceCrop = try ABFaceExtract.largestAlignedFace(in: cg) else {
            throw ABWorldError.noFaceInEnrolImage(personName)
        }
        let embedding = try FaceEmbedder().embed(face: faceCrop)
        let capture = QualityCapture(id: UUID(), pose: "straight", embedding: embedding,
                                     score: -1, yaw: 0, pitch: 0,
                                     variant: nil, occludesEyes: false, isCorrection: false)
        let person = EnrolledPerson(id: personID, name: personName, captures: [capture])
        _ = try await Backend.enrolmentWriter.write(person: person, accountID: accountID,
                                                    modelVersion: Backend.embedderModelVersion)
        // Opt P into the shared Click (idempotent upserts; 0053 lands it approved).
        guard let targetVersion = try await Backend.crypto.heldGroupKeyVersion(forClick: sharedClickID),
              let familyClickID = AppSettings.storedHomeClickID(forAccount: accountID) else {
            throw ABWorldError.optInPrereqMissing(sharedClickID)
        }
        let contentKey = try await Backend.crypto.recoverOwnedContentKey(personID: personID, fromFamilyClick: familyClickID)
        try await Backend.crypto.wrapRecoveredContentKey(personID: personID, contentKey: contentKey, intoGroupKeyVersion: targetVersion)
        _ = try await Backend.api.optInPerson(clickID: sharedClickID, personID: personID, consentRef: nil)
    }

    private func stampedPersonID(personName: String, accountID: UUID) -> UUID {
        let key = "ab-rig.personID.\(accountID.uuidString).\(personName)"
        if let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    // MARK: member

    private func buildMemberWorld(_ config: ABTestConfig, accountID: UUID) async throws {
        // Join the shared Click from the relayed handoff (no invite-token launch arg — see group NOTE).
        guard let handoff = staging.readHandoff() else {
            Self.log.error("ABWorldBuilder member: no relayed invite handoff yet — nothing to join")
            return
        }
        _ = try await Backend.api.joinClick(inviteToken: handoff.inviteToken)   // idempotent: returns the existing membership
        // Once ADMITTED (the peer sim's next admin reconcile), self appears in list_click_members. Request
        // the photographer role if we are an active member and haven't already. Converges on re-run.
        if let me = try await Backend.api.listClickMembers(clickID: handoff.clickID)
            .first(where: { $0.accountID == accountID }),
           !me.canCapture, me.captureRequestState == .none {
            try await Backend.api.requestCapture(clickID: handoff.clickID)
        }
    }

    enum ABWorldError: Error { case noFaceInEnrolImage(String), optInPrereqMissing(UUID) }
}
