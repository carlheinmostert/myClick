#if DEBUG
import Foundation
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
            // `-ABRekey` is a DEDICATED admin action, not another world-build pass: A relaunches (still
            // carrying `-ABBuildWorld`, which is how it reaches this entry — see `ABTestEntry`) to revoke
            // the peer and rotate the key. Branch first and return so we do NOT re-admit / re-distribute
            // in the very run whose whole point is revocation.
            if config.rekey {
                try await runRekey(config, accountID: accountID)
                return
            }
            switch config.role {
            case .admin:  try await buildAdminWorld(config, accountID: accountID)
            case .member: try await buildMemberWorld(config, accountID: accountID)
            }
        } catch {
            Self.log.fault("ABWorldBuilder failed (role=\(config.role.rawValue, privacy: .public)): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: rekey (A-only revocation)

    /// The `-ABRekey` admin action (reconciliation R4): remove the peer member from the shared Click and
    /// rotate + reseal the group key, so B loses the content key and its next re-import reads P as a
    /// stranger under the new key (forward-only revocation). The OUTCOME is asserted by B's marker flip,
    /// not by any key-version hook here.
    ///
    /// REUSES the app's real admin remove-then-rotate orchestration VERBATIM — the same two calls
    /// `ClickMembersModel.removeMember` makes: `remove_member` (the roster flip) followed by
    /// `CryptoCore.rotateGroupKey(forClick:removedAccountID:)` (the on-device reseal engine — mint v+1,
    /// wrap for the REMAINING members, re-wrap the roster's content keys, re-seal the names, and delete
    /// the removed member's old wraps). NO hand-rolled crypto.
    ///
    /// Idempotent + admin-only: a second run (peer already removed / key already rotated) finds no peer
    /// member and is a clean no-op; a non-admin role or a missing shared Click short-circuits with a log.
    private func runRekey(_ config: ABTestConfig, accountID: UUID) async throws {
        guard config.role == .admin else {
            Self.log.info("ABWorldBuilder rekey: ignored on non-admin role (\(config.role.rawValue, privacy: .public))")
            return
        }
        // Resolve the SAME shared Click the admin world build created, via its persisted stamp — never
        // create one here (a rekey run must not mint a fresh empty Click). Nil ⇒ nothing built yet ⇒ no-op.
        let name = config.clickName ?? "AB Shared"
        guard let clickID = try await findSharedClickID(name: name, accountID: accountID) else {
            Self.log.error("ABWorldBuilder rekey: no admin-owned shared Click '\(name, privacy: .public)' — nothing to rotate")
            return
        }
        // The peer = the one ACTIVE member that is not self. Absent ⇒ already removed ⇒ idempotent no-op.
        guard let peer = try await Backend.api.listClickMembers(clickID: clickID)
            .first(where: { $0.accountID != accountID }) else {
            Self.log.info("ABWorldBuilder rekey: no peer member to remove — already rotated / peer absent (no-op)")
            return
        }
        // FLIP then ROTATE — the exact app path (`ClickMembersModel.removeMember`): drop the peer from the
        // active roster, then rotate+reseal the group key for the remaining members via CryptoCore.
        try await Backend.api.removeMember(clickID: clickID, accountID: peer.accountID)
        _ = try await Backend.crypto.rotateGroupKey(forClick: clickID, removedAccountID: peer.accountID)
        Self.log.info("ABWorldBuilder rekey: removed peer + rotated group key for click \(clickID.uuidString, privacy: .public)")
    }

    /// Resolve the admin's shared Click by the SAME stamp `ensureSharedClick` writes, WITHOUT creating
    /// one. Returns nil when the stamp is absent or the stamped Click is no longer an admin-owned Click
    /// of this account (so the caller no-ops instead of rotating a Click it doesn't hold).
    private func findSharedClickID(name: String, accountID: UUID) async throws -> UUID? {
        let key = "ab-rig.sharedClick.\(accountID.uuidString).\(name)"
        guard let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw) else { return nil }
        guard try await Backend.api.listMyClicks().contains(where: { $0.clickID == id && $0.isAdmin }) else { return nil }
        return id
    }

    // MARK: admin

    private func buildAdminWorld(_ config: ABTestConfig, accountID: UUID) async throws {
        let clickName = config.clickName ?? "AB Shared"
        // 1. Ensure the shared PEER Click (family Clicks cannot stream/share; a peer target is what
        //    lets P's content key be group-wrapped for the member to inherit). Idempotent via a local
        //    stamp keyed by (account, name); the per-run world reset keeps the create path clean.
        let clickID = try await ensureSharedClick(name: clickName, accountID: accountID, personName: config.personName)

        // 2. Enrol person P (from the staged roster's rich, pose-diverse captures) into the FAMILY
        //    Click, then opt P into the shared Click (real cross-Click content-key re-wrap). Idempotent:
        //    enrol_person is idempotent on the client-owned person id; the opt-in wrap + optInPerson both upsert.
        if let personName = config.personName {
            try await ensureEnrolledAndShared(personName: personName, sharedClickID: clickID, accountID: accountID)
        }

        // 3. Mint a fresh invite for the shared Click and publish it for the orchestrator to relay to
        //    Sim B (there is no invite-token launch arg — see the group NOTE). `createInvite` issues a
        //    new token every admin pass; harmless because `joinClick` is idempotent on the membership it
        //    produces, not on the token itself.
        let token = try await Backend.api.createInvite(clickID: clickID, expiry: nil, inviterNameCiphertextBase64: nil)
        try staging.writeHandoff(.init(inviteToken: token, clickID: clickID))

        // 4. Reconcile memberships: admit anyone the peer sim has queued, then approve any outstanding
        //    capture request. No-op on the first run (nobody pending yet); converges on re-run.
        try await ABMembershipReconcile.admin(clickID: clickID, seam: Backend.api, distributor: Backend.crypto)
    }

    /// Create-or-reuse the shared peer Click. The stamp (UserDefaults, DEBUG rig key) is the idempotency
    /// bridge within a run; `createClickEstablishingGroupKey` mints the Click + group-key v1 held by self
    /// AND (non-family) enables streaming for the publish flow.
    ///
    /// Self-heals like `findSharedClickID`: when the stamped Click id no longer resolves server-side
    /// (e.g. `reset_test_account_world` tore it down), a fresh Click is minted. When that happens we ALSO
    /// clear the stamped person id (0094): `reset_test_account_world` → `delete_person` TOMBSTONES, not
    /// deletes, `distribution_revocation` / `stream_blob_subject` rows against the old person id, so
    /// re-enrolling the SAME UUID into the NEW Click could bind a stale tombstone from the previous run.
    private func ensureSharedClick(name: String, accountID: UUID, personName: String?) async throws -> UUID {
        let key = "ab-rig.sharedClick.\(accountID.uuidString).\(name)"
        if let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw) {
            if try await Backend.api.listMyClicks().contains(where: { $0.clickID == id && $0.isAdmin }) {
                return id
            }
            if let personName {
                clearStampedPersonID(personName: personName, accountID: accountID)
            }
        }
        let id = try await Backend.provisioner.createClickEstablishingGroupKey(
            name: name, category: .peer, accountID: accountID, purposes: [])
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    /// Enrol P from the STAGED ROSTER (the app's real device-roster shape, which the recognition bench
    /// also consumes), reusing P's rich, pose-diverse captures VERBATIM — a bench-quality enrolment so
    /// the cross-account recognition test reliably passes, rather than embedding a single staged
    /// portrait on device. Write via the real `EnrolmentBackendWriter` (opts P into the family Click),
    /// then re-wrap P's content key under the shared Click's group key and opt in — the same steps
    /// `OptInChildModel.optInSelectedChild` runs.
    private func ensureEnrolledAndShared(personName: String, sharedClickID: UUID, accountID: UUID) async throws {
        let personID = stampedPersonID(personName: personName, accountID: accountID)
        // Source P's captures from the staged roster, matched by name (case-insensitively), and enrol
        // them verbatim under the stamped id (fail-loud if P is not present in the staged roster).
        let roster = try JSONDecoder().decode([EnrolledPerson].self, from: Data(contentsOf: staging.rosterURL))
        guard let rosterPerson = roster.first(where: {
            $0.name.caseInsensitiveCompare(personName) == .orderedSame
        }) else {
            throw ABWorldError.personNotInRoster(personName)
        }
        let person = EnrolledPerson(id: personID, name: personName, captures: rosterPerson.captures)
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

    /// Clear the stamped person id for `personName` so `stampedPersonID` mints a fresh UUID on its next
    /// call. Idempotent (a no-op when nothing is stamped).
    private func clearStampedPersonID(personName: String, accountID: UUID) {
        UserDefaults.standard.removeObject(forKey: "ab-rig.personID.\(accountID.uuidString).\(personName)")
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

    enum ABWorldError: Error { case personNotInRoster(String), optInPrereqMissing(UUID) }
}
#endif
