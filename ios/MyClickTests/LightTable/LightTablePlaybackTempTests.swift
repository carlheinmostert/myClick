import XCTest
@testable import MyClick

/// The two halves of the temp-path fix, both pure logic and both hardware-free.
///
/// 1. **Uniqueness.** Every decrypt of an OBSCURED render movie must land on its own path. A shared
///    per-frame path is what let one reader (the loupe) unlink the file another reader (the film
///    strip) was playing — a dead transport, twice over.
/// 2. **The sweep's matching rule.** Unique paths accumulate with nothing reaping them, so the launch
///    sweep is not optional. It must remove OUR orphans, must not remove anything else in
///    `temporaryDirectory` (which is shared with system and framework machinery), and must not remove
///    a file young enough to still be in use.
final class LightTablePlaybackTempTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-playback-temp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// Write a file and backdate BOTH of its timestamps, so the sweep — which judges on the NEWER of
    /// creation / modification — sees it as `age` old.
    @discardableResult
    private func write(_ name: String, age: TimeInterval) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        let stamp = Date().addingTimeInterval(-age)
        try FileManager.default.setAttributes([.creationDate: stamp, .modificationDate: stamp],
                                              ofItemAtPath: url.path)
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: - 1. A unique path per load

    /// THE PIN for half one. Two decrypts of the SAME frame must not resolve to the same file — that
    /// shared path is the whole root cause. Both readers of a frame get their own copy to own and shred.
    func test_twoMintsForTheSameFrame_produceDifferentPaths() {
        let frameID = UUID()
        let first = LightTablePlaybackTemp.url(for: .play, frameID: frameID, pathExtension: "mov", in: dir)
        let second = LightTablePlaybackTemp.url(for: .play, frameID: frameID, pathExtension: "mov", in: dir)

        XCTAssertNotEqual(first, second,
                          "two loads of one frame share a temp path — the loupe can still shred the strip's file")
        XCTAssertTrue(LightTablePlaybackTemp.isOurs(first.lastPathComponent))
        XCTAssertTrue(LightTablePlaybackTemp.isOurs(second.lastPathComponent))
        // The frame id rides along for diagnosis (the controller publishes it as `loadedAssetIdentity`).
        XCTAssertTrue(first.lastPathComponent.contains(frameID.uuidString))
        XCTAssertEqual(first.pathExtension, "mov")
    }

    /// Uniqueness must hold across a realistic burst, not just a pair — the Light Table open fires
    /// several decrypts of one frame in a single beat.
    func test_repeatedMints_neverCollide() {
        let frameID = UUID()
        let names = (0..<64).map {
            _ in LightTablePlaybackTemp.url(for: .play, frameID: frameID, pathExtension: "mov", in: dir)
                .lastPathComponent
        }
        XCTAssertEqual(Set(names).count, names.count, "a minted playback temp path repeated")
    }

    /// The Live pairing hands its caller a still AND a movie. They must be distinct files even though
    /// they share a purpose and a frame.
    func test_livePairStillAndMovie_areDistinctFiles() {
        let frameID = UUID()
        let still = LightTablePlaybackTemp.url(for: .livePair, frameID: frameID, pathExtension: "heic", in: dir)
        let movie = LightTablePlaybackTemp.url(for: .livePair, frameID: frameID, pathExtension: "mov", in: dir)

        XCTAssertNotEqual(still.deletingPathExtension(), movie.deletingPathExtension())
    }

    // MARK: - 2. The sweep

    /// An orphan from a previous run is reaped. Without this, unique paths would just pile up.
    func test_sweep_removesAnOldOrphanOfOurs() throws {
        let orphan = try write(
            LightTablePlaybackTemp.url(for: .play, frameID: UUID(), pathExtension: "mov", in: dir).lastPathComponent,
            age: 3600)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertFalse(exists(orphan), "a stranded decrypted render movie was left on disk")
        XCTAssertEqual(report.reaped, [orphan.lastPathComponent])
        XCTAssertEqual(report.spared, 0)
        XCTAssertTrue(report.failed.isEmpty)
    }

    /// THE SAFETY PIN. A freshly minted file is one that may be OPEN IN A PLAYER RIGHT NOW. Reaping it
    /// would recreate the exact bug this branch fixes, just with the sweep as the trigger instead of a
    /// second controller.
    func test_sweep_sparesAFreshFile() throws {
        let live = try write(
            LightTablePlaybackTemp.url(for: .play, frameID: UUID(), pathExtension: "mov", in: dir).lastPathComponent,
            age: 0)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertTrue(exists(live), "the sweep deleted a file young enough to be playing")
        XCTAssertTrue(report.reaped.isEmpty)
        XCTAssertEqual(report.spared, 1)
    }

    /// `temporaryDirectory` is shared with system and framework machinery. The sweep matches on OUR
    /// prefix and must never blindly empty the directory, however old the other files are.
    func test_sweep_leavesNonMatchingFilesAloneHoweverOld() throws {
        let foreign = try write("com.apple.something.cache", age: 86_400)
        let alsoForeign = try write("roster.json", age: 86_400)
        // The pre-fix name, which the sweep is deliberately NOT taught: it is not ours to recognise any
        // more, and matching a bare `play-` prefix in a shared directory would be reckless.
        let legacy = try write("play-\(UUID()).mov", age: 86_400)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertTrue(exists(foreign))
        XCTAssertTrue(exists(alsoForeign))
        XCTAssertTrue(exists(legacy))
        XCTAssertTrue(report.reaped.isEmpty)
        XCTAssertEqual(report.spared, 0, "a non-matching file was even considered")
    }

    /// All three rules at once, which is the state a real launch meets.
    func test_sweep_reapsOnlyOurOldFiles() throws {
        let oldOurs = try write(
            LightTablePlaybackTemp.url(for: .keyStill, frameID: UUID(), pathExtension: "mov", in: dir).lastPathComponent,
            age: 3600)
        let freshOurs = try write(
            LightTablePlaybackTemp.url(for: .livePair, frameID: UUID(), pathExtension: "heic", in: dir).lastPathComponent,
            age: 1)
        let oldForeign = try write("someone-elses-file.mov", age: 3600)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertFalse(exists(oldOurs))
        XCTAssertTrue(exists(freshOurs))
        XCTAssertTrue(exists(oldForeign))
        XCTAssertEqual(report.reaped, [oldOurs.lastPathComponent])
        XCTAssertEqual(report.spared, 1)
    }

    /// Fail loud: a directory that cannot be enumerated is thrown, never swallowed into a quiet
    /// "swept nothing" that would hide a backstop which is not actually running.
    func test_sweep_throwsWhenTheDirectoryCannotBeRead() {
        let missing = dir.appendingPathComponent("no-such-directory-\(UUID().uuidString)")
        XCTAssertThrowsError(try LightTablePlaybackTemp.sweepOrphans(in: missing, olderThan: 60))
    }

    /// A quiet sweep (nothing orphaned) is the normal case and must report itself as such, so the launch
    /// caller stays silent instead of logging noise on every cold start.
    func test_sweep_ofAnEmptyDirectory_isQuiet() throws {
        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)
        XCTAssertTrue(report.isQuiet)
        XCTAssertEqual(report, LightTablePlaybackTemp.SweepReport())
    }
}
