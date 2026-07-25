import XCTest
import RecognitionKit
@testable import MyClick

/// Covers `RosterCloudBackfill` — the local-roster → family-Click reconciliation that migrates people
/// enrolled BEFORE cloud storage of Clicks shipped (or while signed out).
///
/// These are REGRESSION tests for a live defect: the founder's enrolled family never reached the cloud.
/// The reconciliation read a FRESH `RosterStore.production()` rather than the SHARED store the app
/// enrols into, found it empty, hit its `isEmpty` guard, and returned — and because the importer's
/// summary was discarded (`_ = await importer.run(...)`), the whole no-op was silent. Three things are
/// pinned here, one per defect:
///
///   1. the back-fill reads THE store it was handed — including after that store is re-pointed at a
///      different file underneath it (which a freshly-constructed store could never track);
///   2. a non-empty local roster actually reaches the writer;
///   3. a failed or partial import SURFACES (and does not settle, so it retries) rather than vanishing.
///
/// Driven against a REAL `RosterStore` on a temp file — not a fake — because "reads the same store the
/// app enrols into" is precisely the property under test, and a fake roster source could not fail the
/// way the real bug failed.
final class RosterCloudBackfillTests: XCTestCase {

    // MARK: - Doubles

    /// An in-memory `EnrolmentWriting` recording every person it was asked to write, with a primed
    /// per-person outcome. Mirrors `LocalRosterImporterTests.FakeWriter` (the same seam, the same shape)
    /// so the two suites stay legible together.
    private final class FakeWriter: EnrolmentWriting, @unchecked Sendable {
        enum Outcome { case wrote, alreadyPresent, fail(Error) }
        struct StubError: Error, Equatable { let what: String }

        var outcomes: [UUID: Outcome]
        private(set) var attempted: [UUID] = []
        private let lock = NSLock()

        init(outcomes: [UUID: Outcome] = [:]) { self.outcomes = outcomes }

        func write(person: EnrolledPerson, accountID: UUID, modelVersion: String)
            async throws -> EnrolmentBackendWriter.Result {
            lock.lock()
            attempted.append(person.id)
            let outcome = outcomes[person.id] ?? .wrote
            lock.unlock()
            switch outcome {
            case .wrote:          return .init(serverPersonID: person.id, newlyWritten: true)
            case .alreadyPresent: return .init(serverPersonID: person.id, newlyWritten: false)
            case .fail(let e):    throw e
            }
        }
    }

    /// A roster source that reports a `loadFailure` — the "a roster EXISTS on disk but we could not
    /// decrypt it" state, which `all()` alone cannot tell apart from "nobody is enrolled".
    private final class UnreadableRoster: LocalRosterSource {
        struct Failure: Error {}
        func all() -> [EnrolledPerson] { [] }
        var loadFailure: Error? { Failure() }
    }

    // MARK: - Fixtures

    private func tempFile(_ label: String = UUID().uuidString) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("roster-backfill-\(label).json")
    }

    /// A real, temp-file-backed store with the sidecar integration disabled — the same construction
    /// `ViewfinderModelTests` / `ShutterFeedbackTests` use for an isolated roster.
    private func store(at url: URL) -> RosterStore { RosterStore(fileURL: url) }

    private func person(_ name: String) -> EnrolledPerson {
        EnrolledPerson(id: UUID(), name: name, captures: [])
    }

    /// A deterministic reason mapper, so a thrown error renders a stable string (production passes
    /// `AuthDiagnostics.userFacingMessage`; the test pins the wording itself).
    private let reason: (Error) -> String = { ($0 as? FakeWriter.StubError)?.what ?? "unknown" }

    @MainActor
    private func backfill(roster: LocalRosterSource, writer: FakeWriter) -> RosterCloudBackfill {
        RosterCloudBackfill(roster: roster, writer: writer, modelVersion: "v1", reason: reason)
    }

    override func tearDown() {
        let dir = FileManager.default.temporaryDirectory
        let stale = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent.hasPrefix("roster-backfill-") } ?? []
        for url in stale { try? FileManager.default.removeItem(at: url) }
        super.tearDown()
    }

    // MARK: - 1. The injection fix: the back-fill reads the store the app enrols into

    /// THE REGRESSION. A person enrolled into the SHARED store must be seen by the back-fill.
    ///
    /// This is what silently failed on the founder's device: the back-fill read a store it had built
    /// itself, so the person the app had enrolled into the shared store was invisible to it.
    @MainActor
    func test_readsTheInjectedStore_soAnEnrolledPersonIsMigrated() async {
        let store = store(at: tempFile())
        let mekenzie = person("Mekenzie")
        try? store.add(mekenzie)   // the app enrols HERE

        let writer = FakeWriter()
        let state = await backfill(roster: store, writer: writer).run(accountID: UUID(), trigger: .provision)

        XCTAssertEqual(writer.attempted, [mekenzie.id],
                       "the back-fill must read the SHARED store the app enrols into — this exact assertion is what the RosterStore.production() default broke")
        XCTAssertEqual(state, .settled(added: 1, alreadyPresent: 0))
    }

    /// The SPLIT-BRAIN itself, pinned. The shared store is re-pointed at a per-account file underneath
    /// the back-fill (what the DEBUG account switcher does via `ViewfinderModel.repointLocalRoster`).
    /// The back-fill must follow the store to the NEW file and migrate the people it now holds.
    ///
    /// A freshly-constructed `RosterStore.production()` — the old default — reads the bare `roster.json`
    /// and CANNOT track a re-point, which is exactly how the live roster went missing. Holding the store
    /// OBJECT is what makes this pass.
    #if MYCLICK_DEVELOPER
    @MainActor
    func test_followsTheStoreWhenItIsRepointedAtAnotherAccountsFile() async {
        let fileA = tempFile("account-a")
        let fileB = tempFile("account-b")
        let carl = person("Carl")
        let lauren = person("Lauren")

        // Two accounts' rosters on disk, exactly as the switcher partitions them.
        try? store(at: fileA).add(carl)
        try? store(at: fileB).add(lauren)

        // The shared store starts on account A; the back-fill is built over that ONE object.
        let shared = store(at: fileA)
        let writer = FakeWriter()
        let backfill = backfill(roster: shared, writer: writer)

        _ = await backfill.run(accountID: UUID(), trigger: .provision)
        XCTAssertEqual(writer.attempted, [carl.id], "account A's roster migrates")

        // The switcher re-points the SHARED store at account B's file.
        shared.usePerAccountFile(named: fileB.lastPathComponent)

        let accountB = UUID()
        let state = await backfill.run(accountID: accountB, trigger: .provision)
        XCTAssertEqual(writer.attempted, [carl.id, lauren.id],
                       "the back-fill follows the shared store to the re-pointed file; a fresh RosterStore.production() never could")
        XCTAssertEqual(state, .settled(added: 1, alreadyPresent: 0))
    }
    #endif

    /// A legitimately empty roster is a no-op — but an HONEST one, distinguishable from every failure.
    @MainActor
    func test_emptyRoster_isAnHonestNoOp() async {
        let writer = FakeWriter()
        let state = await backfill(roster: store(at: tempFile()), writer: writer)
            .run(accountID: UUID(), trigger: .provision)
        XCTAssertTrue(writer.attempted.isEmpty, "nobody is enrolled, so nothing is written")
        XCTAssertEqual(state, .settled(added: 0, alreadyPresent: 0))
    }

    /// A roster that EXISTS but cannot be decrypted also reports `all() == []`. It must NOT be read as
    /// "nothing to migrate" — that is the silent fallback this whole fix exists to kill. Refuse loudly,
    /// and do not settle, so a later run (once the Keychain is reachable again) retries.
    @MainActor
    func test_unreadableRoster_refusesLoudly_andNeverSettles() async {
        let writer = FakeWriter()
        let backfill = backfill(roster: UnreadableRoster(), writer: writer)
        let accountID = UUID()

        let state = await backfill.run(accountID: accountID, trigger: .provision)
        XCTAssertTrue(writer.attempted.isEmpty, "we cannot know who to migrate, so nothing is written")
        guard case .unreadableRoster = state else {
            return XCTFail("an undecryptable roster must surface as its own state, never as a clean empty run; got \(state)")
        }
        XCTAssertNotNil(state.userFacingMessage, "the refusal is surfaced, not swallowed")

        // Not settled: it retries rather than declaring the roster migrated.
        _ = await backfill.run(accountID: accountID, trigger: .reconcile)
        guard case .unreadableRoster = backfill.state else {
            return XCTFail("an unreadable roster must not settle into a success on a repeat run")
        }
    }

    // MARK: - 2. A non-empty roster actually triggers an import

    /// The full live roster reaches the writer — every person, in one run.
    @MainActor
    func test_wholeLocalRosterIsHandedToTheWriter() async {
        let store = store(at: tempFile())
        let people = [person("Mekenzie"), person("Lauren"), person("Carl"), person("mary anne")]
        for p in people { try? store.add(p) }

        let writer = FakeWriter()
        // "mary anne" was enrolled AFTER cloud storage shipped, so she is already up there: the
        // idempotent writer no-ops her. The other three are the pre-cloud people being migrated.
        writer.outcomes = [people[3].id: .alreadyPresent]

        let state = await backfill(roster: store, writer: writer).run(accountID: UUID(), trigger: .provision)

        XCTAssertEqual(Set(writer.attempted), Set(people.map(\.id)), "every locally-enrolled person is attempted")
        XCTAssertEqual(state, .settled(added: 3, alreadyPresent: 1),
                       "the three pre-cloud people migrate; the already-present one is an idempotent no-op, not a failure")
    }

    /// Settled work is not repeated: a second run with the same account and the same people is free
    /// (no network), which is what makes the new "run on every foreground" seam safe.
    @MainActor
    func test_settledRun_shortCircuitsOnRepeat() async {
        let store = store(at: tempFile())
        try? store.add(person("Mekenzie"))
        let writer = FakeWriter()
        let backfill = backfill(roster: store, writer: writer)
        let accountID = UUID()

        _ = await backfill.run(accountID: accountID, trigger: .provision)
        _ = await backfill.run(accountID: accountID, trigger: .reconcile)
        _ = await backfill.run(accountID: accountID, trigger: .reconcile)

        XCTAssertEqual(writer.attempted.count, 1, "an already-settled roster is not re-written on every foreground")
    }

    /// A person enrolled AFTER the roster settled changes the set, so the next reconcile picks them up
    /// without a sign-in. (The enrolment dual-write normally writes them itself; this is the safety net.)
    @MainActor
    func test_newlyEnrolledPerson_reOpensTheSettledRun() async {
        let store = store(at: tempFile())
        let first = person("Mekenzie")
        try? store.add(first)
        let writer = FakeWriter()
        let backfill = backfill(roster: store, writer: writer)
        let accountID = UUID()

        _ = await backfill.run(accountID: accountID, trigger: .provision)

        let second = person("Lauren")
        try? store.add(second)
        _ = await backfill.run(accountID: accountID, trigger: .reconcile)

        XCTAssertEqual(writer.attempted, [first.id, first.id, second.id],
                       "a changed roster re-opens the run; the idempotent writer makes re-attempting the first person a no-op")
    }

    /// A DIFFERENT account never inherits the previous account's settle-stamp.
    @MainActor
    func test_settleStampIsPerAccount() async {
        let store = store(at: tempFile())
        let p = person("Mekenzie")
        try? store.add(p)
        let writer = FakeWriter()
        let backfill = backfill(roster: store, writer: writer)

        _ = await backfill.run(accountID: UUID(), trigger: .provision)
        _ = await backfill.run(accountID: UUID(), trigger: .provision)

        XCTAssertEqual(writer.attempted, [p.id, p.id], "a second account re-runs its own migration")
    }

    /// `reset()` (sign-out) drops the stamp, so the next account genuinely re-reads the roster.
    @MainActor
    func test_reset_clearsTheSettleStamp() async {
        let store = store(at: tempFile())
        let p = person("Mekenzie")
        try? store.add(p)
        let writer = FakeWriter()
        let backfill = backfill(roster: store, writer: writer)
        let accountID = UUID()

        _ = await backfill.run(accountID: accountID, trigger: .provision)
        backfill.reset()
        XCTAssertEqual(backfill.state, .idle)
        _ = await backfill.run(accountID: accountID, trigger: .provision)

        XCTAssertEqual(writer.attempted, [p.id, p.id], "a reset stamp re-runs the migration")
    }

    // MARK: - 3. A failed / partial import SURFACES rather than being swallowed

    /// A TOTAL failure is surfaced with its reasons and does NOT settle.
    ///
    /// The old call site was `_ = await importer.run(...)`: a run in which every single person failed to
    /// reach the cloud was indistinguishable from a run with nothing to do. Both were silence.
    @MainActor
    func test_totalFailure_surfacesAndDoesNotSettle() async {
        let store = store(at: tempFile())
        let a = person("Mekenzie"), b = person("Lauren")
        try? store.add(a); try? store.add(b)

        let writer = FakeWriter(outcomes: [
            a.id: .fail(FakeWriter.StubError(what: "network down")),
            b.id: .fail(FakeWriter.StubError(what: "network down")),
        ])
        let backfill = backfill(roster: store, writer: writer)
        let accountID = UUID()

        let state = await backfill.run(accountID: accountID, trigger: .provision)

        XCTAssertEqual(state, .incomplete(added: 0, alreadyPresent: 0, failures: [
            .init(name: "Mekenzie", reason: "network down"),
            .init(name: "Lauren", reason: "network down"),
        ]), "every failure is reported, with its curated reason — never discarded")
        XCTAssertNotNil(state.userFacingMessage, "the failure reaches a surface the user can actually see")

        // The whole point of not settling: it retries, so a blip self-heals on the next seam.
        _ = await backfill.run(accountID: accountID, trigger: .reconcile)
        XCTAssertEqual(writer.attempted.count, 4, "an incomplete run is retried, not treated as done")
    }

    /// A PARTIAL failure surfaces too — the dangerous case, because some people DID land, so a naive
    /// "did anything work?" check would call it a success and strand the rest silently.
    @MainActor
    func test_partialFailure_surfacesAndDoesNotSettle() async {
        let store = store(at: tempFile())
        let ok = person("Mekenzie"), bad = person("Lauren")
        try? store.add(ok); try? store.add(bad)

        let writer = FakeWriter(outcomes: [
            ok.id: .wrote,
            bad.id: .fail(FakeWriter.StubError(what: "network down")),
        ])
        let backfill = backfill(roster: store, writer: writer)
        let accountID = UUID()

        let state = await backfill.run(accountID: accountID, trigger: .provision)

        XCTAssertEqual(state, .incomplete(added: 1, alreadyPresent: 0,
                                          failures: [.init(name: "Lauren", reason: "network down")]),
                       "one person landing does not make the run a success while another is stranded")
        XCTAssertEqual(state.userFacingMessage,
                       "Couldn't add Lauren (network down) to your family Click yet. Your camera still recognises them on this phone. We'll try again.",
                       "the surfaced line names who is stranded and is honest about what still works")

        // Retried on the next seam; when the network returns, the run completes and settles.
        writer.outcomes[bad.id] = .wrote
        let healed = await backfill.run(accountID: accountID, trigger: .reconcile)
        XCTAssertEqual(healed, .settled(added: 2, alreadyPresent: 0),
                       "the retry heals without a sign-in — the founder's roster self-heals once the write succeeds")
    }

    /// A clean run says NOTHING to the user: no news is genuinely no news, so the loud states stay loud.
    @MainActor
    func test_cleanRun_saysNothingToTheUser() async {
        let store = store(at: tempFile())
        try? store.add(person("Mekenzie"))
        let state = await backfill(roster: store, writer: FakeWriter()).run(accountID: UUID(), trigger: .provision)
        XCTAssertNil(state.userFacingMessage, "a successful migration is not something to nag about")
        XCTAssertNil(RosterCloudBackfill.State.idle.userFacingMessage)
        XCTAssertNil(RosterCloudBackfill.State.running.userFacingMessage)
    }

    /// The wiring-defect state is loud — it is the state that says "nobody's roster can EVER migrate".
    @MainActor
    func test_notWiredState_isSurfaced() {
        XCTAssertNotNil(RosterCloudBackfill.State.notWired.userFacingMessage,
                        "a back-fill that was never wired must announce itself, not fail silent as before")
    }
}
