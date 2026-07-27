import XCTest
import CryptoKit
import RecognitionKit
@testable import MyClick

// MARK: - Shared test doubles for the recognition-union backend-roster path
//
// These are deliberately small and internal so BOTH `BackendRosterProviderTests` (the provider's own
// contract) and `ViewfinderModelTests` (the model filling its snapshot from the provider) drive the
// same deterministic seams instead of the live `CryptoCore` + Secure Enclave + auth session + GPS.

/// An in-memory `AccountIDProviding` — "am I signed in, and as whom?". `nil` models signed-out.
final class FakeAccountIDs: AccountIDProviding {
    let id: UUID?
    init(id: UUID?) { self.id = id }
    func currentAccountID() async -> UUID? { id }
}

/// A `MembershipListing` double: returns primed `MyClickRow`s, or throws (the transport-fault path).
struct FakeMemberships: MembershipListing {
    struct ListFailed: Error, Equatable {}
    let result: Result<[MyClickRow], Error>
    init(_ rows: [MyClickRow]) { self.result = .success(rows) }
    init(failure: Error) { self.result = .failure(failure) }
    func listMyClicks() async throws -> [MyClickRow] {
        switch result { case .success(let r): return r; case .failure(let e): throw e }
    }
}

/// A `PremisesListing` double: returns primed `PremisesRow`s, or throws (the premises-read fault path).
struct FakePremises: PremisesListing {
    struct ListFailed: Error, Equatable {}
    let result: Result<[PremisesRow], Error>
    init(_ rows: [PremisesRow] = []) { self.result = .success(rows) }
    init(failure: Error) { self.result = .failure(failure) }
    func listMyPremises() async throws -> [PremisesRow] {
        switch result { case .success(let r): return r; case .failure(let e): throw e }
    }
}

/// A `LocationResolving` double: hands back a SEEDED coordinate (or `nil` for "no fix" / location off).
/// The geo half is sim-testable truth, and this is how a seeded position is injected.
struct FakeLocation: LocationResolving {
    let coordinate: GeoCoordinate?
    /// Model iOS "Precise Location" OFF (`reducedAccuracy`): the coarse fix can never match a
    /// house-sized geofence, so the union surfaces `.preciseLocationOff`. Defaults OFF.
    var reducedAccuracy: Bool = false
    var isAuthorized: Bool { coordinate != nil }
    var hasReducedAccuracy: Bool { reducedAccuracy }
    func requestAuthorizationIfNeeded(hasPremisesGatedClick: Bool) {}
    func startUpdating() {}
    func stopUpdating() {}
    func currentCoordinate() -> GeoCoordinate? { coordinate }
    // No-op recompute hook (#455): the static double never delivers a "second" fix, so it has nothing to
    // fire. `MovingFakeLocation` below exercises the cold-open-then-fix sequence the edge exists for.
    var onCoordinateUpdate: (@Sendable () -> Void)?
}

/// A `LocationResolving` double that models the COLD-OPEN-THEN-FIX sequence the recompute edge exists
/// for (#455): `currentCoordinate()` returns `nil` on the FIRST read (no fix yet — the union fails
/// closed `.outOfPremises`), then the seeded INSIDE coordinate on every read after. A class so the
/// "have I been read once?" flag is reference-shared between the provider's two reads (the cold pass and
/// the post-fix re-run); thread-safe via a lock since `LocationResolving` is `Sendable`.
final class MovingFakeLocation: LocationResolving, @unchecked Sendable {
    private let afterFix: GeoCoordinate
    private var lock = NSLock()
    private var reads = 0
    private var hook: (@Sendable () -> Void)?
    init(afterFix: GeoCoordinate) { self.afterFix = afterFix }
    var isAuthorized: Bool { true }
    func requestAuthorizationIfNeeded(hasPremisesGatedClick: Bool) {}
    func startUpdating() {}
    func stopUpdating() {}
    func currentCoordinate() -> GeoCoordinate? {
        lock.lock(); defer { lock.unlock() }
        defer { reads += 1 }
        return reads == 0 ? nil : afterFix   // first read: no fix; after the fix lands: inside the polygon
    }
    var onCoordinateUpdate: (@Sendable () -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return hook }
        set { lock.lock(); hook = newValue; lock.unlock() }
    }
}

/// A `RosterDecrypting` double keyed PER CLICK: each Click id maps to a primed roster or a thrown error
/// (the fail-closed path — including the SIMULATOR's "software identity key can't unwrap a
/// device-Enclave-wrapped group key"). Unlisted Click ids default to a thrown error (fail-closed).
///
/// The result is a `DecryptedRoster`, so a test can ALSO prime per-Click `undecryptablePersonIDs` to
/// exercise the fail-loud aggregation + the subtract-merged-roster safety (#457). The convenience
/// `Result<[UUID: [Data]], Error>` inits keep the legacy union/scope tests unchanged (no undecryptable).
struct FakeDecrypt: RosterDecrypting {
    struct DecryptFailed: Error, Equatable {}
    /// Single-Click convenience: every Click decrypts to the same result (the legacy one-Click tests).
    let uniform: Result<DecryptedRoster, Error>?
    /// Per-Click results for the union tests.
    let perClick: [UUID: Result<DecryptedRoster, Error>]

    init(result: Result<[UUID: [Data]], Error>) {
        self.uniform = result.map { DecryptedRoster(roster: $0) }
        self.perClick = [:]
    }
    init(perClick: [UUID: Result<[UUID: [Data]], Error>]) {
        self.uniform = nil
        self.perClick = perClick.mapValues { $0.map { DecryptedRoster(roster: $0) } }
    }
    /// Fail-loud init (#457): prime each Click with a full `DecryptedRoster` so a test can carry
    /// `undecryptablePersonIDs` alongside the roster.
    init(decrypted perClick: [UUID: Result<DecryptedRoster, Error>]) {
        self.uniform = nil
        self.perClick = perClick
    }

    func decryptRoster(clickID: UUID) async throws -> DecryptedRoster {
        let r = uniform ?? perClick[clickID] ?? .failure(DecryptFailed())
        switch r { case .success(let roster): return roster; case .failure(let e): throw e }
    }
}

/// A `RosterNameSource` backed by a plain dictionary, so the provider's name bridge is exercised without
/// a real `RosterStore`.
struct FakeNames: RosterNameSource {
    let map: [UUID: String]
    func nameByID() -> [UUID: String] { map }
}

/// A `ClickNameDecrypting` double: the chip name is E2EE at rest (migration 0023), so the test
/// `clickRow` helper base64-encodes the plaintext name into `nameCiphertextBase64`; this double
/// decodes it straight back, so the chip-name assertions still read the seeded names. A nil/empty
/// ciphertext (or undecodable) yields nil (fail-closed), exactly like the real seam for a non-member.
struct FakeClickNames: ClickNameDecrypting {
    func openClickName(_ ciphertext: Data?, forClick clickID: UUID) async throws -> String? {
        guard let ciphertext, !ciphertext.isEmpty else { return nil }
        return String(data: ciphertext, encoding: .utf8)
    }
}

/// Build a `MyClickRow` with the union-relevant flags; the rest are filler.
///
/// The chip name is E2EE at rest, so the seeded `name` is base64-encoded into `nameCiphertextBase64`
/// (the new field) and `FakeClickNames` decodes it back on the chip path. The category is `.peer`, NOT
/// `.family`: a `.family` Click resolves its chip name to the fixed `familyClickDisplayName`, which would
/// swallow the seeded name and break the chip-name assertions ("My family"/"Greenfield 3B"/"Good"/"Bad").
/// `.peer` exercises the decrypt seam so the seeded name actually flows through.
///
/// `category` and `streamingEnabled` are defaulted so every pre-existing call site keeps compiling; the C29
/// publish-destination tests pass them to build a `.family` row, or a streaming-on row.
func clickRow(_ id: UUID, name: String = "Click",
              canCapture: Bool = true, state: MembershipState = .active,
              category: ClickCategory = .peer, streamingEnabled: Bool = false) -> MyClickRow {
    MyClickRow(clickID: id, nameCiphertextBase64: Data(name.utf8).base64EncodedString(),
               nameNeedsBackfill: false, category: category,
               canCapture: canCapture, isAdmin: true, state: state, memberCount: 1,
               streamingEnabled: streamingEnabled)
}

/// A unit square polygon from (0,0) to (10,10) in lon/lat, exterior ring closed.
func squarePolygon() -> GeoJSONPolygon {
    GeoJSONPolygon(coordinates: [[[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]])
}

/// A permanent premises row for `clickID` with the given polygon.
func permanentPremises(_ clickID: UUID, polygon: GeoJSONPolygon = squarePolygon()) -> PremisesRow {
    PremisesRow(premisesID: UUID(), clickID: clickID, kind: .permanent, label: "place",
                polygon: polygon, startAt: nil, endAt: nil)
}

/// A permanent premises row with a BLANK (whitespace-only) label — a real premises the user drew but
/// never named. The AN10 companion case: inside this polygon is genuinely HERE, but there is no pin.
func unnamedPremises(_ clickID: UUID, polygon: GeoJSONPolygon = squarePolygon()) -> PremisesRow {
    PremisesRow(premisesID: UUID(), clickID: clickID, kind: .permanent, label: "   ",
                polygon: polygon, startAt: nil, endAt: nil)
}

/// Tests for `BackendRosterProvider` — the source of the camera's recognition roster, now the
/// premises-scoped UNION of the photographer's can_capture Clicks (recognition-union spec §3).
///
/// Three load-bearing contracts:
///   1. **Reconstruction** — a decrypted `personID -> [blob]` map becomes `[EnrolledPerson]` with names
///      from the local cache, templates rebuilt on the base bar (unchanged from before).
///   2. **The union** — N applicable Clicks merge; a person in two Clicks appears once; a failing Click
///      drops out without affecting survivors; the contributing-Click set is correct.
///   3. **Scope + outcome** — memberships + premises + location decide the applicable set, and each input
///      shape maps to the right `RosterOutcome` (incl. the new `.noCaptureClick` / `.outOfPremises`).
///
/// All fail-closed: EVERY failure path yields an EMPTY recognition roster (everyone obscured), never a
/// fallback to the local plaintext roster.
final class BackendRosterProviderTests: XCTestCase {

    private let accountID = UUID()
    private let clickID = UUID()
    private let fixedNow = Date(timeIntervalSince1970: 1_000_000)

    /// A 2048-byte template blob whose Float32 reinterpretation L2-normalises to a known direction, so a
    /// reconstructed `Embedding` can be matched back exactly.
    private func blob(seed: Float) -> Data {
        let values = (0..<Embedding.dimension).map { Float($0 % 5) + seed }
        return try! Embedding(values: values).blob
    }

    /// A single-Click provider over one entitled Click (no premises ⇒ always applicable), the simplest
    /// shape — used by the reconstruction + single-Click fail-closed tests.
    private func provider(decrypt: Result<[UUID: [Data]], Error>,
                          names: [UUID: String] = [:],
                          signedIn: Bool = true,
                          entitled: Bool = true) -> BackendRosterProvider {
        let rows = entitled ? [clickRow(clickID, name: "My family")] : []
        return BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: signedIn ? accountID : nil),
            crypto: FakeDecrypt(result: decrypt),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships(rows),
            premises: FakePremises([]),               // no premises ⇒ unrestricted ⇒ always applicable
            location: FakeLocation(coordinate: nil),  // no fix needed for an unrestricted Click
            names: FakeNames(map: names),
            now: { self.fixedNow })
    }

    // MARK: - (1) reconstruction (unchanged engine contract)

    func test_reconstructs_namesFromCache_templatesFromBlobs() async {
        let personA = UUID(), personB = UUID()
        let a0 = blob(seed: 1), a1 = blob(seed: 2), b0 = blob(seed: 3)
        let snapshot = await provider(
            decrypt: .success([personA: [a0, a1], personB: [b0]]),
            names: [personA: "Ada", personB: "Grace"]).currentRoster()

        guard case .ready = snapshot.outcome else { return XCTFail("expected .ready, got \(snapshot.outcome)") }
        let byID = Dictionary(uniqueKeysWithValues: snapshot.roster.map { ($0.id, $0) })
        XCTAssertEqual(Set(byID.keys), [personA, personB])
        XCTAssertEqual(byID[personA]?.name, "Ada")
        XCTAssertEqual(byID[personB]?.name, "Grace")
        XCTAssertEqual(byID[personA]?.captures.count, 2)
        XCTAssertEqual(byID[personB]?.captures.count, 1)
        for capture in (byID[personA]?.captures ?? []) {
            XCTAssertFalse(capture.occludesEyes)
            XCTAssertFalse(capture.isCorrection)
            XCTAssertNil(capture.variant)
        }
        func matchesSomeSource(_ recovered: Embedding, _ sources: [Data]) -> Bool {
            sources.contains { recovered.cosineSimilarity(to: try! Embedding(blob: $0)) > 0.9999 }
        }
        for e in (byID[personA]?.embeddings ?? []) {
            XCTAssertTrue(matchesSomeSource(e, [a0, a1]))
        }
        XCTAssertTrue(matchesSomeSource(byID[personB]!.embeddings[0], [b0]))
    }

    func test_reconstructs_unknownName_usesNeutralPlaceholder() async {
        let person = UUID()
        let snapshot = await provider(decrypt: .success([person: [blob(seed: 1)]]),
                                      names: [:]).currentRoster()
        guard case .ready = snapshot.outcome else { return XCTFail() }
        let name = snapshot.roster.first?.name
        XCTAssertEqual(name, BackendRosterProvider.unknownNamePlaceholder)
        XCTAssertFalse(name?.isEmpty ?? true)
    }

    func test_reconstructedRoster_isConsumedByTheMatcherUnchanged() async {
        let personA = UUID(), personB = UUID()
        let aBlob = blob(seed: 1.5), bBlob = blob(seed: 9.0)
        let snapshot = await provider(
            decrypt: .success([personA: [aBlob], personB: [bBlob]]),
            names: [personA: "Ada", personB: "Grace"]).currentRoster()
        let matcher = Matcher(threshold: Matcher.defaultThreshold)
        let result = matcher.match(try! Embedding(blob: aBlob), against: snapshot.roster)
        XCTAssertTrue(result.isMatch)
        XCTAssertEqual(result.person?.id, personA)
    }

    // MARK: - (1b) OwnerFamilyRoster — reinstall capture rebuild (#473 captures half)
    //
    // The owner's "My Family" list rebuilds each family person's CAPTURES from the server after a
    // reinstall, reusing the SAME decrypt seam + the SAME `reconstruct` the recognition union uses. These
    // assert the family-Click resolution, the real-capture reconstruction, and the fail-soft contract.

    /// A `.family` MyClickRow (the resolution target). `clickRow` hardcodes `.peer`, so this is its
    /// family-category sibling — only the union-irrelevant `category` differs.
    private func familyClickRow(_ id: UUID, state: MembershipState = .active) -> MyClickRow {
        MyClickRow(clickID: id, nameCiphertextBase64: nil, nameNeedsBackfill: false, category: .family,
                   canCapture: true, isAdmin: true, state: state, memberCount: 1)
    }

    func test_ownerFamilyRoster_rebuildsCapturesFromFamilyClick() async {
        let family = UUID(), peer = UUID()
        let personA = UUID(), personB = UUID()
        let a0 = blob(seed: 1), a1 = blob(seed: 2), b0 = blob(seed: 3)
        // Two entitled Clicks; only the FAMILY one is the source. The peer Click decrypts to a different
        // person who must NOT appear — resolution must pick the family Click, not "any decryptable Click".
        let result = await OwnerFamilyRoster.reconstructedFamilyPersons(
            memberships: FakeMemberships([familyClickRow(family), clickRow(peer, name: "Peers")]),
            crypto: FakeDecrypt(perClick: [
                family: .success([personA: [a0, a1], personB: [b0]]),
                peer: .success([UUID(): [blob(seed: 9)]]),
            ]))
        XCTAssertEqual(Set(result.keys), [personA, personB])
        XCTAssertEqual(result[personA]?.captures.count, 2)   // real count rebuilt from the blobs
        XCTAssertEqual(result[personB]?.captures.count, 1)
    }

    func test_ownerFamilyRoster_noFamilyClick_returnsEmpty() async {
        // A school-/peer-only account has no `.family` Click → nothing to rebuild → empty (fail-soft).
        let result = await OwnerFamilyRoster.reconstructedFamilyPersons(
            memberships: FakeMemberships([clickRow(UUID(), name: "Peers")]),
            crypto: FakeDecrypt(result: .success([UUID(): [blob(seed: 1)]])))
        XCTAssertTrue(result.isEmpty)
    }

    func test_ownerFamilyRoster_decryptFails_returnsEmpty_failSoft() async {
        // The family Click resolves but its roster won't decrypt → empty map (the caller keeps the
        // cloud-only synced state for those persons; never a crash, never a wrong identity).
        let family = UUID()
        let result = await OwnerFamilyRoster.reconstructedFamilyPersons(
            memberships: FakeMemberships([familyClickRow(family)]),
            crypto: FakeDecrypt(perClick: [family: .failure(FakeDecrypt.DecryptFailed())]))
        XCTAssertTrue(result.isEmpty)
    }

    func test_ownerFamilyRoster_membershipReadFails_returnsEmpty_failSoft() async {
        // The membership read throws (transport fault) → empty map, fail-soft.
        let result = await OwnerFamilyRoster.reconstructedFamilyPersons(
            memberships: FakeMemberships(failure: FakeMemberships.ListFailed()),
            crypto: FakeDecrypt(result: .success([:])))
        XCTAssertTrue(result.isEmpty)
    }

    // MARK: - (2) the union: N Clicks, de-dup, drop-failing, contributing set

    /// A person opted into TWO applicable Clicks appears ONCE in the union (de-dup by personID), and the
    /// contributing-Click set names BOTH Clicks.
    func test_union_personInTwoClicks_appearsOnce_contributingSetNamesBoth() async {
        let clickA = UUID(), clickB = UUID()
        let shared = UUID(), onlyB = UUID()
        let sharedBlob = blob(seed: 1), bBlob = blob(seed: 2)
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [
                clickA: .success([shared: [sharedBlob]]),
                clickB: .success([shared: [sharedBlob], onlyB: [bBlob]]),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(clickA, name: "My family"),
                                         clickRow(clickB, name: "Greenfield 3B")]),
            premises: FakePremises([]),                       // both unrestricted ⇒ both applicable
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [shared: "Mila", onlyB: "Theo"]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        guard case .ready(let contributing) = snapshot.outcome else {
            return XCTFail("expected .ready, got \(snapshot.outcome)")
        }
        // The shared person appears exactly once; the union has 2 people total.
        XCTAssertEqual(snapshot.roster.count, 2)
        let mila = snapshot.roster.first { $0.id == shared }
        XCTAssertEqual(mila?.captures.count, 1, "the identical shared slot collapses to one template")
        // Both Clicks contributed at least one person ⇒ both in the chip set.
        XCTAssertEqual(Set(contributing.map(\.clickID)), [clickA, clickB])
        XCTAssertEqual(Set(contributing.map(\.name)), ["My family", "Greenfield 3B"])
    }

    /// THE "RECOGNISING HERE" REGRESSION END-TO-END (the Lauren bug): a person opted into TWO applicable
    /// Clicks with the SAME template and NOBODY else still credits BOTH Clicks in `contributing`, while the
    /// roster the matcher consumes holds EXACTLY ONE person for that id. Before the fix the older Click won
    /// her in the de-dup and the other Click contributed only already-seen blobs, so it vanished from the
    /// chip — confusing the user who correctly expects every Click that contains a recognised person to show.
    func test_union_samePersonIdenticalTemplateInTwoClicks_bothInChip_oneRosterEntry() async {
        let family = UUID(), peer = UUID()
        let lauren = UUID()
        let template = blob(seed: 1)   // the SAME template through both Clicks (de-dups to one slot)
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [
                family: .success([lauren: [template]]),
                peer: .success([lauren: [template]]),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(family, name: "My family"),
                                         clickRow(peer, name: "Lauren & Me")]),
            premises: FakePremises([]),                       // both unrestricted ⇒ both applicable
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [lauren: "Lauren"]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        guard case .ready(let contributing) = snapshot.outcome else {
            return XCTFail("expected .ready, got \(snapshot.outcome)")
        }
        // The matcher roster is de-duped: exactly ONE person, with the single collapsed slot.
        XCTAssertEqual(snapshot.roster.map(\.id), [lauren], "the matcher roster holds exactly one person id")
        XCTAssertEqual(snapshot.roster.first { $0.id == lauren }?.captures.count, 1,
                       "the identical shared slot collapses to one template (no double-count)")
        // BOTH Clicks appear in 'Recognising here' — each genuinely contains Lauren.
        XCTAssertEqual(Set(contributing.map(\.clickID)), [family, peer],
                       "both Clicks contain the recognised person ⇒ both in the contributing chip set")
        XCTAssertEqual(Set(contributing.map(\.name)), ["My family", "Lauren & Me"])
    }

    /// One Click decrypting + one Click FAILING: the survivor forms the roster, the failure drops out,
    /// and the outcome is `.ready` with ONLY the survivor in the contributing set (per-Click fail-closed).
    func test_union_oneClickFails_survivorStands_failureDropsOut() async {
        let good = UUID(), bad = UUID()
        let person = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [
                good: .success([person: [blob(seed: 1)]]),
                bad: .failure(FakeDecrypt.DecryptFailed()),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(good, name: "Good"), clickRow(bad, name: "Bad")]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [person: "Ada"]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        guard case .ready(let contributing) = snapshot.outcome else {
            return XCTFail("a survivor means .ready, got \(snapshot.outcome)")
        }
        XCTAssertEqual(snapshot.roster.map(\.id), [person])
        XCTAssertEqual(contributing.map(\.clickID), [good], "only the survivor is in the chip set")
    }

    /// EVERY applicable Click fails to decrypt (the genuine fault, also the permanent simulator state) ->
    /// EMPTY snapshot, `.decryptFailed`.
    func test_union_everyClickFails_decryptFailed() async {
        let a = UUID(), b = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [
                a: .failure(FakeDecrypt.DecryptFailed()),
                b: .failure(FakeDecrypt.DecryptFailed()),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(a), clickRow(b)]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [:]),
            now: { self.fixedNow })
        let snapshot = await provider.currentRoster()
        XCTAssertEqual(snapshot.roster, [])
        XCTAssertEqual(snapshot.outcome, .decryptFailed)
    }

    // MARK: - (2b) fail-loud: undecryptable enrolment surfaced on the snapshot (#457)

    /// The snapshot CARRIES the cross-Click union of undecryptable persons, alongside a fully-`.ready`
    /// recognition roster. One good person decrypts; one person held-but-undecryptable in the SAME Click
    /// is flagged. Recognition is UNCHANGED — the good person is still recognised — and the bad one rides
    /// in `undecryptablePersonIDs` so the camera can say so out loud instead of silently obscuring it.
    func test_undecryptable_singleClick_readyRosterStillCarriesTheFlaggedPerson() async {
        let click = UUID()
        let good = UUID(), bad = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(decrypted: [
                click: .success(DecryptedRoster(roster: [good: [blob(seed: 1)]],
                                                undecryptablePersonIDs: [bad])),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(click, name: "My family")]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [good: "Mila"]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        // Recognition is UNCHANGED: the good person is recognised; the bad one is NOT in the roster.
        guard case .ready = snapshot.outcome else { return XCTFail("expected .ready, got \(snapshot.outcome)") }
        XCTAssertEqual(snapshot.roster.map(\.id), [good], "the good person is still recognised — additive only")
        // FAIL-LOUD: the undecryptable person is surfaced on the snapshot.
        XCTAssertEqual(snapshot.undecryptablePersonIDs, [bad],
                       "a held-but-undecryptable enrolment is flagged, not silently dropped (#457)")
    }

    /// THE SUBTRACT-MERGED-ROSTER SAFETY (#457): a person undecryptable in Click A but DECRYPTABLE in
    /// Click B is being recognised here, so must NOT be flagged. The provider subtracts everyone present
    /// in the merged recognition roster from the cross-Click undecryptable union. Here `shared` is bad in
    /// A, good in B (so recognised) and must drop out; `onlyBad` is undecryptable in A and decrypts
    /// nowhere, so it stays flagged.
    func test_undecryptable_decryptableInAnotherClick_isNotFlagged() async {
        let clickA = UUID(), clickB = UUID()
        let shared = UUID(), onlyBad = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(decrypted: [
                // Click A: held both, but BOTH would not open here.
                clickA: .success(DecryptedRoster(roster: [:],
                                                 undecryptablePersonIDs: [shared, onlyBad])),
                // Click B: `shared` decrypts cleanly (so she IS recognised); `onlyBad` is absent.
                clickB: .success(DecryptedRoster(roster: [shared: [blob(seed: 1)]],
                                                 undecryptablePersonIDs: [])),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(clickA, name: "My family"),
                                         clickRow(clickB, name: "Greenfield 3B")]),
            premises: FakePremises([]),                       // both unrestricted ⇒ both applicable
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [shared: "Mila"]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        guard case .ready = snapshot.outcome else { return XCTFail("expected .ready, got \(snapshot.outcome)") }
        XCTAssertEqual(snapshot.roster.map(\.id), [shared], "the person decryptable in Click B is recognised")
        // `shared` decrypts in B ⇒ subtracted out; only `onlyBad` (decrypts NOWHERE) is flagged.
        XCTAssertEqual(snapshot.undecryptablePersonIDs, [onlyBad],
                       "a person decryptable in ANOTHER Click is not flagged (false-alarm guard, #457)")
    }

    // MARK: - (2c) fail-loud: whole-Click orphan surfaced on the snapshot (ADR-0019 Option D, #495)

    /// One orphaned Click (decrypt reports `groupKeyUnavailable`) ALONGSIDE one healthy Click. Recognition
    /// stays `.ready` from the healthy Click, AND the snapshot carries the orphaned Click's id in
    /// `orphanedClickIDs` so the camera can say so out loud. INDEPENDENT of `outcome` — D never blocks the
    /// survivors. This is a DIFFERENT signal from #457's per-person `undecryptablePersonIDs`.
    func test_orphanedClick_readyFromHealthyClick_stillCarriesTheOrphanedClick() async {
        let healthy = UUID(), orphaned = UUID()
        let person = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(decrypted: [
                // The healthy Click decrypts a person normally.
                healthy: .success(DecryptedRoster(roster: [person: [blob(seed: 1)]])),
                // The orphaned Click: no people decrypted, no held key — D's signature.
                orphaned: .success(DecryptedRoster(roster: [:], groupKeyUnavailable: true)),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(healthy, name: "Greenfield 3B"),
                                         clickRow(orphaned, name: "Lost Click")]),
            premises: FakePremises([]),                       // both unrestricted ⇒ both applicable
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [person: "Mila"]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        // Recognition is live from the healthy Click — D never blocks survivors.
        guard case .ready = snapshot.outcome else { return XCTFail("expected .ready, got \(snapshot.outcome)") }
        XCTAssertEqual(snapshot.roster.map(\.id), [person], "the healthy Click's person is still recognised")
        // FAIL-LOUD: the orphaned Click is surfaced, independent of outcome.
        XCTAssertEqual(snapshot.orphanedClickIDs, [orphaned],
                       "a Click with rows but no held key is flagged orphaned, not silently dropped (ADR-0019 D, #495)")
    }

    /// A healthy-ONLY roster (no Click orphaned) carries an EMPTY `orphanedClickIDs`.
    func test_orphanedClick_healthyOnly_isEmpty() async {
        let click = UUID(), person = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(decrypted: [
                click: .success(DecryptedRoster(roster: [person: [blob(seed: 1)]])),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(click, name: "Greenfield 3B")]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [person: "Mila"]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        guard case .ready = snapshot.outcome else { return XCTFail("expected .ready, got \(snapshot.outcome)") }
        XCTAssertTrue(snapshot.orphanedClickIDs.isEmpty, "no orphaned Click ⇒ empty set (ADR-0019 D)")
    }

    /// An EMPTY-roster Click (decrypt succeeds, no people, NOT orphaned: `groupKeyUnavailable == false`)
    /// is NOT flagged — it is the legitimate "nobody opted in" case. The outcome is `.emptyRoster` and
    /// `orphanedClickIDs` stays empty.
    func test_orphanedClick_emptyRosterClick_isNotFlagged() async {
        let click = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(decrypted: [
                click: .success(DecryptedRoster(roster: [:])),   // succeeds, empty, NOT orphaned
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(click, name: "Greenfield 3B")]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [:]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        guard case .emptyRoster = snapshot.outcome else {
            return XCTFail("expected .emptyRoster, got \(snapshot.outcome)")
        }
        XCTAssertTrue(snapshot.orphanedClickIDs.isEmpty,
                      "nobody opted in (empty rows) is the legitimate case, never flagged orphaned (ADR-0019 D)")
    }

    /// CAPTURE ELIGIBILITY BY ACL (migration 0026 / ADR-0012): a `.peer` Click with `canCapture: true`
    /// and `state: .active` is capture-ELIGIBLE by its symmetric ACL — decoupled from the deferred
    /// billing licence — so it CONTRIBUTES to the recognition union. This locks in the fix for the
    /// "recognition went 100% dark because can_capture was false everywhere" bug: a peer membership
    /// whose can_capture is true (as create_click / admit_member now set for symmetric Clicks) makes
    /// its people recognised, landing in `.ready(contributing:)`.
    func test_eligibility_peerClickWithCanCaptureTrue_contributesToUnion() async {
        let peerClick = UUID(), person = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [peerClick: .success([person: [blob(seed: 1)]])]),
            clickNames: FakeClickNames(),
            // A peer Click (symmetric ACL) the account can capture under: canCapture true + active.
            memberships: FakeMemberships([clickRow(peerClick, name: "Braai crew",
                                                   canCapture: true, state: .active)]),
            premises: FakePremises([]),                // unrestricted ⇒ always applicable
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [person: "Theo"]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        guard case .ready(let contributing) = snapshot.outcome else {
            return XCTFail("an eligible peer Click must light up recognition, got \(snapshot.outcome)")
        }
        XCTAssertEqual(snapshot.roster.map(\.id), [person], "the eligible peer Click's person is recognised")
        XCTAssertEqual(contributing.map(\.clickID), [peerClick],
                       "the can_capture peer Click is in the contributing chip set")
        XCTAssertEqual(contributing.map(\.name), ["Braai crew"])
    }

    // MARK: - (3) scope resolution (premises + location ⇒ applicable set)

    /// A premises-gated Click is applicable when the seeded coordinate is INSIDE its polygon, and a
    /// no-premises Click is ALWAYS applicable — both contribute.
    func test_scope_insidePremises_andUnrestricted_bothApplicable() async {
        let gated = UUID(), unrestricted = UUID()
        let gatedPerson = UUID(), freePerson = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [
                gated: .success([gatedPerson: [blob(seed: 1)]]),
                unrestricted: .success([freePerson: [blob(seed: 2)]]),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(gated, name: "School"),
                                         clickRow(unrestricted, name: "Braai crew")]),
            premises: FakePremises([permanentPremises(gated)]),   // only the gated Click has premises
            location: FakeLocation(coordinate: GeoCoordinate(longitude: 5, latitude: 5)), // inside the square
            names: FakeNames(map: [gatedPerson: "Sam", freePerson: "Theo"]),
            now: { self.fixedNow })
        let snapshot = await provider.currentRoster()
        guard case .ready(let contributing) = snapshot.outcome else {
            return XCTFail("expected .ready, got \(snapshot.outcome)")
        }
        XCTAssertEqual(Set(snapshot.roster.map(\.id)), [gatedPerson, freePerson])
        XCTAssertEqual(Set(contributing.map(\.clickID)), [gated, unrestricted])
    }

    /// OUTSIDE the only Click's polygon, with no unrestricted Click ⇒ nothing applies ⇒ `.outOfPremises`.
    func test_scope_outsidePremises_outOfPremises() async {
        let gated = UUID(), person = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [gated: .success([person: [blob(seed: 1)]])]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(gated, name: "School")]),
            premises: FakePremises([permanentPremises(gated)]),
            location: FakeLocation(coordinate: GeoCoordinate(longitude: 50, latitude: 50)), // outside
            names: FakeNames(map: [person: "Sam"]),
            now: { self.fixedNow })
        let snapshot = await provider.currentRoster()
        XCTAssertEqual(snapshot.roster, [])
        XCTAssertEqual(snapshot.outcome, .outOfPremises)
        XCTAssertTrue(snapshot.locationNeeded, "a premises-gated Click means location is needed")
    }

    /// iOS "Precise Location" OFF (`reducedAccuracy`) with a premises-gated Click ⇒ the coarse (~km) fix
    /// can NEVER match a house-sized geofence, so nothing applies — but for a different reason than being
    /// at the wrong place. The union must surface the DISTINCT `.preciseLocationOff` (issue #455), so the
    /// banner can name the real cause + the fix (turn Precise Location on) rather than the generic
    /// out-of-premises copy. No fix is available while reduced (a reduced fix would still miss the fence).
    func test_scope_preciseLocationOff_premisesGated_preciseLocationOffOutcome() async {
        let gated = UUID(), person = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [gated: .success([person: [blob(seed: 1)]])]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(gated, name: "School")]),
            premises: FakePremises([permanentPremises(gated)]),
            location: FakeLocation(coordinate: nil, reducedAccuracy: true), // Precise Location OFF, no usable fix
            names: FakeNames(map: [person: "Sam"]),
            now: { self.fixedNow })
        let snapshot = await provider.currentRoster()
        XCTAssertEqual(snapshot.roster, [], "fail-closed: a reduced-accuracy fix recognises NOBODY")
        XCTAssertEqual(snapshot.outcome, .preciseLocationOff,
                       "Precise Location off is its own honest state, distinct from .outOfPremises")
        XCTAssertTrue(snapshot.locationNeeded, "a premises-gated Click means location is needed")
    }

    /// THE RECOMPUTE-ON-FIX REGRESSION (#455): the missing edge from the location feed back to the
    /// union. On a COLD camera open the union resolves while `currentCoordinate()` is still `nil` (no fix
    /// yet) — a premises-gated family Click fails closed `.outOfPremises` (correct, fail-safe). ~1s later
    /// a fix lands INSIDE the polygon. The bug: nothing re-scoped, so the Click stayed "outside the
    /// fence" forever even though the device is inside it. The fix wires `onCoordinateUpdate` so the
    /// fix triggers a re-run of `currentRoster()`, which now reads the inside coordinate and recomposes
    /// the Click in. This proves the recompute-on-fix CONTRACT without a device: a second `currentRoster()`
    /// call (what the hook drives) flips the gated Click from non-contributing to contributing.
    func test_recomputeOnFix_coldOpenNoFix_thenFixInside_clickContributes() async {
        let gated = UUID(), person = UUID()
        let location = MovingFakeLocation(afterFix: GeoCoordinate(longitude: 5, latitude: 5)) // inside the square
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [gated: .success([person: [blob(seed: 1)]])]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(gated, name: "My family")]),
            premises: FakePremises([permanentPremises(gated)]),       // the family Click is premises-gated
            location: location,
            names: FakeNames(map: [person: "Sam"]),
            now: { self.fixedNow })

        // (1) Cold open: no fix yet ⇒ fail-closed out-of-premises, the gated Click does NOT contribute.
        let cold = await provider.currentRoster()
        XCTAssertEqual(cold.roster, [], "cold open with no fix recognises NOBODY (fail-closed)")
        XCTAssertEqual(cold.outcome, .outOfPremises)
        XCTAssertTrue(cold.locationNeeded, "a premises-gated Click means location is armed")

        // (2) Post-fix re-run (what `onCoordinateUpdate` drives): the fix is now inside the polygon, so
        //     the gated Click recomposes into the union and its roster recognises here.
        let afterFix = await provider.currentRoster()
        guard case .ready(let contributing) = afterFix.outcome else {
            return XCTFail("expected .ready after the fix lands, got \(afterFix.outcome)")
        }
        XCTAssertEqual(Set(afterFix.roster.map(\.id)), [person],
                       "once the fix lands inside the polygon, the gated Click's roster recognises here")
        XCTAssertEqual(Set(contributing.map(\.clickID)), [gated],
                       "the inside-polygon Click is now contributing — the fence flipped within ~1s")
    }

    /// THE FAIL-OPEN REGRESSION (BLOCKING): the premises read THROWS while a Click HAS premises and the
    /// device is INSIDE that Click's polygon. Before the fix, the throw collapsed premises to an empty map,
    /// the gated Click looked "premises-less ⇒ unrestricted ⇒ applicable EVERYWHERE," and its whole roster
    /// recognised off-premises — a school Click leaking its roster anywhere the read failed. The fix is
    /// fail-CLOSED: the read failure makes NO Click applicable (we can't distinguish "no premises" from
    /// "premises failed to load"), the roster is EMPTY, and the distinct loud `.premisesUnavailable` state
    /// fires. The coordinate being inside the polygon is the trap the old code fell into; assert it does NOT.
    func test_scope_premisesReadFails_insidePolygon_failsClosed_notRecognised() async {
        let gated = UUID(), person = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [gated: .success([person: [blob(seed: 1)]])]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(gated, name: "School")]),
            premises: FakePremises(failure: FakePremises.ListFailed()),   // the premises READ throws
            location: FakeLocation(coordinate: GeoCoordinate(longitude: 5, latitude: 5)), // INSIDE the square
            names: FakeNames(map: [person: "Sam"]),
            now: { self.fixedNow })
        let snapshot = await provider.currentRoster()
        // The school Click is NOT recognised despite the device being inside its (un-loadable) polygon.
        XCTAssertEqual(snapshot.roster, [], "fail-closed: a premises-read failure recognises NOBODY")
        XCTAssertFalse(snapshot.roster.contains { $0.id == person },
                       "the gated Click's roster must NOT leak when its premises failed to load")
        XCTAssertEqual(snapshot.outcome, .premisesUnavailable,
                       "a read failure is its own loud state, distinct from .outOfPremises")
        XCTAssertTrue(snapshot.locationNeeded, "location stays armed so the next pass can re-scope")
    }

    /// The PURE resolver mirror of the above: `premisesReadFailed == true` makes EVERY entitled Click
    /// unapplicable — even a genuinely no-premises Click and even with a coordinate in hand — because we
    /// cannot tell unrestricted from failed-to-load. (Guards the scope core directly, sim-testable.)
    func test_resolveScope_premisesReadFailed_dropsEveryClick_evenUnrestricted() {
        let gated = UUID(), unrestricted = UUID()
        let scope = BackendRosterProvider.resolveScope(
            entitled: [clickRow(gated, name: "School"), clickRow(unrestricted, name: "Braai crew")],
            premisesByClick: [:],                 // read failed ⇒ nothing in the map
            premisesReadFailed: true,
            coordinate: GeoCoordinate(longitude: 5, latitude: 5),
            now: fixedNow)
        XCTAssertTrue(scope.applicable.isEmpty,
                      "a premises read failure drops EVERY Click, including the unrestricted one")
    }

    /// Location UNAVAILABLE (no fix) ⇒ a premises-gated Click is NOT applicable (fail-closed), while a
    /// no-premises Click STILL is. The unrestricted person is recognised; the gated one is not.
    func test_scope_locationUnavailable_premisesGatedOut_unrestrictedStaysIn() async {
        let gated = UUID(), unrestricted = UUID()
        let gatedPerson = UUID(), freePerson = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: [
                gated: .success([gatedPerson: [blob(seed: 1)]]),
                unrestricted: .success([freePerson: [blob(seed: 2)]]),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(gated, name: "School"),
                                         clickRow(unrestricted, name: "Braai crew")]),
            premises: FakePremises([permanentPremises(gated)]),
            location: FakeLocation(coordinate: nil),   // no fix — denied / not yet
            names: FakeNames(map: [gatedPerson: "Sam", freePerson: "Theo"]),
            now: { self.fixedNow })
        let snapshot = await provider.currentRoster()
        guard case .ready(let contributing) = snapshot.outcome else {
            return XCTFail("the unrestricted Click still applies, got \(snapshot.outcome)")
        }
        XCTAssertEqual(snapshot.roster.map(\.id), [freePerson], "only the unrestricted person is recognised")
        XCTAssertEqual(contributing.map(\.clickID), [unrestricted])
    }

    // MARK: - (4) outcome mapping (each input → the right RosterOutcome)

    /// Signed out ⇒ `.signedOut` (the earliest fail-closed gate; memberships are never even listed).
    func test_outcome_signedOut() async {
        let snapshot = await provider(decrypt: .success([UUID(): [blob(seed: 1)]]),
                                      signedIn: false).currentRoster()
        XCTAssertEqual(snapshot.roster, [])
        XCTAssertEqual(snapshot.outcome, .signedOut)
    }

    /// Signed in but NO can_capture Click ⇒ `.noCaptureClick` (a pending/non-capture membership is no
    /// entitlement). Replaces the old single-stamp `.noActiveClick`.
    func test_outcome_noCaptureClick_whenNotEntitled() async {
        // A membership I cannot capture under, and one that is only pending — neither is entitled.
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(result: .success([UUID(): [blob(seed: 1)]])),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(UUID(), canCapture: false, state: .active),
                                         clickRow(UUID(), canCapture: true, state: .pending)]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [:]),
            now: { self.fixedNow })
        let snapshot = await provider.currentRoster()
        XCTAssertEqual(snapshot.roster, [])
        XCTAssertEqual(snapshot.outcome, .noCaptureClick)
    }

    /// A NON-PHOTOGRAPHER still gets hub placements. The premises read used to sit BELOW the
    /// `.noCaptureClick` early return, so this account's snapshot carried an empty placement list and the
    /// My Clicks hub had nothing to group on — it rendered every Click as dormant, blaming the location
    /// even for Clicks with no premises at all. `resolvePlacements` is specified over every ACTIVE
    /// non-family Click, "NOT just capturable ones"; this is that contract.
    func test_noCaptureClick_stillCarriesPlacementsForTheHub() async {
        let unrestricted = UUID(), placed = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(result: .success([:])),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(unrestricted, canCapture: false, state: .active),
                                          clickRow(placed, canCapture: false, state: .active)]),
            premises: FakePremises([permanentPremises(placed)]),
            location: FakeLocation(coordinate: nil),   // no fix: nothing armed location for this account
            names: FakeNames(map: [:]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()

        XCTAssertEqual(snapshot.outcome, .noCaptureClick, "still fail-closed: nothing to capture under")
        XCTAssertEqual(snapshot.roster, [], "still fail-closed: no roster without a capture right")
        XCTAssertEqual(snapshot.clickPlacements.count, 2, "the hub needs a placement for every active Click")

        let byID = Dictionary(uniqueKeysWithValues: snapshot.clickPlacements.map { ($0.clickID, $0) })
        // Zero premises ⇒ unrestricted ⇒ the hub groups it under Everywhere. This is the row the old code
        // could only show as "Not at this Click's place" — for a Click that HAS no place.
        XCTAssertEqual(byID[unrestricted]?.isUnrestricted, true)
        XCTAssertEqual(byID[unrestricted]?.isHere, true)
        // A placed Click with no fix is honestly location-unavailable, NOT "you are somewhere else".
        XCTAssertEqual(byID[placed]?.isUnrestricted, false)
        XCTAssertEqual(byID[placed]?.reason, .locationUnavailable)
        XCTAssertEqual(byID[placed]?.premisesLabel, "place", "the row still names where it would light up")
    }

    /// The same non-photographer, standing inside the Click's premises with a fix available: the hub can
    /// group the row under its PLACE, not under Unavailable.
    func test_noCaptureClick_insidePremises_placementIsHereWithItsLabel() async {
        let placed = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(result: .success([:])),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(placed, canCapture: false, state: .active)]),
            premises: FakePremises([permanentPremises(placed)]),
            location: FakeLocation(coordinate: GeoCoordinate(longitude: 5, latitude: 5)), // inside the square
            names: FakeNames(map: [:]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()

        XCTAssertEqual(snapshot.outcome, .noCaptureClick)
        XCTAssertEqual(snapshot.clickPlacements.first?.isHere, true)
        XCTAssertEqual(snapshot.clickPlacements.first?.premisesLabel, "place")
    }

    /// Location is armed for RECOGNITION only: an account with no capture right anywhere is never prompted
    /// just to label a hub row. Guards against "fix the grouping" quietly turning into a location prompt.
    func test_noCaptureClick_doesNotArmLocation() async {
        let placed = UUID()
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(result: .success([:])),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(placed, canCapture: false, state: .active)]),
            premises: FakePremises([permanentPremises(placed)]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [:]),
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()

        XCTAssertEqual(snapshot.outcome, .noCaptureClick)
        XCTAssertFalse(snapshot.locationNeeded,
                       "no entitled Click is premises-gated, so location must not be requested")
    }

    /// An applicable Click that decrypts to NOBODY ⇒ `.emptyRoster`.
    func test_outcome_emptyRoster() async {
        let snapshot = await provider(decrypt: .success([:])).currentRoster()
        XCTAssertEqual(snapshot.roster, [])
        XCTAssertEqual(snapshot.outcome, .emptyRoster)
    }

    /// The membership read FAILING (transport fault) ⇒ fail-closed `.decryptFailed`.
    func test_outcome_membershipReadFails_decryptFailed() async {
        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(result: .success([UUID(): [blob(seed: 1)]])),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships(failure: FakeMemberships.ListFailed()),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [:]),
            now: { self.fixedNow })
        let snapshot = await provider.currentRoster()
        XCTAssertEqual(snapshot.roster, [])
        XCTAssertEqual(snapshot.outcome, .decryptFailed)
    }

    /// A single-Click decrypt THROW ⇒ EMPTY, `.decryptFailed`. The local name cache being non-empty must
    /// NOT leak people (the local roster is never read for templates).
    func test_failClosed_whenDecryptThrows_emptyRosterNeverLocal() async {
        let localPerson = UUID()
        let snapshot = await provider(
            decrypt: .failure(FakeDecrypt.DecryptFailed()),
            names: [localPerson: "A LOCAL NAME"]).currentRoster()
        XCTAssertEqual(snapshot.roster, [])
        XCTAssertEqual(snapshot.outcome, .decryptFailed)
        XCTAssertFalse(snapshot.roster.contains { $0.id == localPerson })
    }

    /// A wrong-length blob is skipped; if a person's ONLY blob is malformed the whole roster collapses to
    /// zero people, reported fail-closed (`.decryptFailed`) rather than a lying `.ready`-with-empty.
    func test_failClosed_whenEveryBlobMalformed_decryptFailed() async {
        let person = UUID()
        let badBlob = Data(repeating: 0, count: Embedding.byteLength - 1)
        let snapshot = await provider(decrypt: .success([person: [badBlob]]),
                                      names: [person: "Ada"]).currentRoster()
        XCTAssertEqual(snapshot.roster, [])
        XCTAssertEqual(snapshot.outcome, .decryptFailed)
    }

    // MARK: - the banner mapping (the loud, never-silent surface)

    /// `.ready` shows NO banner; every fail-closed outcome shows a non-empty, distinct, founder-voice line.
    func test_bannerMapping_readyIsSilent_everyFailureIsLoud() {
        XCTAssertNil(ViewfinderModel.banner(for: .ready(contributing: [])))
        let failures: [BackendRosterProvider.RosterOutcome] =
            [.signedOut, .noCaptureClick, .outOfPremises, .preciseLocationOff, .premisesUnavailable, .decryptFailed, .emptyRoster]
        let banners = failures.map { ViewfinderModel.banner(for: $0) }
        for banner in banners { XCTAssertFalse((banner ?? "").isEmpty, "a fail-closed state must say so loudly") }
        XCTAssertEqual(Set(banners.compactMap { $0 }).count, failures.count, "each failure has its own copy")
    }

    /// When membership RPC fails but a persisted snapshot exists, use cached Clicks — not fail-closed empty.
    func test_outcome_membershipReadFails_usesCachedSnapshot() async {
        let clickID = UUID()
        let row = clickRow(clickID, name: "Cached Click")
        let snapshot = ClicksHubSnapshot(
            accountID: accountID,
            serverRevision: "rev",
            clicks: [row],
            resolvedClickNames: [clickID: "Cached Click"],
            premises: [],
            actionableCounts: [:],
            perClickCapture: [:])
        let key = RosterCryptoKey(account: "test.roster.cached." + UUID().uuidString, forceBareKey: true)
        defer { key.deleteStoredKey() }
        let snapshotStore = ClicksHubSnapshotStore(cryptoKey: key)
        try? snapshotStore.save(snapshot)

        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(result: .success([UUID(): [blob(seed: 1)]])),
            clickNames: FakeClickNames(),
            memberships: CachedMembershipListing(
                live: FakeMemberships(failure: FakeMemberships.ListFailed()),
                snapshotStore: snapshotStore,
                accountIDs: FakeAccountIDs(id: accountID)),
            premises: CachedPremisesListing(
                live: FakePremises(),
                snapshotStore: snapshotStore,
                accountIDs: FakeAccountIDs(id: accountID)),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [:]),
            now: { self.fixedNow })

        let snapshotResult = await provider.currentRoster()
        if case .ready = snapshotResult.outcome {
            XCTAssertFalse(snapshotResult.roster.isEmpty)
        } else {
            XCTFail("expected ready from cached membership, got \(snapshotResult.outcome)")
        }
    }

    func test_union_membershipFailsWithNoSnapshot_usesFamilyEmergencyLocalRoster() async {
        let familyClickID = UUID()
        let personID = UUID()
        let embedding = try! Embedding(values: (0..<512).map { _ in Float(0.7) })
        let enrolled = EnrolledPerson(
            id: personID,
            name: "Sam",
            captures: [QualityCapture(pose: "straight", embedding: embedding, score: -1, yaw: 0, pitch: 0)])
        struct FakeHomeClick: HomeClickStore {
            let id: UUID
            func homeClickID(forAccount accountID: UUID) -> UUID? { id }
            func setHomeClickID(_ clickID: UUID, forAccount accountID: UUID) {}
        }

        let provider = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(result: .success([:])),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships(failure: FakeMemberships.ListFailed()),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [personID: "Sam"]),
            homeClick: FakeHomeClick(id: familyClickID),
            localRoster: { [enrolled] },
            now: { self.fixedNow })

        let snapshot = await provider.currentRoster()
        guard case .ready(let contributing) = snapshot.outcome else {
            return XCTFail("expected family emergency .ready, got \(snapshot.outcome)")
        }
        XCTAssertEqual(snapshot.roster.count, 1)
        XCTAssertEqual(contributing.map(\.clickID), [familyClickID])
    }

    // MARK: - (5) resolvePlacements geometry vs label (AN10 companion — the unnamed-here placement)

    /// Helper: run `resolvePlacements` over ONE placed Click with the given premises + signals.
    private func placement(for clickID: UUID,
                           premises: [PremisesRow],
                           coordinate: GeoCoordinate?,
                           muted: Set<UUID> = [],
                           contributing: Set<UUID> = [],
                           orphaned: Set<UUID> = []) -> BackendRosterProvider.ClickPlacement {
        BackendRosterProvider.resolvePlacements(
            activeNonFamily: [clickRow(clickID)],
            premisesByClick: [clickID: premises],
            premisesReadFailed: false,
            coordinate: coordinate,
            now: fixedNow,
            mutedClickIDs: muted,
            contributingClickIDs: contributing,
            orphanedClickIDs: orphaned).first!
    }

    /// A coordinate inside `squarePolygon()` (0,0)-(10,10), and one well outside it.
    private var insideSquare: GeoCoordinate { GeoCoordinate(longitude: 5, latitude: 5) }
    private var outsideSquare: GeoCoordinate { GeoCoordinate(longitude: 50, latitude: 50) }

    /// THE AN10 COMPANION. Standing INSIDE a premises the user never named, with recognition LIVE (the
    /// Click is contributing): the placement must now report `isHere == true`, `reason == .recognisingHere`,
    /// and a NIL label — the exact shape the merged `HubAvailabilityPolicy.classify` maps to
    /// `.recognisingHereUnnamed`. Before this fix the blank label made the geo test read "inside nothing",
    /// so the Click fell to `.outOfPremises` and the state was unreachable in the field.
    func test_resolvePlacements_insideUnnamedPremises_recognising_isHereRecognisingHereNilLabel() {
        let click = UUID()
        let result = placement(for: click, premises: [unnamedPremises(click)],
                               coordinate: insideSquare, contributing: [click])
        XCTAssertTrue(result.isHere, "inside the polygon is HERE regardless of the label")
        XCTAssertEqual(result.reason, .recognisingHere)
        XCTAssertNil(result.premisesLabel, "an unnamed premises has no pin")
        // End-to-end: this placement is what the merged policy turns into the AN10 available state.
        XCTAssertEqual(
            HubAvailabilityPolicy.classify(placement: result, isMuted: false, isRecognising: true),
            .recognisingHereUnnamed)
    }

    /// NAMED premises unchanged: inside a named, recognising premises stays `isHere` + `.recognisingHere`
    /// with the premises label as the pin (→ `.atPlace`, never the unnamed state).
    func test_resolvePlacements_insideNamedPremises_recognising_isHereWithLabel_unchanged() {
        let click = UUID()
        let result = placement(for: click, premises: [permanentPremises(click)],
                               coordinate: insideSquare, contributing: [click])
        XCTAssertTrue(result.isHere)
        XCTAssertEqual(result.reason, .recognisingHere)
        XCTAssertEqual(result.premisesLabel, "place")
        XCTAssertEqual(
            HubAvailabilityPolicy.classify(placement: result, isMuted: false, isRecognising: true),
            .atPlace("place"))
    }

    /// GENUINELY OUT-OF-PREMISES unchanged: a fix that is OUTSIDE the fence is still `.outOfPremises`,
    /// `isHere == false`. The fix must not turn "somewhere else" into "here".
    func test_resolvePlacements_outsidePremises_stillOutOfPremises_unchanged() {
        let click = UUID()
        let result = placement(for: click, premises: [permanentPremises(click)],
                               coordinate: outsideSquare, contributing: [click])
        XCTAssertFalse(result.isHere)
        XCTAssertEqual(result.reason, .outOfPremises)
        XCTAssertEqual(result.premisesLabel, "place", "still names WHERE it would light up")
    }

    /// Outside an UNNAMED premises is still out — the fix does not flip anything when we are not inside.
    func test_resolvePlacements_outsideUnnamedPremises_stillOutOfPremises() {
        let click = UUID()
        let result = placement(for: click, premises: [unnamedPremises(click)],
                               coordinate: outsideSquare, contributing: [click])
        XCTAssertFalse(result.isHere)
        XCTAssertEqual(result.reason, .outOfPremises)
    }

    /// MUTED unchanged: mute is the user's eye-off choice and wins over the contribution signal — inside
    /// an unnamed premises while muted resolves to `.mutedHere` (still `isHere`), never the recognising
    /// state. Guards the fix against surfacing a muted Click as "Recognising here".
    func test_resolvePlacements_insideUnnamedPremises_muted_isMutedHereNotRecognising() {
        let click = UUID()
        let result = placement(for: click, premises: [unnamedPremises(click)],
                               coordinate: insideSquare, muted: [click], contributing: [click])
        XCTAssertTrue(result.isHere)
        XCTAssertEqual(result.reason, .mutedHere)
    }

    /// NO-ROSTER edge (flagged): inside an unnamed premises but NOT contributing and not muted resolves to
    /// `.hereNoRoster` (honestly here, nobody opted in) — `isHere == true`, nil label. This is a
    /// deliberate consequence of "geometry decides isHere": the person really IS inside, so `.outOfPremises`
    /// would be a lie. The hub copy is unchanged from before ("Not at this Click's place"), so there is no
    /// user-visible regression; only `.recognisingHere` earns the available AN10 state.
    func test_resolvePlacements_insideUnnamedPremises_noRoster_isHereNoRosterNilLabel() {
        let click = UUID()
        let result = placement(for: click, premises: [unnamedPremises(click)],
                               coordinate: insideSquare)   // not contributing, not muted
        XCTAssertTrue(result.isHere)
        XCTAssertEqual(result.reason, .hereNoRoster)
        XCTAssertNil(result.premisesLabel)
        XCTAssertEqual(
            HubAvailabilityPolicy.classify(placement: result, isMuted: false, isRecognising: false),
            .unavailable("Not at \(HubAvailabilityPolicy.unnamedPlace)"),
            "not recognising ⇒ dormant copy unchanged; never the recognising-here state")
    }

    /// NO FIX unchanged: a placed Click with NO coordinate this pass is `.locationUnavailable`, not-here —
    /// "we can't check your places right now", never a false out-of-place or a false here.
    func test_resolvePlacements_noFix_isLocationUnavailable_unchanged() {
        let click = UUID()
        let result = placement(for: click, premises: [unnamedPremises(click)], coordinate: nil)
        XCTAssertFalse(result.isHere)
        XCTAssertEqual(result.reason, .locationUnavailable)
    }

    // MARK: - (5) C29 publish destinations: `streamingClickIDs` requires the PHOTOGRAPHER right
    //
    // `streamingClickIDs` is the Light Table's Publish band rack — the destinations a downward flick can send
    // a photo into. Both server gates (`authorize_stream_upload`, `publish_stream_blob`) refuse a publish
    // into a Click the account has no `can_capture` for, so a band without it is a DEAD DESTINATION: armable,
    // aimable, and refused every time. These pin the client-side filter that stops offering it — and pin that
    // the family suppression set stays correct whichever way `can_capture` falls, since the two sets are read
    // against each other by id at render time.

    /// A provider over exactly these membership rows, with no premises (⇒ every entitled Click applies) and
    /// every Click decrypting to one person, so the pass reaches `.ready` and carries the publish destinations.
    private func destinationProvider(_ rows: [MyClickRow]) -> BackendRosterProvider {
        let perClick = Dictionary(uniqueKeysWithValues: rows.map {
            ($0.clickID, Result<[UUID: [Data]], Error>.success([UUID(): [blob(seed: 1)]]))
        })
        return BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(perClick: perClick),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships(rows),
            premises: FakePremises([]),               // unrestricted ⇒ every entitled Click applies
            location: FakeLocation(coordinate: nil),
            names: FakeNames(map: [:]),
            now: { self.fixedNow })
    }

    /// THE DEFECT (Carl, 2026-07-27: "if I disable photographer rights on a Click for myself, the Click still
    /// shows up as a publish target"). A streaming-enabled Click the account is an active member of but has
    /// NO `can_capture` in is not a destination; the otherwise-identical Click it CAN capture in is.
    func test_publishDestinations_excludeStreamingClickWithoutCaptureRight() async {
        let capturable = UUID(), revoked = UUID()
        let snapshot = await destinationProvider([
            clickRow(capturable, name: "Class 3B", canCapture: true, streamingEnabled: true),
            clickRow(revoked, name: "Swim squad", canCapture: false, streamingEnabled: true),
        ]).currentRoster()
        XCTAssertEqual(snapshot.streamingClickIDs, [capturable],
                       "a Click without can_capture is a dead destination — the server refuses every publish")
        XCTAssertEqual(snapshot.streamingClickRefs.map(\.clickID), [capturable],
                       "the band labels track the destination list exactly")
    }

    /// The same Click, with the right restored, IS a destination — the filter gates on `can_capture` and
    /// nothing else about the row changed.
    func test_publishDestinations_includeStreamingClickWithCaptureRight() async {
        let click = UUID()
        let snapshot = await destinationProvider([
            clickRow(click, name: "Swim squad", canCapture: true, streamingEnabled: true),
        ]).currentRoster()
        XCTAssertEqual(snapshot.streamingClickIDs, [click])
    }

    /// Streaming OFF still hides the Click even with the capture right — the two predicates are independent
    /// and both required (this is the pre-C29 rule, pinned so the added conjunct didn't displace it).
    func test_publishDestinations_excludeNonStreamingClickWithCaptureRight() async {
        let streaming = UUID(), quiet = UUID()
        let snapshot = await destinationProvider([
            clickRow(streaming, name: "Class 3B", canCapture: true, streamingEnabled: true),
            clickRow(quiet, name: "Book club", canCapture: true, streamingEnabled: false),
        ]).currentRoster()
        XCTAssertEqual(snapshot.streamingClickIDs, [streaming])
    }

    /// FAMILY SUPPRESSION, capture right INTACT: the family Click never becomes a destination even when it
    /// is streaming-enabled and capturable, and it IS in `familyClickIDs` so the rack suppresses it by id.
    func test_publishDestinations_familyClickSuppressed_withCaptureRight() async {
        let family = UUID(), peer = UUID()
        let snapshot = await destinationProvider([
            clickRow(family, name: "My family", canCapture: true, category: .family, streamingEnabled: true),
            clickRow(peer, name: "Class 3B", canCapture: true, streamingEnabled: true),
        ]).currentRoster()
        XCTAssertEqual(snapshot.streamingClickIDs, [peer])
        XCTAssertEqual(snapshot.familyClickIDs, [family])
    }

    /// FAMILY SUPPRESSION, capture right GONE: `familyClickIDs` used to derive from the `can_capture`-filtered
    /// entitled set, so an account that relinquished capture on its own family Click emptied the suppression
    /// set and `isFamilyClick` stopped hiding the family band. Deriving it over every ACTIVE membership keeps
    /// the suppression correct whichever way `can_capture` falls.
    func test_publishDestinations_familySuppressionSurvivesLostCaptureRight() async {
        let family = UUID(), peer = UUID()
        let snapshot = await destinationProvider([
            clickRow(family, name: "My family", canCapture: false, category: .family, streamingEnabled: true),
            clickRow(peer, name: "Class 3B", canCapture: true, streamingEnabled: true),
        ]).currentRoster()
        XCTAssertEqual(snapshot.familyClickIDs, [family],
                       "family-ness is a property of the Click, not of my rights in it")
        XCTAssertEqual(snapshot.streamingClickIDs, [peer])
    }

    /// An account with streaming Clicks but NO capture right ANYWHERE has no publish destinations at all —
    /// it never reaches the decrypt (the `.noCaptureClick` early return) and the rack is empty, not stocked
    /// with Clicks that would refuse every flick.
    func test_publishDestinations_emptyWhenNoCaptureRightAnywhere() async {
        let a = UUID(), b = UUID()
        let snapshot = await destinationProvider([
            clickRow(a, name: "Class 3B", canCapture: false, streamingEnabled: true),
            clickRow(b, name: "Swim squad", canCapture: false, streamingEnabled: true),
        ]).currentRoster()
        XCTAssertEqual(snapshot.outcome, .noCaptureClick)
        XCTAssertTrue(snapshot.streamingClickIDs.isEmpty)
    }
}
