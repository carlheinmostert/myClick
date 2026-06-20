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
        /// The display name now crosses as BASE64 CIPHERTEXT (E2EE at rest, migration 0020), never
        /// plaintext — the test asserts the param is not the plaintext name and decrypts back to it.
        struct CreateCall: Equatable { let id: UUID; let displayNameCiphertextBase64: String; let isSelf: Bool; let ageBandCiphertextBase64: String? }
        struct UpdateCall: Equatable { let personID: UUID; let displayNameCiphertextBase64: String }
        private(set) var calls: [CreateCall] = []
        /// Records every name sync (the `update_person` seam), so a test can assert a rename reaches
        /// the backend as CIPHERTEXT. Primable to throw (fail-soft path).
        private(set) var updateCalls: [UpdateCall] = []
        /// Records every re-enrolment clear (the `reenroll_person` seam), so a test can assert a
        /// biometric change clears the stale slots before the fresh set is re-stored. Primable to throw.
        private(set) var reenrollCalls: [UUID] = []
        var errorToThrow: Error?
        var updateErrorToThrow: Error?
        var reenrollErrorToThrow: Error?

        @discardableResult
        func createPerson(id: UUID, displayNameCiphertextBase64: String, isSelf: Bool, ageBandCiphertextBase64: String?) async throws -> UUID {
            if let errorToThrow { throw errorToThrow }
            calls.append(CreateCall(id: id, displayNameCiphertextBase64: displayNameCiphertextBase64, isSelf: isSelf, ageBandCiphertextBase64: ageBandCiphertextBase64))
            return id   // idempotent RPC: the returned id is always the client-supplied id.
        }

        func updateDisplayName(personID: UUID, displayNameCiphertextBase64: String) async throws {
            if let updateErrorToThrow { throw updateErrorToThrow }
            updateCalls.append(UpdateCall(personID: personID, displayNameCiphertextBase64: displayNameCiphertextBase64))
        }

        func reenroll(personID: UUID) async throws {
            if let reenrollErrorToThrow { throw reenrollErrorToThrow }
            reenrollCalls.append(personID)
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

    /// In-memory `HomeClickStore` — the per-account home-Click store stand-in.
    private final class MockHomeClick: HomeClickStore, @unchecked Sendable {
        private var map: [UUID: UUID] = [:]
        func homeClickID(forAccount accountID: UUID) -> UUID? { map[accountID] }
        func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) { map[accountID] = clickID }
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
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)

        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: optInApi, homeClick: stamp)

        let p = person(name: "Charlie", embeddingCount: 6)
        let result = try await writer.write(
            person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        let serverID = result.serverPersonID

        // (a) create_person once, called with the CLIENT id, and the returned canonical id equals
        //     that client id (the phone owns the id — no re-mint), newly written.
        XCTAssertEqual(personApi.calls.count, 1)
        XCTAssertEqual(personApi.calls.first?.id, p.id, "create_person is called with the client-supplied person id")
        XCTAssertEqual(personApi.calls.first?.isSelf, false)
        XCTAssertEqual(serverID, p.id, "the canonical id is the client id — nothing to reconcile")
        XCTAssertTrue(result.newlyWritten, "the first write actually performed the backend write")

        // E2EE-at-rest name (migration 0020): the create_person param is CIPHERTEXT, never the
        // plaintext name. It is valid base64 and is NOT the plaintext bytes.
        let nameCT = Data(base64Encoded: try XCTUnwrap(personApi.calls.first?.displayNameCiphertextBase64))
        XCTAssertNotNil(nameCT, "the display name crosses as base64 ciphertext")
        XCTAssertNil(nameCT!.range(of: Data("Charlie".utf8)), "the plaintext name never appears in the ciphertext")

        // The roster scope is membership-gated server-side — read it as a member to inspect.
        ctx.api.optins[clickID] = [serverID]   // the approve half admits the person to the roster
        ctx.api.currentAccountID = ctx.memberID   // read the roster AS the Click member

        // And the name decrypts back to "Charlie" under the SAME content key that opens the
        // embeddings (one content key, opted into the Click) — recover it as the member.
        let contentKey = try await ctx.core.groupKeyService().recoverContentKey(
            personID: serverID, fromClick: clickID, identity: ctx.memberIdentity)
        let recoveredName = String(data: try BlobCrypto.open(nameCT!, with: contentKey), encoding: .utf8)
        XCTAssertEqual(recoveredName, "Charlie", "the sealed name decrypts back under the person's content key")

        // E2EE-at-rest age band (migration 0025): the create_person param is CIPHERTEXT too, never a
        // plaintext enum. It is sent (not nil), is valid base64, does not contain the plaintext label,
        // and decrypts back to "unknown" (the default enrolment age band) under the SAME content key.
        let ageCTBase64 = try XCTUnwrap(personApi.calls.first?.ageBandCiphertextBase64, "the age band crosses as base64 ciphertext, not nil")
        let ageCT = try XCTUnwrap(Data(base64Encoded: ageCTBase64), "the age band crosses as valid base64 ciphertext")
        XCTAssertNil(ageCT.range(of: Data("unknown".utf8)), "the plaintext age-band label never appears in the ciphertext")
        let recoveredAge = String(data: try BlobCrypto.open(ageCT, with: contentKey), encoding: .utf8)
        XCTAssertEqual(recoveredAge, "unknown", "the sealed age band decrypts back under the person's content key")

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

        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)

        let zeroedBox = ZeroedBox()
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            homeClick: stamp, onTemplatesZeroed: { zeroedBox.record($0) })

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
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)

        let zeroedBox = ZeroedBox()
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: optInApi,
            homeClick: stamp, onTemplatesZeroed: { zeroedBox.record($0) })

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
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)

        let zeroedBox = ZeroedBox()
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: optInApi,
            homeClick: stamp, onTemplatesZeroed: { zeroedBox.record($0) })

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
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: personApi, optInApi: optInApi, homeClick: stamp)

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

    /// A rename calls `update_person` with the new name as CIPHERTEXT (sealed under the person's
    /// content key, recovered from the active Click — E2EE at rest, migration 0020), trimmed, so the
    /// chosen name reaches the server without ever sending plaintext. This is the seam both rename
    /// call sites (enrolment review + the People-list inline rename) drive.
    func test_syncDisplayName_callsUpdatePerson_withSealedTrimmedName() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let personApi = MockPersonApi()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(), homeClick: stamp)

        // First WRITE a person, so its content key exists in the Click roster for the rename to recover.
        let p = person(name: "Charlie", embeddingCount: 6)
        _ = try await writer.write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[clickID] = [p.id]   // admit to the roster so recoverContentKey finds the person

        // Now rename: syncDisplayName recovers the content key AS SELF (the active-Click owner) and
        // seals the new name under it — the update_person call carries CIPHERTEXT, never plaintext.
        await writer.syncDisplayName(personID: p.id, displayName: "  Charlene  ", accountID: ctx.accountID)

        let update = try XCTUnwrap(personApi.updateCalls.first)
        XCTAssertEqual(update.personID, p.id)
        let ct = try XCTUnwrap(Data(base64Encoded: update.displayNameCiphertextBase64))
        XCTAssertNil(ct.range(of: Data("Charlene".utf8)), "the plaintext name never appears in the ciphertext")
        // It decrypts back to the trimmed name under the person's content key. Read the roster AS the
        // Click MEMBER (self's private identity key isn't exposed to the test), which holds the same
        // content key — one embedding, many locks.
        ctx.api.currentAccountID = ctx.memberID
        let contentKey = try await ctx.core.groupKeyService().recoverContentKey(
            personID: p.id, fromClick: clickID, identity: ctx.memberIdentity)
        let recovered = String(data: try BlobCrypto.open(ct, with: contentKey), encoding: .utf8)
        XCTAssertEqual(recovered, "Charlene", "the rename reaches update_person as the sealed, trimmed name")
    }

    /// An empty (or whitespace-only) trimmed name is SKIPPED — never push a blank over a good server
    /// name. Nothing is sent to the backend (the early return is before any seal/Click lookup).
    func test_syncDisplayName_skipsEmptyName() async throws {
        let personApi = MockPersonApi()
        let writer = EnrolmentBackendWriter(
            crypto: Backend.crypto, personApi: personApi, optInApi: MockOptInApi(), homeClick: MockHomeClick())

        await writer.syncDisplayName(personID: UUID(), displayName: "   ", accountID: UUID())

        XCTAssertTrue(personApi.updateCalls.isEmpty, "a blank name is never synced")
    }

    /// No active Click ⇒ no roster to recover the content key from ⇒ the sync is skipped (the honest
    /// "not opted in yet" state). Nothing is sent — and crucially NO plaintext name is ever sent as a
    /// fallback (fail-closed-on-write, spec §5.6).
    func test_syncDisplayName_skipsWhenNoActiveClick() async throws {
        let personApi = MockPersonApi()
        let writer = EnrolmentBackendWriter(
            crypto: Backend.crypto, personApi: personApi, optInApi: MockOptInApi(), homeClick: MockHomeClick())

        await writer.syncDisplayName(personID: UUID(), displayName: "Dana", accountID: UUID())

        XCTAssertTrue(personApi.updateCalls.isEmpty, "no active Click → no content key to seal under → skip; never a plaintext send")
    }

    /// Fail-SOFT (not fail-loud): a name-sync RPC error must NOT crash or throw — the local name is
    /// already preserved and the next save/rename retries. `syncDisplayName` is non-throwing, so the
    /// error is caught (and logged privately inside); the call simply returns.
    func test_syncDisplayName_failsSoft_onRpcError() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let personApi = MockPersonApi()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(), homeClick: stamp)

        let p = person(name: "Dana", embeddingCount: 6)
        _ = try await writer.write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[clickID] = [p.id]
        personApi.updateErrorToThrow = OptInFailed()   // the update_person RPC throws

        // No throw, no crash — the call just returns; the error was caught and logged, not surfaced.
        await writer.syncDisplayName(personID: p.id, displayName: "Dana", accountID: ctx.accountID)
    }

    // MARK: - resyncBiometrics — a biometric change reaches the backend (the bug fix)

    /// A `PersonProvisioningApi` whose `reenroll` ALSO clears the stateful family-6 double's
    /// embedding rows — modelling the real server, where `reenroll_person` and `store_embedding` hit
    /// the SAME Postgres. Without this, the mock would record the clear but the stateful storage port
    /// would keep the stale slots, so a re-sync to a shorter set could not be observed. `create_person`
    /// echoes the client id (idempotent); the name seam is unused here.
    private final class ResyncPersonApi: PersonProvisioningApi {
        private let api: StatefulKeyDistributionApi
        private(set) var reenrollCalls: [UUID] = []
        init(api: StatefulKeyDistributionApi) { self.api = api }
        @discardableResult
        func createPerson(id: UUID, displayNameCiphertextBase64: String, isSelf: Bool, ageBandCiphertextBase64: String?) async throws -> UUID { id }
        func updateDisplayName(personID: UUID, displayNameCiphertextBase64: String) async throws {}
        func reenroll(personID: UUID) async throws {
            reenrollCalls.append(personID)
            api.clearEmbeddings(personID: personID)   // the server clears the rows the re-store refills
        }
    }

    /// The fix: after the fire-once `write`, a person whose looks CHANGE (here, a different,
    /// SHORTER template set) re-syncs to the backend — `reenroll_person` clears the stale slots and
    /// the re-sealed set is stored under the SAME content key, so a Click MEMBER decrypts the NEW set
    /// (not the original). This proves the gap is closed: the changed looks reach the server roster
    /// the camera matches against, not just the local roster.
    func test_resyncBiometrics_replacesServerTemplates_underSameContentKey() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let personApi = ResyncPersonApi(api: ctx.api)
        let optInApi = MockOptInApi()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: optInApi, homeClick: stamp)

        // First enrolment: a 4-template person, written + opted into the active Click.
        let original = person(name: "Nadia", embeddingCount: 4)
        let serverID = try await writer.write(
            person: original, accountID: ctx.accountID, modelVersion: "mfn-v1").serverPersonID
        ctx.api.optins[clickID] = [serverID]   // the approve half admits the person to the roster

        // Now the looks CHANGE: a different, shorter (2-template) set — e.g. a look removed and one
        // re-captured. Re-sync it.
        let changed = EnrolledPerson(
            id: serverID,
            name: "Nadia",
            captures: (0..<2).map { slot in
                let values = (0..<Embedding.dimension).map { Float(($0 + slot) % 5) + 11 }   // distinct from original
                return QualityCapture(pose: "straight", embedding: Embedding(values: values),
                                      score: 0.9, yaw: 0, pitch: 0)
            })
        await writer.resyncBiometrics(person: changed, accountID: ctx.accountID, modelVersion: "mfn-v2")

        // The re-enrolment clear fired exactly once for this person (the slots were superseded).
        XCTAssertEqual(personApi.reenrollCalls, [serverID], "reenroll_person clears the stale slots before the re-store")

        // The server now holds the NEW set's slot count (the shorter set dropped the orphaned slots).
        XCTAssertEqual(ctx.api.embeddingSlotCount(personID: serverID), 2,
                       "the server embeddings are replaced with the shorter set (no orphaned higher slots)")

        // The round-trip is real: a Click MEMBER decrypts the roster back to the NEW plaintext blobs
        // (under the SAME content key — the existing group wrap still opens them), not the original.
        ctx.api.currentAccountID = ctx.memberID
        let roster = try await ctx.core.groupKeyService().decryptRoster(
            clickID: clickID, identity: ctx.memberIdentity)
        let newBlobs = changed.embeddings.map(\.blob)
        let originalBlobs = original.embeddings.map(\.blob)
        XCTAssertEqual(roster[serverID]?.sorted(by: { $0.lexicographicallyPrecedes($1) }),
                       newBlobs.sorted(by: { $0.lexicographicallyPrecedes($1) }),
                       "the member decrypts the NEW look set under the same content key")
        XCTAssertEqual(roster[serverID]?.count, 2, "exactly the new set — the original templates are gone")
        // Belt-and-braces: none of the original (now-superseded) blobs survive in the roster.
        for original in originalBlobs {
            XCTAssertFalse(roster[serverID]?.contains(original) ?? false,
                           "a superseded original template must not remain in the server roster")
        }
    }

    /// Fail-SOFT (not fail-loud): a re-sync RPC/crypto error must NOT crash or throw — the local set
    /// is already preserved and the next look-change retries. `resyncBiometrics` is non-throwing, so
    /// the error is caught (and logged privately inside); the call simply returns. Here the
    /// `reenroll_person` clear throws.
    func test_resyncBiometrics_failsSoft_onRpcError() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let personApi = MockPersonApi()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(), homeClick: stamp)

        let p = person(name: "Olive", embeddingCount: 3)
        let serverID = try await writer.write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1").serverPersonID
        ctx.api.optins[clickID] = [serverID]

        // Prime the re-enrolment clear to throw — a backend hiccup mid re-sync.
        personApi.reenrollErrorToThrow = OptInFailed()

        // No throw, no crash — the call just returns; the error was caught and logged, not surfaced.
        let changed = EnrolledPerson(id: serverID, name: "Olive", captures: p.captures)
        await writer.resyncBiometrics(person: changed, accountID: ctx.accountID, modelVersion: "mfn-v1")
    }

    /// A no-active-Click account SKIPS the re-sync (there is no Click roster to recover the content
    /// key from) — fail-soft, never a crash. Nothing is cleared on the backend.
    func test_resyncBiometrics_skips_whenNoActiveClick() async throws {
        let personApi = MockPersonApi()
        let writer = EnrolmentBackendWriter(
            crypto: Backend.crypto, personApi: personApi, optInApi: MockOptInApi(), homeClick: MockHomeClick())

        await writer.resyncBiometrics(
            person: person(name: "Pat", embeddingCount: 2), accountID: UUID(), modelVersion: "mfn-v1")

        XCTAssertTrue(personApi.reenrollCalls.isEmpty, "no re-enrolment clear without an active Click")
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
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: personApi, optInApi: MockOptInApi(), homeClick: stamp)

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
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: personApi, optInApi: optInApi, homeClick: stamp)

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
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: personApi, optInApi: optInApi, homeClick: stamp)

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
            crypto: core, personApi: MockPersonApi(), optInApi: MockOptInApi(), homeClick: MockHomeClick())

        do {
            _ = try await writer.write(
                person: person(name: "Ivan", embeddingCount: 1), accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected a no-active-Click error (fail loud)")
        } catch is EnrolmentBackendWriter.NoHomeClickError {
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
