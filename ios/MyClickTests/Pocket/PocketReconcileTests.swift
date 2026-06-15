import XCTest
import CoreGraphics
@testable import MyClick

final class PocketReconcileTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("recon-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid() -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8)); return ctx.makeImage()!
    }

    func test_reconcile_dropsRecordWithMissingBlob() throws {
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try s.putUndecided(original: solid(), render: solid(), faces: [])
        try FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).render.enc"))
        try s.reconcile()
        XCTAssertEqual(try s.loadAll().count, 0)
        // ADR-0008: a sidecar referencing a missing blob is dropped — the `<id>.meta.enc` file itself is gone.
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(id).meta.enc").path))
    }

    func test_reconcile_deletesOrphanBlob_butNotSidecars() throws {
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let healthy = try s.putUndecided(original: solid(), render: solid(), faces: [])
        // A torn write: blobs on disk, no commit-marker sidecar (ADR-0008 §Atomicity).
        let orphan = dir.appendingPathComponent("\(UUID()).orig.enc")
        try Data([1, 2, 3]).write(to: orphan)
        try s.reconcile()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))               // orphan blob gone
        // The healthy item's sidecar is a `*.meta.enc`, NOT a blob — reconcile must never treat it as an orphan.
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(healthy).meta.enc").path))
        XCTAssertEqual(try s.loadAll().count, 1)
    }

    func test_reconcile_keepsHealthyItem() throws {
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key)
        _ = try s.putUndecided(original: solid(), render: solid(), faces: [])
        try s.reconcile()
        XCTAssertEqual(try s.loadAll().count, 1)
    }

    func test_reconcile_keepsThumbnailBlob_ofHealthyItem() throws {
        // wave-lazy-render: a healthy item's thumbnail blob is REFERENCED, so reconcile must not prune it as an
        // orphan — and the item still loads its thumbnail (not re-derived) afterwards.
        let s = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try s.putUndecided(original: solid(), render: solid(), faces: [])
        let thumb = dir.appendingPathComponent("\(id).thumb.enc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumb.path))   // written at persist time
        try s.reconcile()
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumb.path))   // not pruned
        XCTAssertEqual(try s.loadAll().count, 1)
    }
}
