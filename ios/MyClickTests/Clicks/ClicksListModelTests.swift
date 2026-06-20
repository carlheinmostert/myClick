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

    /// A LEGACY Click row (migration 0024): no ciphertext, `nameNeedsBackfill == true`, and the
    /// MEMBER-ONLY legacy plaintext in `namePlaintextForBackfill` — the shape `list_my_clicks` returns
    /// for a Click a member must re-seal.
    private func legacyRow(_ plaintext: String) -> MyClickRow {
        MyClickRow(clickID: UUID(), nameCiphertextBase64: nil, nameNeedsBackfill: true,
                   namePlaintextForBackfill: plaintext, category: .peer, canCapture: false,
                   isAdmin: true, state: .active, memberCount: 1)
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

    /// FIX D (migration 0024): a legacy Click — no ciphertext, `nameNeedsBackfill == true` — must NOT be
    /// nameless for a member. The model decrypts nil, then runs the MEMBER backfill seam (seal the legacy
    /// plaintext + write it), uses that name, and the seam is actually invoked for exactly that row.
    func test_legacyClick_memberBackfill_sealsAndResolvesPlaintext() async {
        let api = FakeClicksApi(); api.result = .success([legacyRow("Test Class Click")])
        var backfilled: [UUID] = []   // record which Clicks the backfill seam was asked to re-seal
        let m = ClicksListModel(
            api: api,
            // No ciphertext to decrypt on a legacy row — the decrypt seam returns nil, forcing the backfill path.
            decryptName: { _ in nil },
            backfillName: { row in
                backfilled.append(row.clickID)
                // Stand in for "sealed under the held group key + written via update_click": return the
                // plaintext the seam would have re-sealed.
                return row.namePlaintextForBackfill
            })
        await m.load()
        XCTAssertEqual(resolvedNames(m), ["Test Class Click"],
                       "a legacy Click is backfilled to its real name for a member, not left nameless")
        XCTAssertEqual(backfilled, [m.clicks[0].clickID],
                       "the member backfill seam ran for exactly the legacy row")
    }

    /// FIX D fail-soft: if the backfill seam fails (a non-member / no group key / transport), the legacy
    /// Click simply shows no name (fail-closed) — never a crash, never a leaked placeholder.
    func test_legacyClick_backfillFails_failsClosed_noName() async {
        let api = FakeClicksApi(); api.result = .success([legacyRow("Secret Class")])
        let m = ClicksListModel(api: api, decryptName: { _ in nil }, backfillName: { _ in nil })
        await m.load()
        XCTAssertNil(m.displayName(forClick: m.clicks[0].clickID),
                     "a failed backfill shows no name — never the leaked plaintext placeholder")
    }

    /// FIX D scope: a row that is NOT a legacy backfill (it has ciphertext) must NOT trigger the backfill
    /// seam — backfill is only for `nameNeedsBackfill` rows.
    func test_sealedClick_doesNotTriggerBackfill() async {
        let api = FakeClicksApi(); api.result = .success([row("Greenfield 3B")])
        var backfillCalls = 0
        let m = ClicksListModel(
            api: api,
            decryptName: { r in r.nameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } } },
            backfillName: { _ in backfillCalls += 1; return nil })
        await m.load()
        XCTAssertEqual(resolvedNames(m), ["Greenfield 3B"])
        XCTAssertEqual(backfillCalls, 0, "a sealed Click never enters the backfill path")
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
