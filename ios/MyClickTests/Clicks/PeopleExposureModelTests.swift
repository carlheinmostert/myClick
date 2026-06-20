import XCTest
@testable import MyClick

/// A test double for the narrow `PeopleExposureReadApi` seam — swaps a live `SupabaseClient` for a
/// programmable result, so the model's load / fail-soft / slice logic is exercised with no backend
/// (mirrors `FakeClicksApi` in ClicksListModelTests).
private final class FakeExposureApi: PeopleExposureReadApi, @unchecked Sendable {
    var result: Result<[PersonClickExposureRow], Error> = .success([])
    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] { try result.get() }
}

@MainActor
final class PeopleExposureModelTests: XCTestCase {
    // Stable ids the assertions reference across the flat rows.
    private let mia = UUID()
    private let leo = UUID()
    private let school = UUID()
    private let peer = UUID()

    /// A flat exposure row. Both the person name (0020) and the Click name (0023) are E2EE at rest. The
    /// PERSON rows here are LEGACY (nameNeedsBackfill: true, nil ciphertext) so the model resolves the
    /// person name from the injected local-name map. The CLICK name is base64-encoded into
    /// `clickNameCiphertextBase64`, and the test's `decryptClickName` decodes it back (a member); the
    /// `clickNamePlaceholder` carries the same readable name so a fail-closed Click also reads cleanly.
    private func row(person: UUID, click: UUID, clickName: String,
                     state: OptInState, admin: Bool) -> PersonClickExposureRow {
        PersonClickExposureRow(personID: person, personNameCiphertextBase64: nil, nameNeedsBackfill: true,
                               clickID: click, clickNamePlaceholder: clickName,
                               clickNameCiphertextBase64: Data(clickName.utf8).base64EncodedString(),
                               clickNameNeedsBackfill: false, clickCategory: .school,
                               optinState: state, iAdmin: admin)
    }

    /// Build a model whose person-name resolution reads from a fixed id→name map (the local-roster
    /// seam), and whose Click-name decrypt decodes the base64 the `row` helper encoded — so both resolve
    /// deterministically without a backend or crypto.
    private func model(api: FakeExposureApi, names: [UUID: String]) -> PeopleExposureModel {
        PeopleExposureModel(
            api: api,
            decryptName: { _ in nil },
            decryptClickName: { r in r.clickNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } } },
            localName: { names[$0] })
    }

    func test_load_populatesRows() async {
        let api = FakeExposureApi()
        api.result = .success([row(person: mia, click: school,
                                   clickName: "Greenfield 3B", state: .approved, admin: true)])
        let m = model(api: api, names: [mia: "Mia"])
        await m.load()
        XCTAssertEqual(m.rows.count, 1)
        XCTAssertTrue(m.hasLoaded)
    }

    func test_load_resolvesNameFromLocalRosterForLegacyRow() async {
        // A legacy row (nameNeedsBackfill) resolves its name from the device's local roster.
        let api = FakeExposureApi()
        api.result = .success([row(person: mia, click: school,
                                   clickName: "Greenfield 3B", state: .approved, admin: true)])
        let m = model(api: api, names: [mia: "Mia"])
        await m.load()
        XCTAssertEqual(m.displayName(forPersonID: mia), "Mia")
    }

    func test_load_failClosed_showsNoNameWhenUndecryptableAndNoLocal() async {
        // Not a legacy row (ciphertext present) but it can't be decrypted AND the device has no local
        // name → fail-closed: the name is simply absent (never a leaked placeholder).
        let api = FakeExposureApi()
        api.result = .success([
            PersonClickExposureRow(personID: mia, personNameCiphertextBase64: "Y2lwaGVy", nameNeedsBackfill: false,
                                   clickID: school, clickNamePlaceholder: "Click 4444",
                                   clickNameCiphertextBase64: "Y2xpY2s=", clickNameNeedsBackfill: false,
                                   clickCategory: .school, optinState: .approved, iAdmin: true)
        ])
        // decryptName returns nil (fail-closed) and there's no local name for mia.
        let m = PeopleExposureModel(api: api, decryptName: { _ in nil }, localName: { _ in nil })
        await m.load()
        XCTAssertNil(m.displayName(forPersonID: mia), "an undecryptable name with no local fallback shows nothing")
    }

    func test_clicksForPerson_filtersToThatPerson() async {
        let api = FakeExposureApi()
        api.result = .success([
            row(person: mia, click: school, clickName: "Greenfield 3B", state: .approved, admin: true),
            row(person: mia, click: peer, clickName: "Saturday football", state: .pending, admin: false),
            row(person: leo, click: school, clickName: "Greenfield 3B", state: .approved, admin: true),
        ])
        let m = model(api: api, names: [mia: "Mia", leo: "Leo"]); await m.load()
        XCTAssertEqual(Set(m.clicks(forPerson: mia).map(\.clickID)), [school, peer])
        XCTAssertEqual(m.clicks(forPerson: leo).map(\.clickID), [school])
    }

    func test_peopleInClick_filtersAndSortsByResolvedName() async {
        let api = FakeExposureApi()
        api.result = .success([
            row(person: mia, click: school, clickName: "Greenfield 3B", state: .approved, admin: true),
            row(person: leo, click: school, clickName: "Greenfield 3B", state: .pending, admin: true),
            row(person: leo, click: peer, clickName: "Saturday football", state: .approved, admin: false),
        ])
        // mia → "Zara", leo → "Ari": sorted by RESOLVED name, Ari before Zara.
        let m = model(api: api, names: [mia: "Zara", leo: "Ari"]); await m.load()
        XCTAssertEqual(m.people(inClick: school).map { m.displayName(forPersonID: $0.personID) }, ["Ari", "Zara"])
        XCTAssertEqual(m.people(inClick: peer).map { m.displayName(forPersonID: $0.personID) }, ["Ari"])
    }

    /// The Click name is E2EE at rest (migration 0023): when the caller is a member (decrypt succeeds),
    /// the pill shows the decrypted name.
    func test_clickName_decryptsForAMember() async {
        let api = FakeExposureApi()
        api.result = .success([row(person: mia, click: school, clickName: "Greenfield 3B", state: .approved, admin: true)])
        let m = model(api: api, names: [mia: "Mia"]); await m.load()
        XCTAssertEqual(m.clickDisplayName(forClickID: school), "Greenfield 3B")
    }

    /// FAIL-CLOSED for the Click name: when the caller is NOT a member of the Click (decrypt fails), the
    /// pill falls back to the non-PII server placeholder — never a leaked real name.
    func test_clickName_failsClosedToPlaceholder_forNonMember() async {
        let api = FakeExposureApi()
        api.result = .success([
            PersonClickExposureRow(personID: mia, personNameCiphertextBase64: nil, nameNeedsBackfill: true,
                                   clickID: school, clickNamePlaceholder: "Click 0001",
                                   clickNameCiphertextBase64: "Y2lwaGVy", clickNameNeedsBackfill: false,
                                   clickCategory: .school, optinState: .approved, iAdmin: false)
        ])
        // decryptClickName fails (a non-member) → the placeholder is used.
        let m = PeopleExposureModel(api: api, decryptName: { _ in nil },
                                    decryptClickName: { _ in nil }, localName: { _ in "Mia" })
        await m.load()
        XCTAssertEqual(m.clickDisplayName(forClickID: school), "Click 0001",
                       "a Click the caller isn't a member of falls back to the non-PII placeholder")
    }

    func test_emptyResult_yieldsEmptySlices() async {
        let api = FakeExposureApi(); api.result = .success([])
        let m = model(api: api, names: [:]); await m.load()
        XCTAssertTrue(m.clicks(forPerson: mia).isEmpty)   // "Only in My Family" on the card
        XCTAssertTrue(m.people(inClick: school).isEmpty)  // "No one of yours here yet" on the row
        XCTAssertTrue(m.hasLoaded)
    }

    func test_failedLoad_failsSoft_keepsLastGood_marksLoaded() async {
        let api = FakeExposureApi()
        api.result = .success([row(person: mia, click: school,
                                   clickName: "Greenfield 3B", state: .approved, admin: true)])
        let m = model(api: api, names: [mia: "Mia"]); await m.load()
        // A subsequent failure must NOT blank the last-good map (the pills are decorative, fail-soft).
        api.result = .failure(URLError(.notConnectedToInternet))
        await m.load()
        XCTAssertEqual(m.rows.count, 1)   // last-good retained
        XCTAssertTrue(m.hasLoaded)
    }
}
