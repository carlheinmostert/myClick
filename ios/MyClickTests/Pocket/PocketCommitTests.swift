import XCTest
import CoreGraphics
@testable import MyClick

private final class SpySaver: PhotoSaving {
    var saved: [CGImage] = []
    private(set) var lastStamp: ProvenanceStamp?
    var failAfter: Int? = nil      // throw once this many saves have succeeded
    struct Boom: Error {}
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws {
        if let n = failAfter, saved.count >= n { throw Boom() }
        saved.append(image)
        lastStamp = stamp
    }
}

final class PocketCommitTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("commit-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid(_ g: UInt8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(g) / 255, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return ctx.makeImage()!
    }
    private func store() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: key)
    }

    /// #668: seed tap→read→OK + a matching empty-roster stamp so develop is allowed in these
    /// commit-shape tests (the gate itself is covered by AttentionDevelopGateTests).
    private func unlockDevelop(_ s: EncryptedPocketStore, _ id: UUID, clickRefs: [UUID]? = nil) throws {
        let stamp = RosterVersionStamp.make(roster: [], clickRefs: clickRefs)
        try s.setRosterVersionStamp(id, stamp)
        try s.acknowledgeAttention(id)
    }

    func test_commit_savesStamped_keepsUndecided() async throws {
        let s = try store()
        let stamped = try s.putUndecided(original: solid(1), render: solid(2), faces: [])
        _ = try s.putUndecided(original: solid(3), render: solid(4), faces: [])   // undecided
        try unlockDevelop(s, stamped)
        try s.stamp(stamped)
        let saver = SpySaver()

        try await s.commit(using: saver, liveRoster: [], rosterKnown: true)

        XCTAssertEqual(saver.saved.count, 1)                 // only the stamped one
        let remaining = try s.loadAll()
        XCTAssertEqual(remaining.count, 1)                   // the undecided one stays
        XCTAssertEqual(remaining.first?.state, .undecided)
    }

    func test_commit_buildsStampFromRecord_andHandsItToTheSaver() async throws {
        let s = try store()
        // Seal an import record with one matched-kept face and one hidden face, under one Click.
        let click = UUID()
        let kept = ReviewFace(rect: CGRect(x: 0, y: 0, width: 2, height: 2), isMatch: true, isHidden: false)
        let hidden = ReviewFace(rect: CGRect(x: 2, y: 2, width: 2, height: 2), isMatch: false, isHidden: true)
        let id = try s.putUndecided(original: solid(1), render: solid(2),
                                    faces: [kept, hidden].map(FaceBridge.record),
                                    mode: "i", clickRefs: [click])
        try unlockDevelop(s, id, clickRefs: [click])
        try s.stamp(id)

        let saver = SpySaver()
        try await s.commit(using: saver, liveRoster: [], rosterKnown: true)
        let stamp = try XCTUnwrap(saver.lastStamp, "commit must build a stamp and hand it to the saver")
        XCTAssertEqual(stamp.mode, .import)
        XCTAssertEqual(stamp.clickIDs, [click])
        XCTAssertEqual(stamp.kept, 1)
        XCTAssertEqual(stamp.obscured, 1)
    }

    func test_commit_isIdempotent_afterInterruption() async throws {
        let s = try store()
        let a = try s.putUndecided(original: solid(1), render: solid(2), faces: [])
        let b = try s.putUndecided(original: solid(3), render: solid(4), faces: [])
        try unlockDevelop(s, a); try unlockDevelop(s, b)
        try s.stamp(a); try s.stamp(b)

        let crashy = SpySaver(); crashy.failAfter = 1
        await XCTAssertThrowsErrorAsync(try await s.commit(using: crashy, liveRoster: [], rosterKnown: true))   // dies after 1 save

        // Re-run with a clean saver: the already-saved item must NOT be saved again.
        let resume = SpySaver()
        try await s.commit(using: resume, liveRoster: [], rosterKnown: true)
        XCTAssertEqual(resume.saved.count, 1)                // only the not-yet-saved one
        XCTAssertEqual(try s.loadAll().count, 0)             // both committed + shredded
    }
}

// Small async-throws assertion helper.
func XCTAssertThrowsErrorAsync(_ expression: @autoclosure () async throws -> Void,
                               file: StaticString = #filePath, line: UInt = #line) async {
    do { try await expression(); XCTFail("Expected error", file: file, line: line) }
    catch { /* expected */ }
}
