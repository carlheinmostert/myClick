#if DEBUG
import Foundation
import RecognitionKit
import os

/// The narrow membership surface the rig's two convergence passes drive (all six methods already exist
/// on `ApiClient`). Named so both passes are unit-testable with one fake.
protocol ABMembershipSeam: Sendable {
    func listPendingMembers(clickID: UUID) async throws -> [PendingMemberRow]
    func admitMember(clickID: UUID, accountID: UUID) async throws
    func listClickMembers(clickID: UUID) async throws -> [ClickMemberRow]
    func approveCapture(clickID: UUID, accountID: UUID) async throws
    func requestCapture(clickID: UUID) async throws
    func selfGrantCapture(clickID: UUID) async throws
}
extension ApiClient: ABMembershipSeam {}

/// The crypto-free, convergent membership reconcile — the idempotency-critical core, unit-tested.
enum ABMembershipReconcile {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABMembershipReconcile")

    /// Shapes the convergence loop cannot drive to `can_capture = true` on its own. Every one of these is
    /// a STOP, not a retry: the rig's value is that it refuses to paper over a bad world.
    enum ConvergenceError: Error, CustomStringConvertible {
        case memberRowVanished(clickID: UUID, accountID: UUID)
        case captureRequestDidNotLand(clickID: UUID, accountID: UUID, underlying: String?)
        case captureGrantWedged(clickID: UUID, accountID: UUID, stamp: CaptureRequestState)
        case peerCaptureGrantWedged(clickID: UUID, accountIDs: [UUID])

        /// The wedge cases name the OPERATOR remedy on purpose — no PHOTOGRAPHER RPC reaches the shape,
        /// so every exit from it is outside the pass that found it.
        ///
        /// Accurate about which RPCs do and do not clear it, because an over-broad "no RPC can" reads
        /// as "you are stuck" and sends an operator looking for a fix that exists. Migration 0099 made
        /// both membership exits reset the stamp, but they are NOT interchangeable and this text must
        /// never offer them as if they were: `leave_click` lands on `'left'`, which `join_click`'s
        /// conflict path promotes back to `'pending'` for `admit_member`, so the member has a way
        /// home. `remove_member` lands on `'removed'`, and NOTHING recovers it — verified against
        /// staging by enumerating every function that writes `membership.state`: each one predicates
        /// on `'pending'` or `'active'`, and `join_click` promotes only `'left'`. Offering removal as
        /// a remedy would permanently strip the member to fix a stamp, so it is deliberately absent.
        private static let wedgeRemedy = "no PHOTOGRAPHER RPC clears (can_capture = false, "
            + "approved/self_granted): request/cancel/approve/decline/revoke/relinquish all no-op or "
            + "refuse there, and self_grant_capture is admin-gated AND self-scoped. Migration 0099 "
            + "made the MEMBERSHIP EXITS reset the stamp, but only leaving is recoverable: leave_click "
            + "lands on 'left', which join_click promotes to 'pending' for admit_member. remove_member "
            + "lands on 'removed', which NOTHING on the server moves out of — do not use it to clear a "
            + "stamp. Remedy: have the member LEAVE and re-join (fresh invite + admin admission, and "
            + "the group key rotates), or reset the whole world with the reset_test_account_world RPC."

        var description: String {
            switch self {
            case let .memberRowVanished(clickID, accountID):
                return "ABMembershipReconcile: member \(accountID.uuidString) vanished from click "
                    + "\(clickID.uuidString) between the capture request and the verification read — "
                    + "they were removed mid-pass, so this world is not settled and must not be reported as such."
            case let .captureRequestDidNotLand(clickID, accountID, underlying):
                return "ABMembershipReconcile: request_capture did not move member \(accountID.uuidString) "
                    + "off 'none' in click \(clickID.uuidString). An ACTIVE member is moved off 'none' "
                    + "unconditionally, so the write never reached the row."
                    + (underlying.map { " Underlying error: \($0)" } ?? "")
            case let .captureGrantWedged(clickID, accountID, stamp):
                return "ABMembershipReconcile: member \(accountID.uuidString) in click \(clickID.uuidString) "
                    + "is wedged at (can_capture = false, \(stamp.rawValue)) — \(Self.wedgeRemedy)"
            case let .peerCaptureGrantWedged(clickID, accountIDs):
                return "ABMembershipReconcile: peer member(s) "
                    + accountIDs.map(\.uuidString).joined(separator: ", ")
                    + " in click \(clickID.uuidString) are wedged at (can_capture = false, "
                    + "approved/self_granted) — \(Self.wedgeRemedy)"
            }
        }
    }

    /// Admit every pending member KEY-FIRST (distribute the current group key, then flip active — the
    /// PROTOCOL §6.2 order `PendingMembersModel.admit` enforces), then approve every member whose
    /// capture request is still outstanding, then self-heal the admin's OWN grant if it is wedged.
    /// Idempotent: a settled world lists nobody pending and no `.requested` member, so nothing is called.
    /// Convergent across the two-sided grant — the orchestrator re-runs the sim's world build (relaunch
    /// with `-ABBuildWorld`) after the peer acts.
    ///
    /// `accountID` is what lets the pass tell its OWN row from a peer's: the admin can clear its own dead
    /// end in this pass, and a peer's is a fail-loud stop.
    static func admin(clickID: UUID, accountID: UUID,
                      seam: ABMembershipSeam, distributor: GroupKeyDistributing) async throws {
        for pending in try await seam.listPendingMembers(clickID: clickID) {
            try await distributor.distributeCurrentGroupKey(toNewMember: pending.accountID, inClick: clickID)
            try await seam.admitMember(clickID: clickID, accountID: pending.accountID)
        }
        let members = try await seam.listClickMembers(clickID: clickID)

        // Approve every OUTSTANDING request. The `&& !member.canCapture` pre-filter that used to be here
        // is gone for the same reason the member pass lost its stamp pre-filter: `approve_capture` is
        // state-stamped on 'requested' SERVER-side, so the client filter could only ever be wrong — and
        // the one shape it excluded, (can_capture = true, 'requested'), then stayed stamped 'requested'
        // forever, leaving the admin's pending-request queue non-empty on a world the rig calls settled.
        for member in members where member.captureRequestState == .requested {
            try await seam.approveCapture(clickID: clickID, accountID: member.accountID)
        }

        // Self-heal the ADMIN's OWN dead end. `self_grant_capture` is the only RPC that moves a LIVE
        // membership out of (can_capture = false, 'approved' / 'self_granted') WITHOUT ending it — it is
        // gated on can_capture = false and ignores the stamp entirely — and it is admin-gated +
        // self-scoped, so it reaches this row and no other. One call, converges in THIS pass, no
        // operator. (The two membership EXITS also clear the stamp since 0099, but they clear it by
        // ending the membership, which is a repair only in the sense that a demolition is one.)
        if let me = members.first(where: { $0.accountID == accountID }), !me.canCapture,
           me.captureRequestState == .approved || me.captureRequestState == .selfGranted {
            log.error("ABMembershipReconcile admin: own capture grant wedged at \(me.captureRequestState.rawValue, privacy: .public) — self-granting to clear it")
            try await seam.selfGrantCapture(clickID: clickID)
        }

        // REPORT — never paper over — a PEER stuck in the same dead end. No PHOTOGRAPHER RPC either side
        // holds reaches it: approve/decline are stamped on 'requested', revoke needs can_capture = true,
        // relinquish needs can_capture = true, cancel needs 'requested', and self_grant is self-scoped to
        // an admin. `remove_member` WOULD clear it (0099 resets the stamp with the grant), and this pass
        // deliberately does not call it: removing the peer rotates the group key and drops them from the
        // Click, which destroys the very world the rig is trying to converge. A repair that ends the
        // membership is the operator's call, not a reconcile's.
        // This is not a transient — approve_capture, self_grant_capture and accept_capture each write
        // can_capture and the stamp in ONE update, so the shape is only ever pre-0099 exit residue.
        // Thrown LAST, so all the recoverable work above still lands on the pass that reports it.
        let wedged = members.filter {
            $0.accountID != accountID && !$0.canCapture
                && ($0.captureRequestState == .approved || $0.captureRequestState == .selfGranted)
        }
        if !wedged.isEmpty {
            throw ConvergenceError.peerCaptureGrantWedged(clickID: clickID, accountIDs: wedged.map(\.accountID))
        }
    }

    /// The MEMBER half of the convergence loop. The terminal state is `can_capture = true` and NOTHING
    /// else; the stamp beside it is advisory (see `CaptureRequestState` — `canCapture` carries the
    /// authoritative grant). One call drives it: `request_capture`, whose own server-side state stamp is
    /// the only authority on whether it lands.
    ///
    /// WHY there is no client-side stamp pre-filter any more. The old gate was
    /// `!me.canCapture, me.captureRequestState == .none`, and it was wrong twice over: it was NARROWER
    /// than the RPC it guarded (`request_capture` moves out of BOTH 'none' and 'declined'), and it judged
    /// a SNAPSHOT the admin sim may already have invalidated. A row wearing any non-'none' stamp therefore
    /// never re-asked, so the admin reconcile — which only ever approves an OUTSTANDING 'requested' — had
    /// nothing to approve and the five-pass loop spun forever. `request_capture` is idempotent and
    /// state-stamped server-side, so calling it unconditionally is both safe and strictly more correct
    /// than pre-judging it here: the database decides, and a stale cached row cannot suppress the write.
    ///
    /// The post-call re-read is the VERDICT, not a nicety. It is the authoritative shape, it defeats a
    /// stale cached row, and it is what lets the two dead-end shapes be NAMED instead of looped on. It is
    /// also why a THROW from `request_capture` is captured rather than propagated: the RPC now RAISES on a
    /// stamp that already asserts a grant (see supabase/schema/functions/request_capture.sql), and a raw
    /// PostgREST error would replace this pass's named diagnosis — and its operator remedy — with a
    /// stringly server message. Same reasoning as `ClickMembersModel.requestCapture`: never trust the
    /// call's outcome, let the settled row say what happened.
    ///
    /// WHERE THE CAPTURED THROW GOES, branch by branch — because "nothing is swallowed" is a claim worth
    /// being exact about, and the older wording ("reported verbatim inside `captureRequestDidNotLand`")
    /// was true of one branch only and silently false of the rest:
    ///
    ///   * `can_capture = true` and `'requested'` — the SETTLED STATE explains the throw completely. The
    ///     row is where the call was trying to put it, so whatever went wrong on the wire did not stop
    ///     the write; there is no unexplained error left to report.
    ///   * `'approved'` / `'self_granted'` — the throw IS the diagnosis, and the diagnosis is already
    ///     being raised as `captureGrantWedged` with its operator remedy. `request_capture` raises on
    ///     exactly this stamp by design, so carrying the server's own message alongside a named error
    ///     that says the same thing better would be duplication, not disclosure.
    ///   * `'none'` — unexplained, and reported verbatim as `captureRequestDidNotLand`'s `underlying`.
    ///   * `'declined'` — unexplained, and the branch that USED to swallow it. It is recoverable (the
    ///     next member pass re-requests from 'declined'), so it logs rather than throws — but it no
    ///     longer asserts the admin-declined-mid-pass story it cannot support when the write threw.
    ///
    /// The pass's TERMINAL verdict — including every `ConvergenceError` thrown from here — is written to
    /// the app container by `ABWorldBuildStatus`, because os_log cannot be read back off a real device.
    static func member(clickID: UUID, accountID: UUID, seam: ABMembershipSeam) async throws {
        // Not admitted yet: `list_click_members` is `state = 'active'`-filtered AND `is_member`-gated, so a
        // PENDING membership reads zero rows — and could not legally call `request_capture` anyway (it
        // raises for a non-active member). Nothing to do; the admin's next reconcile admits us. Converges.
        guard let me = try await seam.listClickMembers(clickID: clickID)
            .first(where: { $0.accountID == accountID }) else {
            log.info("ABMembershipReconcile member: not admitted yet (no active row in \(clickID.uuidString, privacy: .public)) — waiting for the admin reconcile")
            return
        }
        if me.canCapture { return }   // terminal; whatever stamp sits beside the grant is advisory

        var requestError: String?
        do {
            try await seam.requestCapture(clickID: clickID)
        } catch {
            requestError = String(describing: error)
        }

        // Re-read the AUTHORITATIVE shape. A membership that vanished between the two reads was removed
        // mid-pass — fail loud rather than report a settled world.
        guard let after = try await seam.listClickMembers(clickID: clickID)
            .first(where: { $0.accountID == accountID }) else {
            throw ConvergenceError.memberRowVanished(clickID: clickID, accountID: accountID)
        }
        if after.canCapture { return }   // terminal; the settled state explains any throw above
        switch after.captureRequestState {
        case .requested:
            // The row is where the call was trying to put it, so a throw above did not stop the write.
            log.info("ABMembershipReconcile member: capture request outstanding — the admin reconcile approves it next pass")
        case .declined:
            // `request_capture` accepts 'declined' and moves it to 'requested', so this row did NOT
            // move. Two readings, and the throw is what tells them apart — which is why it is consumed
            // here rather than dropped: with no throw, an admin declined BETWEEN our write and this
            // read; with a throw, the far likelier reading is that the write never reached the row at
            // all. Reporting the first unconditionally was asserting a second party's decision on no
            // evidence. Either way it is RECOVERABLE — the next member pass re-requests from
            // 'declined' — so it logs and returns rather than throwing; a failure that never converges
            // ends up in ABWorldBuildStatus as whatever the last pass throws.
            if let requestError {
                log.error("ABMembershipReconcile member: still 'declined' after a request_capture that THREW — the write most likely never landed; re-requesting next pass. Underlying error: \(requestError, privacy: .public)")
            } else {
                log.error("ABMembershipReconcile member: declined between the request and the read — re-requesting next pass")
            }
        case .none:
            // Unreachable by construction: `request_capture` moves an ACTIVE member off 'none'
            // unconditionally. A row still at 'none' means the write never reached it — so if the call
            // threw, THAT is the diagnosis and it is carried through verbatim.
            throw ConvergenceError.captureRequestDidNotLand(clickID: clickID, accountID: accountID,
                                                            underlying: requestError)
        case .approved, .selfGranted:
            // `requestError` is deliberately NOT carried here. request_capture RAISES on exactly this
            // stamp by design, so the throw and this named error are the same finding — and this one
            // carries the operator remedy the raw PostgREST string does not.
            throw ConvergenceError.captureGrantWedged(clickID: clickID, accountID: accountID,
                                                      stamp: after.captureRequestState)
        }
    }
}

/// The world build's DURABLE verdict, written as a plain-text file inside the app container.
///
/// **Why a file.** `ABMembershipReconcile.ConvergenceError` exists so the rig refuses to paper over a
/// bad world — but `ABWorldBuilder.run()` catches every error one frame up, and a caught error that
/// only reaches `os_log` is invisible to the orchestrator: `xcrun devicectl device console` returns
/// nothing on a real phone. The build then returned normally and NOTHING — not the exit status, not
/// the container, not a marker — recorded that convergence had failed, so the whole fail-loud posture
/// stopped at a log line nobody could read. Same problem and same answer as `ABRecognitionDiagnostics`:
/// write it where `xcrun devicectl device copy from` (or `simctl get_app_container`) can read it back.
///
/// **Three readings, not two.** The file is CLEARED at the start of every run, so:
///   * `OK …`     — this run's build (or rekey) completed and converged;
///   * `FAILED …` — it threw, and the next lines are the error verbatim, `ConvergenceError` included;
///   * ABSENT     — the build never reached either end. That is a distinct failure (a crash, a hang, a
///     launch that never got past provisioning) and the orchestrator must not read it as success,
///     which is exactly what it would have done against a stale file from the previous run.
///
/// Deliberately does NOT crash the app: the rig's job is to report a bad world, and a process that
/// dies takes the report with it.
enum ABWorldBuildStatus {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABWorldBuildStatus")

    /// `Documents/ab-rig/diagnostics/world-build.status` — beside `recognition.log`, so the
    /// orchestrator pulls every rig diagnostic from the one directory it already knows about.
    static var statusURL: URL {
        ABRigStaging.defaultBase
            .appendingPathComponent("diagnostics", isDirectory: true)
            .appendingPathComponent("world-build.status")
    }

    enum Verdict {
        case ok
        case failed(Error)
    }

    /// Clear any previous run's verdict. Call BEFORE the work, so the window in which the file exists
    /// is exactly the window in which it describes THIS run.
    static func beginRun() {
        try? FileManager.default.removeItem(at: statusURL)
    }

    /// Record the run's terminal verdict. Best-effort: a diagnostics write must never be the thing that
    /// breaks the run it is diagnosing, so a failure is logged and swallowed.
    static func record(_ verdict: Verdict, config: ABTestConfig) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let header = "action=\(config.rekey ? "rekey" : "build")"
            + " role=\(config.role.rawValue) account=\(config.account.rawValue) at=\(stamp)"
        let text: String
        switch verdict {
        case .ok:
            text = "OK \(header)\n"
        case .failed(let error):
            // `String(describing:)` renders `ConvergenceError`'s `CustomStringConvertible` description,
            // which is the whole diagnosis including the operator remedy — the reason this is worth a
            // file at all.
            text = "FAILED \(header)\n\(String(describing: error))\n"
        }
        do {
            try FileManager.default.createDirectory(at: statusURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(text.utf8).write(to: statusURL, options: .atomic)
        } catch {
            log.error("ABWorldBuildStatus: could not write the world-build verdict (\(error.localizedDescription, privacy: .public))")
        }
    }
}

/// Builds the shared-Click + enrolled-P + granted-capture world ON DEVICE, idempotently and
/// convergently, role-scoped by `-ABRole`. It runs the REAL RPCs / crypto (that is WHY the world
/// builds on device — `enrol_person` and the group-key distribution need this account's identity key,
/// which on the sim is the runtime-gated software fallback). DEBUG-only — the `#if DEBUG` wrap is the
/// whole gate; there is no simulator condition on the rig itself (removed 2026-07-27, `9184de82`).
/// The runtime `DeviceEnvironment.isSimulator` check named just above is a DIFFERENT and still-live
/// gate — `IdentityKeyStore`'s software-key fallback — not a gate on this type. See `ABTestEntry` for
/// what actually contains the rig, and ADR-0053 §4-§5.
@MainActor
struct ABWorldBuilder {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABWorldBuilder")
    private let staging = ABRigStaging()

    func run(_ config: ABTestConfig, accountID: UUID) async {
        // Clear the previous run's verdict FIRST, so the file can only ever describe this run — and so
        // the absence of a file at the end means "never finished", which is its own failure.
        ABWorldBuildStatus.beginRun()
        do {
            // `-ABRekey` is a DEDICATED admin action, not another world-build pass: A relaunches (still
            // carrying `-ABBuildWorld`, which is how it reaches this entry — see `ABTestEntry`) to revoke
            // the peer and rotate the key. Branch first, and never fall through, so we do NOT re-admit /
            // re-distribute in the very run whose whole point is revocation.
            if config.rekey {
                try await runRekey(config, accountID: accountID)
            } else {
                switch config.role {
                case .admin:  try await buildAdminWorld(config, accountID: accountID)
                case .member: try await buildMemberWorld(config, accountID: accountID)
                }
            }
            ABWorldBuildStatus.record(.ok, config: config)
        } catch {
            // Keep the os_log line for a simulator run, where the console IS readable — but the FILE is
            // the record that survives to the orchestrator. A ConvergenceError whose entire purpose is
            // to refuse a bad world must not evaporate into a channel that cannot be read back off a
            // device (`devicectl device console` returns nothing there).
            Self.log.fault("ABWorldBuilder failed (role=\(config.role.rawValue, privacy: .public)): \(String(describing: error), privacy: .public)")
            ABWorldBuildStatus.record(.failed(error), config: config)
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

        // 4. Reconcile memberships: admit anyone the peer sim has queued, then approve every outstanding
        //    capture request, then self-heal our OWN grant if it is wedged. No-op on the first run (nobody
        //    pending yet); converges on re-run. Raises if the PEER is wedged — a shape no RPC can reach.
        try await ABMembershipReconcile.admin(clickID: clickID, accountID: accountID,
                                              seam: Backend.api, distributor: Backend.crypto)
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
        try await ABMembershipReconcile.member(clickID: handoff.clickID, accountID: accountID, seam: Backend.api)
    }

    enum ABWorldError: Error { case personNotInRoster(String), optInPrereqMissing(UUID) }
}
#endif
