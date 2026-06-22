import XCTest
import RecognitionKit
@testable import MyClick

/// Covers the Slice-4 ONE-TIME local-roster import ORCHESTRATION — the pure logic that pushes the
/// device's legacy local people into the active Click via the (idempotent) backend writer, aggregates
/// per-person outcomes, and decides whether the per-account "import done" flag may be stamped. The
/// orchestrator is decoupled from the live `EnrolmentBackendWriter` (and from `AuthDiagnostics`) behind
/// two seams so the full matrix — all-new, all-already-present, mixed, total-failure — is deterministic.
final class LocalRosterImporterTests: XCTestCase {

    /// An in-memory `EnrolmentWriting` that returns a primed per-person outcome (a `newlyWritten`
    /// flag) or throws a primed error, keyed by `person.id`. Records every id it was asked to write
    /// so the test can assert it iterated the whole roster (and didn't stop at the first failure).
    final class FakeWriter: EnrolmentWriting, @unchecked Sendable {
        enum Outcome { case wrote, alreadyPresent, fail(Error) }
        struct StubError: Error, Equatable { let what: String }

        private let outcomes: [UUID: Outcome]
        private(set) var attempted: [UUID] = []
        private let lock = NSLock()

        init(outcomes: [UUID: Outcome]) { self.outcomes = outcomes }

        func write(person: EnrolledPerson, accountID: UUID, modelVersion: String)
            async throws -> EnrolmentBackendWriter.Result {
            lock.lock(); attempted.append(person.id); lock.unlock()
            switch outcomes[person.id] ?? .wrote {
            case .wrote:          return .init(serverPersonID: person.id, newlyWritten: true)
            case .alreadyPresent: return .init(serverPersonID: person.id, newlyWritten: false)
            case .fail(let e):    throw e
            }
        }
    }

    private func person(_ name: String) -> EnrolledPerson {
        EnrolledPerson(id: UUID(), name: name, captures: [])
    }

    /// A deterministic reason mapper so a thrown error renders a stable string in the failure summary
    /// (production passes `AuthDiagnostics.userFacingMessage`; the test pins the wording itself).
    private let reason: (Error) -> String = { ($0 as? FakeWriter.StubError)?.what ?? "unknown" }

    @MainActor
    func test_emptyRoster_isANoOp_andMayStampDone() async {
        let importer = LocalRosterImporter(writer: FakeWriter(outcomes: [:]), reason: reason)
        let summary = await importer.run(people: [], accountID: UUID(), modelVersion: "v1")
        XCTAssertEqual(summary.added, 0)
        XCTAssertEqual(summary.alreadyPresent, 0)
        XCTAssertTrue(summary.failures.isEmpty)
        XCTAssertTrue(summary.allSucceeded, "an empty run failed nothing, so the done flag may be stamped")
    }

    @MainActor
    func test_allNew_countsAdded_andMayStampDone() async {
        let a = person("Ada"), b = person("Bo")
        let writer = FakeWriter(outcomes: [a.id: .wrote, b.id: .wrote])
        let importer = LocalRosterImporter(writer: writer, reason: reason)
        let summary = await importer.run(people: [a, b], accountID: UUID(), modelVersion: "v1")
        XCTAssertEqual(summary.added, 2)
        XCTAssertEqual(summary.alreadyPresent, 0)
        XCTAssertTrue(summary.failures.isEmpty)
        XCTAssertTrue(summary.allSucceeded)
        XCTAssertEqual(Set(writer.attempted), Set([a.id, b.id]), "every person is attempted exactly once")
    }

    @MainActor
    func test_idempotentNoOp_alreadyPresentDoesNotCountAsFailure() async {
        // The writer is idempotent: a person already in the backend returns newlyWritten == false. That
        // is a NO-OP success, not a failure — it counts as alreadyPresent and still permits the done flag.
        let a = person("Ada"), b = person("Bo")
        let writer = FakeWriter(outcomes: [a.id: .wrote, b.id: .alreadyPresent])
        let importer = LocalRosterImporter(writer: writer, reason: reason)
        let summary = await importer.run(people: [a, b], accountID: UUID(), modelVersion: "v1")
        XCTAssertEqual(summary.added, 1)
        XCTAssertEqual(summary.alreadyPresent, 1)
        XCTAssertTrue(summary.failures.isEmpty)
        XCTAssertTrue(summary.allSucceeded, "an idempotent no-op is a success — the done flag may be stamped")
    }

    @MainActor
    func test_partialFailure_continuesPastFailures_aggregates_andBlocksDone() async {
        // FAIL-LOUD + AGGREGATED: a per-person failure must NOT abort the run — the importer continues,
        // collects the failures with their reasons, and reports allSucceeded == false so the caller does
        // NOT stamp the done flag (a retry can resend only what didn't land; the writer is idempotent).
        let a = person("Ada"), b = person("Bo"), c = person("Cy")
        let writer = FakeWriter(outcomes: [
            a.id: .wrote,
            b.id: .fail(FakeWriter.StubError(what: "network down")),
            c.id: .wrote])
        let importer = LocalRosterImporter(writer: writer, reason: reason)
        let summary = await importer.run(people: [a, b, c], accountID: UUID(), modelVersion: "v1")

        XCTAssertEqual(summary.added, 2, "Ada and Cy landed even though Bo failed in between")
        XCTAssertEqual(summary.alreadyPresent, 0)
        XCTAssertEqual(summary.failures.count, 1)
        XCTAssertEqual(summary.failures.first?.name, "Bo")
        XCTAssertEqual(summary.failures.first?.reason, "network down")
        XCTAssertFalse(summary.allSucceeded, "a single failure must block the done flag so the run can be retried")
        XCTAssertEqual(Set(writer.attempted), Set([a.id, b.id, c.id]),
                       "the run continued past Bo's failure and attempted Cy")
    }

    @MainActor
    func test_totalFailure_noneAdded_allCollected_blocksDone() async {
        let a = person("Ada"), b = person("Bo")
        let writer = FakeWriter(outcomes: [
            a.id: .fail(FakeWriter.StubError(what: "no active Click")),
            b.id: .fail(FakeWriter.StubError(what: "no active Click"))])
        let importer = LocalRosterImporter(writer: writer, reason: reason)
        let summary = await importer.run(people: [a, b], accountID: UUID(), modelVersion: "v1")
        XCTAssertEqual(summary.added, 0)
        XCTAssertEqual(summary.failures.count, 2)
        XCTAssertFalse(summary.allSucceeded)
    }

    // The human-readable summary line is founder-voice and reflects the three buckets. Pinned so the
    // copy is testable without rendering SwiftUI (the alert just shows this string).
    @MainActor
    func test_summaryLine_readsAllThreeBuckets() async {
        let a = person("Ada"), b = person("Bo"), c = person("Cy")
        let writer = FakeWriter(outcomes: [
            a.id: .wrote,
            b.id: .alreadyPresent,
            c.id: .fail(FakeWriter.StubError(what: "network down"))])
        let importer = LocalRosterImporter(writer: writer, reason: reason)
        let summary = await importer.run(people: [a, b, c], accountID: UUID(), modelVersion: "v1")
        let line = summary.summaryLine
        XCTAssertTrue(line.contains("Added 1"), "names the added count: \(line)")
        XCTAssertTrue(line.contains("1 already"), "names the already-present count: \(line)")
        XCTAssertTrue(line.contains("Cy"), "names the failed person: \(line)")
        XCTAssertTrue(line.contains("network down"), "names the failure reason: \(line)")
    }
}
