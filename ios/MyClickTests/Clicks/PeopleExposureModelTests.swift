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

    /// A flat exposure row. Names are E2EE at rest (migration 0020): the read carries ciphertext or a
    /// `nameNeedsBackfill` flag, never plaintext. These rows are LEGACY (nameNeedsBackfill: true, nil
    /// ciphertext) so the model resolves names from the injected local-name map — exercising the
    /// migration-window fallback with no crypto in the unit test.
    private func row(person: UUID, click: UUID, clickName: String,
                     state: OptInState, admin: Bool) -> PersonClickExposureRow {
        PersonClickExposureRow(personID: person, personNameCiphertextBase64: nil, nameNeedsBackfill: true,
                               clickID: click, clickName: clickName, clickCategory: .school,
                               optinState: state, iAdmin: admin)
    }

    /// Build a model whose name resolution reads from a fixed id→name map (the local-roster seam), so
    /// the legacy-row fallback resolves deterministically without a backend or crypto.
    private func model(api: FakeExposureApi, names: [UUID: String]) -> PeopleExposureModel {
        PeopleExposureModel(api: api, decryptName: { _ in nil }, localName: { names[$0] })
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
                                   clickID: school, clickName: "Greenfield 3B", clickCategory: .school,
                                   optinState: .approved, iAdmin: true)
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
