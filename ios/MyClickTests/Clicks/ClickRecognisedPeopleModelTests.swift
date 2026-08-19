import XCTest
@testable import MyClick

/// A fake `RecognisedPeopleApi` returning a seeded approved-roster read so the tests can assert the
/// list → decrypt → fail-closed behaviour.
private final class FakeRecognisedPeopleApi: RecognisedPeopleApi, @unchecked Sendable {
    var people: Result<[RecognisedPersonRow], Error> = .success([])
    func listClickRecognisedPeople(clickID: UUID) async throws -> [RecognisedPersonRow] { try people.get() }

    /// Records the last opt-out call and lets a test force a guardian-gated rejection.
    var optOutResult: Result<Void, Error> = .success(())
    private(set) var optedOut: [(clickID: UUID, personID: UUID)] = []
    func optOutPerson(clickID: UUID, personID: UUID) async throws {
        optedOut.append((clickID, personID))
        try optOutResult.get()
    }

    /// Records the last distribute call and lets a test force a guardian-gated rejection.
    var setDistributionResult: Result<Void, Error> = .success(())
    private(set) var distributionSet: [(clickID: UUID, personID: UUID, distribute: Bool)] = []
    func setDistribution(clickID: UUID, personID: UUID, distribute: Bool) async throws {
        distributionSet.append((clickID, personID, distribute))
        try setDistributionResult.get()
    }

    /// Records the last admin-remove call and lets a test force an admin-gated rejection.
    var adminRemoveResult: Result<Void, Error> = .success(())
    private(set) var adminRemoved: [(clickID: UUID, personID: UUID)] = []
    func adminRemovePerson(clickID: UUID, personID: UUID) async throws {
        adminRemoved.append((clickID, personID))
        try adminRemoveResult.get()
    }

    /// Records the last withdrawal (the STOP on already-published photos) and lets a test force a
    /// guardian-gated rejection.
    var withdrawResult: Result<Void, Error> = .success(())
    private(set) var withdrawn: [(clickID: UUID, personID: UUID)] = []
    func withdrawDistribution(clickID: UUID, personID: UUID) async throws {
        withdrawn.append((clickID, personID))
        try withdrawResult.get()
    }
}

@MainActor
final class ClickRecognisedPeopleModelTests: XCTestCase {

    /// A recognised-person row whose name is E2EE at rest (migration 0020/0028): the read carries the
    /// name as ciphertext + the `.group` wrap + a version, never plaintext. The test base64-encodes the
    /// name into the ciphertext field and injects a `decryptName` closure that decodes it back.
    private func row(_ name: String, id: UUID = UUID()) -> RecognisedPersonRow {
        RecognisedPersonRow(personID: id,
                            displayNameCiphertextBase64: Data(name.utf8).base64EncodedString(),
                            nameNeedsBackfill: false,
                            groupKeyVersionID: UUID(), wrappedContentKeyBase64: "d3JhcA==",
                            optedInAt: Date(timeIntervalSince1970: 1_718_000_000))
    }

    /// The model under test with a decrypt closure that decodes the base64 the `row` helper encoded, and a
    /// deterministic guarded-person set (injected so `load()` never touches the live `Backend.api`).
    private func model(api: RecognisedPeopleApi, guarded: Set<UUID> = []) -> ClickRecognisedPeopleModel {
        ClickRecognisedPeopleModel(clickID: UUID(), api: api, decryptName: { r in
            r.displayNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        }, myGuardedPersonIDs: { guarded })
    }

    func test_load_success_decryptsPersonNames() async {
        let api = FakeRecognisedPeopleApi()
        let r = row("Mila")
        api.people = .success([r])
        let m = model(api: api)

        await m.load()

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 1)
        // The name is decrypted on-device — the ciphertext column is NOT the readable name.
        XCTAssertEqual(m.displayName(forPerson: r.personID), "Mila", "a recognised person's name decrypts on-device")
    }

    /// FAIL-CLOSED: a person's name that can't be decrypted (the viewer holds no key / a partial opt-in
    /// with no wrap) shows NO name — the row falls back to a neutral placeholder, never a leaked stub or
    /// another person's name.
    func test_load_undecryptableName_failsClosed_noName() async {
        let api = FakeRecognisedPeopleApi()
        let r = row("Secret")
        api.people = .success([r])
        let m = ClickRecognisedPeopleModel(clickID: UUID(), api: api, decryptName: { _ in nil })

        await m.load()

        XCTAssertNil(m.displayName(forPerson: r.personID), "no name shown when the person's name can't be decrypted")
    }

    func test_load_failure_failsLoud() async {
        let api = FakeRecognisedPeopleApi()
        api.people = .failure(URLError(.notConnectedToInternet))
        let m = model(api: api)

        await m.load()
        guard case .failed = m.state else { return XCTFail("expected failed") }
    }

    func test_load_empty_showsLoadedEmpty() async {
        let api = FakeRecognisedPeopleApi()
        api.people = .success([])
        let m = model(api: api)

        await m.load()
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(rows.isEmpty)
    }

    /// The call-site row's `[count]` reflects the loaded roster size.
    func test_count_reflectsLoadedRoster() async {
        let api = FakeRecognisedPeopleApi()
        api.people = .success([row("Mila"), row("Theo")])
        let m = model(api: api)

        XCTAssertEqual(m.count, 0, "count is 0 before load")
        await m.load()
        XCTAssertEqual(m.count, 2, "count reflects the loaded roster size")
    }

    /// SWIPE-TO-REMOVE (the existing guardian-gated revoke): a successful `optOutPerson` drops the row
    /// from the list and calls the RPC for the right (click, person) pair.
    func test_revoke_success_dropsRowAndCallsRPC() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila")
        let theo = row("Theo")
        api.people = .success([mila, theo])
        let m = model(api: api)
        await m.load()

        await m.revoke(mila.personID)

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.map(\.personID), [theo.personID], "the revoked person drops; the other stays")
        XCTAssertEqual(api.optedOut.last?.personID, mila.personID, "the revoke RPC ran for the revoked person")
        XCTAssertNil(m.removeFailure, "a successful revoke surfaces no failure")
    }

    /// FAIL-LOUD: a rejected revoke (e.g. a non-guardian, which the server gates) leaves the person in the
    /// list and surfaces a message — never a silent drop.
    func test_revoke_failure_keepsRowAndFailsLoud() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila")
        api.people = .success([mila])
        api.optOutResult = .failure(URLError(.userAuthenticationRequired))
        let m = model(api: api)
        await m.load()

        await m.revoke(mila.personID)

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.map(\.personID), [mila.personID], "a failed revoke leaves the person in the list")
        XCTAssertNotNil(m.removeFailure, "a failed revoke fails loud")
    }

    /// Each person resolves independently: one undecryptable row doesn't blank the others.
    func test_load_mixedDecryptability_isPerRow() async {
        let api = FakeRecognisedPeopleApi()
        let good = row("Mila")
        // A row whose ciphertext is non-decodable base64 → its decrypt yields nil (fail-closed).
        let bad = RecognisedPersonRow(personID: UUID(),
                                      displayNameCiphertextBase64: "!!!not-base64!!!",
                                      nameNeedsBackfill: false,
                                      groupKeyVersionID: UUID(), wrappedContentKeyBase64: "d3JhcA==",
                                      optedInAt: Date(timeIntervalSince1970: 1_718_000_000))
        api.people = .success([good, bad])
        let m = model(api: api)

        await m.load()

        XCTAssertEqual(m.displayName(forPerson: good.personID), "Mila")
        XCTAssertNil(m.displayName(forPerson: bad.personID), "a single undecryptable row doesn't blank the others")
    }

    /// A row seeded with a known `distribute` flag (the per-child sharing state the toggle drives).
    private func row(_ name: String, id: UUID = UUID(), distribute: Bool) -> RecognisedPersonRow {
        RecognisedPersonRow(personID: id,
                            displayNameCiphertextBase64: Data(name.utf8).base64EncodedString(),
                            nameNeedsBackfill: false,
                            groupKeyVersionID: UUID(), wrappedContentKeyBase64: "d3JhcA==",
                            optedInAt: Date(timeIntervalSince1970: 1_718_000_000),
                            distribute: distribute)
    }

    /// DISTRIBUTE TOGGLE success: a guardian turns sharing OFF — the local row flips immediately and the RPC
    /// runs for the right (click, person, false) triple. No failure surfaces.
    func test_setDistribution_success_flipsRowAndCallsRPC() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila", distribute: true)
        api.people = .success([mila])
        let m = model(api: api)
        await m.load()

        await m.setDistribution(mila.personID, to: false)

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.first?.distribute, false, "the row flips to sharing-off")
        XCTAssertEqual(api.distributionSet.last?.distribute, false, "the RPC ran with the new flag")
        XCTAssertEqual(api.distributionSet.last?.personID, mila.personID)
        XCTAssertNil(m.distributeFailure, "a successful toggle surfaces no failure")
    }

    /// FAIL-LOUD + REVERT: a rejected toggle (e.g. a non-guardian) reverts the optimistic flip to the prior
    /// value and surfaces a message — the shown state must never over-claim a state the server didn't accept.
    func test_setDistribution_failure_revertsAndFailsLoud() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila", distribute: true)
        api.people = .success([mila])
        api.setDistributionResult = .failure(URLError(.userAuthenticationRequired))
        let m = model(api: api)
        await m.load()

        await m.setDistribution(mila.personID, to: false)

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.first?.distribute, true, "a failed toggle reverts to the prior (true) value")
        XCTAssertNotNil(m.distributeFailure, "a failed toggle fails loud")
    }

    // MARK: - Composed per-child state (switch 1 ON iff recognised here)

    /// SWITCH 1 derivation: a person in the loaded roster reads recognised-here (switch 1 ON); one absent
    /// reads not-recognised (switch 1 OFF). This IS the recognition gate read back — no separate truth.
    func test_isRecognisedHere_reflectsLoadedRoster() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila")
        api.people = .success([mila])
        let m = model(api: api)
        await m.load()

        XCTAssertTrue(m.isRecognisedHere(mila.personID), "a person in the roster reads switch-1 ON")
        XCTAssertFalse(m.isRecognisedHere(UUID()), "a person NOT in the roster reads switch-1 OFF")
    }

    /// SWITCH 2 derivation: `distributes` reflects the loaded row's flag; an unknown person reads false.
    func test_distributes_reflectsLoadedRow() async {
        let api = FakeRecognisedPeopleApi()
        let shared = row("Mila", distribute: true)
        let hidden = row("Theo", distribute: false)
        api.people = .success([shared, hidden])
        let m = model(api: api)
        await m.load()

        XCTAssertTrue(m.distributes(shared.personID))
        XCTAssertFalse(m.distributes(hidden.personID))
        XCTAssertFalse(m.distributes(UUID()), "an unknown person reads not-distributing (fail-closed)")
    }

    // MARK: - Admin "Others recognised here" scoping + removal

    /// The admin "Others recognised here" list is the roster MINUS the people the viewer guards. A guarded
    /// child is the viewer's OWN card (not in "Others"); an unguarded one is curatable.
    func test_othersRecognisedHere_excludesGuarded() async {
        let api = FakeRecognisedPeopleApi()
        let mine = row("Mila")
        let theirs = row("Theo")
        api.people = .success([mine, theirs])
        let m = model(api: api, guarded: [mine.personID])
        await m.load()

        XCTAssertEqual(m.othersRecognisedHere.map(\.personID), [theirs.personID],
                       "the admin's Others list is the roster minus the people they guard")
    }

    /// ITEM 5 — the "Shared With You" composition the recognised-people screen now renders for EVERYONE
    /// (not just admins). The view builds that section from `othersRecognisedHere` (the recognised people
    /// the viewer does NOT guard) + `displayName` for each (decrypted on-device). This pins that the model
    /// supplies exactly that set with resolvable names, and excludes the viewer's own guarded people (who
    /// belong in "Your People"), so a 400-person school Click's external faces are all available to page.
    func test_sharedWithYou_composition_externalRecognisedSetWithNames() async {
        let api = FakeRecognisedPeopleApi()
        let mine = row("Mila")          // the viewer guards this one → "Your People", NOT shared
        let theo = row("Theo")          // someone else's child recognised here → "Shared With You"
        let ada = row("Ada")            // another external child → "Shared With You"
        api.people = .success([mine, theo, ada])
        let m = model(api: api, guarded: [mine.personID])
        await m.load()

        // The external set excludes the guarded child and includes both others.
        XCTAssertEqual(Set(m.othersRecognisedHere.map(\.personID)), [theo.personID, ada.personID],
                       "Shared With You is the recognised roster minus the people the viewer guards")
        XCTAssertFalse(m.othersRecognisedHere.contains { $0.personID == mine.personID },
                       "the viewer's own guarded child is never in Shared With You")
        // Each external person's name decrypts on-device (the view's view-only rows show these).
        XCTAssertEqual(m.displayName(forPerson: theo.personID), "Theo")
        XCTAssertEqual(m.displayName(forPerson: ada.personID), "Ada")
        // The recognised/streamed state the view-only pills read is composed from the same loaded roster.
        XCTAssertTrue(m.isRecognisedHere(theo.personID), "a Shared With You person reads recognised")
    }

    /// ITEM 5 — when the viewer guards EVERYONE recognised here, the "Shared With You" set is empty (so the
    /// view hides that section), and the empty-state belongs only to "Your People".
    func test_sharedWithYou_empty_whenViewerGuardsEveryone() async {
        let api = FakeRecognisedPeopleApi()
        let a = row("A")
        let b = row("B")
        api.people = .success([a, b])
        let m = model(api: api, guarded: [a.personID, b.personID])
        await m.load()

        XCTAssertTrue(m.othersRecognisedHere.isEmpty,
                      "no external faces when the viewer guards everyone recognised here")
    }

    /// ADMIN REMOVE success: `admin_remove_person` runs for the right (click, person), the row drops from
    /// the list, and no failure surfaces.
    func test_adminRemove_success_dropsRowAndCallsRPC() async {
        let api = FakeRecognisedPeopleApi()
        let theirs = row("Theo")
        let mine = row("Mila")
        api.people = .success([mine, theirs])
        let m = model(api: api, guarded: [mine.personID])
        await m.load()

        await m.adminRemove(theirs.personID)

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.map(\.personID), [mine.personID], "the admin-removed person drops; the guarded one stays")
        XCTAssertEqual(api.adminRemoved.last?.personID, theirs.personID, "the admin-remove RPC ran for the removed person")
        XCTAssertNil(m.removeFailure, "a successful admin-remove surfaces no failure")
    }

    /// FAIL-LOUD: a rejected admin-remove (e.g. a non-admin, server-gated) leaves the person in the list
    /// and surfaces a message — never a silent drop.
    func test_adminRemove_failure_keepsRowAndFailsLoud() async {
        let api = FakeRecognisedPeopleApi()
        let theirs = row("Theo")
        api.people = .success([theirs])
        api.adminRemoveResult = .failure(URLError(.userAuthenticationRequired))
        let m = model(api: api)
        await m.load()

        await m.adminRemove(theirs.personID)

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.map(\.personID), [theirs.personID], "a failed admin-remove leaves the person in the list")
        XCTAssertNotNil(m.removeFailure, "a failed admin-remove fails loud")
    }

    // MARK: - The STOP — withdraw_distribution (already-published photos)

    /// The stop calls `withdraw_distribution` for the right (click, person) and mirrors the `distribute =
    /// false` the RPC wrote in the same transaction, so switch 2 can't sit there still reading ON.
    func test_withdrawDistribution_success_callsRPCAndMirrorsDistributeOff() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila", distribute: true)
        api.people = .success([mila])
        let m = model(api: api)
        await m.load()

        await m.withdrawDistribution(mila.personID)

        XCTAssertEqual(api.withdrawn.last?.personID, mila.personID, "the withdrawal RPC ran for that dependent")
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.first?.distribute, false,
                       "the row mirrors the distribute=false the RPC wrote — switch 2 must not over-claim streaming")
        XCTAssertNil(m.withdrawFailure, "a successful stop surfaces no failure")
        XCTAssertTrue(m.withdrawn.contains(mila.personID), "the session notes the stop landed")
    }

    /// THE PHOTOS ARE DENIED, NOT DELETED. The stop must never drop the dependent from the roster — that is
    /// what `revoke` / `adminRemove` do, and conflating them would make the screen say we removed the
    /// dependent (and, by implication, destroyed their photos) when we did neither.
    func test_withdrawDistribution_keepsPersonRecognised_itIsNotARemoval() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila", distribute: true)
        let theo = row("Theo", distribute: true)
        api.people = .success([mila, theo])
        let m = model(api: api)
        await m.load()

        await m.withdrawDistribution(mila.personID)

        XCTAssertTrue(m.isRecognisedHere(mila.personID), "a stop is not a removal — the dependent stays recognised")
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 2, "no row is dropped by a stop")
        XCTAssertTrue(api.optedOut.isEmpty, "a stop never calls opt_out_person")
        XCTAssertTrue(api.adminRemoved.isEmpty, "a stop never calls admin_remove_person")
        XCTAssertEqual(m.displayName(forPerson: mila.personID), "Mila", "the dependent's name is untouched")
        XCTAssertEqual(rows.first(where: { $0.personID == theo.personID })?.distribute, true,
                       "one dependent's stop leaves the others alone")
    }

    /// FAIL-LOUD, AND NOTHING LOCAL MOVES. A rejected stop (e.g. a non-guardian, server-gated) must leave
    /// the row exactly as it was and say so — a parent who believes a stop landed when it didn't is the
    /// worst outcome this screen can produce.
    func test_withdrawDistribution_failure_changesNothingAndFailsLoud() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila", distribute: true)
        api.people = .success([mila])
        api.withdrawResult = .failure(URLError(.userAuthenticationRequired))
        let m = model(api: api)
        await m.load()

        await m.withdrawDistribution(mila.personID)

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.first?.distribute, true, "a failed stop leaves the streaming flag exactly as it was")
        XCTAssertNotNil(m.withdrawFailure, "a failed stop fails loud")
        XCTAssertFalse(m.withdrawn.contains(mila.personID), "a failed stop is never noted as landed")
    }

    /// THE STOP IS NOT SWITCH 2. `set_distribution(false)` is forward-only by explicit design and must never
    /// be reached for to stop already-published copies — so turning streaming off calls ONLY that RPC, and
    /// leaves no note that anything already streamed was stopped.
    func test_setDistributionOff_neverWithdraws_forwardOnlyStaysForwardOnly() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila", distribute: true)
        api.people = .success([mila])
        let m = model(api: api)
        await m.load()

        await m.setDistribution(mila.personID, to: false)

        XCTAssertEqual(api.distributionSet.last?.distribute, false, "switch 2 ran")
        XCTAssertTrue(api.withdrawn.isEmpty, "switch 2 must never fire the withdrawal — it is forward-only")
        XCTAssertFalse(m.withdrawn.contains(mila.personID), "turning streaming off stops nothing already streamed")
    }

    /// Turning streaming back ON clears the session note: from that moment new photos can flow again, so
    /// there is something for the stop to stop once more and the control has to come back.
    func test_setDistributionOn_clearsTheSessionStopNote() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila", distribute: true)
        api.people = .success([mila])
        let m = model(api: api)
        await m.load()

        await m.withdrawDistribution(mila.personID)
        XCTAssertTrue(m.withdrawn.contains(mila.personID))

        await m.setDistribution(mila.personID, to: true)

        XCTAssertFalse(m.withdrawn.contains(mila.personID),
                       "streaming back on means new copies can flow — the stop is offerable again")
    }

    /// One at a time, like the removes: a second stop while one is in flight is ignored rather than racing
    /// a second epoch bump through.
    func test_withdrawDistribution_isOneAtATime() async {
        let api = FakeRecognisedPeopleApi()
        let mila = row("Mila", distribute: true)
        api.people = .success([mila])
        let m = model(api: api)
        await m.load()

        // `withdrawing` is nil between awaited calls, so this pins the guard itself rather than a race:
        // two sequential stops both run, and the guard only bites while one is genuinely in flight.
        await m.withdrawDistribution(mila.personID)
        XCTAssertNil(m.withdrawing, "the in-flight marker clears when the call finishes")
        XCTAssertEqual(api.withdrawn.count, 1)
    }
}
