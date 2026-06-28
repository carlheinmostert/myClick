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

    /// Records the guardian opt-in + admin approve halves. With ATOMIC enrolment (migration 0036)
    /// the writer NO LONGER calls these in `write` (the single `enrol_person` RPC folds the opt-in +
    /// auto-approve into one transaction) — the tests assert these stay EMPTY. The seam is retained
    /// because the cross-Click opt-in still drives it; passing it lets the existing init shape stand.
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

    /// The STATEFUL `enrol_person` double (migration 0036) — the single transactional self-family
    /// enrol the writer's `write` now makes. It records the call (so a test asserts the name + age
    /// crossed as ciphertext, the embeddings count, isSelf, the held version), and FAITHFULLY APPLIES
    /// the same effect the real RPC has on the DB into the shared `StatefulKeyDistributionApi`:
    ///   * stores every embedding ciphertext (store_embedding);
    ///   * stores the vault wrap + the group wrap (put_content_key_wraps under the named version);
    ///   * mints the APPROVED opt-in by adding the person to `optins[clickID]` (the §7.3 roster scope).
    /// So the full enrol → member-decrypt round-trip is exercised over the same modelled DB, exactly
    /// as before — just through ONE seam instead of five. Echoes the client id back (idempotent) and
    /// is primable to throw (the fail-loud / no-local-write path). All work runs ATOMICALLY in the
    /// test's eyes: on the throw path it applies NOTHING (the early `if let errorToThrow` guard), so a
    /// failed enrol leaves the modelled DB untouched — the server-side all-or-nothing, modelled.
    private final class StatefulEnrolApi: AtomicEnrolApi {
        struct EnrolCall: Equatable {
            let id: UUID
            let displayNameCiphertextBase64: String
            let ageBandCiphertextBase64: String?
            let isSelf: Bool
            let clickID: UUID
            let groupKeyVersionID: UUID
            let embeddingCount: Int
        }
        private let api: StatefulKeyDistributionApi
        private(set) var calls: [EnrolCall] = []
        var errorToThrow: Error?

        init(api: StatefulKeyDistributionApi) { self.api = api }

        @discardableResult
        func enrolPerson(
            id: UUID,
            displayNameCiphertextBase64: String,
            ageBandCiphertextBase64: String?,
            isSelf: Bool,
            clickID: UUID,
            groupKeyVersionID: UUID,
            embeddings: [EnrolEmbedding],
            vaultWrappedContentKeyBase64: String,
            groupWrappedContentKeyBase64: String,
            modelVersion: String
        ) async throws -> UUID {
            // Atomic: a throw applies NOTHING (the all-or-nothing transaction, modelled).
            if let errorToThrow { throw errorToThrow }
            calls.append(EnrolCall(
                id: id, displayNameCiphertextBase64: displayNameCiphertextBase64,
                ageBandCiphertextBase64: ageBandCiphertextBase64, isSelf: isSelf,
                clickID: clickID, groupKeyVersionID: groupKeyVersionID,
                embeddingCount: embeddings.count))
            // Apply the same effect the real RPC has on the DB, so the round-trip works:
            for e in embeddings {
                _ = try await api.storeEmbedding(
                    personID: id, templateIndex: e.templateIndex,
                    ciphertextBase64: e.ciphertextBase64, modelVersion: modelVersion)
            }
            _ = try await api.putContentKeyWraps(personID: id, wraps: [
                .vault(wrappedContentKeyBase64: vaultWrappedContentKeyBase64),
                .group(versionID: groupKeyVersionID, wrappedContentKeyBase64: groupWrappedContentKeyBase64),
            ])
            // The APPROVED opt-in: the person enters this Click's roster scope (§7.3).
            api.optins[clickID, default: []].insert(id)
            return id   // idempotent RPC: the returned id is always the client-supplied id.
        }
    }

    /// In-memory `HomeClickStore` — the per-account home-Click store stand-in.
    private final class MockHomeClick: HomeClickStore, @unchecked Sendable {
        private var map: [UUID: UUID] = [:]
        func homeClickID(forAccount accountID: UUID) -> UUID? { map[accountID] }
        func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) { map[accountID] = clickID }
    }

    /// Records the owned-people enumeration the name backfill reads (`fetch_my_persons`). Primable
    /// with the rows the server would return (each carrying a `nameNeedsBackfill` flag) and primable
    /// to throw (the transport-failure path). Counts the calls so a test can assert how often the
    /// backfill enumerated. Guardianship is modelled by the test only seeding the account's own rows.
    private final class MockMyPersonsApi: MyPersonsReadApi, @unchecked Sendable {
        var rows: [MyPersonRow] = []
        var errorToThrow: Error?
        private(set) var fetchCount = 0
        func fetchMyPersons() async throws -> [MyPersonRow] {
            fetchCount += 1
            if let errorToThrow { throw errorToThrow }
            return rows
        }
    }

    /// Build a `MyPersonRow` the way `fetch_my_persons` would return it for the name backfill — only
    /// the fields the backfill reads (`personID`, `nameNeedsBackfill`) vary; the rest are inert.
    private func myPersonRow(personID: UUID, nameNeedsBackfill: Bool) -> MyPersonRow {
        MyPersonRow(personID: personID,
                    displayNameCiphertextBase64: nameNeedsBackfill ? nil : "Y2lwaGVy",
                    isSelf: false,
                    ageBandCiphertextBase64: nil,
                    ageBandLegacy: nil,
                    nameNeedsBackfill: nameNeedsBackfill,
                    ageBandNeedsBackfill: false)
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
            return QualityCapture(pose: "straight", embedding: try! Embedding(values: values),
                                  score: 0.9, yaw: 0, pitch: 0)
        }
        return EnrolledPerson(name: name, captures: captures)
    }

    // MARK: - (a)(b)(c) the happy-path dual-write end to end

    /// ATOMIC enrolment (migration 0036): (a) `enrol_person` is called ONCE with the client-supplied
    ///     id, and the canonical id the writer returns equals it — no re-mint; (b) the embeddings
    ///     crossed as opaque ciphertext under the model version; (c) the person entered the ACTIVE
    ///     Click's roster via the single transactional call (no separate opt-in/approve — those
    ///     granular seams stay EMPTY). The whole round-trip still decrypts as a member.
    func test_write_mintsPerson_sealsEmbeddings_andOptsIntoActiveClick() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let optInApi = MockOptInApi()
        let enrolApi = StatefulEnrolApi(api: ctx.api)
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)

        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: optInApi, enrolApi: enrolApi, homeClick: stamp)

        let p = person(name: "Charlie", embeddingCount: 6)
        let result = try await writer.write(
            person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        let serverID = result.serverPersonID

        // (a) enrol_person once, called with the CLIENT id, and the returned canonical id equals that
        //     client id (the phone owns the id — no re-mint), newly written.
        XCTAssertEqual(enrolApi.calls.count, 1, "enrol_person is the single backend write")
        XCTAssertEqual(enrolApi.calls.first?.id, p.id, "enrol_person is called with the client-supplied person id")
        XCTAssertEqual(enrolApi.calls.first?.isSelf, false)
        XCTAssertEqual(enrolApi.calls.first?.clickID, clickID, "opted into the home (family) Click")
        XCTAssertEqual(enrolApi.calls.first?.embeddingCount, 6, "every sealed template travels in the one call")
        XCTAssertEqual(serverID, p.id, "the canonical id is the client id — nothing to reconcile")
        XCTAssertTrue(result.newlyWritten, "the first write actually performed the backend write")

        // E2EE-at-rest name (migration 0020): the enrol_person param is CIPHERTEXT, never the
        // plaintext name. It is valid base64 and is NOT the plaintext bytes.
        let nameCT = Data(base64Encoded: try XCTUnwrap(enrolApi.calls.first?.displayNameCiphertextBase64))
        XCTAssertNotNil(nameCT, "the display name crosses as base64 ciphertext")
        XCTAssertNil(nameCT!.range(of: Data("Charlie".utf8)), "the plaintext name never appears in the ciphertext")

        // The roster scope is membership-gated server-side — read it as a member to inspect. The
        // approved opt-in was minted by enrol_person itself (no separate admit step needed).
        ctx.api.currentAccountID = ctx.memberID   // read the roster AS the Click member

        // And the name decrypts back to "Charlie" under the SAME content key that opens the
        // embeddings (one content key, opted into the Click) — recover it as the member.
        let contentKey = try await ctx.core.groupKeyService().recoverContentKey(
            personID: serverID, fromClick: clickID, identity: ctx.memberIdentity)
        let recoveredName = String(data: try BlobCrypto.open(nameCT!, with: contentKey), encoding: .utf8)
        XCTAssertEqual(recoveredName, "Charlie", "the sealed name decrypts back under the person's content key")

        // E2EE-at-rest age band (migration 0025): the enrol_person param is CIPHERTEXT too, never a
        // plaintext enum. It is sent (not nil), is valid base64, does not contain the plaintext label,
        // and decrypts back to "unknown" (the default enrolment age band) under the SAME content key.
        let ageCTBase64 = try XCTUnwrap(enrolApi.calls.first?.ageBandCiphertextBase64, "the age band crosses as base64 ciphertext, not nil")
        let ageCT = try XCTUnwrap(Data(base64Encoded: ageCTBase64), "the age band crosses as valid base64 ciphertext")
        XCTAssertNil(ageCT.range(of: Data("unknown".utf8)), "the plaintext age-band label never appears in the ciphertext")
        let recoveredAge = String(data: try BlobCrypto.open(ageCT, with: contentKey), encoding: .utf8)
        XCTAssertEqual(recoveredAge, "unknown", "the sealed age band decrypts back under the person's content key")

        // (b) one embedding per template, under the right person id + model version, all opaque
        //     ciphertext (no plaintext blob appears in any ciphertext).
        let plaintextBlobs = p.embeddings.map(\.blob)
        let rows = try await ctx.api.fetchRosterCiphertext(clickID: clickID)
        XCTAssertEqual(rows.count, plaintextBlobs.count)
        for row in rows {
            XCTAssertEqual(row.modelVersion, "mfn-v1")
            let ct = Data(base64Encoded: row.embeddingCiphertextBase64)!
            for blob in plaintextBlobs { XCTAssertNil(ct.range(of: blob)) }
        }

        // (c) the granular opt-in / approve seams are NOT used — enrol_person folds them into its one
        //     transaction (the atomicity guarantee). The person is nonetheless in the roster scope.
        XCTAssertTrue(optInApi.optInCalls.isEmpty, "the atomic enrol does not call the granular opt_in_person")
        XCTAssertTrue(optInApi.approvedOptinIDs.isEmpty, "the atomic enrol does not call the granular approve_optin")

        // And the round-trip is real: a Click MEMBER decrypts the roster back to the exact
        // plaintext embedding blobs — one content key, opted into the Click (one embedding, many
        // locks). This is what Slice 3's camera read recovers.
        let roster = try await ctx.core.groupKeyService().decryptRoster(
            clickID: clickID, identity: ctx.memberIdentity).roster
        XCTAssertEqual(roster[serverID]?.sorted(by: { $0.lexicographicallyPrecedes($1) }),
                       plaintextBlobs.sorted(by: { $0.lexicographicallyPrecedes($1) }))
    }

    /// Group-key NOT held: the writer FAILS LOUD with `NoHeldGroupKeyError` BEFORE making any backend
    /// write — `enrol_person` is never called, so NOTHING is written (the atomicity precondition: a
    /// missing key leaves no state). Models the original bug's trigger surfaced as a clean fail.
    func test_write_failsLoud_andSendsNothing_whenNoHeldGroupKey() async throws {
        // A click the account holds NO group key for: build a context whose home click is a DIFFERENT
        // id than the one group-key v1 was distributed for, so heldGroupKeyVersion returns nil.
        let distributedClickID = UUID()
        let ctx = try await makeClickContext(clickID: distributedClickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let unkeyedClickID = UUID()   // no group key was ever distributed for this one
        let enrolApi = StatefulEnrolApi(api: ctx.api)
        let stamp = MockHomeClick()
        stamp.setHomeClickID(unkeyedClickID, forAccount: ctx.accountID)
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: MockOptInApi(), enrolApi: enrolApi, homeClick: stamp)

        do {
            _ = try await writer.write(
                person: person(name: "Quinn", embeddingCount: 2), accountID: ctx.accountID, modelVersion: "mfn-v1")
            XCTFail("expected NoHeldGroupKeyError (fail loud before any write)")
        } catch let error as EnrolmentBackendWriter.NoHeldGroupKeyError {
            XCTAssertEqual(error.clickID, unkeyedClickID)
        }
        XCTAssertTrue(enrolApi.calls.isEmpty, "no enrol_person call when the group key isn't held — nothing is written")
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
            enrolApi: StatefulEnrolApi(api: ctx.api),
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
    /// the plaintext on EVERY exit path, including a thrown error from a step AFTER sealing. Here the
    /// single `enrol_person` RPC throws (the post-seal step in the atomic flow): assert the zeroing
    /// seam STILL fired with all-zero buffers (raw biometrics did not linger despite the failure) AND
    /// the error still propagated (fail-loud — the defer only guarantees the wipe, never swallows).
    func test_write_zeroesTemplatesEvenOnEnrolError() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let enrolApi = StatefulEnrolApi(api: ctx.api)
        enrolApi.errorToThrow = OptInFailed()   // the one enrol_person RPC throws (post-seal step)
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)

        let zeroedBox = ZeroedBox()
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: MockOptInApi(), enrolApi: enrolApi,
            homeClick: stamp, onTemplatesZeroed: { zeroedBox.record($0) })

        do {
            _ = try await writer.write(
                person: person(name: "Judy", embeddingCount: 3), accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected the enrol_person error to propagate (fail loud)")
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

    /// Same guarantee for a DIFFERENT post-seal error type — proving the defer'd wipe is independent
    /// of WHICH error the single transactional write throws. The plaintext must still be zeroed and
    /// the error must still propagate (the atomicity model: a thrown enrol applies nothing server-side,
    /// and the §4.6 wipe still happens client-side).
    func test_write_zeroesTemplatesEvenOnEnrolError_differentErrorType() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let enrolApi = StatefulEnrolApi(api: ctx.api)
        enrolApi.errorToThrow = ApproveFailed()   // a different post-seal error from the one RPC
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)

        let zeroedBox = ZeroedBox()
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: MockOptInApi(), enrolApi: enrolApi,
            homeClick: stamp, onTemplatesZeroed: { zeroedBox.record($0) })

        do {
            _ = try await writer.write(
                person: person(name: "Mallory", embeddingCount: 2), accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected the enrol_person error to propagate (fail loud)")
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
    /// a later call for the SAME person id short-circuits and does NOT re-enrol. A retry never mints
    /// a duplicate: enrol_person is called exactly once and with the SAME client id (the phone owns
    /// the id).
    func test_write_isFireOnce_perEnrolmentSession() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let optInApi = MockOptInApi()
        let enrolApi = StatefulEnrolApi(api: ctx.api)
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: optInApi, enrolApi: enrolApi, homeClick: stamp)

        let p = person(name: "Eve", embeddingCount: 2)
        let first = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1")
        let second = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1")

        XCTAssertEqual(first.serverPersonID, second.serverPersonID, "repeat saves return the same canonical id")
        XCTAssertEqual(first.serverPersonID, p.id, "the canonical id is the client id (phone owns the id)")
        XCTAssertTrue(first.newlyWritten, "the first save performed the write")
        XCTAssertFalse(second.newlyWritten, "the second save short-circuited without re-writing")
        XCTAssertEqual(enrolApi.calls.count, 1, "enrol_person runs exactly once per session")
        XCTAssertEqual(enrolApi.calls.map(\.id), [p.id],
                       "the single enrol_person uses the client id — a retry would never mint a different person")
        XCTAssertTrue(optInApi.optInCalls.isEmpty, "the atomic enrol never calls the granular opt_in_person")
        XCTAssertTrue(optInApi.approvedOptinIDs.isEmpty, "the atomic enrol never calls the granular approve_optin")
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
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)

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
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)

        let p = person(name: "Dana", embeddingCount: 6)
        _ = try await writer.write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[clickID] = [p.id]
        personApi.updateErrorToThrow = OptInFailed()   // the update_person RPC throws

        // No throw, no crash — the call just returns; the error was caught and logged, not surfaced.
        await writer.syncDisplayName(personID: p.id, displayName: "Dana", accountID: ctx.accountID)
    }

    // MARK: - backfillLegacyPersonNames — self-healing legacy person-name backfill (migration 0020)

    /// A person the server reports as `nameNeedsBackfill` (NULL ciphertext) and that has a LOCAL
    /// plaintext name gets re-sealed under their content key and stored via `update_person` as
    /// CIPHERTEXT — the legacy person finally has an encrypted name, so "Recognised people" can show
    /// it. The plaintext name never appears in the ciphertext, and it decrypts back under the same
    /// content key (one embedding, many locks).
    func test_backfill_sealsAndStores_aLegacyPersonNeedingBackfill() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let personApi = MockPersonApi()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)
        let myPersons = MockMyPersonsApi()
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp, myPersonsApi: myPersons)

        // WRITE the person first so its content key exists in the Click roster for the heal to recover.
        let p = person(name: "Lauren", embeddingCount: 4)
        _ = try await writer.write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[clickID] = [p.id]   // admit to the roster so recoverContentKey finds the person

        // The server reports this owned person still has an unencrypted name; the device holds the
        // local plaintext name "Lauren".
        myPersons.rows = [myPersonRow(personID: p.id, nameNeedsBackfill: true)]

        await writer.backfillLegacyPersonNames(
            accountID: ctx.accountID, localName: { $0 == p.id ? "Lauren" : nil })

        // It enumerated the owned persons exactly once and stored the re-sealed name.
        XCTAssertEqual(myPersons.fetchCount, 1)
        let update = try XCTUnwrap(personApi.updateCalls.first, "the legacy person's name was re-sealed + stored")
        XCTAssertEqual(update.personID, p.id)
        let ct = try XCTUnwrap(Data(base64Encoded: update.displayNameCiphertextBase64))
        XCTAssertNil(ct.range(of: Data("Lauren".utf8)), "the plaintext name never appears in the ciphertext")

        // It decrypts back to the local name under the person's content key (read AS the Click member,
        // since self's private identity key isn't exposed to the test).
        ctx.api.currentAccountID = ctx.memberID
        let contentKey = try await ctx.core.groupKeyService().recoverContentKey(
            personID: p.id, fromClick: clickID, identity: ctx.memberIdentity)
        let recovered = String(data: try BlobCrypto.open(ct, with: contentKey), encoding: .utf8)
        XCTAssertEqual(recovered, "Lauren", "the backfilled name decrypts back under the person's content key")
    }

    /// A person whose server name is ALREADY encrypted (`nameNeedsBackfill == false`) is SKIPPED —
    /// the pass is idempotent and never re-seals a name that's already sealed. No `update_person`.
    func test_backfill_skips_anAlreadyEncryptedPerson() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let personApi = MockPersonApi()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)
        let myPersons = MockMyPersonsApi()
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp, myPersonsApi: myPersons)

        let p = person(name: "Mara", embeddingCount: 3)
        _ = try await writer.write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[clickID] = [p.id]

        // The server says this person's name is already sealed — nothing to heal — even though a local
        // name exists. The backfill must NOT touch it.
        myPersons.rows = [myPersonRow(personID: p.id, nameNeedsBackfill: false)]

        await writer.backfillLegacyPersonNames(
            accountID: ctx.accountID, localName: { _ in "Mara" })

        XCTAssertEqual(myPersons.fetchCount, 1)
        XCTAssertTrue(personApi.updateCalls.isEmpty, "an already-encrypted person is never re-sealed (idempotent)")
    }

    /// A person whose CONTENT KEY this account does NOT hold (not in any roster version the account
    /// holds) is SKIPPED, not falsely "healed": the content-key recovery throws inside the reused
    /// `syncDisplayName` seam, which fails soft (caught + logged) and sends NOTHING — crucially never a
    /// plaintext name. The backfill never crashes on it. (Models Carl's view of Lauren's person, whose
    /// content key only Lauren's device holds.)
    func test_backfill_skips_personWhoseContentKeyIsNotHeld() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let personApi = MockPersonApi()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)
        let myPersons = MockMyPersonsApi()
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp, myPersonsApi: myPersons)

        // A person id that was NEVER written to this account's Click roster — so there is no content-key
        // wrap for the account to recover. The server reports it needs backfill and a local name exists.
        let strangerPersonID = UUID()
        myPersons.rows = [myPersonRow(personID: strangerPersonID, nameNeedsBackfill: true)]

        await writer.backfillLegacyPersonNames(
            accountID: ctx.accountID, localName: { _ in "Lauren" })

        XCTAssertEqual(myPersons.fetchCount, 1)
        XCTAssertTrue(personApi.updateCalls.isEmpty,
                      "a person whose content key isn't held is skipped — never sealed, NEVER a plaintext send")
    }

    /// A person with no LOCAL plaintext name on THIS device (e.g. enrolled on another device) is
    /// skipped — there is nothing on this device to re-seal, and we never invent a name. The other
    /// person, which DOES have a local name, still heals.
    func test_backfill_skips_personWithNoLocalName_butHealsTheOther() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        let personApi = MockPersonApi()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)
        let myPersons = MockMyPersonsApi()
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp, myPersonsApi: myPersons)

        let named = person(name: "Noah", embeddingCount: 2)
        _ = try await writer.write(person: named, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[clickID] = [named.id]
        let noLocalNamePersonID = UUID()

        myPersons.rows = [
            myPersonRow(personID: noLocalNamePersonID, nameNeedsBackfill: true),  // no local name → skip
            myPersonRow(personID: named.id, nameNeedsBackfill: true),             // has local name → heal
        ]

        await writer.backfillLegacyPersonNames(
            accountID: ctx.accountID, localName: { $0 == named.id ? "Noah" : nil })

        XCTAssertEqual(personApi.updateCalls.map(\.personID), [named.id],
                       "only the person with a local name heals; the nameless one is skipped, not invented")
    }

    /// One person's failure does NOT stop the others: a `update_person` RPC failure on the first
    /// person (fail-soft, caught inside the reused `syncDisplayName`) still lets the second person's
    /// heal go through. The pass never throws.
    func test_backfill_perPersonFailure_doesNotStopTheOthers() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        // A person api that throws ONLY for the first person's update, then succeeds — so we can prove
        // the loop continued past the failure.
        final class FlakyPersonApi: PersonProvisioningApi, @unchecked Sendable {
            let failForPersonID: UUID
            private(set) var succeededUpdates: [UUID] = []
            init(failForPersonID: UUID) { self.failForPersonID = failForPersonID }
            @discardableResult
            func createPerson(id: UUID, displayNameCiphertextBase64: String, isSelf: Bool, ageBandCiphertextBase64: String?) async throws -> UUID { id }
            func updateDisplayName(personID: UUID, displayNameCiphertextBase64: String) async throws {
                if personID == failForPersonID { throw OptInFailed() }   // first person's store throws
                succeededUpdates.append(personID)
            }
            func reenroll(personID: UUID) async throws {}
        }

        // Write TWO persons so both content keys are recoverable from the roster.
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: ctx.accountID)
        let setupWriter = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)
        let first = person(name: "Olga", embeddingCount: 2)
        let second = person(name: "Pim", embeddingCount: 2)
        _ = try await setupWriter.write(person: first, accountID: ctx.accountID, modelVersion: "mfn-v1")
        _ = try await setupWriter.write(person: second, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[clickID] = [first.id, second.id]

        let flaky = FlakyPersonApi(failForPersonID: first.id)
        let myPersons = MockMyPersonsApi()
        myPersons.rows = [
            myPersonRow(personID: first.id, nameNeedsBackfill: true),   // store throws — fail-soft
            myPersonRow(personID: second.id, nameNeedsBackfill: true),  // must still heal
        ]
        let writer = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: flaky, optInApi: MockOptInApi(),
            homeClick: stamp, myPersonsApi: myPersons)

        // No throw despite the first person's failure.
        await writer.backfillLegacyPersonNames(
            accountID: ctx.accountID,
            localName: { id in id == first.id ? "Olga" : (id == second.id ? "Pim" : nil) })

        XCTAssertEqual(flaky.succeededUpdates, [second.id],
                       "the second person heals even though the first one's store failed (per-person fail-soft)")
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
            crypto: ctx.core, personApi: personApi, optInApi: optInApi,
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)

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
                return QualityCapture(pose: "straight", embedding: try! Embedding(values: values),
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
            clickID: clickID, identity: ctx.memberIdentity).roster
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
            crypto: ctx.core, personApi: personApi, optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)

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

    // MARK: - (d) the local roster write (now caller-driven, local-write-last) agrees on one id

    /// (d) LOCAL-WRITE-LAST: the writer itself does NO local roster write (atomic enrolment moved it
    ///     to the caller, run only on server success). When the caller DOES write locally — after the
    ///     backend write returns — the local record and the canonical id the writer returns are the
    ///     SAME value (the phone owns the id, migration 0013): nothing to reconcile.
    func test_localWriteLast_localRecordAndServerIDAgree_noReconcile() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)

        let store = makeIsolatedRosterStore()
        let p = person(name: "Frank", embeddingCount: 2)

        // The backend write runs FIRST and returns the client id; no reconcile step.
        let serverID = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1").serverPersonID
        XCTAssertEqual(serverID, p.id, "the backend write returns the client id")

        // The caller writes the local roster ONLY after the server succeeded (local-write-last),
        // under the SAME client-owned id — local + backend already agree.
        try store.upsert(p)
        XCTAssertEqual(serverID, p.id, "the backend write returns the client id — local + backend already agree")

        let localPeople = store.all()
        XCTAssertEqual(localPeople.count, 1, "still exactly one local record (no duplicate)")
        XCTAssertEqual(localPeople.first?.id, p.id, "local record keeps the client id — nothing re-keyed")
        XCTAssertEqual(localPeople.first?.name, "Frank")
        XCTAssertEqual(localPeople.first?.captures.count, 2, "captures preserved")
    }

    // MARK: - (f) fail-loud — backend errors propagate, never swallowed

    /// (f1) an `enrol_person` error PROPAGATES (fail-loud) — not swallowed. With atomic enrolment the
    ///      single RPC either commits the whole person or NOTHING; a thrown error means nothing was
    ///      written, and the granular opt-in seam is never touched (the atomicity guarantee).
    func test_write_propagatesEnrolError() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let optInApi = MockOptInApi()
        let enrolApi = StatefulEnrolApi(api: ctx.api)
        enrolApi.errorToThrow = CreatePersonFailed()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: optInApi, enrolApi: enrolApi, homeClick: stamp)

        do {
            _ = try await writer.write(
                person: person(name: "Grace", embeddingCount: 2), accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected the enrol_person error to propagate (fail loud)")
        } catch is CreatePersonFailed {
            // expected — the error reached the caller.
        }
        XCTAssertTrue(enrolApi.calls.isEmpty, "the atomic enrol applied NOTHING (the throw left no committed call)")
        XCTAssertTrue(optInApi.optInCalls.isEmpty, "no granular opt-in — the atomic enrol folds it in")
    }

    /// (f2) an `enrol_person` error PROPAGATES (fail-loud) and the session is left UNMAPPED, so the
    ///      next auto-save retries cleanly (no half-committed state silently swallowed). On recovery
    ///      the retry runs the single enrol exactly once — idempotent and resumable.
    func test_write_propagatesEnrolError_andLeavesSessionUnmapped() async throws {
        let clickID = UUID()
        let ctx = try await makeClickContext(clickID: clickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let core = ctx.core; let accountID = ctx.accountID

        let optInApi = MockOptInApi()
        let enrolApi = StatefulEnrolApi(api: ctx.api)
        enrolApi.errorToThrow = OptInFailed()
        let stamp = MockHomeClick()
        stamp.setHomeClickID(clickID, forAccount: accountID)
        let writer = EnrolmentBackendWriter(
            crypto: core, personApi: MockPersonApi(), optInApi: optInApi, enrolApi: enrolApi, homeClick: stamp)

        let p = person(name: "Heidi", embeddingCount: 2)
        do {
            _ = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1")
            XCTFail("expected the enrol_person error to propagate (fail loud)")
        } catch is OptInFailed {
            // expected.
        }

        // The session was NOT mapped (the write failed), so a retry re-runs — the writer is not
        // stuck in a "already done" state after a fail-loud error.
        enrolApi.errorToThrow = nil
        _ = try await writer.write(person: p, accountID: accountID, modelVersion: "mfn-v1")
        XCTAssertEqual(enrolApi.calls.count, 1, "the recovered retry enrols exactly once (idempotent resume)")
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

    // MARK: - #496: re-enrolment REUSES the content key (never re-mints, never orphans peers)

    /// A `PersonProvisioningApi` whose `reenroll` clears the stateful double's embedding rows — so the
    /// re-enrolment RESYNC shape (#496 reuse branch) can be observed: the slots are cleared and refilled
    /// under the SAME content key. Mirrors `ResyncPersonApi`; the name seam is unused here.
    private final class ReuseReenrollApi: PersonProvisioningApi {
        private let api: StatefulKeyDistributionApi
        private(set) var reenrollCalls: [UUID] = []
        init(api: StatefulKeyDistributionApi) { self.api = api }
        @discardableResult
        func createPerson(id: UUID, displayNameCiphertextBase64: String, isSelf: Bool, ageBandCiphertextBase64: String?) async throws -> UUID { id }
        func updateDisplayName(personID: UUID, displayNameCiphertextBase64: String) async throws {}
        func reenroll(personID: UUID) async throws {
            reenrollCalls.append(personID)
            api.clearEmbeddings(personID: personID)
        }
    }

    /// A `CryptoCore` subclass-style spy is not possible (CryptoCore is final), so instead this records
    /// whether a FRESH content key was minted by observing the vault wrap CHANGING. A re-enrolment that
    /// REUSES the key leaves the vault wrap byte-identical; a (buggy) re-mint would replace it. The test
    /// snapshots the vault wrap before/after to assert no re-mint.

    /// Distribute group-key v1 for an ADDITIONAL (peer/school) Click to SELF + a separate member, so the
    /// writer's account holds the peer Click's key and a peer member can later decrypt its roster. Returns
    /// the peer member's identity AND account id (the test sets `currentAccountID` to it before reading the
    /// peer roster, since the stateful double gates the member fetch on `currentAccountID`).
    private func distributePeerClick(_ peerClickID: UUID, ctx: ClickContext) async throws -> (identity: IdentityKey, accountID: UUID) {
        let peerMemberIdentity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        let peerMemberID = UUID()
        let selfPub = try ctx.core.ownIdentityPublicKey()
        _ = try await ctx.core.groupKeyService().createAndDistribute(
            clickID: peerClickID, groupKey: GroupKey.generate(),
            members: [(ctx.accountID, selfPub), (peerMemberID, peerMemberIdentity.publicKey)])
        return (peerMemberIdentity, peerMemberID)
    }

    /// THE CORE #496 TEST. Enrol P into the home Click H and opt P into a peer Click S. Then re-run
    /// `write()` on a FRESH writer instance (simulating a reinstall — empty in-process guard, SAME vault
    /// key). P must STILL be decryptable in BOTH H and S afterwards, and the peer Click's `.group` wrap
    /// must be UNTOUCHED (the content key never changed). This is the regression the old "re-mint + only
    /// re-propagate to family" behaviour failed (R-RE1).
    func test_reEnrolmentReusesContentKey_allOptedInClicksStayDecryptable() async throws {
        let homeClickID = UUID()
        let ctx = try await makeClickContext(clickID: homeClickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }

        // A peer/school Click the account also holds the key for, with its own member who can decrypt it.
        let peerClickID = UUID()
        let (peerMemberIdentity, peerMemberID) = try await distributePeerClick(peerClickID, ctx: ctx)

        let stamp = MockHomeClick()
        stamp.setHomeClickID(homeClickID, forAccount: ctx.accountID)

        // First enrolment (the mint): P enrolled into the home Click.
        let p = person(name: "Priya", embeddingCount: 4)
        let firstWriter = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)
        _ = try await firstWriter.write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")

        // Opt P into the PEER Click S (the cross-Click opt-in): recover the content key from the home
        // Click's vault wrap and add S's `.group` wrap of the SAME key.
        let vaultWrapBase64 = try XCTUnwrap(ctx.api.vaultWrapBase64(personID: p.id))
        let vaultWrap = try XCTUnwrap(Data(base64Encoded: vaultWrapBase64))
        let peerVersionOptional = try await ctx.core.heldGroupKeyVersion(forClick: peerClickID)
        let peerVersion = try XCTUnwrap(peerVersionOptional)
        try await ctx.core.optInOwnedPerson(
            personID: p.id, vaultWrappedContentKey: vaultWrap, groupKeyVersion: peerVersion)
        ctx.api.optins[peerClickID] = [p.id]   // admit P to S's roster scope

        // Snapshot the peer Click's `.group` content-key wrap + the vault wrap BEFORE the re-enrolment.
        let peerWrapBefore = ctx.api.groupContentWrapBase64(personID: p.id, versionID: peerVersion.versionID)
        let vaultWrapBefore = ctx.api.vaultWrapBase64(personID: p.id)
        XCTAssertNotNil(peerWrapBefore, "P is opted into the peer Click before the re-enrolment")

        // ---- REINSTALL: a FRESH writer instance (empty in-process guard), SAME crypto core/vault key. ----
        let reenrollApi = ReuseReenrollApi(api: ctx.api)
        let freshWriter = EnrolmentBackendWriter(
            crypto: ctx.core, personApi: reenrollApi, optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)
        let result = try await freshWriter.write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v2")
        XCTAssertTrue(result.newlyWritten, "the reinstall re-write does perform a write (the resync)")
        XCTAssertEqual(reenrollApi.reenrollCalls, [p.id], "the reuse branch took the RESYNC shape (reenroll_person)")

        // The vault wrap is UNCHANGED — the content key was reused, not re-minted (R-RE1).
        XCTAssertEqual(ctx.api.vaultWrapBase64(personID: p.id), vaultWrapBefore,
                       "re-enrolment must NOT re-mint the content key (vault wrap unchanged)")
        // The peer Click's `.group` wrap is UNTOUCHED — the resync touches ONLY embeddings (R-RE1).
        XCTAssertEqual(ctx.api.groupContentWrapBase64(personID: p.id, versionID: peerVersion.versionID),
                       peerWrapBefore, "the peer Click's wrap is left valid by construction (key never changed)")

        // P is STILL decryptable in the HOME Click (read as the home member).
        ctx.api.currentAccountID = ctx.memberID
        let homeRoster = try await ctx.core.groupKeyService().decryptRoster(
            clickID: homeClickID, identity: ctx.memberIdentity).roster
        XCTAssertNotNil(homeRoster[p.id], "P is still recognised in the home Click after re-enrolment")

        // AND P is STILL decryptable in the PEER Click — the regression #496 fixes (read as the peer member).
        ctx.api.currentAccountID = peerMemberID
        let peerRoster = try await ctx.core.groupKeyService().decryptRoster(
            clickID: peerClickID, identity: peerMemberIdentity).roster
        XCTAssertNotNil(peerRoster[p.id],
                        "P is STILL recognised in the PEER Click after re-enrolment — the #496 fix (peer not orphaned)")
    }

    /// A spy `CryptoCore` is impossible (final), so this proves "no re-mint" structurally: re-enrolment
    /// leaves the vault wrap byte-identical AND does NOT add a new vault wrap / opt-in. The StatefulEnrolApi
    /// (the only seam that writes wraps) must NOT be called on the reuse branch — only the resync (reenroll
    /// + store_embedding) runs. Asserting `enrolApi.calls.isEmpty` after a re-write proves nothing minted.
    func test_reEnrolmentDoesNotMint() async throws {
        let homeClickID = UUID()
        let ctx = try await makeClickContext(clickID: homeClickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let stamp = MockHomeClick()
        stamp.setHomeClickID(homeClickID, forAccount: ctx.accountID)

        let p = person(name: "Quincy", embeddingCount: 3)
        // Mint via the first writer.
        _ = try await EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)
            .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")

        // Re-write on a fresh writer: the enrol_person (mint) seam must NOT fire.
        let reenrollApi = ReuseReenrollApi(api: ctx.api)
        let enrolSpy = StatefulEnrolApi(api: ctx.api)
        _ = try await EnrolmentBackendWriter(
            crypto: ctx.core, personApi: reenrollApi, optInApi: MockOptInApi(),
            enrolApi: enrolSpy, homeClick: stamp)
            .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v2")

        XCTAssertTrue(enrolSpy.calls.isEmpty, "re-enrolment must NOT call enrol_person (no mint) — it resyncs")
        XCTAssertEqual(reenrollApi.reenrollCalls, [p.id], "re-enrolment took the resync (reenroll_person) shape")
    }

    /// A never-before-seen person (no vault wrap, no server embeddings) STILL MINTS — the happy first-
    /// enrolment path is intact and unchanged.
    func test_firstEnrolmentStillMints() async throws {
        let homeClickID = UUID()
        let ctx = try await makeClickContext(clickID: homeClickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let stamp = MockHomeClick()
        stamp.setHomeClickID(homeClickID, forAccount: ctx.accountID)

        let enrolApi = StatefulEnrolApi(api: ctx.api)
        let reenrollApi = ReuseReenrollApi(api: ctx.api)
        let p = person(name: "Rosa", embeddingCount: 3)
        let result = try await EnrolmentBackendWriter(
            crypto: ctx.core, personApi: reenrollApi, optInApi: MockOptInApi(),
            enrolApi: enrolApi, homeClick: stamp)
            .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")

        XCTAssertEqual(enrolApi.calls.count, 1, "a never-seen person mints via enrol_person")
        XCTAssertEqual(enrolApi.calls.first?.id, p.id)
        XCTAssertTrue(reenrollApi.reenrollCalls.isEmpty, "the first enrolment does NOT take the resync shape")
        XCTAssertTrue(result.newlyWritten)
        // And it's decryptable as a member — a real round-trip.
        ctx.api.currentAccountID = ctx.memberID
        let roster = try await ctx.core.groupKeyService().decryptRoster(
            clickID: homeClickID, identity: ctx.memberIdentity).roster
        XCTAssertNotNil(roster[p.id])
    }

    /// A vault wrap that is PRESENT but will NOT open (wrong/tampered/cross-account) ABORTS fail-loud
    /// (R-RE3) — the strict recovery throws and NOTHING is written (no mint, no resync). Modelled by
    /// seeding a garbage vault wrap for a person who has server embeddings.
    func test_vaultWrapUnreadableAborts() async throws {
        let homeClickID = UUID()
        let ctx = try await makeClickContext(clickID: homeClickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let stamp = MockHomeClick()
        stamp.setHomeClickID(homeClickID, forAccount: ctx.accountID)

        // Enrol P legitimately first (so it has embeddings + a real vault wrap), then CORRUPT the vault wrap.
        let p = person(name: "Sven", embeddingCount: 2)
        _ = try await EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)
            .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.seedCorruptVaultWrap(personID: p.id, garbageBase64: Data("not a real wrap".utf8).base64EncodedString())

        let enrolApi = StatefulEnrolApi(api: ctx.api)
        let reenrollApi = ReuseReenrollApi(api: ctx.api)
        do {
            _ = try await EnrolmentBackendWriter(
                crypto: ctx.core, personApi: reenrollApi, optInApi: MockOptInApi(),
                enrolApi: enrolApi, homeClick: stamp)
                .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v2")
            XCTFail("expected a fail-loud abort when the vault wrap won't open (R-RE3)")
        } catch is CryptoCore.ContentKeyUnrecoverableError {
            // expected — the strict recovery threw.
        }
        XCTAssertTrue(enrolApi.calls.isEmpty, "nothing minted on the unreadable-vault-wrap abort")
        XCTAssertTrue(reenrollApi.reenrollCalls.isEmpty, "nothing resynced on the unreadable-vault-wrap abort")
    }

    /// A TRANSPORT error reading the vault wrap ABORTS fail-loud (R-RE3) — the strict recovery propagates
    /// the read error (NOT `try?`), so the write throws and nothing is written.
    func test_vaultWrapTransportErrorAborts() async throws {
        let homeClickID = UUID()
        let ctx = try await makeClickContext(clickID: homeClickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let stamp = MockHomeClick()
        stamp.setHomeClickID(homeClickID, forAccount: ctx.accountID)

        let p = person(name: "Tara", embeddingCount: 2)
        _ = try await EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)
            .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")

        // Prime the vault-wrap read to throw a transport error on the NEXT read.
        ctx.api.vaultWrapReadError = StatefulKeyDistributionApi.RpcError.invalid("transport down")

        let enrolApi = StatefulEnrolApi(api: ctx.api)
        let reenrollApi = ReuseReenrollApi(api: ctx.api)
        do {
            _ = try await EnrolmentBackendWriter(
                crypto: ctx.core, personApi: reenrollApi, optInApi: MockOptInApi(),
                enrolApi: enrolApi, homeClick: stamp)
                .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v2")
            XCTFail("expected the vault-wrap transport error to propagate (R-RE3 fail-loud)")
        } catch {
            // expected — the transport error propagated (any error type; it is NOT swallowed).
        }
        XCTAssertTrue(enrolApi.calls.isEmpty, "nothing minted on the vault-wrap transport abort")
        XCTAssertTrue(reenrollApi.reenrollCalls.isEmpty, "nothing resynced on the vault-wrap transport abort")
    }

    /// The strict recovery on the write path NEVER consults the group-key path (R-RE3): even when a stale
    /// home-Click group wrap COULD recover a (different) content key, a missing vault wrap is treated as
    /// "absent" (→ mint-vs-abort), NOT silently rescued by the group path. Here the vault wrap is cleared
    /// but the home-Click group wrap (+ embeddings) remain → the write must ABORT (legacy-hole), proving
    /// the group path was not used to rescue recovery.
    func test_noGroupFallbackOnWritePath() async throws {
        let homeClickID = UUID()
        let ctx = try await makeClickContext(clickID: homeClickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let stamp = MockHomeClick()
        stamp.setHomeClickID(homeClickID, forAccount: ctx.accountID)

        let p = person(name: "Uma", embeddingCount: 2)
        _ = try await EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)
            .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[homeClickID] = [p.id]   // P is in the home roster (group wrap recoverable)

        // Drop ONLY the vault wrap. The home-Click group wrap + embeddings remain, so a (forbidden) group
        // fallback WOULD recover a key — but the strict write path must NOT use it.
        ctx.api.clearVaultWrap(personID: p.id)

        let enrolApi = StatefulEnrolApi(api: ctx.api)
        do {
            _ = try await EnrolmentBackendWriter(
                crypto: ctx.core, personApi: ReuseReenrollApi(api: ctx.api), optInApi: MockOptInApi(),
                enrolApi: enrolApi, homeClick: stamp)
                .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v2")
            XCTFail("expected an abort — the strict write path must not group-fallback to rescue recovery (R-RE3)")
        } catch is EnrolmentBackendWriter.ContentKeyUnrecoverableError {
            // expected — absent vault wrap + existing embeddings = the legacy-hole abort (NOT a group rescue).
        }
        XCTAssertTrue(enrolApi.calls.isEmpty, "no mint when the group path is (correctly) not consulted")
    }

    /// THE LEGACY-MINT-HOLE correction: a person with NO recoverable vault wrap but WITH server embeddings
    /// must ABORT, never mint over the existing embeddings (minting a fresh key would re-orphan every peer
    /// Click — the exact #496 defect).
    func test_legacyNoVaultWrapButHasEmbeddingsAborts() async throws {
        let homeClickID = UUID()
        let ctx = try await makeClickContext(clickID: homeClickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let stamp = MockHomeClick()
        stamp.setHomeClickID(homeClickID, forAccount: ctx.accountID)

        let p = person(name: "Vik", embeddingCount: 2)
        _ = try await EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)
            .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[homeClickID] = [p.id]
        ctx.api.clearVaultWrap(personID: p.id)   // legacy/defect: embeddings present, vault wrap gone

        let enrolApi = StatefulEnrolApi(api: ctx.api)
        do {
            _ = try await EnrolmentBackendWriter(
                crypto: ctx.core, personApi: ReuseReenrollApi(api: ctx.api), optInApi: MockOptInApi(),
                enrolApi: enrolApi, homeClick: stamp)
                .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v2")
            XCTFail("expected the legacy-mint-hole abort (absent vault wrap + existing embeddings)")
        } catch is EnrolmentBackendWriter.ContentKeyUnrecoverableError {
            // expected — never mint over existing embeddings.
        }
        XCTAssertTrue(enrolApi.calls.isEmpty, "the legacy-hole case must NOT mint over existing embeddings")
    }

    /// The write-time self-check (#496 part D): a recovered content key that opens NONE of the person's
    /// current embeddings (recovery contamination, #337/#472) ABORTS with `ContentKeyDoesNotOpenError`
    /// BEFORE any write. Modelled by seeding a vault wrap of a DIFFERENT (mismatched) content key over a
    /// person whose embeddings are sealed under the original key.
    func test_selfCheckRejectsWrongKey() async throws {
        let homeClickID = UUID()
        let ctx = try await makeClickContext(clickID: homeClickID)
        defer { ctx.idStore.deleteForTesting(); ctx.vaultStore.deleteForTesting() }
        let stamp = MockHomeClick()
        stamp.setHomeClickID(homeClickID, forAccount: ctx.accountID)

        let p = person(name: "Wren", embeddingCount: 2)
        _ = try await EnrolmentBackendWriter(
            crypto: ctx.core, personApi: MockPersonApi(), optInApi: MockOptInApi(),
            enrolApi: StatefulEnrolApi(api: ctx.api), homeClick: stamp)
            .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v1")
        ctx.api.optins[homeClickID] = [p.id]

        // Replace the vault wrap with a wrap of a DIFFERENT content key (recovers a key that opens — but
        // opens nothing, because the embeddings are sealed under the ORIGINAL key). This is the
        // #337/#472 contamination shape: a recoverable-but-wrong key.
        let wrongKey = SymmetricKey(size: .bits256)
        let wrongVaultWrap = try ctx.core.vaultCrypto().wrapContentKeyUnderVault(wrongKey)
        ctx.api.seedVaultWrap(personID: p.id, base64: wrongVaultWrap.base64EncodedString())

        let enrolApi = StatefulEnrolApi(api: ctx.api)
        let reenrollApi = ReuseReenrollApi(api: ctx.api)
        do {
            _ = try await EnrolmentBackendWriter(
                crypto: ctx.core, personApi: reenrollApi, optInApi: MockOptInApi(),
                enrolApi: enrolApi, homeClick: stamp)
                .write(person: p, accountID: ctx.accountID, modelVersion: "mfn-v2")
            XCTFail("expected ContentKeyDoesNotOpenError from the write-time self-check (#496 part D)")
        } catch let error as EnrolmentBackendWriter.ContentKeyDoesNotOpenError {
            XCTAssertEqual(error.personID, p.id)
        }
        XCTAssertTrue(enrolApi.calls.isEmpty, "the self-check fails BEFORE any write")
        XCTAssertTrue(reenrollApi.reenrollCalls.isEmpty, "the self-check aborts BEFORE the resync clear")
    }
}
