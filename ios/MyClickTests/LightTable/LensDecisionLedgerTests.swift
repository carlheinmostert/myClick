import XCTest
import CoreGraphics
@testable import MyClick

/// The lens DECISION LEDGER (build-1513 verdict-nondeterminism instrumentation): JSON-lines record shape,
/// the engine hooks (resolve on request, complete with duration/superseded), and the rotation bound.
@MainActor
final class LensDecisionLedgerTests: XCTestCase {

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("lens-ledger-tests-\(UUID().uuidString)", isDirectory: true)
    }

    private func tempLedger(capacity: Int = 500) -> LensDecisionLedger {
        LensDecisionLedger(directory: tempDir(), capacity: capacity)
    }

    private func image() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    private func face(name: String?, personID: UUID?) -> FaceRecord {
        FaceRecord(rect: CGRect(x: 0, y: 0, width: 10, height: 10), isMatch: true, isHidden: false,
                   source: "detected", shape: "rect", name: name, personID: personID)
    }

    private func json(_ line: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
    }

    // MARK: Record shape

    func test_resolveRecord_carriesDecisionInputs_perFaceVerdicts_andMapStatus() {
        let ledger = tempLedger()
        let lauren = UUID(), photo = UUID(), dest = UUID()
        let faces = [face(name: "Lauren", personID: lauren), face(name: nil, personID: nil)]
        let distribute: [PersonID: Bool] = [lauren: true]
        let key = DestinationLensEngine.Key(photoID: photo, destinationID: dest, style: .mosaic(.square),
                                            faces: faces, distribute: distribute, reviewed: image())

        let seq = ledger.recordResolve(key: key, faces: faces, distribute: distribute,
                                       distributeSource: "cached(1)+refreshing", cacheState: "miss")
        let lines = ledger.snapshotLines()
        XCTAssertEqual(lines.count, 1)
        let record = json(lines[0])
        XCTAssertEqual(record["ev"] as? String, "resolve")
        XCTAssertEqual(record["seq"] as? Int, seq)
        XCTAssertEqual(record["photo"] as? String, photo.uuidString)
        XCTAssertEqual(record["dest"] as? String, dest.uuidString)
        XCTAssertEqual(record["distCount"] as? Int, 1)
        XCTAssertEqual(record["distSource"] as? String, "cached(1)+refreshing")
        XCTAssertEqual(record["cache"] as? String, "miss")
        XCTAssertEqual(record["facesFp"] as? Int, key.facesFingerprint)
        XCTAssertEqual(record["distFp"] as? Int, key.distributeFingerprint)

        let faceEntries = record["faces"] as? [[String: Any]] ?? []
        XCTAssertEqual(faceEntries.count, 2)
        // Lauren: resolved id, explicit true -> keep/member.
        XCTAssertEqual(faceEntries[0]["name"] as? String, "Lauren")
        XCTAssertEqual(faceEntries[0]["pid"] as? String, lauren.uuidString)
        XCTAssertEqual(faceEntries[0]["mem"] as? String, "true")
        XCTAssertEqual(faceEntries[0]["decision"] as? String, "keep")
        XCTAssertEqual(faceEntries[0]["reason"] as? String, "member")
        // Unresolved face: nil pid -> absent lookup -> obscure/id?.
        XCTAssertNil(faceEntries[1]["pid"] as? String)
        XCTAssertEqual(faceEntries[1]["mem"] as? String, "absent")
        XCTAssertEqual(faceEntries[1]["decision"] as? String, "obscure")
        XCTAssertEqual(faceEntries[1]["reason"] as? String, "id?")
    }

    func test_completeRecord_joinsBySeq() {
        let ledger = tempLedger()
        ledger.recordComplete(seq: 77, duration: 0.1834, ok: true, superseded: false)
        let record = json(ledger.snapshotLines()[0])
        XCTAssertEqual(record["ev"] as? String, "complete")
        XCTAssertEqual(record["seq"] as? Int, 77)
        XCTAssertEqual(record["ms"] as? Int, 183)
        XCTAssertEqual(record["ok"] as? Bool, true)
        XCTAssertEqual(record["superseded"] as? Bool, false)
    }

    // MARK: Rotation bound

    func test_rotation_keepsNewestCapacityLines() {
        let ledger = tempLedger(capacity: 50)
        for i in 0..<200 {
            ledger.recordComplete(seq: i, duration: 0, ok: true, superseded: false)
        }
        let lines = ledger.snapshotLines()
        XCTAssertLessThanOrEqual(lines.count, 60, "bounded: capacity + slack, never unbounded growth")
        // The newest record always survives rotation.
        XCTAssertEqual(json(lines[lines.count - 1])["seq"] as? Int, 199)
    }

    // MARK: On-disk privacy posture (ADR-0005 scratch) + the off-by-default names gate

    /// The ledger file — which carries typed display names — must land with the ADR-0005 scratch posture:
    /// excluded from iCloud/iTunes backup, and (on a device) `NSFileProtectionComplete`. The simulator does
    /// not enforce data protection, so the protection-class assertion is conditional; backup exclusion is the
    /// property that actually stops the leak and it is asserted unconditionally.
    func test_ledgerFile_carriesScratchPosture() {
        let dir = tempDir()
        let ledger = LensDecisionLedger(directory: dir, capacity: 500)   // default isEnabled == { true }
        ledger.recordComplete(seq: 1, duration: 0, ok: true, superseded: false)
        _ = ledger.snapshotLines()   // sync barrier over the IO queue: the append + posture write have run

        let url = dir.appendingPathComponent(LensDecisionLedger.relativePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let backup = try? url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(backup?.isExcludedFromBackup, true, "ledger must be excluded from iCloud backup")
        if let prot = try? FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey]
            as? FileProtectionType {
            XCTAssertEqual(prot, .complete, "when the platform reports protection, it must be complete")
        }
    }

    /// With the master switch OFF (the default), the names ledger writes NOTHING — no file, no line, no
    /// display name on disk. This is the gate that closes the production leak.
    func test_disabledLedger_writesNothingToDisk() {
        let dir = tempDir()
        let ledger = LensDecisionLedger(directory: dir, capacity: 500, isEnabled: { false })
        let lauren = UUID()
        let faces = [face(name: "Lauren", personID: lauren)]
        let key = DestinationLensEngine.Key(photoID: UUID(), destinationID: UUID(), style: .mosaic(.square),
                                            faces: faces, distribute: [lauren: true], reviewed: image())
        _ = ledger.recordResolve(key: key, faces: faces, distribute: [lauren: true],
                                 distributeSource: "cached(1)", cacheState: "miss")
        ledger.recordComplete(seq: 1, duration: 0.1, ok: true, superseded: false)

        XCTAssertEqual(ledger.snapshotLines(), [], "disabled ledger records nothing")
        let url = dir.appendingPathComponent(LensDecisionLedger.relativePath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "disabled ledger writes no file")
    }

    // MARK: Engine hooks

    /// A cache-missing request appends a resolve event; its completion appends a joined complete event
    /// carrying the superseded flag when the selection has moved on.
    /// Same continuation-gated resolver idiom as `DestinationLensEngineTests.GatedResolver`.
    @MainActor
    private final class Gate {
        var completions: [CheckedContinuation<CGImage?, Never>] = []
        var resolver: DestinationLensEngine.Resolver {
            { [weak self] _, _, _, _, _ in
                await withCheckedContinuation { continuation in
                    guard let self else { continuation.resume(returning: nil); return }
                    self.completions.append(continuation)
                }
            }
        }
    }

    func test_engineHooks_resolveAndComplete_withSupersededFlag() async {
        let ledger = tempLedger()
        let gate = Gate()
        let engine = DestinationLensEngine(resolver: gate.resolver)
        engine.ledger = ledger
        let source = image()
        let keyA = DestinationLensEngine.Key(photoID: UUID(), destinationID: UUID(), style: .mosaic(.square),
                                             faces: [], distribute: [:], reviewed: source)
        let keyB = DestinationLensEngine.Key(photoID: UUID(), destinationID: UUID(), style: .mosaic(.square),
                                             faces: [], distribute: [:], reviewed: source)

        engine.request(keyA, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square),
                       distributeSource: "absent")
        engine.request(keyB, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square),
                       distributeSource: "cached(0)")
        var attempts = 0
        while gate.completions.count < 2, attempts < 200 { await Task.yield(); attempts += 1 }
        gate.completions[0].resume(returning: image())   // A lands AFTER B superseded it
        gate.completions[1].resume(returning: image())
        attempts = 0
        while attempts < 20 { await Task.yield(); attempts += 1 }

        let records = ledger.snapshotLines().map(json)
        let resolves = records.filter { $0["ev"] as? String == "resolve" }
        let completes = records.filter { $0["ev"] as? String == "complete" }
        XCTAssertEqual(resolves.count, 2)
        XCTAssertEqual(completes.count, 2)
        XCTAssertEqual(resolves[0]["distSource"] as? String, "absent")
        XCTAssertEqual(resolves[1]["distSource"] as? String, "cached(0)")
        // A's completion is superseded (B was presented by then); B's is not.
        let aSeq = resolves[0]["seq"] as? Int
        let aComplete = completes.first { $0["seq"] as? Int == aSeq }
        XCTAssertEqual(aComplete?["superseded"] as? Bool, true)
        let bSeq = resolves[1]["seq"] as? Int
        let bComplete = completes.first { $0["seq"] as? Int == bSeq }
        XCTAssertEqual(bComplete?["superseded"] as? Bool, false)
    }

    /// A cache HIT still appends a resolve event (cache="hit") — hits are exactly where a wrong-but-cached
    /// render re-presents, so they must be visible in the ledger.
    func test_engineHooks_cacheHit_isLogged() async {
        let ledger = tempLedger()
        let render = image()
        let engine = DestinationLensEngine(resolver: { _, _, _, _, _ in render })
        engine.ledger = ledger
        let source = image()
        let key = DestinationLensEngine.Key(photoID: UUID(), destinationID: UUID(), style: .mosaic(.square),
                                            faces: [], distribute: [:], reviewed: source)
        engine.request(key, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))
        var attempts = 0
        while engine.image(for: key) == nil, attempts < 200 { await Task.yield(); attempts += 1 }
        engine.request(key, reviewed: source, faces: [], distribute: [:], style: .mosaic(.square))

        let cacheStates = ledger.snapshotLines().map(json)
            .filter { $0["ev"] as? String == "resolve" }
            .compactMap { $0["cache"] as? String }
        XCTAssertEqual(cacheStates, ["miss", "hit"])
    }
}
