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
        func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? { image }
    }
    private struct FailingObscurer: ImageObscuring {
        func obscure(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? { nil }   // render failure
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
