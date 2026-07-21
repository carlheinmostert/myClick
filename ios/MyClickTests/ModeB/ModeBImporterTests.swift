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

    func test_warmUp_emitsRosterThenFaceModelThenPipeline_beforeImporting() async throws {
        // Pre-progress: cold-start stages fire onTick BEFORE any photo is attempted, then phase flips to
        // `.importing` for the attended grid. A blocked gate still emits the roster stage first.
        let (importer, _, _) = try makeImporter(.ready(contributing: []),
                                                roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])])
        var ticks: [ModeBImporter.ProgressTick] = []
        _ = await importer.importImages([img()], onProgress: { _, _ in }) { tick in
            ticks.append(tick)
        }
        let warmPhases = ticks.compactMap { tick -> ModeBImporter.WarmUpStage? in
            if case .warmingUp(let stage) = tick.phase { return stage }
            return nil
        }
        XCTAssertEqual(warmPhases, [.roster, .faceModel, .pipeline])
        XCTAssertTrue(ticks.contains { $0.phase == .importing })
        // Warm-up ticks never claim a photo was attempted.
        XCTAssertTrue(ticks.filter {
            if case .warmingUp = $0.phase { return true }
            return false
        }.allSatisfy { $0.done == 0 })
    }

    func test_warmUp_blockedGate_stillEmitsRosterStage_thenStops() async throws {
        let (importer, s, session) = try makeImporter(.outOfPremises)
        var ticks: [ModeBImporter.ProgressTick] = []
        let result = await importer.importImages([img(), img()], onProgress: { _, _ in }) { tick in
            ticks.append(tick)
        }
        if case .blocked = result {} else { XCTFail("expected blocked") }
        XCTAssertEqual(ticks.count, 1)
        if case .warmingUp(.roster) = ticks[0].phase {} else {
            XCTFail("expected roster warm-up before the gate blocks")
        }
        XCTAssertEqual(try s.loadAll().count, 0)
        XCTAssertEqual(session.negativeFrames.count, 0)
    }

    func test_cancelDuringWarmUp_sealsNothing() async throws {
        // Cancel while roster warm-up is still in flight (slow context) — nothing has been sealed yet,
        // so the result must be `.cancelled(0, 0)` with an empty pocket.
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(
            roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])],
            outcome: .ready(contributing: []))
        let importer = ModeBImporter(context: SlowContext(snap: snap, delayNanoseconds: 200_000_000),
                                     recognizer: OneFaceRecognizer(),
                                     obscurer: PassThroughObscurer(),
                                     store: s, session: session)
        let task = Task { await importer.importImages([img(), img(), img()]) }
        try await Task.sleep(nanoseconds: 30_000_000)   // let the roster stage start
        task.cancel()
        let result = await task.value
        guard case let .cancelled(count, failed) = result else { return XCTFail("expected cancelled") }
        XCTAssertEqual(count, 0)
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(try s.loadAll().count, 0)
        XCTAssertEqual(session.negativeFrames.count, 0)
    }

    /// Context that sleeps before returning — lets cancel land during the roster warm-up stage.
    private struct SlowContext: ModeBContextProviding {
        let snap: BackendRosterProvider.RosterSnapshot
        let delayNanoseconds: UInt64
        func currentContext() async -> BackendRosterProvider.RosterSnapshot {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            return snap
        }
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

    func test_importedFrame_carriesClickContextImmediately_withoutReload() async throws {
        let click = BackendRosterProvider.ClickRef(clickID: UUID(), name: "Greenfield 3B")
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(
            roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])],
            outcome: .ready(contributing: [click]))
        let importer = ModeBImporter(context: FixedContext(snap: snap),
                                     recognizer: OneFaceRecognizer(), obscurer: PassThroughObscurer(),
                                     store: s, session: session)

        _ = await importer.importImages([img()])

        // This is the already-open session: no load/reopen is allowed between import and these assertions.
        let frame = try XCTUnwrap(session.negativeFrames.first)
        XCTAssertEqual(frame.mode, ProvenanceStamp.Mode.import.rawValue)
        XCTAssertEqual(frame.contributingClickIDs, [click.clickID])
        XCTAssertEqual(
            ProvenanceOverlaySummary(frame: frame, clickName: { $0 == click.clickID ? click.name : nil }).clickNames,
            [click.name])
    }

    func test_cancel_finishesCurrentThenStops_keepsWhatWasSealed() async throws {
        // ADR-0026 (item #19): cancel is finish-current-then-stop. Cancel AFTER warm-up once photo 1 is
        // in flight — that photo finishes and stays sealed; later photos do not start.
        let (importer, s, session) = try makeImporter(.ready(contributing: []),
                                                      roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])])
        let gate = CancelGate()
        let task = Task {
            await importer.importImages([img(), img(), img()], onProgress: { _, _ in }) { tick in
                if tick.phase == .importing {
                    gate.signal()
                }
            }
        }
        await gate.wait()
        task.cancel()
        let result = await task.value
        guard case let .cancelled(count, failed) = result else { return XCTFail("expected cancelled") }
        XCTAssertEqual(count, 1)                 // the in-flight photo finished
        XCTAssertEqual(failed, 0)
        XCTAssertEqual(try s.loadAll().count, 1) // and it STAYS sealed in the pocket (non-destructive)
        XCTAssertEqual(session.negativeFrames.count, 1)
    }

    /// Tiny async gate so a test can cancel the import Task the moment `.importing` begins.
    private final class CancelGate: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<Void, Never>?
        private var fired = false
        func signal() {
            lock.lock()
            defer { lock.unlock() }
            fired = true
            cont?.resume()
            cont = nil
        }
        func wait() async {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock()
                if fired {
                    lock.unlock()
                    c.resume()
                } else {
                    cont = c
                    lock.unlock()
                }
            }
        }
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

    // MARK: - Source-copy release (AN3/OCD60): batch cleanup fires on EVERY importer exit

    /// Plant `count` files and wrap them in a batch whose `cleanup` deletes whatever still exists — the
    /// contract `FilesImportPicker` builds over its claimed temp copies. `decode` deliberately does NOT
    /// delete here: these tests pin the IMPORTER's obligation (invoke `cleanup` on every exit path), so
    /// every planted file's fate rides on the `defer { batch.cleanup() }` alone and a dropped defer fails
    /// ALL of them. The picker's own eager per-photo delete is pinned separately in `ImagePickerTempTests`.
    private func plantedBatch(count: Int) throws -> (batch: ModeBImportBatch, files: [URL]) {
        let picked = dir.appendingPathComponent("picked")
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
        var files: [URL] = []
        for i in 0..<count {
            let url = picked.appendingPathComponent("planted-\(i).jpg")
            try Data("x".utf8).write(to: url)
            files.append(url)
        }
        let image = img()
        let tracked = files
        let batch = ModeBImportBatch(count: tracked.count, decode: { index in
            tracked.indices.contains(index) ? image : nil
        }, cleanup: {
            for url in tracked where FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        })
        return (batch, files)
    }

    private func allGone(_ files: [URL]) -> Bool {
        files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }
    }

    func test_batchCleanup_releasesSourceCopies_onImported() async throws {
        let (importer, _, _) = try makeImporter(.ready(contributing: []),
                                                roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])])
        let (batch, files) = try plantedBatch(count: 3)
        let result = await importer.importImages(batch)
        if case .imported(let count, _) = result { XCTAssertEqual(count, 3) } else { XCTFail("expected imported") }
        XCTAssertTrue(allGone(files), "a clean finish left picked source copies on disk")
    }

    func test_batchCleanup_releasesSourceCopies_onBlocked() async throws {
        let (importer, s, _) = try makeImporter(.outOfPremises)
        let (batch, files) = try plantedBatch(count: 2)
        let result = await importer.importImages(batch)
        if case .blocked = result {} else { XCTFail("expected blocked") }
        XCTAssertEqual(try s.loadAll().count, 0)
        XCTAssertTrue(allGone(files),
                      "a blocked gate left picked source copies on disk — the exact stranding this fix closes")
    }

    func test_batchCleanup_releasesSourceCopies_onCancelledMidBatch() async throws {
        let (importer, _, _) = try makeImporter(.ready(contributing: []),
                                                roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])])
        let (batch, files) = try plantedBatch(count: 3)
        let gate = CancelGate()
        let task = Task {
            await importer.importImages(batch, onProgress: { _, _ in }) { tick in
                if tick.phase == .importing {
                    gate.signal()
                }
            }
        }
        await gate.wait()
        task.cancel()
        let result = await task.value
        guard case .cancelled = result else { return XCTFail("expected cancelled") }
        XCTAssertTrue(allGone(files), "a mid-batch cancel left the remaining picked source copies on disk")
    }

    func test_batchCleanup_releasesSourceCopies_onCancelledDuringWarmUp() async throws {
        let s = try store()
        let session = LightTableSession(store: s)
        let snap = BackendRosterProvider.RosterSnapshot(
            roster: [EnrolledPerson(id: UUID(), name: "Sam", captures: [])],
            outcome: .ready(contributing: []))
        let importer = ModeBImporter(context: SlowContext(snap: snap, delayNanoseconds: 200_000_000),
                                     recognizer: OneFaceRecognizer(),
                                     obscurer: PassThroughObscurer(),
                                     store: s, session: session)
        let (batch, files) = try plantedBatch(count: 2)
        let task = Task { await importer.importImages(batch) }
        try await Task.sleep(nanoseconds: 30_000_000)   // let the roster stage start
        task.cancel()
        let result = await task.value
        guard case .cancelled = result else { return XCTFail("expected cancelled") }
        XCTAssertTrue(allGone(files), "a warm-up cancel left every picked source copy on disk")
    }
}
