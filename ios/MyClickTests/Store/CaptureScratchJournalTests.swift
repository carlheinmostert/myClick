import XCTest
@testable import MyClick

/// THE SAFETY NET FOR THE ONE FILE THE MODE A GUARANTEE SAYS MUST NOT SURVIVE.
///
/// A Mode A video / Live Photo is recorded as a raw UNOBSCURED movie in a scratch directory, then sealed into
/// the pocket and destroyed. Before this journal existed the destroy was a bare best-effort
/// `try? FileManager.removeItem` in a `defer` — correct on the normal path and only there. A crash, a jetsam
/// kill, or a dead battery between the write and the seal left that movie on disk with nothing recording that
/// it existed and nothing that would ever look for it (ADR-0005, PROTOCOL §8.4).
///
/// These tests are written to go RED if the journal is removed, not merely to pass alongside it. The
/// crash-recovery case especially: `test_reconcile_destroysAStrandedClearFile_leftByACrash` fabricates exactly
/// the post-crash state (a registered record plus its file, no seal, no destroy) and asserts the file is gone
/// afterwards. Delete the reconciler and it fails; delete the registration and it fails.
final class CaptureScratchJournalTests: XCTestCase {
    private var dir: URL!
    private var journalURL: URL!
    private var scratchDir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratch-journal-\(UUID().uuidString)")
        journalURL = dir.appendingPathComponent("journal.json")
        scratchDir = dir.appendingPathComponent("video-capture", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeJournal() -> CaptureScratchJournal {
        CaptureScratchJournal(fileURL: journalURL, scratchDirectory: scratchDir)
    }

    /// Stand in for the recorder: a file at `name` in the dedicated scratch directory.
    @discardableResult
    private func writeClearMovie(named name: String) throws -> URL {
        let url = scratchDir.appendingPathComponent(name)
        try Data("pretend this is an unobscured movie of somebody's children".utf8).write(to: url)
        return url
    }

    // MARK: - Registration happens BEFORE the bytes, and is durable

    /// The record must be on DISK the moment `register` returns — not in memory awaiting a later flush. A
    /// journal entry that appears after the file is the same bug in a smaller window.
    func test_register_isDurableImmediately_beforeAnyFileExists() throws {
        let url = scratchDir.appendingPathComponent("capture-\(UUID().uuidString).mov")
        XCTAssertTrue(makeJournal().register(path: url), "registration must succeed and report so")

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "the fixture deliberately registers BEFORE writing — that ordering is the point")
        XCTAssertTrue(FileManager.default.fileExists(atPath: journalURL.path),
                      "the record must be on disk, not pending in memory")

        // A COMPLETELY FRESH instance — i.e. what the next launch sees — must find the record.
        let relaunched = makeJournal()
        XCTAssertEqual(relaunched.outstanding().map(\.path), [url.path])
        XCTAssertEqual(relaunched.outstanding().first?.state, .registered)
    }

    /// The journal is excluded from backup, matching the on-device-only posture of everything it describes.
    func test_register_excludesTheJournalFromBackup() throws {
        let url = scratchDir.appendingPathComponent("capture-\(UUID().uuidString).mov")
        XCTAssertTrue(makeJournal().register(path: url))
        let values = try journalURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    // MARK: - The normal path still deletes the file

    /// The journal is a safety net, not a replacement for the delete. The ordinary seal-then-destroy path must
    /// leave the file gone AND the record cleared, so the healthy resting state is an empty journal.
    func test_destroy_removesTheFileAndClearsTheRecord() throws {
        let journal = makeJournal()
        let url = scratchDir.appendingPathComponent("capture-\(UUID().uuidString).mov")
        XCTAssertTrue(journal.register(path: url))
        try writeClearMovie(named: url.lastPathComponent)

        try journal.destroy(path: url)

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "the clear movie must be gone")
        XCTAssertTrue(journal.outstanding().isEmpty, "no work may remain owed after a successful destroy")
        XCTAssertTrue(makeJournal().outstanding().isEmpty, "and the next launch must agree")
    }

    /// Destroying a path whose file never appeared (the recorder failed before writing) is not an error — the
    /// record is settled all the same. Idempotence is what makes a reconciler safe to re-run.
    func test_destroy_isIdempotent_andToleratesAnAbsentFile() throws {
        let journal = makeJournal()
        let url = scratchDir.appendingPathComponent("capture-\(UUID().uuidString).mov")
        XCTAssertTrue(journal.register(path: url))

        XCTAssertNoThrow(try journal.destroy(path: url))
        XCTAssertNoThrow(try journal.destroy(path: url), "a second destroy must be a no-op, not a throw")
        XCTAssertTrue(journal.outstanding().isEmpty)
    }

    // MARK: - Crash recovery — the case the whole class exists for

    /// THE POST-CRASH STATE, FABRICATED EXACTLY.
    ///
    /// Register, write the clear movie, and then simply stop — no seal, no destroy, as if the app were killed
    /// mid-capture. A fresh instance (the next launch) must destroy the stranded movie and clear the record.
    ///
    /// This is the test that must fail if the journal is removed: without the record there is nothing to
    /// reconcile FROM, and the unobscured movie sits in the temp directory forever.
    func test_reconcile_destroysAStrandedClearFile_leftByACrash() throws {
        let url = scratchDir.appendingPathComponent("capture-\(UUID().uuidString).mov")
        do {
            let crashing = makeJournal()
            XCTAssertTrue(crashing.register(path: url))
            try writeClearMovie(named: url.lastPathComponent)
            // ... and the process dies here. No seal. No destroy.
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path),
                      "precondition: the crash left an unobscured movie on disk")

        let relaunched = makeJournal()
        let outcome = try relaunched.reconcile()

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "launch reconciliation MUST destroy the stranded unobscured movie")
        XCTAssertEqual(outcome.strandedDestroyed, 1)
        XCTAssertTrue(relaunched.outstanding().isEmpty, "the record is only cleared once the path is absent")
    }

    /// A crash AFTER the unlink but before the record was cleared leaves a stale record and no file. That is
    /// ordinary, not an alarm: reconciliation clears it and reports it separately from a genuine stranding.
    func test_reconcile_clearsAStaleRecordWhoseFileIsAlreadyGone() throws {
        let url = scratchDir.appendingPathComponent("capture-\(UUID().uuidString).mov")
        XCTAssertTrue(makeJournal().register(path: url))

        let outcome = try makeJournal().reconcile()

        XCTAssertEqual(outcome.staleRecordsCleared, 1)
        XCTAssertEqual(outcome.strandedDestroyed, 0, "no file was stranded — do not cry wolf")
        XCTAssertTrue(makeJournal().outstanding().isEmpty)
    }

    /// PROTOCOL §8.4: "an unjournaled clear file in the dedicated directory is unlinked and reported as an
    /// orphan." Every install that predates this journal is in exactly that state, so the first launch after
    /// the fix is what cleans up whatever the old best-effort delete already lost.
    func test_reconcile_destroysUnjournaledOrphansInTheScratchDirectory() throws {
        let orphan = try writeClearMovie(named: "capture-from-a-build-before-the-journal.mov")

        let outcome = try makeJournal().reconcile()

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path),
                       "a clear file no record describes is still an unobscured movie and must go")
        XCTAssertEqual(outcome.orphansDestroyed, 1)
    }

    /// Reconciliation is idempotent and safe to re-run — the second pass finds nothing and reports nothing.
    func test_reconcile_isIdempotent() throws {
        let url = scratchDir.appendingPathComponent("capture-\(UUID().uuidString).mov")
        XCTAssertTrue(makeJournal().register(path: url))
        try writeClearMovie(named: url.lastPathComponent)

        let journal = makeJournal()
        XCTAssertEqual(try journal.reconcile().strandedDestroyed, 1)
        let second = try journal.reconcile()
        XCTAssertEqual(second.strandedDestroyed, 0)
        XCTAssertEqual(second.staleRecordsCleared, 0)
        XCTAssertEqual(second.orphansDestroyed, 0)
    }

    /// An empty journal on a first launch is the healthy resting state, not a failure.
    func test_reconcile_onAFirstLaunchWithNoJournal_isAQuietNoOp() throws {
        let outcome = try makeJournal().reconcile()
        XCTAssertEqual(outcome.strandedDestroyed, 0)
        XCTAssertEqual(outcome.staleRecordsCleared, 0)
        XCTAssertEqual(outcome.orphansDestroyed, 0)
    }

    // MARK: - Unreadable is UNKNOWN, never empty

    /// THE FAILURE MODE THAT WOULD MAKE THE WHOLE THING A PLACEBO.
    ///
    /// `DeletionTombstone` can read a corrupt file as empty — its worst case is a re-deletable resurrection.
    /// Here, reading a corrupt file as empty would mean silently forgetting an unobscured movie and reporting
    /// a clean sweep. So a present-but-unreadable journal fails LOUD, and reconciliation refuses to claim
    /// success.
    func test_reconcile_failsLoud_whenTheJournalIsPresentButUnreadable() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("this is not the json you are looking for".utf8).write(to: journalURL)

        XCTAssertThrowsError(try makeJournal().reconcile()) { error in
            guard case CaptureScratchJournal.ReconcileFailure.journalUnreadable = error else {
                return XCTFail("expected journalUnreadable, got \(error)")
            }
        }
    }

    /// A path that survives the unlink must NOT be reported reconciled, and the record must survive so the
    /// next launch retries it. Simulated by registering a DIRECTORY at the recorded path with a child, which
    /// `removeItem` cannot remove — a stand-in for any unlink that fails to make the path absent.
    func test_reconcile_keepsTheRecordAndThrows_whenThePathSurvivesTheUnlink() throws {
        let stubborn = scratchDir.appendingPathComponent("capture-stubborn.mov", isDirectory: true)
        try FileManager.default.createDirectory(at: stubborn, withIntermediateDirectories: true)
        let journal = makeJournal()
        XCTAssertTrue(journal.register(path: stubborn))
        // Make the removal fail: an immutable child the delete cannot get past.
        let child = stubborn.appendingPathComponent("locked")
        try Data("x".utf8).write(to: child)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: child.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: child.path) }

        XCTAssertThrowsError(try journal.reconcile(), "a path we cannot prove absent must fail loud")
        XCTAssertEqual(journal.outstanding().map(\.path), [stubborn.path],
                       "the work is still owed — the record must survive for the next launch")
    }

    // MARK: - Support recovery: reset() (AN5 / OCD61)

    /// The escape hatch out of the one state `reconcile()` cannot recover from. A present-but-unreadable
    /// journal makes `reconcile()` throw forever (correctly — it will not claim a sweep it can't substantiate),
    /// so the rare, confirming support Reset must go straight to the ground truth on disk: wipe the journal,
    /// purge every clear file, and come back clean.
    func test_reset_recoversFromAnUnreadableJournal_andPurgesTheScratchDirectory() throws {
        try Data("this is not the json you are looking for".utf8).write(to: journalURL)
        let orphan = try writeClearMovie(named: "capture-left-behind.mov")

        // Precondition: reconcile() cannot make progress here — that is exactly why reset() exists.
        XCTAssertThrowsError(try makeJournal().reconcile())

        let outcome = try makeJournal().reset()

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path),
                       "reset must destroy the unobscured clear file")
        XCTAssertEqual(outcome.orphansDestroyed, 1)
        // The next launch must now read a CLEAN journal — the corrupt file must not re-latch `loadFailed`,
        // so a fresh reconcile() succeeds where it threw before.
        XCTAssertNoThrow(try makeJournal().reconcile(),
                         "after reset the corrupt journal is gone, so the next launch reconciles cleanly")
        XCTAssertTrue(makeJournal().outstanding().isEmpty)
    }

    /// Reset drops any outstanding records too — it abandons whatever the (possibly corrupt) journal claimed
    /// and settles on disk reality — and is fail-loud: a file it cannot prove absent still throws.
    func test_reset_clearsOutstandingRecords() throws {
        let journal = makeJournal()
        let url = scratchDir.appendingPathComponent("capture-\(UUID().uuidString).mov")
        XCTAssertTrue(journal.register(path: url))
        try writeClearMovie(named: url.lastPathComponent)

        _ = try journal.reset()

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(journal.outstanding().isEmpty, "reset leaves no work owed")
        XCTAssertTrue(makeJournal().outstanding().isEmpty, "and the next launch agrees")
    }
}
