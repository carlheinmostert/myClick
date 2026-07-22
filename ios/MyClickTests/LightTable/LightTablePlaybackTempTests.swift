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
///    a file young enough to still be in use. Since AN3/OCD60 "ours" spans a prefix LIST
///    (`sweptPrefixes`): the playback temps minted here; Mode B's claimed Files-picker copies
///    (`ModeBImportTemp`) — cleartext picked originals; the video render worker's staged movies
///    (`VideoRenderWorker`) — the `videorender-in-` file is the decrypted UNOBSCURED ORIGINAL; and
///    the pocket's develop temps (`EncryptedPocketStore`). All share this same one reaper as their
///    crash backstop.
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
    /// prefixes and must never blindly empty the directory, however old the other files are.
    func test_sweep_leavesNonMatchingFilesAloneHoweverOld() throws {
        let foreign = try write("com.apple.something.cache", age: 86_400)
        let alsoForeign = try write("roster.json", age: 86_400)
        // The pre-fix name, which the sweep is deliberately NOT taught: it is not ours to recognise any
        // more, and matching a bare `play-` prefix in a shared directory would be reckless.
        let legacy = try write("play-\(UUID()).mov", age: 86_400)
        // A near-miss of the Mode B prefix (no trailing separator) is not ours either.
        let nearMiss = try write("myclick-modeb-importx.jpg", age: 86_400)
        // Near-misses of the render-worker and pocket-develop prefixes (no trailing separator): not ours.
        let renderNearMiss = try write("videorender-input.mov", age: 86_400)
        let developNearMiss = try write("myclick-pocket-developx.mov", age: 86_400)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertTrue(exists(foreign))
        XCTAssertTrue(exists(alsoForeign))
        XCTAssertTrue(exists(legacy))
        XCTAssertTrue(exists(nearMiss))
        XCTAssertTrue(exists(renderNearMiss))
        XCTAssertTrue(exists(developNearMiss))
        XCTAssertTrue(report.reaped.isEmpty)
        XCTAssertEqual(report.spared, 0, "a non-matching file was even considered")
    }

    /// All three rules at once, across EVERY owned namespace — the state a real launch meets.
    func test_sweep_reapsOnlyOurOldFiles() throws {
        let oldOurs = try write(
            LightTablePlaybackTemp.url(for: .keyStill, frameID: UUID(), pathExtension: "mov", in: dir).lastPathComponent,
            age: 3600)
        let oldModeB = try write(
            ModeBImportTemp.url(pathExtension: "jpg", in: dir).lastPathComponent,
            age: 3600)
        let oldRenderIn = try write(
            "\(VideoRenderWorker.tempInputFilenamePrefix)\(UUID()).mov", age: 3600)
        let oldDevelop = try write(
            "\(EncryptedPocketStore.developTempFilenamePrefix)\(UUID()).mov", age: 3600)
        let freshOurs = try write(
            LightTablePlaybackTemp.url(for: .livePair, frameID: UUID(), pathExtension: "heic", in: dir).lastPathComponent,
            age: 1)
        let oldForeign = try write("someone-elses-file.mov", age: 3600)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertFalse(exists(oldOurs))
        XCTAssertFalse(exists(oldModeB))
        XCTAssertFalse(exists(oldRenderIn))
        XCTAssertFalse(exists(oldDevelop))
        XCTAssertTrue(exists(freshOurs))
        XCTAssertTrue(exists(oldForeign))
        XCTAssertEqual(Set(report.reaped), [oldOurs.lastPathComponent, oldModeB.lastPathComponent,
                                            oldRenderIn.lastPathComponent, oldDevelop.lastPathComponent])
        XCTAssertEqual(report.spared, 1)
    }

    // MARK: - 3. The sweep also backstops Mode B's claimed picker copies (AN3/OCD60)

    /// A Mode B picker copy stranded by a crash between pick and decode is CLEARTEXT of a picked
    /// original. The one launch reaper must recognise and remove it.
    func test_sweep_reapsAnOldModeBImportCopy() throws {
        let orphan = try write(ModeBImportTemp.url(pathExtension: "jpg", in: dir).lastPathComponent,
                               age: 3600)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertFalse(exists(orphan), "a stranded cleartext picked copy was left on disk")
        XCTAssertEqual(report.reaped, [orphan.lastPathComponent])
        XCTAssertTrue(report.failed.isEmpty)
    }

    /// The same safety pin as the playback temps: a fresh Mode B copy may belong to an import in
    /// flight RIGHT NOW and must be spared.
    func test_sweep_sparesAFreshModeBImportCopy() throws {
        let live = try write(ModeBImportTemp.url(pathExtension: "jpg", in: dir).lastPathComponent,
                             age: 0)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertTrue(exists(live), "the sweep deleted a copy young enough to belong to a pick in progress")
        XCTAssertTrue(report.reaped.isEmpty)
        XCTAssertEqual(report.spared, 1)
    }

    // MARK: - 4. The sweep also backstops the video render worker's staged movies

    /// THE HIGH-SEVERITY CASE this coverage exists for. `VideoRenderWorker.renderOne` stages the
    /// DECRYPTED UNOBSCURED ORIGINAL as `videorender-in-<id>.mov`; a jetsam / force-quit mid-render
    /// outlives the in-process `defer`, and if the pocket item is later shredded no re-render can
    /// ever heal the strand. The one launch reaper must recognise and remove both worker namespaces.
    func test_sweep_reapsOldRenderWorkerTemps() throws {
        let id = UUID()
        let strandedOriginal = try write(
            "\(VideoRenderWorker.tempInputFilenamePrefix)\(id).mov", age: 3600)
        let strandedRender = try write(
            "\(VideoRenderWorker.tempOutputFilenamePrefix)\(id).mov", age: 3600)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertFalse(exists(strandedOriginal),
                       "a stranded decrypted UNOBSCURED original movie was left on disk")
        XCTAssertFalse(exists(strandedRender))
        XCTAssertEqual(Set(report.reaped),
                       [strandedOriginal.lastPathComponent, strandedRender.lastPathComponent])
        XCTAssertTrue(report.failed.isEmpty)
    }

    /// The safety pin for the render namespaces: the viewfinder's launch drain re-enqueues
    /// interrupted renders WITHOUT user action, so a worker temp can be genuinely in use while the
    /// launch sweep runs — the minimum age is what makes that race safe.
    func test_sweep_sparesFreshRenderWorkerTemps() throws {
        let id = UUID()
        let liveIn = try write("\(VideoRenderWorker.tempInputFilenamePrefix)\(id).mov", age: 0)
        let liveOut = try write("\(VideoRenderWorker.tempOutputFilenamePrefix)\(id).mov", age: 0)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertTrue(exists(liveIn), "the sweep deleted the input of a render in flight")
        XCTAssertTrue(exists(liveOut), "the sweep deleted the output of a render in flight")
        XCTAssertTrue(report.reaped.isEmpty)
        XCTAssertEqual(report.spared, 2)
    }

    // MARK: - 5. The sweep also backstops the pocket's develop temps

    /// A develop interrupted by a crash strands decrypted OBSCURED derivatives (the render movie /
    /// paired Live Photo halves staged for the Photos save). Same rule: old ones reaped, fresh ones
    /// (a develop takes seconds and may be running right now) spared.
    func test_sweep_reapsOldPocketDevelopTemps_andSparesFreshOnes() throws {
        let id = UUID()
        let orphanMovie = try write(
            "\(EncryptedPocketStore.developTempFilenamePrefix)\(id).mov", age: 3600)
        let orphanStill = try write(
            "\(EncryptedPocketStore.developTempFilenamePrefix)\(id)-live.heic", age: 3600)
        let liveDevelop = try write(
            "\(EncryptedPocketStore.developTempFilenamePrefix)\(UUID())-raw.mov", age: 0)

        let report = try LightTablePlaybackTemp.sweepOrphans(in: dir, olderThan: 60)

        XCTAssertFalse(exists(orphanMovie), "a stranded develop temp movie was left on disk")
        XCTAssertFalse(exists(orphanStill))
        XCTAssertTrue(exists(liveDevelop), "the sweep deleted a temp of a develop in flight")
        XCTAssertEqual(Set(report.reaped),
                       [orphanMovie.lastPathComponent, orphanStill.lastPathComponent])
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
