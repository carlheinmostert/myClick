import XCTest
import RecognitionKit
@testable import MyClick

@MainActor
final class ModeBImporterTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("modeb-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func img(_ s: Int = 8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: s)); return ctx.makeImage()!
    }
    private func store() throws -> EncryptedPocketStore { try EncryptedPocketStore(directory: dir, keyProvider: key) }

    // Fakes
    private struct FixedContext: ModeBContextProviding {
        let snap: BackendRosterProvider.RosterSnapshot
        func currentContext() async -> BackendRosterProvider.RosterSnapshot { snap }
    }
    private struct OneFaceRecognizer: StillRecognizing {
        func process(_ image: CGImage, roster: [EnrolledPerson]) -> ReviewItem? {
            ReviewItem(id: UUID(), original: image,
                       faces: [ReviewFace(rect: CGRect(x: 0, y: 0, width: 4, height: 4), isMatch: false, isHidden: true)])
        }
    }
    private struct PassThroughObscurer: ImageObscuring {
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { image }
    }
    private struct FailingObscurer: ImageObscuring {
        func obscure(_ image: CGImage, blurring boxes: [CGRect],
                     style: ObscureStyle, quality: StyleFill.Quality) -> CGImage? { nil }   // render failure
    }

    private func makeImporter(_ outcome: BackendRosterProvider.RosterOutcome,
                              roster: [EnrolledPerson] = []) throws -> (ModeBImporter, EncryptedPocketStore, LightTableSession) {
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(roster: roster, outcome: outcome)
        let importer = ModeBImporter(context: FixedContext(snap: snap),
                                     recognizer: OneFaceRecognizer(),
                                     obscurer: PassThroughObscurer(),
                                     store: s, session: session)
        return (importer, s, session)
    }

    func test_proceed_sealsEachImageAndSurfacesOnLightTable() async throws {
        let (importer, s, session) = try makeImporter(.ready(contributing: []),
                                                      roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])])
        let result = await importer.importImages([img(), img(), img()])
        if case .imported(let count, _) = result { XCTAssertEqual(count, 3) } else { XCTFail("expected imported") }
        XCTAssertEqual(try s.loadAll().count, 3)            // sealed to the encrypted pocket
        XCTAssertEqual(session.negativeFrames.count, 3)     // surfaced on the Light Table
    }

    func test_proceed_reportsProgressPerImage_increasingDoneOverTotal() async throws {
        let (importer, _, _) = try makeImporter(.ready(contributing: []),
                                                roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])])
        var progress: [(done: Int, total: Int)] = []
        let result = await importer.importImages([img(), img(), img(), img()]) { done, total in
            progress.append((done: done, total: total))
        }
        // onProgress fires once per image (N times), with done counting 1...N and the correct total (N).
        XCTAssertEqual(progress.map(\.done), [1, 2, 3, 4])
        XCTAssertTrue(progress.allSatisfy { $0.total == 4 })
        // The Result reflects all four sealed.
        if case .imported(let count, _) = result { XCTAssertEqual(count, 4) } else { XCTFail("expected imported(4)") }
    }

    func test_renderFailure_progressAdvancesPerAttempt_butCountStaysZero() async throws {
        // A fail-closed skip must still ADVANCE the progress bar (per attempt) without inflating the sealed count.
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])],
                                                        outcome: .ready(contributing: []))
        let importer = ModeBImporter(context: FixedContext(snap: snap),
                                     recognizer: OneFaceRecognizer(),   // a hidden face -> non-empty blurRects
                                     obscurer: FailingObscurer(),        // every obscure render fails -> every photo skipped
                                     store: s, session: session)
        var progress: [(done: Int, total: Int)] = []
        let result = await importer.importImages([img(), img()]) { done, total in
            progress.append((done: done, total: total))
        }
        XCTAssertEqual(progress.map(\.done), [1, 2])          // bar advanced per attempt
        XCTAssertTrue(progress.allSatisfy { $0.total == 2 })
        if case .imported(let count, _) = result { XCTAssertEqual(count, 0) } else { XCTFail("expected imported(0)") }
        XCTAssertEqual(try s.loadAll().count, 0)              // nothing sealed (fail-closed)
    }

    func test_blocked_sealsNothing() async throws {
        let (importer, s, session) = try makeImporter(.outOfPremises)
        let result = await importer.importImages([img(), img()])
        if case .blocked = result {} else { XCTFail("expected blocked") }
        XCTAssertEqual(try s.loadAll().count, 0)
        XCTAssertEqual(session.negativeFrames.count, 0)
    }

    func test_emptyRoster_stillSealsButCarriesBanner() async throws {
        let (importer, s, _) = try makeImporter(.emptyRoster)
        let result = await importer.importImages([img()])
        if case .imported(let count, let banner) = result {
            XCTAssertEqual(count, 1)
            XCTAssertNotNil(banner)
        } else { XCTFail("expected imported with banner") }
        XCTAssertEqual(try s.loadAll().count, 1)
    }

    func test_importedRecords_carryModeImport_andTheContributingClickIDs() async throws {
        let a = BackendRosterProvider.ClickRef(clickID: UUID(), name: "3B")
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(
            roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])],
            outcome: .ready(contributing: [a]))
        let importer = ModeBImporter(context: FixedContext(snap: snap),
                                     recognizer: OneFaceRecognizer(), obscurer: PassThroughObscurer(),
                                     store: s, session: session)
        _ = await importer.importImages([img()])
        // Re-open the sealed sidecar and assert the provenance fields landed (mode + Click ids).
        let journal = PocketJournal(directory: dir, storeKey: try key.storeKey())
        let records = try journal.load()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].mode, "i")
        XCTAssertEqual(records[0].clickRefs, [a.clickID])
    }

    func test_cancel_finishesCurrentThenStops_keepsWhatWasSealed() async throws {
        // ADR-0026 (item #19): cancel is finish-current-then-stop. Cancelling the surrounding task before the run
        // starts still seals the FIRST image (the in-flight photo finishes), then bails — and everything sealed
        // STAYS (non-destructive). Result is `.cancelled` with the kept count.
        let (importer, s, session) = try makeImporter(.ready(contributing: []),
                                                      roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])])
        let task = Task { await importer.importImages([img(), img(), img()]) }
        task.cancel()
        let result = await task.value
        guard case let .cancelled(count, failed) = result else { return XCTFail("expected cancelled") }
        XCTAssertEqual(count, 1)                 // the in-flight photo finished
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(try s.loadAll().count, 1) // and it STAYS sealed in the pocket (non-destructive)
        XCTAssertEqual(session.negativeFrames.count, 1)
    }

    func test_tick_reportsFailedCount_andEventuallyAnETA() async throws {
        // The richer tick carries the cumulative FAILED count (for ERROR cells) and a rolling ETA once it has
        // enough samples. A failing obscurer fails every photo closed, so `failed` climbs 1,2,3,4.
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])],
                                                        outcome: .ready(contributing: []))
        let importer = ModeBImporter(context: FixedContext(snap: snap),
                                     recognizer: OneFaceRecognizer(), obscurer: FailingObscurer(),
                                     store: s, session: session)
        var ticks: [ModeBImporter.ProgressTick] = []
        _ = await importer.importImages([img(), img(), img(), img()], onProgress: { _, _ in }) { tick in
            ticks.append(tick)
        }
        // K19 emits several ticks per photo (the per-photo ring passes decode -> seal -> done stages). The
        // cumulative failed count at each per-photo boundary (done == 1,2,3,4) must climb 1,2,3,4 — every failure
        // counted, none silently skipped. Take the highest `failed` seen at each `done`.
        let failedByDone = (1...4).map { d in ticks.filter { $0.done == d }.map(\.failed).max() ?? -1 }
        XCTAssertEqual(failedByDone, [1, 2, 3, 4])
        XCTAssertEqual(ticks.last?.done, 4)
        // The first tick has too few samples to project an honest time (nil); a later one, with the final image
        // done, has no remaining work so its ETA is also nil — the count is what matters for the failed-cell test.
        XCTAssertNil(ticks.first?.etaSeconds)
    }

    func test_rollingETA_degradesEarly_thenProjects() {
        var eta = RollingETA()
        XCTAssertNil(eta.secondsRemaining(remaining: 10))   // no samples
        eta.record(0.5)
        XCTAssertNil(eta.secondsRemaining(remaining: 10))   // one sample — still too noisy
        eta.record(0.5)
        // Two steady samples -> an honest projection (~0.5s x remaining).
        let est = eta.secondsRemaining(remaining: 10)
        XCTAssertNotNil(est)
        XCTAssertEqual(est ?? 0, 5.0, accuracy: 0.001)
        XCTAssertNil(eta.secondsRemaining(remaining: 0))    // nothing left -> nil
    }

    func test_renderFailure_failsClosed_sealsNothing() async throws {
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])],
                                                        outcome: .ready(contributing: []))
        let importer = ModeBImporter(context: FixedContext(snap: snap),
                                     recognizer: OneFaceRecognizer(),   // a hidden face -> non-empty blurRects
                                     obscurer: FailingObscurer(),        // obscure render fails
                                     store: s, session: session)
        let result = await importer.importImages([img()])
        if case .imported(let count, _) = result { XCTAssertEqual(count, 0) } else { XCTFail("expected imported(0)") }
        // The privacy-critical assertion: a render failure must NOT write the unobscured original to the pocket.
        XCTAssertEqual(try s.loadAll().count, 0)
        XCTAssertEqual(session.negativeFrames.count, 0)
    }
}
