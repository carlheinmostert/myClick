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

    private func row(person: UUID, name: String, click: UUID, clickName: String,
                     state: OptInState, admin: Bool) -> PersonClickExposureRow {
        PersonClickExposureRow(personID: person, personName: name, clickID: click,
                               clickName: clickName, clickCategory: .school,
                               optinState: state, iAdmin: admin)
    }

    func test_load_populatesRows() async {
        let api = FakeExposureApi()
        api.result = .success([row(person: mia, name: "Mia", click: school,
                                   clickName: "Greenfield 3B", state: .approved, admin: true)])
        let m = PeopleExposureModel(api: api)
        await m.load()
        XCTAssertEqual(m.rows.count, 1)
        XCTAssertTrue(m.hasLoaded)
    }

    func test_clicksForPerson_filtersToThatPerson() async {
        let api = FakeExposureApi()
        api.result = .success([
            row(person: mia, name: "Mia", click: school, clickName: "Greenfield 3B", state: .approved, admin: true),
            row(person: mia, name: "Mia", click: peer, clickName: "Saturday football", state: .pending, admin: false),
            row(person: leo, name: "Leo", click: school, clickName: "Greenfield 3B", state: .approved, admin: true),
        ])
        let m = PeopleExposureModel(api: api); await m.load()
        XCTAssertEqual(Set(m.clicks(forPerson: mia).map(\.clickID)), [school, peer])
        XCTAssertEqual(m.clicks(forPerson: leo).map(\.clickID), [school])
    }

    func test_peopleInClick_filtersAndSortsByName() async {
        let api = FakeExposureApi()
        api.result = .success([
            row(person: mia, name: "Zara", click: school, clickName: "Greenfield 3B", state: .approved, admin: true),
            row(person: leo, name: "Ari", click: school, clickName: "Greenfield 3B", state: .pending, admin: true),
            row(person: leo, name: "Ari", click: peer, clickName: "Saturday football", state: .approved, admin: false),
        ])
        let m = PeopleExposureModel(api: api); await m.load()
        // Both people in the school, sorted by name (Ari before Zara); only Ari in the peer cohort.
        XCTAssertEqual(m.people(inClick: school).map(\.personName), ["Ari", "Zara"])
        XCTAssertEqual(m.people(inClick: peer).map(\.personName), ["Ari"])
    }

    func test_emptyResult_yieldsEmptySlices() async {
        let api = FakeExposureApi(); api.result = .success([])
        let m = PeopleExposureModel(api: api); await m.load()
        XCTAssertTrue(m.clicks(forPerson: mia).isEmpty)   // "Only in My Family" on the card
        XCTAssertTrue(m.people(inClick: school).isEmpty)  // "No one of yours here yet" on the row
        XCTAssertTrue(m.hasLoaded)
    }

    func test_failedLoad_failsSoft_keepsLastGood_marksLoaded() async {
        let api = FakeExposureApi()
        api.result = .success([row(person: mia, name: "Mia", click: school,
                                   clickName: "Greenfield 3B", state: .approved, admin: true)])
        let m = PeopleExposureModel(api: api); await m.load()
        // A subsequent failure must NOT blank the last-good map (the pills are decorative, fail-soft).
        api.result = .failure(URLError(.notConnectedToInternet))
        await m.load()
        XCTAssertEqual(m.rows.count, 1)   // last-good retained
        XCTAssertTrue(m.hasLoaded)
    }
}
