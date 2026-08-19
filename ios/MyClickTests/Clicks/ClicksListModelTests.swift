import XCTest
@testable import MyClick

/// A test double for the narrow `ClicksReadApi` seam — swaps a live `SupabaseClient` for a
/// programmable result, so the model's load / fail-loud / empty-state logic is exercised with
/// no backend (mirrors the `FakeClickProvisioningApi` pattern in AccountProvisionerTests).
private final class FakeClicksApi: ClicksReadApi, @unchecked Sendable {
    var result: Result<[MyClickRow], Error> = .success([])
    /// How many times `listMyClicks` was invoked — so a test can prove the reload-on-account-switch
    /// path (FIX B) actually re-hits the API rather than serving a stale cached list.
    private(set) var loadCount = 0
    func listMyClicks() async throws -> [MyClickRow] {
        loadCount += 1
        return try result.get()
    }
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

    /// A PENDING Click row — the caller asked to join but isn't admitted (state `pending`), so they
    /// hold no group key. The server still returns the row (so the caller can SEE they applied), but
    /// with no ciphertext they can decrypt (`nameNeedsBackfill == true`, no member plaintext).
    private func pendingRow(category: ClickCategory = .school, count: Int = 1) -> MyClickRow {
        MyClickRow(clickID: UUID(), nameCiphertextBase64: nil, nameNeedsBackfill: true,
                   category: category, canCapture: false, isAdmin: false,
                   state: .pending, memberCount: count)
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

    // MARK: - Migration 0134 — the server-visible name takes precedence (ADR-0063 §3.6)

    /// A Click that carries a SERVER-VISIBLE name shows THAT name, without decrypting anything. This
    /// is the precedence rule the whole two-names design rests on: where a readable name exists, it IS
    /// the Click's name, on every surface. ADR-0063 §3.6 requires this to land WITH the migration —
    /// until it does, a Click renamed from a console goes on showing its old sealed name on a phone,
    /// which is the exact drift precedence exists to prevent.
    func test_serverVisibleName_winsOverTheSealedName_andSkipsDecrypt() async {
        var published = row("Sealed Old Name")
        published = MyClickRow(clickID: published.clickID,
                               nameCiphertextBase64: published.nameCiphertextBase64,
                               nameNeedsBackfill: false,
                               nameServerVisible: "Grade 3 Photos",
                               nameServerVisibleIsSet: true,
                               category: .school, canCapture: false, isAdmin: true,
                               state: .active, memberCount: 1)
        let api = FakeClicksApi(); api.result = .success([published])
        var decryptCalls = 0
        let m = ClicksListModel(api: api, decryptName: { r in
            decryptCalls += 1
            return r.nameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        })
        await m.load()
        XCTAssertEqual(resolvedNames(m), ["Grade 3 Photos"],
                       "where a readable name exists it IS the Click's name — the sealed one does not win")
        XCTAssertEqual(decryptCalls, 0,
                       "a Click with a readable name does not need the group key to show its name")
    }

    /// The other half, and the one that keeps the decision scoped: a Click with NO server-visible name
    /// resolves exactly as it always has. Every Click in existence is in this state, so this is the
    /// path that must not move.
    func test_noServerVisibleName_stillDecryptsTheSealedName() async {
        let api = FakeClicksApi(); api.result = .success([row("Greenfield 3B")])
        let m = ClicksListModel(api: api, decryptName: { r in
            r.nameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        })
        await m.load()
        XCTAssertFalse(m.clicks[0].nameServerVisibleIsSet)
        XCTAssertEqual(resolvedNames(m), ["Greenfield 3B"])
    }

    /// A set-but-BLANK readable name can only come from a hand-edited row — both RPCs refuse blank —
    /// and an empty name would render as nothing. It falls through to the sealed name rather than
    /// blanking the Click: fail-closed, not fail-silent.
    func test_blankServerVisibleName_fallsThroughToTheSealedName() async {
        let base = row("Greenfield 3B")
        let blank = MyClickRow(clickID: base.clickID,
                               nameCiphertextBase64: base.nameCiphertextBase64,
                               nameNeedsBackfill: false,
                               nameServerVisible: "   ",
                               nameServerVisibleIsSet: true,
                               category: .peer, canCapture: false, isAdmin: true,
                               state: .active, memberCount: 1)
        let api = FakeClicksApi(); api.result = .success([blank])
        let m = ClicksListModel(api: api, decryptName: { r in
            r.nameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        })
        await m.load()
        XCTAssertEqual(resolvedNames(m), ["Greenfield 3B"],
                       "a blank published name must not blank the Click — fall through to the sealed name")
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

    // MARK: - Awaiting approval (pending memberships) — Carl's feedback #2

    /// A PENDING membership shows up in the list, separated from the active rows. The model exposes the
    /// split so the view, the count, and the empty state all agree.
    func test_pendingMembership_isListedSeparately_fromActive() async {
        let api = FakeClicksApi()
        api.result = .success([row("Greenfield 3B"), pendingRow()])
        let m = model(api: api)
        await m.load()
        XCTAssertEqual(m.activeClicks.count, 1, "the decryptable active Click is openable")
        XCTAssertEqual(m.pendingClicks.count, 1, "the pending request appears as an awaiting-approval row")
        XCTAssertEqual(m.activeClicks.first.map { resolvedName(m, $0) }, "Greenfield 3B")
    }

    /// A pending Click holds no group key, so its name can't decrypt — the model serves an honest
    /// kind title rather than a blank or a leaked name (fail-closed).
    func test_pendingClick_nameResolvesToKindTitle_notALeakedName() async {
        let api = FakeClicksApi()
        let pending = pendingRow(category: .peer)
        api.result = .success([pending])
        // The decrypt seam ALWAYS fails for a pending Click (no group key held).
        let m = ClicksListModel(api: api, decryptName: { _ in nil })
        await m.load()
        let shown = m.displayName(forClick: pending.clickID)
        XCTAssertEqual(shown, ClickNameCache.pendingKindTitle(for: .peer),
                       "the pending name is an honest kind title, never a real name or raw id")
    }

    /// ITEM 1 — a pending Click the user joined via a NAMED invite link shows the REAL (link-carried)
    /// name, not the opaque id-stub. The link name was stashed locally at join time (server-blind); the
    /// model prefers it for a pending row. The decrypt seam still fails (no group key) — the name comes
    /// purely from the local stash.
    func test_pendingClick_withStashedLinkName_showsRealName_notIdStub() async {
        let api = FakeClicksApi()
        let pending = pendingRow()
        api.result = .success([pending])
        // No group key → decrypt fails; the stash carries the link-carried friendly name.
        let m = ClicksListModel(api: api, decryptName: { _ in nil },
                                pendingClickName: { id in id == pending.clickID ? "Greenfield 3B" : nil })
        await m.load()
        XCTAssertEqual(m.displayName(forClick: pending.clickID), "Greenfield 3B",
                       "a pending Click joined via a named link shows the real name, not the id-stub")
    }

    /// ITEM 1 — with NO stashed link name (an old token-only link), a pending Click falls back to the
    /// honest kind title, never a blank or raw id fragment.
    func test_pendingClick_noStashedLinkName_fallsBackToKindTitle() async {
        let api = FakeClicksApi()
        let pending = pendingRow(category: .school)
        api.result = .success([pending])
        let m = ClicksListModel(api: api, decryptName: { _ in nil }, pendingClickName: { _ in nil })
        await m.load()
        XCTAssertEqual(m.displayName(forClick: pending.clickID),
                       ClickNameCache.pendingKindTitle(for: .school),
                       "no link name → the honest kind title, never a blank or raw id")
    }

    /// ITEM 1 — once a Click's canonical name DECRYPTS (admitted, group key held), the model drops the
    /// now-redundant link-name stash so a later rename can't be shadowed by the stale stash.
    func test_resolvedName_clearsTheStashedPendingName() async {
        let api = FakeClicksApi()
        let admitted = row("Greenfield 3B")   // a decryptable, active row (admitted)
        api.result = .success([admitted])
        var cleared: [UUID] = []
        let m = ClicksListModel(
            api: api,
            decryptName: { r in r.nameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } } },
            pendingClickName: { _ in "stale stash" },
            clearPendingClickName: { cleared.append($0) })
        await m.load()
        XCTAssertEqual(resolvedNames(m), ["Greenfield 3B"], "the canonical decrypted name wins")
        XCTAssertEqual(cleared, [admitted.clickID], "the redundant link-name stash is dropped once the real name resolves")
    }

    /// The pending row is NON-OPENABLE by construction: the model classifies it as pending (never
    /// active), so the view renders it as a status row, not a `NavigationLink` into the detail. This
    /// asserts the structural guarantee the view relies on — a pending Click never appears in
    /// `activeClicks` (the only collection the view makes openable).
    func test_pendingClick_isNeverInTheOpenableActiveSet() async {
        let api = FakeClicksApi()
        let pending = pendingRow()
        api.result = .success([pending])
        let m = model(api: api)
        await m.load()
        XCTAssertTrue(m.activeClicks.isEmpty, "a pending Click is never openable")
        XCTAssertEqual(m.pendingClicks.map(\.clickID), [pending.clickID])
    }

    /// A pending Click must NOT trigger the member-only legacy backfill (it would seal under a key the
    /// caller doesn't hold and call the member-gated `update_click`). The backfill seam stays untouched.
    func test_pendingClick_doesNotTriggerMemberOnlyBackfill() async {
        let api = FakeClicksApi()
        api.result = .success([pendingRow()])
        var backfillCalls = 0
        let m = ClicksListModel(api: api, decryptName: { _ in nil },
                                backfillName: { _ in backfillCalls += 1; return nil })
        await m.load()
        XCTAssertEqual(backfillCalls, 0, "no member-only write is attempted for a Click you only asked to join")
    }

    /// A family Click is never surfaced as a pending row (it's auto-joined plumbing, filtered out of
    /// both slices), so the family Click stays hidden in either state.
    func test_familyClick_isHiddenFromBothActiveAndPending() async {
        let api = FakeClicksApi()
        api.result = .success([
            row("server-name", category: .family),
            row("Greenfield 3B")
        ])
        let m = model(api: api)
        await m.load()
        XCTAssertEqual(m.activeClicks.map { resolvedName(m, $0) }, ["Greenfield 3B"])
        XCTAssertTrue(m.pendingClicks.isEmpty)
    }

    /// The empty state holds only when BOTH slices are empty — a sole pending request is not "no Clicks".
    func test_pendingOnly_isNotTreatedAsEmpty() async {
        let api = FakeClicksApi()
        api.result = .success([pendingRow()])
        let m = model(api: api)
        await m.load()
        XCTAssertTrue(m.activeClicks.isEmpty)    // no active rows
        XCTAssertEqual(m.pendingClicks.count, 1) // but one pending — the screen isn't empty
    }

    /// The decrypted name of one Click row, via the model surface the view reads.
    private func resolvedName(_ m: ClicksListModel, _ row: MyClickRow) -> String? {
        m.displayName(forClick: row.clickID)
    }

    // MARK: - FIX B: reload-on-account-switch (the Clicks list re-loads for the switched-in account)

    /// THE BUG. The DEBUG dev-switcher re-points crypto + auth + roster on a switch, but the Clicks list
    /// did NOT re-load — a switched-in account saw the PREVIOUS account's stale/empty list though
    /// `list_my_clicks` returns its own Clicks server-side.
    ///
    /// THE FIX is a published generation the view observes (`ViewfinderModel.localRosterGeneration`), the
    /// SAME signal `RosterListView` already uses for BUG 2; on a bump the view re-runs `reload()` →
    /// `model.load()`. This test proves the model half: a second `load()` (what the bumped `.onChange`
    /// triggers) RE-FETCHES from the API and reflects the now-active account's DIFFERENT Clicks — no
    /// stale window. Two `load()` calls hit the API twice; the resolved list swaps from account A's to B's.
    func test_load_reFetches_soASwitchedInAccountSeesItsOwnClicks() async {
        let api = FakeClicksApi()
        // Account A's Clicks.
        api.result = .success([row("Greenfield 3B")])
        let m = model(api: api)
        await m.load()
        XCTAssertEqual(resolvedNames(m), ["Greenfield 3B"])
        XCTAssertEqual(api.loadCount, 1)

        // The switch happens: auth/crypto/roster re-pointed to account B; `list_my_clicks` now returns
        // B's Clicks. The bumped generation drives the view to re-run `load()`.
        api.result = .success([row("Saturday football"), row("Cricket carpool")])
        await m.load()

        // The list re-loaded for the NEW account — B's Clicks, not A's; the API was hit again.
        XCTAssertEqual(api.loadCount, 2, "a switch re-fetches; the list is not served from a stale cache")
        XCTAssertEqual(Set(resolvedNames(m)), ["Saturday football", "Cricket carpool"],
                       "the switched-in account sees ITS OWN Clicks, not the previous account's")
    }

    /// The reload-on-switch is fail-soft like every other load: if B's fetch blips, the model keeps A's
    /// last-good list and surfaces the error — it never blanks mid-switch (a switch can't lose the screen).
    func test_load_onSwitch_keepsLastGoodList_onTransientFailure() async {
        let api = FakeClicksApi()
        api.result = .success([row("Greenfield 3B")])
        let m = model(api: api)
        await m.load()

        api.result = .failure(URLError(.timedOut))
        await m.load()
        XCTAssertEqual(resolvedNames(m), ["Greenfield 3B"], "a blip mid-switch keeps the last-good list")
        XCTAssertNotNil(m.errorMessage)
    }
}
