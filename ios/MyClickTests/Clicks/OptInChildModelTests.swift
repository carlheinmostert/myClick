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
    enum Call: Equatable { case heldKey, recover, optIn, wrap, reWrap }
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
    var reWrapResult: Result<Void, Error>
    var recoverFromClick: UUID?
    var wrappedUnderVersionID: UUID?
    private(set) var reWrappedPersonID: UUID?
    private(set) var reWrappedHomeClick: UUID?

    init(log: CrossClickCallLog,
         heldKey: GroupKeyVersionRef?,
         recoverResult: Result<SymmetricKey, Error> = .success(SymmetricKey(size: .bits256)),
         wrapResult: Result<Void, Error> = .success(()),
         reWrapResult: Result<Void, Error> = .success(())) {
        self.log = log
        self.heldKey = heldKey
        self.recoverResult = recoverResult
        self.wrapResult = wrapResult
        self.reWrapResult = reWrapResult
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

    func reWrapContentKeyAcrossAllClicks(personID: UUID, homeClick homeClickID: UUID) async throws {
        log.append(.reWrap)
        reWrappedPersonID = personID
        reWrappedHomeClick = homeClickID
        try reWrapResult.get()
    }
}

/// A fake `GuardianOptInApi` (the guardian half ONLY — there is structurally no approve here).
private final class FakeGuardianOptInApi: GuardianOptInApi, @unchecked Sendable {
    let log: CrossClickCallLog
    var result: Result<UUID, Error> = .success(UUID())
    private(set) var optedInClick: UUID?
    private(set) var optedInPerson: UUID?
    /// ITEM 3 — the consent marker the opt-in carried (`p_consent_ref`), captured so a test can assert it
    /// was stamped (or left nil for the legacy modal path).
    private(set) var optedInConsentRef: String?

    init(log: CrossClickCallLog) { self.log = log }

    func optInPerson(clickID: UUID, personID: UUID, consentRef: String?) async throws -> UUID {
        log.append(.optIn)
        optedInClick = clickID
        optedInPerson = personID
        optedInConsentRef = consentRef
        return try result.get()
    }
}

/// A fake home-Click stamp returning a fixed source (family) Click id.
private struct FakeOptInHomeClick: HomeClickStore {
    var source: UUID?
    func homeClickID(forAccount accountID: UUID) -> UUID? { source }
    func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) {}
}

/// A fake `DuplicateChildChecking` (#339): returns a primed result (a `Match` triggers the nudge; `nil`
/// proceeds) or throws (the "couldn't check" fail-loud path). Records the Click it was asked about.
private final class FakeDuplicateCheck: DuplicateChildChecking, @unchecked Sendable {
    var result: Result<DuplicateChildDetector.Match?, Error>
    private(set) var checkedClick: UUID?
    private(set) var checkCount = 0

    init(result: Result<DuplicateChildDetector.Match?, Error> = .success(nil)) {
        self.result = result
    }

    func findDuplicate(of child: EnrolledPerson, inClick clickID: UUID,
                       knownNames: [UUID: String]) async throws -> DuplicateChildDetector.Match? {
        checkCount += 1
        checkedClick = clickID
        return try result.get()
    }
}

/// A fake `GuardianRequestApi` (#339): records the co-guardian request and can fail loud.
private final class FakeGuardianRequestApi: GuardianRequestApi, @unchecked Sendable {
    var result: Result<UUID?, Error> = .success(UUID())
    private(set) var requestedPerson: UUID?
    private(set) var requestedClick: UUID?
    private(set) var requestCount = 0

    func requestGuardianship(personID: UUID, clickID: UUID) async throws -> UUID? {
        requestCount += 1
        requestedPerson = personID
        requestedClick = clickID
        return try result.get()
    }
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
        children: [EnrolledPerson],
        duplicateCheck: FakeDuplicateCheck = FakeDuplicateCheck(),     // default: no duplicate ⇒ proceeds
        requestApi: FakeGuardianRequestApi = FakeGuardianRequestApi()
    ) -> OptInChildModel {
        OptInChildModel(
            targetClickID: UUID(),
            targetClickName: "Greenfield 3B",
            accountID: UUID(),
            children: children,
            crypto: crypto,
            optInApi: api,
            homeClick: FakeOptInHomeClick(source: source),
            duplicateCheck: duplicateCheck,
            requestApi: requestApi)
    }

    // MARK: - Happy path: recover → wrap → opt_in, in order, NO approve

    func test_optIn_runsRecoverThenWrapThenOptIn_noApprove() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let child = makeChild()
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(), children: [child])

        await model.optInSelectedChild()

        // Order: held-key check, recover from source, WRAP under target, opt_in, THEN the eager all-Click
        // re-wrap (#496/#507, C4). The wrap lands before the opt-in so no approvable opt-in can exist
        // without its decryptable group wrap; the re-wrap runs last to heal any stranded peer wrap. NO
        // approve anywhere — approve is not even on the seam the model holds.
        XCTAssertEqual(log.calls, [.heldKey, .recover, .wrap, .optIn, .reWrap])
        XCTAssertEqual(crypto.reWrappedPersonID, child.id, "the eager heal re-wraps the opted-in child")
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

        // held-key + recover + wrap + opt_in ran; opt_in threw last, BEFORE the eager heal — so the heal
        // never runs (no .reWrap). The wrap is already in place (an idempotent upsert), so a retry safely
        // re-runs the same sequence.
        XCTAssertEqual(log.calls, [.heldKey, .recover, .wrap, .optIn])
        XCTAssertFalse(model.didOptIn)
        XCTAssertNotNil(model.failure)
    }

    // MARK: - Best-effort heal: a heal hiccup must NOT misreport a LANDED opt-in as failed (#496/#507, review)

    /// The opt-in lands successfully, then the eager content-key heal THROWS (e.g. a transient transport
    /// error, or a Click the owner is off). The opt-in already landed — the child IS recognised — so the
    /// model must still report `didOptIn == true` and NO failure. The heal is a best-effort convergence pass,
    /// not part of the opt-in's success contract; a heal hiccup must never become a "Nothing changed" lie.
    func test_optIn_healFailureAfterLandedOptIn_stillReportsSuccess() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(
            log: log, heldKey: heldVersion(),
            reWrapResult: .failure(NSError(domain: "heal", code: 1)))
        let api = FakeGuardianOptInApi(log: log)
        let child = makeChild()
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(), children: [child])

        await model.optInSelectedChild()

        // The whole sequence ran, including the (failing) heal attempt — but the landed opt-in is reported
        // as SUCCESS, with no failure message. The heal failure was caught + logged, not surfaced.
        XCTAssertEqual(log.calls, [.heldKey, .recover, .wrap, .optIn, .reWrap])
        XCTAssertTrue(model.didOptIn, "the opt-in landed; a heal hiccup must not flip it to a failure")
        XCTAssertNil(model.failure, "a best-effort heal failure is never surfaced as an opt-in failure")
        XCTAssertEqual(api.optedInPerson, child.id, "the child was genuinely opted in")
    }

    // MARK: - ITEM 3: the inline gated-consent toggle stamps the consent marker

    /// The new inline toggle passes a consent marker to `optInSelectedChild(consentRef:)`, which must reach
    /// `opt_in_person`'s `p_consent_ref`. The legacy modal path passed nil; this proves the marker is
    /// carried end-to-end so the guardian's act of consent is recorded with the opt-in.
    func test_optIn_withConsentRef_stampsItOnTheOptIn() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(), children: [makeChild()])

        await model.optInSelectedChild(consentRef: "inline-consent-v1:2026-06-29T00:00:00Z")

        XCTAssertTrue(model.didOptIn)
        XCTAssertEqual(api.optedInConsentRef, "inline-consent-v1:2026-06-29T00:00:00Z",
                       "the inline consent marker is stamped on opt_in_person's consent_ref")
    }

    /// The legacy (no-arg) path still passes nil — the default keeps every existing caller unchanged.
    func test_optIn_withoutConsentRef_stampsNil() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(), children: [makeChild()])

        await model.optInSelectedChild()

        XCTAssertTrue(model.didOptIn)
        XCTAssertNil(api.optedInConsentRef, "the default path stamps no consent ref (unchanged behaviour)")
    }

    /// The consent marker survives the duplicate-override re-entry: a guardian who consents, hits the #339
    /// nudge, then chooses "Different child" still records the consent on the eventual opt-in.
    func test_optIn_consentRef_survivesDuplicateOverride() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let dup = FakeDuplicateCheck(result: .success(makeMatch()))
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(),
                              children: [makeChild()], duplicateCheck: dup)

        await model.optInSelectedChild(consentRef: "inline-consent-v1:marker")  // surfaces the nudge
        XCTAssertNotNil(model.duplicateMatch)
        await model.proceedAsDifferentChild()                                    // re-enters opt-in

        XCTAssertTrue(model.didOptIn)
        XCTAssertEqual(api.optedInConsentRef, "inline-consent-v1:marker",
                       "the consent marker captured before the nudge is preserved across the override")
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

    // MARK: - #339: duplicate-child nudge (the check runs BEFORE opt-in)

    private func makeMatch() -> DuplicateChildDetector.Match {
        DuplicateChildDetector.Match(personID: UUID(), name: "Mila", similarity: 0.82)
    }

    /// A duplicate found → the nudge is surfaced and NO opt-in is written (the orchestration never runs).
    func test_optIn_duplicateFound_surfacesNudge_writesNothing() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let match = makeMatch()
        let dup = FakeDuplicateCheck(result: .success(match))
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(),
                              children: [makeChild()], duplicateCheck: dup)

        await model.optInSelectedChild()

        XCTAssertEqual(model.duplicateMatch, match, "a >= 0.55 match surfaces the co-guardian nudge")
        XCTAssertFalse(model.didOptIn)
        XCTAssertEqual(log.calls, [], "no opt-in orchestration runs while the nudge is up — nothing is written")
        XCTAssertNil(api.optedInPerson)
        XCTAssertEqual(dup.checkedClick, model.targetClickID, "the duplicate check is CLICK-SCOPED to the target")
    }

    /// No duplicate → the check ran, found nothing, and the normal opt-in proceeds end to end.
    func test_optIn_noDuplicate_proceedsNormally() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let dup = FakeDuplicateCheck(result: .success(nil))
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(),
                              children: [makeChild()], duplicateCheck: dup)

        await model.optInSelectedChild()

        XCTAssertNil(model.duplicateMatch)
        XCTAssertTrue(model.didOptIn, "below the bar, the normal cross-Click opt-in proceeds")
        XCTAssertEqual(log.calls, [.heldKey, .recover, .wrap, .optIn, .reWrap])
        XCTAssertEqual(dup.checkCount, 1)
    }

    /// The duplicate check THROWS → fail loud, write nothing (never blindly proceed past a check we
    /// couldn't run).
    func test_optIn_duplicateCheckThrows_failsLoud_writesNothing() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let dup = FakeDuplicateCheck(result: .failure(NSError(domain: "decrypt", code: 1)))
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(),
                              children: [makeChild()], duplicateCheck: dup)

        await model.optInSelectedChild()

        XCTAssertNil(model.duplicateMatch)
        XCTAssertFalse(model.didOptIn)
        XCTAssertNotNil(model.failure)
        XCTAssertEqual(log.calls, [], "a check that couldn't run must not let opt-in proceed")
        XCTAssertNil(api.optedInPerson)
    }

    /// "Join as co-guardian" → fires `request_guardianship` for the matched record + target Click, and
    /// surfaces the request-sent state. No duplicate Person is created (no opt-in orchestration runs).
    func test_requestCoGuardian_firesRequest_forMatchedRecord() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let match = makeMatch()
        let dup = FakeDuplicateCheck(result: .success(match))
        let req = FakeGuardianRequestApi()
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(),
                              children: [makeChild()], duplicateCheck: dup, requestApi: req)

        await model.optInSelectedChild()         // surfaces the nudge
        await model.requestCoGuardian()          // guardian taps "Join as co-guardian"

        XCTAssertEqual(req.requestCount, 1)
        XCTAssertEqual(req.requestedPerson, match.personID, "the request targets the EXISTING matched record")
        XCTAssertEqual(req.requestedClick, model.targetClickID)
        XCTAssertTrue(model.didRequestCoGuardian, "the request-sent state is surfaced")
        XCTAssertFalse(model.didOptIn, "no second record is minted")
        XCTAssertNil(api.optedInPerson)
    }

    /// "Different child" → dismiss the nudge and proceed with the normal opt-in (a separate record IS
    /// the right outcome). The duplicate check is NOT re-run (the guardian overrode it).
    func test_proceedAsDifferentChild_dismissesNudge_andOptsIn() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let dup = FakeDuplicateCheck(result: .success(makeMatch()))
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(),
                              children: [makeChild()], duplicateCheck: dup)

        await model.optInSelectedChild()             // nudge up
        XCTAssertNotNil(model.duplicateMatch)

        await model.proceedAsDifferentChild()        // "This is a different child"

        XCTAssertNil(model.duplicateMatch, "the nudge is dismissed")
        XCTAssertTrue(model.didOptIn, "the normal opt-in proceeds for the genuinely-different child")
        XCTAssertEqual(log.calls, [.heldKey, .recover, .wrap, .optIn, .reWrap])
        XCTAssertEqual(dup.checkCount, 1, "the override skips a second duplicate check")
    }

    /// A failed co-guardian request fails loud and leaves the nudge in place so the guardian can retry
    /// or choose "Different child".
    func test_requestCoGuardian_failure_failsLoud_keepsNudge() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let dup = FakeDuplicateCheck(result: .success(makeMatch()))
        let req = FakeGuardianRequestApi()
        req.result = .failure(NSError(domain: "rpc", code: 1))
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(),
                              children: [makeChild()], duplicateCheck: dup, requestApi: req)

        await model.optInSelectedChild()
        await model.requestCoGuardian()

        XCTAssertFalse(model.didRequestCoGuardian)
        XCTAssertNotNil(model.failure)
        XCTAssertNotNil(model.duplicateMatch, "a failed request keeps the nudge so the guardian can retry")
    }

    /// Changing the selection clears the nudge + the override (they were for the OLD child).
    func test_resetForNewSelection_clearsNudgeAndOverride() async {
        let log = CrossClickCallLog()
        let crypto = FakeCrossClickCrypto(log: log, heldKey: heldVersion())
        let api = FakeGuardianOptInApi(log: log)
        let dup = FakeDuplicateCheck(result: .success(makeMatch()))
        let a = makeChild("Ana"), b = makeChild("Bo")
        let model = makeModel(log: log, crypto: crypto, api: api, source: UUID(),
                              children: [a, b], duplicateCheck: dup)

        await model.optInSelectedChild()
        XCTAssertNotNil(model.duplicateMatch)

        model.selectedChildID = b.id
        model.resetForNewSelection()
        XCTAssertNil(model.duplicateMatch, "switching child clears the prior nudge")
    }
}
