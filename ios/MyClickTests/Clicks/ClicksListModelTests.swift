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
    /// A Click row whose name is E2EE at rest (migration 0023): the plaintext name is base64-encoded
    /// into `nameCiphertextBase64`, and the test injects a `decryptName` closure that decodes it back —
    /// so the model resolves the seeded name without crypto.
    private func row(_ name: String, admin: Bool = false, count: Int = 1, category: ClickCategory = .peer) -> MyClickRow {
        MyClickRow(clickID: UUID(), nameCiphertextBase64: Data(name.utf8).base64EncodedString(),
                   nameNeedsBackfill: false, category: category, canCapture: false,
                   isAdmin: admin, state: .active, memberCount: count)
    }

    /// The model under test with a decrypt closure that decodes the base64 the `row` helper encoded.
    private func model(api: ClicksReadApi) -> ClicksListModel {
        ClicksListModel(api: api, decryptName: { r in
            r.nameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        })
    }

    /// The resolved (decrypted) names of the model's Clicks, in list order — the surface the view reads.
    private func resolvedNames(_ m: ClicksListModel) -> [String] {
        m.clicks.compactMap { m.displayName(forClick: $0.clickID) }
    }

    func test_load_populatesClicks_andDecryptsNames() async {
        let api = FakeClicksApi(); api.result = .success([row("Greenfield 3B")])
        let m = model(api: api)
        await m.load()
        XCTAssertEqual(resolvedNames(m), ["Greenfield 3B"], "the Click name decrypts on-device")
        XCTAssertNil(m.errorMessage)
        XCTAssertFalse(m.isLoading)
        XCTAssertTrue(m.hasLoaded)
    }

    /// A family Click resolves to the fixed local "My Family" string, never the server name.
    func test_familyClick_resolvesToFixedLocalString() async {
        let api = FakeClicksApi()
        api.result = .success([row("whatever-the-server-holds", category: .family)])
        let m = model(api: api)
        await m.load()
        XCTAssertEqual(resolvedNames(m), [ClicksListModel.familyClickDisplayName])
        XCTAssertEqual(ClicksListModel.familyClickDisplayName, "My Family")
    }

    /// FAIL-CLOSED: a Click name that can't be decrypted (the account isn't a member) resolves to no
    /// name — never a leaked placeholder.
    func test_undecryptableName_failsClosed_noName() async {
        let api = FakeClicksApi(); api.result = .success([row("Secret")])
        // A decrypt seam that always fails (a non-member).
        let m = ClicksListModel(api: api, decryptName: { _ in nil })
        await m.load()
        XCTAssertNil(m.displayName(forClick: m.clicks[0].clickID), "no name shown when the name can't be decrypted")
    }

    func test_load_failure_setsFriendlyError_keepsOldData() async {
        let api = FakeClicksApi(); api.result = .success([row("Family")])
        let m = model(api: api); await m.load()
        api.result = .failure(URLError(.notConnectedToInternet)); await m.load()
        XCTAssertEqual(resolvedNames(m), ["Family"]) // last-good retained, not blanked
        XCTAssertNotNil(m.errorMessage)
        XCTAssertFalse(m.isLoading)
    }

    func test_load_success_clearsAStaleError() async {
        let api = FakeClicksApi(); api.result = .failure(URLError(.notConnectedToInternet))
        let m = model(api: api); await m.load()
        XCTAssertNotNil(m.errorMessage)
        api.result = .success([row("Family")]); await m.load()
        XCTAssertNil(m.errorMessage)            // a good load wipes the prior error banner
        XCTAssertEqual(resolvedNames(m), ["Family"])
    }

    func test_isEmpty_trueOnlyWhenLoadedAndEmpty() async {
        let api = FakeClicksApi(); let m = model(api: api)
        XCTAssertFalse(m.isEmpty)        // before first load — not "empty", just unloaded
        await m.load()
        XCTAssertTrue(m.isEmpty)         // loaded + zero
    }
}
