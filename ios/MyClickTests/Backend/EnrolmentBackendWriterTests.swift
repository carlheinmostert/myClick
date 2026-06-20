import XCTest
import CryptoKit
import RecognitionKit
@testable import MyClick

/// Tests for `EnrolmentBackendWriter` — the Slice-2 enrol-to-backend dual-write orchestration.
///
/// The writer ties the post-enrolment round-trip together:
///   1. `create_person` mints the canonical server person id (the backend id is canonical);
///   2. `CryptoCore.enrolOwnedPerson` seals the per-pose embeddings under one content key, wraps
///      it under the vault key, and pushes ONLY opaque ciphertext across the Storage Port;
///   3. the active Click opt-in + inline auto-approve admits the person into the recognition
///      roster, adding the `.group` wrap of the SAME content key.
///
/// These tests drive the orchestration with mock person / opt-in APIs and a real, isolated
/// software-backed `CryptoCore` over a **stateful** family-6 double — so the whole enrol →
/// opt-in → member-decrypt round-trip is exercised, and the server-can't-read-plaintext
/// invariant is asserted at the opaque Storage Port boundary — without a live `SupabaseClient`.
final class EnrolmentBackendWriterTests: XCTestCase {

    /// Records what the writer hands to `create_person`, including the CLIENT-SUPPLIED id (the
    /// phone owns the person id — migration 0013). Mirrors the idempotent RPC by ECHOING the
    /// passed id back, so the tests can assert the returned id equals the client id (no re-mint).
    /// Can be primed to throw (fail-loud path).
    private final class MockPersonApi: PersonProvisioningApi {
        struct CreateCall: Equatable { let id: UUID; let displayName: String; let isSelf: Bool; let ageBand: AgeBand }
        struct UpdateCall: Equatable { let personID: UUID; let displayName: String }
        private(set) var calls: [CreateCall] = []
        /// Records every name sync (the `update_person` seam), so a test can assert a rename reaches
        /// the backend with the trimmed name. Primable to throw (fail-soft path).
        private(set) var updateCalls: [UpdateCall] = []
        var errorToThrow: Error?
        var updateErrorToThrow: Error?

        @discardableResult
        func createPerson(id: UUID, displayName: String, isSelf: Bool, ageBand: AgeBand) async throws -> UUID {
            if let errorToThrow { throw errorToThrow }
            calls.append(CreateCall(id: id, displayName: displayName, isSelf: isSelf, ageBand: ageBand))
            return id   // idempotent RPC: the returned id is always the client-supplied id.
        }

        func updateDisplayName(personID: UUID, displayName: String) async throws {
            if let updateErrorToThrow { throw updateErrorToThrow }
            updateCalls.append(UpdateCall(personID: personID, displayName: displayName))
        }
    }

    /// Records the guardian opt-in + admin approve halves, so the test asserts the person is
    /// opted into the active Click and auto-approved (self-admin family case).
    private final class MockOptInApi: OptInApi {
        struct OptInCall: Equatable { let clickID: UUID; let personID: UUID }
        private(set) var optInCalls: [OptInCall] = []
        private(set) var approvedOptinIDs: [UUID] = []
        let returnedOptinID = UUID()
        var optInError: Error?
        var approveError: Error?

        @discardableResult
        func optInPerson(clickID: UUID, personID: UUID, consentRef: String?) async throws -> UUID {
            if let optInError { throw optInError }
            optInCalls.append(OptInCall(clickID: clickID, personID: personID))
            return returnedOptinID
        }
        func approveOptin(optinID: UUID) async throws {
            if let approveError { throw approveError }
            approvedOptinIDs.append(optinID)
        }
    }

    /// In-memory `ClickStampStore` — the per-account active-Click store stand-in.
    private final class MockClickStamp: ClickStampStore, @unchecked Sendable {
        private var map: [UUID: UUID] = [:]
        func activeClickID(forAccount accountID: UUID) -> UUID? { map[accountID] }
        func setActiveClickID(_ clickID: UUID, forAccount accountID: UUID) { map[accountID] = clickID }
    }

    private struct CreatePersonFailed: Error, Equatable {}
    private struct OptInFailed: Error, Equatable {}
    private struct ApproveFailed: Error, Equatable {}

    /// The shared family Click context a test builds: the isolated core + its stores, the
    /// stateful API, the self account id, and a SEPARATE member who also holds the same group key
    /// (so the test can decrypt the roster as a member to prove the round-trip — self's own
    /// identity private key is not exposed for decrypt, but the member's is).
    private struct ClickContext {
        let core: CryptoCore
        let idStore: IdentityKeyStore
        let vaultStore: VaultKeyStore
        let api: StatefulKeyDistributionApi
        let accountID: UUID
        let memberIdentity: IdentityKey
        let memberID: UUID
    }

    /// Build an isolated, software-backed `CryptoCore` over a stateful family-6 double, bootstrap
    /// it, and distribute group-key v1 for `clickID` to SELF *and* a separate member — so (a) the
    /// writer's held-group-key fetch finds the key it must wrap the opt-in content key under, and
    /// (b) the test can decrypt the roster as that member to prove the full round-trip. Self
    /// remains the held-key fetch scope (`currentAccountID = accountID`).
    private func makeClickContext(clickID: UUID) async throws -> ClickContext {
        let suffix = UUID().uuidString
        let idStore = IdentityKeyStore(account: "ebw.id.\(suffix)", forceSoftwareKey: true)
        let vaultStore = VaultKeyStore(account: "ebw.vault.\(suffix)")
        let api = StatefulKeyDistributionApi()
        let core = CryptoCore(
            identityKeyStore: idStore, vaultKeyStore: vaultStore,
            storagePort: ApiClientStoragePort(api: api))
        _ = try core.bootstrap()

        // Self is the family Click's admin + initial member (Slice 1). Distribute ONE group-key v1
        // to self AND a separate member, both wrapped under their own identity keys — so self holds
        // it (the writer's opt-in fetch) and the member can later decrypt the roster.
        let accountID = UUID()
        let memberIdentity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        let memberID = UUID()
        let selfIdentityPub = try core.ownIdentityPublicKey()
        _ = try await core.groupKeyService().createAndDistribute(
            clickID: clickID, groupKey: GroupKey.generate(),
            members: [(accountID, selfIdentityPub), (memberID, memberIdentity.publicKey)])
        api.currentAccountID = accountID   // the writer's held-key fetch reads the store AS self
        return ClickContext(core: core, idStore: idStore, vaultStore: vaultStore,
                            api: api, accountID: accountID, memberIdentity: memberIdentity,
                            memberID: memberID)
    }

    /// Build an `EnrolledPerson` with `n` real 512-d embeddings (distinct so the ciphertexts and
    /// the zeroing assertion are meaningful).
    private func person(name: String, embeddingCount n: Int) -> EnrolledPerson {
        let captures: [QualityCapture] = (0..<n).map { slot in
            let values = (0..<Embedding.dimension).map { Float(($0 + slot) % 7) + 1 }
            return QualityCapture(pose: "straight", embedding: Embedding(values: values),
                                  score: 0.9, yaw: 0, pitch: 0)
        }
        return EnrolledPerson(name: name, captures: captures)
    }

    // MARK: - (a)(b)(c) the happy-path dual-write end to end

    /// (a) `create_person` is called once WITH the client-supplied person id (the phone owns the
    ///     id), and the canonical id the writer returns equals that client id — no re-mint, nothing
    ///     to reconcile; (b) `enrolOwnedPerson` sealed each embedding blob under the model version,
    ///     with only opaque ciphertext across the port; (c) the person was opted into the ACTIVE
    ///     Click and auto-approved.
    func test_write_mintsPerson_sealsEmbeddings_andOptsIntoActiveClick() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let personApi = MockPersonApi()
        let optInApi = MockOptInApi()
        let stamp = MockClickStamp()
        stamp.setActiveClickID(clickID, forAccount: ctx.accountID)

        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: optInApi, clickStamp: stamp)

        let p = person(name: "Charlie", embeddingCount: 6)
        let result = try await writer.write(
            person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        let serverID = result.serverPersonID

        // (a) create_person once, called with the CLIENT id, and the returned canonical id equals
        //     that client id (the phone owns the id — no re-mint), newly written.
        XCTAssertEqual(personApi.calls.count, 1)
        XCTAssertEqual(personApi.calls.first?.id, p.id, "create_person is called with the client-supplied person id")
        XCTAssertEqual(personApi.calls.first?.displayName, "Charlie")
        XCTAssertEqual(personApi.calls.first?.isSelf, false)
        XCTAssertEqual(serverID, p.id, "the canonical id is the client id — nothing to reconcile")
        XCTAssertTrue(result.newlyWritten, "the first write actually performed the backend write")

        // The roster scope is membership-gated server-side — read it as a member to inspect.
        ctx.api.optins[clickID] = [serverID]   // the approve half admits the person to the roster
        ctx.api.currentAccountID = ctx.memberID   // read the roster AS the Click member

        // (b) one store_embedding per embedding, under the right person id + model version, all
        //     opaque ciphertext (no plaintext blob appears in any ciphertext).
        let plaintextBlobs = p.embeddings.map(\.blob)
        let rows = try await ctx.api.fetchRosterCiphertext(clickID: clickID)
        XCTAssertEqual(rows.count, plaintextBlobs.count)
        for row in rows {
            XCTAssertEqual(row.modelVersion, "mfn-v1")
            let ct = Data(base64Encoded: row.embeddingCiphertextBase64)!
            for blob in plaintextBlobs { XCTAssertNil(ct.range(of: blob)) }
        }

        // (c) opted into the ACTIVE click + auto-approved, both under the canonical server id.
        XCTAssertEqual(optInApi.optInCalls, [.init(clickID: clickID, personID: serverID)])
        XCTAssertEqual(optInApi.approvedOptinIDs, [optInApi.returnedOptinID])

        // And the round-trip is real: a Click MEMBER decrypts the roster back to the exact
        // plaintext embedding blobs — one content key, opted into the Click (one embedding, many
        // locks). This is what Slice 3's camera read will recover.
        let roster = try await ctx.core.groupKeyService().decryptRoster(
            clickID: clickID, identity: ctx.memberIdentity)
        XCTAssertEqual(roster[serverID]?.sorted(by: { $0.lexicographicallyPrecedes($1) }),
                       plaintextBlobs.sorted(by: { $0.lexicographicallyPrecedes($1) }))
    }

    // MARK: - (e) the plaintext templates are zeroed after sealing

    /// (e) the in-memory plaintext template blobs are ZEROED after sealing (§4.6 — raw biometrics
    ///     must not linger). Observed via the writer's zeroing seam: the buffers handed back are
    ///     non-empty (a real template length) and every byte is 0.
    func test_write_zeroesPlaintextTemplates_afterSealing() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let stamp = MockClickStamp()
        stamp.setActiveClickID(clickID, forAccount: accountID)

        let zeroedBox = ZeroedBox()
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            clickStamp: stamp, onTemplatesZeroed: { zeroedBox.record($0) })

        _ = try await writer.write(
            person: person(name: "Dana", embeddingCount: 3), accountID: accountID, modelVersion: "mfn-v1")

        let observed = zeroedBox.buffers
        XCTAssertEqual(observed.count, 3, "one buffer per embedding")
        for buffer in observed {
            XCTAssertEqual(buffer.count, Embedding.byteLength, "a full 2048-byte template buffer")
            XCTAssertTrue(buffer.allSatisfy { $0 == 0 }, "every byte must be zeroed after sealing")
        }
    }

    /// The zeroing is UNCONDITIONAL — a `defer` placed the instant the templates are sealed wipes
    /// the plaintext on EVERY exit path, including a thrown error from a step AFTER sealing. Here
    /// the opt-in throws (a post-seal step): assert the zeroing seam STILL fired with all-zero
    /// buffers (raw biometrics did not linger despite the failure) AND the error still propagated
    /// (fail-loud preserved — the defer only guarantees the wipe, it does not swallow the error).
    func test_write_zeroesTemplatesEvenOnOptInError() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let optInApi = MockOptInApi()
        optInApi.optInError = OptInFailed()   // throws AFTER sealing, in the post-seal opt-in step
        let stamp = MockClickStamp()
        stamp.setActiveClickID(clickID, forAccount: accountID)

        let zeroedBox = ZeroedBox()
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: optInApi,
            clickStamp: stamp, onTemplatesZeroed: { zeroedBox.record($0) })

        do {
            _ = try await writer.write(
                person: person(name: "Judy", embeddingCount: 3), accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected the opt-in error to propagate (fail loud)")
        } catch is OptInFailed {
            // expected — the error still reaches the caller despite the defer'd wipe.
        }

        // The wipe happened regardless of the thrown error: the seam fired with the real-length,
        // all-zero template buffers.
        let observed = zeroedBox.buffers
        XCTAssertEqual(observed.count, 3, "one buffer per embedding, zeroed even on the error path")
        for buffer in observed {
            XCTAssertEqual(buffer.count, Embedding.byteLength, "a full 2048-byte template buffer")
            XCTAssertTrue(buffer.allSatisfy { $0 == 0 },
                          "every byte must be zeroed even when a post-seal step throws")
        }
    }

    /// Same guarantee for a DIFFERENT post-seal throwing step — the admin auto-approve. (The
    /// held-group-key fetch is a concrete `CryptoCore` method that only throws when the core is
    /// un-bootstrapped, which would fail BEFORE sealing; `approveOptin` is the next injectable
    /// step that throws strictly AFTER the seal, so it exercises the same defer'd-wipe property.)
    /// The plaintext must still be zeroed and the error must still propagate.
    func test_write_zeroesTemplatesEvenOnApproveError() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let optInApi = MockOptInApi()
        optInApi.approveError = ApproveFailed()   // throws AFTER sealing, in the post-seal approve step
        let stamp = MockClickStamp()
        stamp.setActiveClickID(clickID, forAccount: accountID)

        let zeroedBox = ZeroedBox()
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: optInApi,
            clickStamp: stamp, onTemplatesZeroed: { zeroedBox.record($0) })

        do {
            _ = try await writer.write(
                person: person(name: "Mallory", embeddingCount: 2), accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected the approve error to propagate (fail loud)")
        } catch is ApproveFailed {
            // expected.
        }

        let observed = zeroedBox.buffers
        XCTAssertEqual(observed.count, 2, "one buffer per embedding, zeroed even on the error path")
        for buffer in observed {
            XCTAssertEqual(buffer.count, Embedding.byteLength, "a full 2048-byte template buffer")
            XCTAssertTrue(buffer.allSatisfy { $0 == 0 },
                          "every byte must be zeroed even when a post-seal step throws")
        }
    }

    /// A tiny thread-safe sink for the zeroing seam (the seam is `@Sendable`).
    private final class ZeroedBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _buffers: [Data] = []
        func record(_ b: [Data]) { lock.lock(); _buffers = b; lock.unlock() }
        var buffers: [Data] { lock.lock(); defer { lock.unlock() }; return _buffers }
    }

    // MARK: - fire-once across the repeated auto-saves of one session

    /// The enrolment flow auto-saves repeatedly under one session id; the writer is fire-once —
    /// a later call for the SAME person id short-circuits and does NOT re-create the person or
    /// re-opt-in. A retry never mints a duplicate: create_person is called exactly once and with
    /// the SAME client id (the phone owns the id).
    func test_write_isFireOnce_perEnrolmentSession() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let personApi = MockPersonApi()
        let optInApi = MockOptInApi()
        let stamp = MockClickStamp()
        stamp.setActiveClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: personApi, optInApi: optInApi, clickStamp: stamp)

        let p = person(name: "Eve", embeddingCount: 2)
        let first = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1")
        let second = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1")

        XCTAssertEqual(first.serverPersonID, second.serverPersonID, "repeat saves return the same canonical id")
        XCTAssertEqual(first.serverPersonID, p.id, "the canonical id is the client id (phone owns the id)")
        XCTAssertTrue(first.newlyWritten, "the first save performed the write")
        XCTAssertFalse(second.newlyWritten, "the second save short-circuited without re-writing")
        XCTAssertEqual(personApi.calls.count, 1, "create_person runs exactly once per session")
        XCTAssertEqual(personApi.calls.map(\.id), [p.id],
                       "the single create_person uses the client id — a retry would never mint a different person")
        XCTAssertEqual(optInApi.optInCalls.count, 1, "opt-in runs exactly once per session")
        XCTAssertEqual(optInApi.approvedOptinIDs.count, 1, "approve runs exactly once per session")
    }

    // MARK: - syncDisplayName — a rename reaches the backend (the bug fix)

    /// A rename calls `update_person` with the TRIMMED display name and the person's id, so the
    /// chosen name reaches the server (and every other account) — not just the local roster. This
    /// is the seam both rename call sites (enrolment review + the People-list inline rename) drive.
    func test_syncDisplayName_callsUpdatePerson_withTrimmedName() async throws {
        let personApi = MockPersonApi()
        let writer = EnrolmentBackendWriter(
            crypto: Backend.crypto, personApi: personApi, optInApi: MockOptInApi(), clickStamp: MockClickStamp())

        let id = UUID()
        await writer.syncDisplayName(personID: id, displayName: "  Charlie  ")

        XCTAssertEqual(personApi.updateCalls, [.init(personID: id, displayName: "Charlie")],
                       "the rename reaches update_person with the trimmed name and the person id")
    }

    /// An empty (or whitespace-only) trimmed name is SKIPPED — never push a blank over a good server
    /// name. Nothing is sent to the backend.
    func test_syncDisplayName_skipsEmptyName() async throws {
        let personApi = MockPersonApi()
        let writer = EnrolmentBackendWriter(
            crypto: Backend.crypto, personApi: personApi, optInApi: MockOptInApi(), clickStamp: MockClickStamp())

        await writer.syncDisplayName(personID: UUID(), displayName: "   ")

        XCTAssertTrue(personApi.updateCalls.isEmpty, "a blank name is never synced")
    }

    /// Fail-SOFT (not fail-loud): a name-sync RPC error must NOT crash or throw — the local name is
    /// already preserved and the next save/rename retries. `syncDisplayName` is non-throwing, so the
    /// error is caught (and logged privately inside); the call simply returns.
    func test_syncDisplayName_failsSoft_onRpcError() async throws {
        let personApi = MockPersonApi()
        personApi.updateErrorToThrow = OptInFailed()   // any thrown backend error
        let writer = EnrolmentBackendWriter(
            crypto: Backend.crypto, personApi: personApi, optInApi: MockOptInApi(), clickStamp: MockClickStamp())

        // No throw, no crash — the call just returns; the error was caught and logged, not surfaced.
        await writer.syncDisplayName(personID: UUID(), displayName: "Dana")
    }

    // MARK: - (d) the local roster write still happens (dual-write), already agreeing on one id

    /// (d) the existing LOCAL roster write is preserved (dual-write) and — because the phone owns
    ///     the person id (migration 0013) — the local record and the canonical id the writer
    ///     returns are ALREADY the same value. There is nothing to reconcile: the local record
    ///     keeps `p.id` and the backend write returns that same id.
    func test_dualWrite_localRecordAndServerIDAgree_noReconcile() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let personApi = MockPersonApi()
        let stamp = MockClickStamp()
        stamp.setActiveClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: personApi, optInApi: MockOptInApi(), clickStamp: stamp)

        // The local roster the camera reads — write the person locally FIRST (the dual-write's
        // local half), exactly as the UI closure does, under the client-owned id.
        let store = makeIsolatedRosterStore()
        let p = person(name: "Frank", embeddingCount: 2)
        try store.upsert(p)
        XCTAssertEqual(store.all().map(\.id), [p.id], "local write happened (dual-write local half)")

        // The backend half registers the person at the SAME id and returns it; no reconcile step.
        let serverID = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1").serverPersonID
        XCTAssertEqual(serverID, p.id, "the backend write returns the client id — local + backend already agree")

        let localPeople = store.all()
        XCTAssertEqual(localPeople.count, 1, "still exactly one local record (no duplicate)")
        XCTAssertEqual(localPeople.first?.id, p.id, "local record keeps the client id — nothing re-keyed")
        XCTAssertEqual(localPeople.first?.name, "Frank")
        XCTAssertEqual(localPeople.first?.captures.count, 2, "captures preserved")
    }

    // MARK: - (f) fail-loud — backend errors propagate, never swallowed

    /// (f1) a `create_person` error PROPAGATES (fail-loud) — not swallowed — and nothing is opted
    ///      in for a person that was never minted.
    func test_write_propagatesCreatePersonError() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let personApi = MockPersonApi()
        personApi.errorToThrow = CreatePersonFailed()
        let optInApi = MockOptInApi()
        let stamp = MockClickStamp()
        stamp.setActiveClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: personApi, optInApi: optInApi, clickStamp: stamp)

        do {
            _ = try await writer.write(
                person: person(name: "Grace", embeddingCount: 2), accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected the create_person error to propagate (fail loud)")
        } catch is CreatePersonFailed {
            // expected — the error reached the caller.
        }
        XCTAssertTrue(optInApi.optInCalls.isEmpty, "no opt-in for a person that was never minted")
    }

    /// (f2) an opt-in error PROPAGATES (fail-loud) and the session is left UNMAPPED, so the next
    ///      auto-save retries cleanly (no half-committed state silently swallowed).
    func test_write_propagatesOptInError_andLeavesSessionUnmapped() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let personApi = MockPersonApi()
        let optInApi = MockOptInApi()
        optInApi.optInError = OptInFailed()
        let stamp = MockClickStamp()
        stamp.setActiveClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: personApi, optInApi: optInApi, clickStamp: stamp)

        let p = person(name: "Heidi", embeddingCount: 2)
        do {
            _ = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected the opt-in error to propagate (fail loud)")
        } catch is OptInFailed {
            // expected.
        }

        // The session was NOT mapped (the round-trip failed), so a retry re-runs — the writer is
        // not stuck in a "already done" state after a fail-loud error.
        optInApi.optInError = nil
        _ = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1")
        XCTAssertEqual(optInApi.optInCalls.count, 1, "the recovered retry opts in exactly once")
    }

    /// A no-active-Click account fails loud (there is nothing to opt the person into) rather than
    /// silently storing an orphaned, un-opted-in embedding.
    func test_write_failsLoud_whenNoActiveClick() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        // Deliberately DON'T stamp an active click for the account.
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: MockOptInApi(), clickStamp: MockClickStamp())

        do {
            _ = try await writer.write(
                person: person(name: "Ivan", embeddingCount: 1), accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected a no-active-Click error (fail loud)")
        } catch is EnrolmentBackendWriter.NoActiveClickError {
            // expected.
        }
    }

    /// An isolated on-disk `RosterStore` (unique file + crypto key) so the dual-write test never
    /// touches the real roster or another test's.
    private func makeIsolatedRosterStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ebw-roster-\(UUID().uuidString).json")
        return RosterStore(fileURL: url, sidecars: nil)
    }
}
