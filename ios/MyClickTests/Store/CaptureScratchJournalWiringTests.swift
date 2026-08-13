import XCTest
@testable import MyClick

/// Pins the ViewfinderModel <-> CaptureScratchJournal wiring (OCD61 / PROTOCOL §8.4), not the journal in
/// isolation — that lives in `CaptureScratchJournalTests`.
///
/// The two load-bearing contracts on the capture path:
///   (a) `recordVideo` refuse-to-record when registration cannot be committed (fail-closed)
///   (b) the clear file is destroyed through the journal after `processVideoCapture` returns (defer)
///
/// REMAINING GAP (deliberately not closed here): `MyClickApp.init` catches a reconcile throw, logs at fault,
/// and continues — partial §8.4 (fail-loud, not media-surface-blocking). Product behaviour; do not change
/// without Carl. Covered neither by these tests nor by asserting launch blocks capture.
@MainActor
final class CaptureScratchJournalWiringTests: XCTestCase {
    private var dir: URL!
    private var journalURL: URL!
    private var scratchDir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scratch-wiring-\(UUID().uuidString)")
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

    private func tempStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return RosterStore(fileURL: url)
    }

    private func makeModel(journal: CaptureScratchJournal) -> ViewfinderModel {
        ViewfinderModel(store: tempStore(), scratchJournal: journal)
    }

    /// Poll until `predicate` is true, or fail after `timeout`.
    private func waitUntil(_ timeout: TimeInterval = 2.0,
                           _ predicate: @escaping () -> Bool,
                           file: StaticString = #filePath,
                           line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("condition not met within \(timeout)s", file: file, line: line)
    }

    // MARK: - (a) Register-before-record, fail-closed

    /// Happy path through the model: `recordVideo` commits a journal entry BEFORE any clear bytes exist, and
    /// reports the recording as in-flight. Under XCTest the camera start is a no-op, so this pins the
    /// registration seam without needing AVFoundation.
    func test_recordVideo_registersInInjectedJournal_beforeAnyClearFileExists() async throws {
        let journal = makeJournal()
        let model = makeModel(journal: journal)
        model.captureMode = .video

        model.recordVideo()

        XCTAssertTrue(model.isRecordingVideo, "registration succeeded — recording must be marked in-flight")
        XCTAssertNil(model.lastError)
        let outstanding = journal.outstanding()
        XCTAssertEqual(outstanding.count, 1, "recordVideo must commit exactly one journal entry")
        XCTAssertEqual(outstanding.first?.state, .registered)
        let url = URL(fileURLWithPath: outstanding[0].path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "register is a precondition of bytes — the clear file must not exist yet")
        XCTAssertTrue(FileManager.default.fileExists(atPath: journalURL.path),
                      "the record must be durable on the injected journal file")

        // Settle so tearDown does not leave a production-scratch path registered in the temp journal.
        // stopVideoRecording is a camera no-op under XCTest; it only clears the in-flight flags.
        model.stopVideoRecording()
        try journal.destroy(path: url)
    }

    /// FAIL-CLOSED: if the journal cannot commit, `recordVideo` must refuse to record and say so. An
    /// unregistered clear file is exactly the unrecoverable state §8.4 forbids.
    func test_recordVideo_failsClosed_whenJournalRegisterCannotCommit() throws {
        // Parent path is a regular file, so the journal cannot create its directory / write — save() fails.
        let blocker = dir.appendingPathComponent("not-a-directory")
        try Data("x".utf8).write(to: blocker)
        let unwritableJournalURL = blocker.appendingPathComponent("journal.json")
        let journal = CaptureScratchJournal(fileURL: unwritableJournalURL, scratchDirectory: scratchDir)
        let model = makeModel(journal: journal)
        model.captureMode = .video

        model.recordVideo()

        XCTAssertFalse(model.isRecordingVideo, "must not start recording without a durable registration")
        XCTAssertEqual(
            model.lastError,
            "Couldn't start recording — the safety record for the unprocessed clip couldn't be saved.")
        XCTAssertTrue(journal.outstanding().isEmpty,
                      "a failed register must leave no in-memory belief in a record that is not on disk")
    }

    // MARK: - (b) Destroy-after-seal through the model

    /// THE NORMAL PATH THROUGH THE MODEL, NOT THE JOURNAL ALONE.
    ///
    /// `recordVideo` registers → a clear file appears (stand-in for the recorder) →
    /// `cameraSession(_:didFinishRecordingTo:)` runs `processVideoCapture`, whose `defer` destroys through
    /// the injected journal. After the seal path returns, the clear file is gone and the journal is empty.
    func test_processVideoCapture_destroysClearFileThroughInjectedJournal() async throws {
        let journal = makeJournal()
        let model = makeModel(journal: journal)
        model.captureMode = .video

        model.recordVideo()
        let outstanding = journal.outstanding()
        XCTAssertEqual(outstanding.count, 1, "precondition: recordVideo registered a path")
        let url = URL(fileURLWithPath: outstanding[0].path)
        try Data("pretend unobscured movie bytes".utf8).write(to: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        // Drive the same finish callback the camera delivers. Under XCTest start was a no-op, so we
        // synthesise the finished URL ourselves — the wiring under test is the model's destroy path.
        model.cameraSession(model.camera, didFinishRecordingTo: url, error: nil,
                            geometry: .legacyPreBaked)

        await waitUntil {
            !FileManager.default.fileExists(atPath: url.path) && journal.outstanding().isEmpty
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "processVideoCapture defer must destroy the clear file through the journal")
        XCTAssertTrue(journal.outstanding().isEmpty,
                      "a successful destroy clears the record — next launch owes nothing")
        XCTAssertFalse(model.isRecordingVideo)
    }
}
