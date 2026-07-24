import XCTest
@testable import MyClick

/// The one-shot, age-gated historical Files-import sweep (AN8). Pure logic, hardware-free.
///
/// Pre-AN3/OCD60 installs read `UIDocumentPickerViewController(asCopy: true)` copies without ever
/// deleting them, stranding CLEARTEXT picked originals in an OS-created tmp SUBDIRECTORY that the
/// per-launch owned-temp reaper (`LightTablePlaybackTemp`, tmp root + our prefixes only) cannot reach.
/// These tests pin the three things that make the historical sweep safe and final:
///
///   1. **It reaps a stranded old image in a subdir**, and **spares a fresh one** (the age gate).
///   2. **It only descends into subdirectories**, never the tmp root, and only touches IMAGE files —
///      non-image scratch and root-level files are left strictly alone.
///   3. **The persisted one-shot stamp prevents a re-run** — a second launch does nothing, even if a
///      new old file appears.
final class HistoricalImportTempSweepTests: XCTestCase {
    /// A private stand-in for the app tmp root, so assertions can enumerate it exactly and no test ever
    /// plants into (or sweeps) the shared temporary directory.
    private var tmpRoot: URL!

    override func setUpWithError() throws {
        tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("an8-historical-sweep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmpRoot) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Make an OS-style per-invocation subdirectory of the tmp root.
    private func makeSubdir(_ name: String = UUID().uuidString) throws -> URL {
        let dir = tmpRoot.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Write a file into `dir` and backdate BOTH timestamps, so the sweep — which judges on the NEWER of
    /// creation / modification — sees it as `age` old.
    @discardableResult
    private func write(_ name: String, into dir: URL, age: TimeInterval) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        let stamp = Date().addingTimeInterval(-age)
        try FileManager.default.setAttributes([.creationDate: stamp, .modificationDate: stamp],
                                              ofItemAtPath: url.path)
        return url
    }

    /// A throwaway `UserDefaults` suite per test, so the persisted one-shot stamp is isolated.
    private func freshDefaults() throws -> UserDefaults {
        let name = "an8-sweep-defaults-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: - 1. Age gate: reap the old stray, spare the fresh one

    /// THE PIN. A stranded cleartext copy in a subdir, old enough to be historical, is reaped.
    func test_reapsAnOldStrandedImageInASubdir() throws {
        let subdir = try makeSubdir()
        let stray = try write("IMG_0001.jpg", into: subdir, age: 86_400)

        let report = try HistoricalImportTempSweep.sweepHistoricalImportTemps(underTmp: tmpRoot, olderThan: 3600)

        XCTAssertFalse(exists(stray), "a stranded historical Files-import copy was left on disk")
        XCTAssertEqual(report.reaped, ["IMG_0001.jpg"])
        XCTAssertEqual(report.spared, 0)
        XCTAssertEqual(report.subdirsScanned, 1)
        XCTAssertTrue(report.failed.isEmpty)
    }

    /// THE SAFETY PIN. A fresh file in a subdir may belong to an in-flight import — never touch it.
    func test_sparesAFreshImageInASubdir() throws {
        let subdir = try makeSubdir()
        let fresh = try write("IMG_0002.jpg", into: subdir, age: 0)

        let report = try HistoricalImportTempSweep.sweepHistoricalImportTemps(underTmp: tmpRoot, olderThan: 3600)

        XCTAssertTrue(exists(fresh), "the sweep deleted a file young enough to be an in-flight import")
        XCTAssertTrue(report.reaped.isEmpty)
        XCTAssertEqual(report.spared, 1)
    }

    // MARK: - 2. Scope: subdirs only, image files only

    /// Root-level files are the per-launch reaper's domain and hold live system files — the historical
    /// sweep must never touch the tmp root, however old a file there is.
    func test_leavesRootLevelFilesAlone() throws {
        let rootImage = try write("IMG_9999.jpg", into: tmpRoot, age: 86_400)

        let report = try HistoricalImportTempSweep.sweepHistoricalImportTemps(underTmp: tmpRoot, olderThan: 3600)

        XCTAssertTrue(exists(rootImage), "the sweep reached into the tmp root")
        XCTAssertTrue(report.reaped.isEmpty)
        XCTAssertEqual(report.subdirsScanned, 0)
    }

    /// Only image files are candidates — non-image scratch another framework may stage in a tmp subdir is
    /// out of scope, however old.
    func test_leavesNonImageFilesAlone() throws {
        let subdir = try makeSubdir()
        let doc = try write("notes.txt", into: subdir, age: 86_400)
        let db = try write("cache.sqlite", into: subdir, age: 86_400)
        let noExt = try write("lockfile", into: subdir, age: 86_400)

        let report = try HistoricalImportTempSweep.sweepHistoricalImportTemps(underTmp: tmpRoot, olderThan: 3600)

        XCTAssertTrue(exists(doc))
        XCTAssertTrue(exists(db))
        XCTAssertTrue(exists(noExt))
        XCTAssertTrue(report.reaped.isEmpty)
        XCTAssertEqual(report.spared, 0, "a non-image file was even considered")
    }

    /// The real shape it heals: several OS-named subdirs, a mix of old images (reap), fresh images
    /// (spare), and non-image scratch (ignore), plus a root-level file (ignore).
    func test_reapsOnlyOldImagesInSubdirs_acrossAMix() throws {
        let a = try makeSubdir()
        let b = try makeSubdir()
        let oldA = try write("A_old.heic", into: a, age: 86_400)
        let freshA = try write("A_fresh.heic", into: a, age: 5)
        let oldB = try write("B_old.png", into: b, age: 172_800)
        let scratchB = try write("B_scratch.log", into: b, age: 86_400)
        let root = try write("root.jpg", into: tmpRoot, age: 86_400)

        let report = try HistoricalImportTempSweep.sweepHistoricalImportTemps(underTmp: tmpRoot, olderThan: 3600)

        XCTAssertFalse(exists(oldA))
        XCTAssertFalse(exists(oldB))
        XCTAssertTrue(exists(freshA))
        XCTAssertTrue(exists(scratchB))
        XCTAssertTrue(exists(root))
        XCTAssertEqual(Set(report.reaped), ["A_old.heic", "B_old.png"])
        XCTAssertEqual(report.spared, 1)
        XCTAssertEqual(report.subdirsScanned, 2)
    }

    // MARK: - 3. The one-shot stamp

    /// The stamp fires once: the first `runOnceIfNeeded` sweeps and stamps; the second is a no-op even
    /// though a NEW old stray has appeared since — proving no second sweep runs.
    func test_oneShotStamp_preventsReRun() throws {
        let defaults = try freshDefaults()
        let subdir = try makeSubdir()
        let firstStray = try write("first.jpg", into: subdir, age: 86_400)

        let first = try HistoricalImportTempSweep.runOnceIfNeeded(defaults: defaults, tmpRoot: tmpRoot, olderThan: 3600)
        XCTAssertNotNil(first, "the first run should have executed")
        XCTAssertEqual(first?.reaped, ["first.jpg"])
        XCTAssertFalse(exists(firstStray))

        // A new old stray appears after the one-shot has fired.
        let secondStray = try write("second.jpg", into: subdir, age: 86_400)
        let second = try HistoricalImportTempSweep.runOnceIfNeeded(defaults: defaults, tmpRoot: tmpRoot, olderThan: 3600)

        XCTAssertNil(second, "the one-shot stamp did not block the second run")
        XCTAssertTrue(exists(secondStray), "a second sweep ran despite the one-shot stamp")
        XCTAssertTrue(defaults.bool(forKey: HistoricalImportTempSweep.hasRunDefaultsKey))
    }

    /// A run that completes sets the stamp even when nothing was found — the cleanup is genuinely once.
    func test_runOnceIfNeeded_stampsEvenWhenNothingToReap() throws {
        let defaults = try freshDefaults()

        let report = try HistoricalImportTempSweep.runOnceIfNeeded(defaults: defaults, tmpRoot: tmpRoot, olderThan: 3600)

        XCTAssertNotNil(report)
        XCTAssertTrue(report?.isQuiet ?? false)
        XCTAssertTrue(defaults.bool(forKey: HistoricalImportTempSweep.hasRunDefaultsKey))
    }
}
