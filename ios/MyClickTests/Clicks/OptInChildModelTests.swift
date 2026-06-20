import XCTest
import CryptoKit
import RecognitionKit
@testable import MyClick

/// An ordered call log shared by the crypto + opt-in fakes, so the tests can assert the
/// recover → wrap → opt_in order — the wrap lands BEFORE the opt-in so no approvable opt-in can exist
/// without its decryptable group wrap (the client-side invariant) — and that APPROVE is never called
/// (it is not even on the `GuardianOptInApi` seam, so a test can only prove the positive sequence; the
/// structural absence of approve is the stronger guarantee).
private final class CrossClickCallLog: @unchecked Sendable {
    enum Call: Equatable { case heldKey, recover, optIn, wrap }
    private(set) var calls: [Call] = []
    func append(_ c: Call) { calls.append(c) }
}

/// A fake `CrossClickOptInCrypto`. `heldKey` is configurable (nil models "not in the target Click"),
/// recovery returns a fixed content key, and every call is logged for ordering.
private final class FakeCrossClickCrypto: CrossClickOptInCrypto, @unchecked Sendable {
    let log: CrossClickCallLog
    var heldKey: GroupKeyVersionRef?
    var recoverResult: Result<SymmetricKey, Error>
    var wrapResult: Result<Void, Error>
    var recoverFromClick: UUID?
    var wrappedUnderVersionID: UUID?

    init(log: CrossClickCallLog,
         heldKey: GroupKeyVersionRef?,
         recoverResult: Result<SymmetricKey, Error> = .success(SymmetricKey(size: .bits256)),
         wrapResult: Result<Void, Error> = .success(())) {
        self.log = log
        self.heldKey = heldKey
        self.recoverResult = recoverResult
        self.wrapResult = wrapResult
    }

    func heldGroupKeyVersion(forClick clickID: UUID) async throws -> GroupKeyVersionRef? {
        log.append(.heldKey)
        return heldKey
    }

    func recoverOwnedContentKey(personID: UUID, fromFamilyClick familyClickID: UUID) async throws -> SymmetricKey {
        log.append(.recover)
        recoverFromClick = familyClickID
        return try recoverResult.get()
    }

    func wrapRecoveredContentKey(personID: UUID, contentKey: SymmetricKey, intoGroupKeyVersion groupKeyVersion: GroupKeyVersionRef) async throws {
        log.append(.wrap)
        wrappedUnderVersionID = groupKeyVersion.versionID
        try wrapResult.get()
    }
}

/// A fake `GuardianOptInApi` (the guardian half ONLY — there is structurally no approve here).
private final class FakeGuardianOptInApi: GuardianOptInApi, @unchecked Sendable {
    let log: CrossClickCallLog
    var result: Result<UUID, Error> = .success(UUID())
    private(set) var optedInClick: UUID?
    private(set) var optedInPerson: UUID?

    init(log: CrossClickCallLog) { self.log = log }

    func optInPerson(clickID: UUID, personID: UUID, consentRef: String?) async throws -> UUID {
        log.append(.optIn)
        optedInClick = clickID
        optedInPerson = personID
        return try result.get()
    }
}

/// A fake click stamp returning a fixed source (family) Click id.
private struct FakeOptInClickStamp: ClickStampStore {
    var source: UUID?
    func activeClickID(forAccount accountID: UUID) -> UUID? { source }
    func setActiveClickID(_ clickID: UUID, forAccount accountID: UUID) {}
}

@MainActor
final class OptInChildModelTests: XCTestCase {

    private func makeChild(_ name: String = "Mila") -> EnrolledPerson {
        EnrolledPerson(id: UUID(), name: name, captures: [])
    }

    private func heldVersion() -> GroupKeyVersionRef {
        GroupKeyVersionRef(versionID: UUID(), key: GroupKey.generate(), version: 3)
    }

    private func makeModel(
        log: CrossClickCallLog,
        crypto: FakeCrossClickCrypto,
        api: FakeGuardianOptInApi,
        source: UUID?,
        children: [EnrolledPerson]
    ) -> OptInChildModel {
        OptInChildModel(
            targetClickID: UUID(),
            targetClickName: "Greenfield 3B",
            accountID: UUID(),
            children: children,
            crypto: crypto,
            optInApi: api,
            clickStamp: FakeOptInClickStamp(source: source))
    }

    // MARK: - Happy path: recover → wrap → opt_in, in order, NO approve

    func test_optIn_runsRecoverThenWrapThenOptIn_noApprove() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let child = makeChild()
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(), children: [child])

        await model.optInSelectedChild()

        // Order: held-key check, recover from source, WRAP under target, THEN opt_in (pending). The wrap
        // lands before the opt-in so no approvable opt-in can exist without its decryptable group wrap.
        // NO approve anywhere — approve is not even on the seam the model holds.
        XCTAssertEqual(log.calls, [.heldKey, .recover, .wrap, .optIn])
        XCTAssertTrue(model.didOptIn)
        XCTAssertNil(model.failure)
        // The opt-in is on the TARGET Click for the selected child.
        XCTAssertEqual(api.optedInClick, model.targetClickID)
        XCTAssertEqual(api.optedInPerson, child.id)
        // The wrap is under the held TARGET key version.
        XCTAssertEqual(crypto.wrappedUnderVersionID, crypto.heldKey?.versionID)
    }

    func test_optIn_recoversFromTheSourceFamilyClick() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let source = UUID()
        let model = makeModel(log: log, crypto: crypto, api: api, source: source, children: [makeChild()])

        await model.optInSelectedChild()
        XCTAssertEqual(crypto.recoverFromClick, source, "recovery reads the guardian's family (source) Click roster")
    }

    // MARK: - Fail loud: no held target key (guardian not admitted)

    func test_optIn_noTargetKey_failsLoud_writesNothing() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: nil)   // not in the target Click
        let api = FakeGuardianOptInApi(log: log)
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(), children: [makeChild()])

        await model.optInSelectedChild()

        // Only the held-key check ran; nothing was recovered, opted in, or wrapped.
        XCTAssertEqual(log.calls, [.heldKey])
        XCTAssertFalse(model.didOptIn)
        XCTAssertNotNil(model.failure)
        XCTAssertTrue(model.failure?.contains("not in this Click yet") ?? false,
                      "the no-key message tells the guardian to ask the admin to let them in")
        XCTAssertNil(api.optedInPerson, "opt_in_person must never be called without a held target key")
    }

    // MARK: - Fail loud: recovery fails (child not in source roster)

    func test_optIn_recoveryFails_failsLoud_noOptInNoWrap() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(
            log: log, heldKey: heldVersion(),
            recoverResult: .failure(GroupKeyService.RecoveryError.contentKeyNotRecovered(personID: UUID(), clickID: UUID())))
        let api = FakeGuardianOptInApi(log: log)
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(), children: [makeChild()])

        await model.optInSelectedChild()

        // held-key + recover ran; the recover threw, so opt_in and wrap never ran.
        XCTAssertEqual(log.calls, [.heldKey, .recover])
        XCTAssertFalse(model.didOptIn)
        XCTAssertNotNil(model.failure)
        XCTAssertNil(api.optedInPerson, "a failed recovery must not opt the child in")
    }

    // MARK: - Fail loud: no source (family) Click stamped

    func test_optIn_noSourceClick_failsLoud() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let model = makeModel(log: log, crypto: crypto, api: api, source: nil, children: [makeChild()])

        await model.optInSelectedChild()

        // The held-key check passed, but there is no source roster to recover from → abort before recover.
        XCTAssertEqual(log.calls, [.heldKey])
        XCTAssertFalse(model.didOptIn)
        XCTAssertNotNil(model.failure)
        XCTAssertNil(api.optedInPerson)
    }

    // MARK: - Fail loud: the wrap fails → opt_in is NEVER called

    func test_optIn_wrapFails_failsLoud_neverOptsIn() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(
            log: log, heldKey: heldVersion(),
            wrapResult: .failure(NSError(domain: "wrap", code: 1)))
        let api = FakeGuardianOptInApi(log: log)
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(), children: [makeChild()])

        await model.optInSelectedChild()

        // held-key + recover + wrap ran; the wrap threw, so opt_in NEVER ran — no approvable opt-in can
        // exist without its group wrap (the client-side invariant the reorder makes structural).
        XCTAssertEqual(log.calls, [.heldKey, .recover, .wrap])
        XCTAssertFalse(model.didOptIn)
        XCTAssertNotNil(model.failure)
        XCTAssertNil(api.optedInPerson, "a failed wrap must never opt the child in")
    }

    // MARK: - Fail loud: the opt_in RPC fails (after the wrap landed)

    func test_optIn_optInRpcFails_failsLoud() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        api.result = .failure(NSError(domain: "rpc", code: 1))
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(), children: [makeChild()])

        await model.optInSelectedChild()

        // held-key + recover + wrap + opt_in ran; opt_in threw last. The wrap is already in place (an
        // idempotent upsert), so a retry safely re-runs the same sequence.
        XCTAssertEqual(log.calls, [.heldKey, .recover, .wrap, .optIn])
        XCTAssertFalse(model.didOptIn)
        XCTAssertNotNil(model.failure)
    }

    // MARK: - Selection

    func test_selectedChild_defaultsToFirst() {
        let log = CrossClickCallLog()
        let a = makeChild("Ana"), b = makeChild("Bo")
        let model = makeModel(log: log,
                              crypto: FakeCrossClickCrypto(log: log, heldKey: heldVersion()),
                              api: FakeGuardianOptInApi(log: log),
                              source: UUID(), children: [a, b])
        XCTAssertEqual(model.selectedChild?.id, a.id)
        model.selectedChildID = b.id
        XCTAssertEqual(model.selectedChild?.id, b.id)
    }
}
