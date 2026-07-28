import XCTest
import CoreGraphics
@testable import MyClick

/// THE ONE-TIME CAPTURE-GEOMETRY MIGRATION (AN4 A24), which rides inside `EncryptedPocketStore.reconcile`.
///
/// Capture stopped baking the upright + aspect crop + quality scale into recorded pixels — the per-frame CoreImage
/// pass cost roughly a quarter of every clip's frames — so the render applies them from a sealed
/// `CaptureGeometry`. Every video already in somebody's pocket predates that stamp and has the operations in its
/// pixels ALREADY, so reconcile writes `.legacyPreBaked` onto it once.
///
/// WHY THE MIGRATION IS LOAD-BEARING RATHER THAN A TIDY-UP. Without it the render's refusal
/// (`VideoRenderError.captureGeometryMissing`) is a real, reachable failure that would eat every pre-existing
/// clip. With it, a missing stamp means a record was written WRONG, and the refusal becomes a true assertion.
///
/// The three things it must not do are the three things tested here: rewrite records that are not videos, undo
/// itself on the second run, and bring a torn record back from the dead.
final class CaptureGeometryMigrationTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("geometry-migration-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
    }

    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// A PRE-EXISTING VIDEO GETS STAMPED, and a still is left completely alone.
    ///
    /// The still half is not decoration: keying the migration off record AGE rather than off `originalVideoBlob`
    /// would give every photo in the pocket a meaningless video geometry and rewrite every sidecar to do it. The
    /// question being asked is "is this a movie", and nothing else.
    func test_reconcile_stampsLegacyVideos_andLeavesStillsUntouched() throws {
        let store = try makeStore()
        let video = try store.putRenderingVideo(originalMovie: Data([1, 2, 3, 4]),
                                                placeholderThumbnail: solid(16, 128))
        let still = try store.putUndecided(original: solid(16, 10), render: solid(16, 20), faces: [])

        // As sealed, before any sweep: no stamp on either.
        XCTAssertNil(try store.captureGeometry(for: video))
        XCTAssertNil(try store.captureGeometry(for: still))

        try store.reconcile()

        XCTAssertEqual(try store.captureGeometry(for: video), .legacyPreBaked,
                       "a video sealed before the deferral must be stamped as already-baked")
        XCTAssertNil(try store.captureGeometry(for: still),
                     "a still has no capture geometry to owe — stamping one is the age-keyed bug")
    }

    /// A GEOMETRY ALREADY STAMPED IS NOT OVERWRITTEN, and re-running changes nothing.
    ///
    /// `reconcile` is NOT launch-only — `ViewfinderModel` calls it on camera open and the streaming rig calls it
    /// too — so an idempotent second pass is the difference between one write per record ever and one write per
    /// record per camera open. More seriously, an unconditional stamp would overwrite a real `.deferred` geometry
    /// with `.legacyPreBaked` and silently re-frame every clip captured since the change.
    func test_reconcile_isIdempotent_andNeverDowngradesARealGeometry() throws {
        let store = try makeStore()
        let deferred = CaptureGeometry.deferred(upright: .right, aspect: .fourByThree,
                                                maxLongEdge: 1920, maxShortEdge: 1440)
        let fresh = try store.putRenderingVideo(originalMovie: Data([9, 9, 9]),
                                                placeholderThumbnail: solid(16, 128),
                                                captureGeometry: deferred)
        let legacy = try store.putRenderingVideo(originalMovie: Data([1]),
                                                 placeholderThumbnail: solid(16, 128))

        try store.reconcile()
        try store.reconcile()
        try store.reconcile()

        XCTAssertEqual(try store.captureGeometry(for: fresh), deferred,
                       "a stamped clip must keep its own geometry — overwriting it re-frames the footage")
        XCTAssertEqual(try store.captureGeometry(for: legacy), .legacyPreBaked)
    }

    /// A TORN RECORD IS STILL DROPPED — the migration must not upsert it back into existence.
    ///
    /// `reconcile`'s other job is deleting records whose load-bearing blobs vanished. The migration writes a
    /// sidecar, and a sidecar IS the commit marker (ADR-0008), so running it on the wrong branch of that decision
    /// would re-create the very file the sweep just decided to delete — resurrecting an item with no movie behind
    /// it. It runs on the kept branch only, and this is what says so.
    func test_reconcile_doesNotResurrectATornVideoRecord() throws {
        let store = try makeStore()
        let torn = try store.putRenderingVideo(originalMovie: Data([7, 7, 7]),
                                               placeholderThumbnail: solid(16, 128))
        // Tear it: the load-bearing original movie blob goes away, the sidecar stays.
        let movieBlob = dir.appendingPathComponent("\(torn).origvid.enc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: movieBlob.path))
        try FileManager.default.removeItem(at: movieBlob)

        try store.reconcile()

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("\(torn)\(PocketJournal.sidecarSuffix)").path),
            "the torn record's sidecar must be gone — a migration upsert here would resurrect it")
        XCTAssertTrue(try store.loadAll().isEmpty)
    }
}
