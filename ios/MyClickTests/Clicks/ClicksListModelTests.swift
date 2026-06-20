import XCTest
@testable import MyClick

/// A test double for the narrow `ClicksReadApi` seam — swaps a live `SupabaseClient` for a
/// programmable result, so the model's load / fail-loud / empty-state logic is exercised with
/// no backend (mirrors the `FakeClickProvisioningApi` pattern in AccountProvisionerTests).
private final class FakeClicksApi: ClicksReadApi, @unchecked Sendable {
    var result: Result<[MyClickRow], Error> = .success([])
    func listMyClicks() async throws -> [MyClickRow] { try result.get() }
}

@MainActor
final class ClicksListModelTests: XCTestCase {
    private func row(_ name: String, admin: Bool = false, count: Int = 1) -> MyClickRow {
        MyClickRow(clickID: UUID(), name: name, category: .peer, canCapture: false,
                   isAdmin: admin, state: .active, memberCount: count)
    }

    func test_load_populatesClicks() async {
        let api = FakeClicksApi(); api.result = .success([row("Greenfield 3B")])
        let m = ClicksListModel(api: api)
        await m.load()
        XCTAssertEqual(m.clicks.map(\.name), ["Greenfield 3B"])
        XCTAssertNil(m.errorMessage)
        XCTAssertFalse(m.isLoading)
        XCTAssertTrue(m.hasLoaded)
    }

    func test_load_failure_setsFriendlyError_keepsOldData() async {
        let api = FakeClicksApi(); api.result = .success([row("Family")])
        let m = ClicksListModel(api: api); await m.load()
        api.result = .failure(URLError(.notConnectedToInternet)); await m.load()
        XCTAssertEqual(m.clicks.map(\.name), ["Family"]) // last-good retained, not blanked
        XCTAssertNotNil(m.errorMessage)
        XCTAssertFalse(m.isLoading)
    }

    func test_load_success_clearsAStaleError() async {
        let api = FakeClicksApi(); api.result = .failure(URLError(.notConnectedToInternet))
        let m = ClicksListModel(api: api); await m.load()
        XCTAssertNotNil(m.errorMessage)
        api.result = .success([row("Family")]); await m.load()
        XCTAssertNil(m.errorMessage)            // a good load wipes the prior error banner
        XCTAssertEqual(m.clicks.map(\.name), ["Family"])
    }

    func test_isEmpty_trueOnlyWhenLoadedAndEmpty() async {
        let api = FakeClicksApi(); let m = ClicksListModel(api: api)
        XCTAssertFalse(m.isEmpty)        // before first load — not "empty", just unloaded
        await m.load()
        XCTAssertTrue(m.isEmpty)         // loaded + zero
    }
}
