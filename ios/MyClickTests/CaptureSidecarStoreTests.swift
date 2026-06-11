import XCTest
import CoreGraphics
import CryptoKit
@testable import MyClick

/// The encrypted face-crop sidecar store (ADR-0007 / PROTOCOL §4.8): round-trip, crypto-shred, and
/// launch reconciliation. Uses an in-memory store key + a temp directory per test, in the same
/// protocol+fake spirit as the pocket-store suites (no app-container or keychain bleed between tests).
final class CaptureSidecarStoreTests: XCTestCase {

    private var directories: [URL] = []

    override func tearDown() {
        for dir in directories { try? FileManager.default.removeItem(at: dir) }
        directories.removeAll()
        super.tearDown()
    }

    private func tempStore(key: SymmetricKey = SymmetricKey(size: .bits256)) throws -> CaptureSidecarStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidecars-" + UUID().uuidString, isDirectory: true)
        directories.append(dir)
        return try CaptureSidecarStore(directory: dir, keyProvider: InMemoryStoreKeyProvider(key: key))
    }

    /// A tiny opaque "matcher crop" stand-in: a 32x32 solid grey JPEG.
    private func cropJPEG() throws -> Data {
        let side = 32
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.5, green: 0.4, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try ImageCodec.encodeJPEG(ctx.makeImage()!, quality: 0.8)
    }

    // MARK: - Round trip

    func test_put_thenLoadImage_roundTrips() throws {
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id)
        XCTAssertTrue(store.hasSidecar(forCaptureID: id))
        let image = try store.loadImage(forCaptureID: id)
        XCTAssertEqual(image.width, 32)
        XCTAssertEqual(image.height, 32)
    }

    func test_blobOnDisk_isNotThePlaintextJPEG() throws {
        // The on-disk artefact is AES-GCM ciphertext, not a readable image: decoding the raw file bytes
        // must fail, and they must differ from the plaintext JPEG.
        let store = try tempStore()
        let id = UUID()
        let jpeg = try cropJPEG()
        try store.put(jpeg, forCaptureID: id)
        let dir = directories.last!
        let blobURL = dir.appendingPathComponent("\(id.uuidString).crop.enc")
        let onDisk = try Data(contentsOf: blobURL)
        XCTAssertNotEqual(onDisk, jpeg, "the stored bytes are sealed, not the plaintext JPEG")
        XCTAssertThrowsError(try ImageCodec.decode(onDisk),
                             "the raw blob must not decode as an image")
    }

    func test_rePut_sameId_replaces() throws {
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id)
        try store.put(try cropJPEG(), forCaptureID: id)
        XCTAssertEqual(store.stats().count, 1, "re-putting the same capture id replaces, never duplicates")
    }

    func test_loadImageForReEmbedding_namedSeamWorks() throws {
        // Decrypt-use (b): the named re-embedding seam returns the same crop. No production caller yet —
        // this pins the seam so the future model-upgrade path has a tested route.
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id)
        XCTAssertEqual(try store.loadImageForReEmbedding(forCaptureID: id).width, 32)
    }

    // MARK: - Crypto-shred

    func test_shred_removesImageAndFile() throws {
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id)
        store.shred(captureIDs: [id])
        XCTAssertFalse(store.hasSidecar(forCaptureID: id))
        XCTAssertThrowsError(try store.loadImage(forCaptureID: id), "a shredded sidecar cannot be loaded")
        let blobURL = directories.last!.appendingPathComponent("\(id.uuidString).crop.enc")
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobURL.path), "the blob file is gone")
        XCTAssertEqual(store.stats().count, 0)
    }

    func test_shred_isIdempotent_andScoped() throws {
        let store = try tempStore()
        let doomed = UUID(), kept = UUID()
        try store.put(try cropJPEG(), forCaptureID: doomed)
        try store.put(try cropJPEG(), forCaptureID: kept)
        store.shred(captureIDs: [doomed])
        store.shred(captureIDs: [doomed])               // second shred: no-op, no throw
        store.shred(captureIDs: [UUID()])               // unknown id: nothing to shred
        XCTAssertTrue(store.hasSidecar(forCaptureID: kept), "shred touches only the named ids")
        XCTAssertEqual(store.stats().count, 1)
    }

    // MARK: - Launch reconciliation (§4.8: no orphans)

    func test_reconcile_shredsOrphans_keepsLive() throws {
        let store = try tempStore()
        let live = UUID(), orphan = UUID()
        try store.put(try cropJPEG(), forCaptureID: live)
        try store.put(try cropJPEG(), forCaptureID: orphan)
        store.reconcile(liveCaptureIDs: [live])
        XCTAssertTrue(store.hasSidecar(forCaptureID: live), "a live capture's sidecar survives")
        XCTAssertFalse(store.hasSidecar(forCaptureID: orphan), "an orphan is crypto-shredded")
        let orphanBlob = directories.last!.appendingPathComponent("\(orphan.uuidString).crop.enc")
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanBlob.path))
    }

    func test_reconcile_prunesRecordsWithVanishedBlobs() throws {
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id)
        // Simulate an interrupted write/delete: the blob file vanished but the record remains.
        try FileManager.default.removeItem(
            at: directories.last!.appendingPathComponent("\(id.uuidString).crop.enc"))
        store.reconcile(liveCaptureIDs: [id])
        XCTAssertFalse(store.hasSidecar(forCaptureID: id),
                       "a record with no blob is pruned (nothing left to protect)")
    }

    func test_reconcile_sweepsStrayKeylessBlobs() throws {
        let store = try tempStore()
        let live = UUID()
        try store.put(try cropJPEG(), forCaptureID: live)
        // A stray .crop.enc with no journal record (an interrupted shred's leftover ciphertext).
        let stray = directories.last!.appendingPathComponent("\(UUID().uuidString).crop.enc")
        try Data([0x01, 0x02, 0x03]).write(to: stray)
        store.reconcile(liveCaptureIDs: [live])
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path), "stray ciphertext is removed")
        XCTAssertTrue(store.hasSidecar(forCaptureID: live))
    }

    func test_reconcile_emptyLiveSet_shredsEverything() throws {
        // The roster is legitimately empty (everyone deleted): every sidecar is an orphan.
        let store = try tempStore()
        try store.put(try cropJPEG(), forCaptureID: UUID())
        try store.put(try cropJPEG(), forCaptureID: UUID())
        store.reconcile(liveCaptureIDs: [])
        XCTAssertEqual(store.stats().count, 0)
    }

    // MARK: - Persistence across instances + stats

    func test_sidecars_persistAcrossInstances_underTheSameKey() throws {
        let key = SymmetricKey(size: .bits256)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidecars-" + UUID().uuidString, isDirectory: true)
        directories.append(dir)
        let id = UUID()
        let first = try CaptureSidecarStore(directory: dir,
                                            keyProvider: InMemoryStoreKeyProvider(key: key))
        try first.put(try cropJPEG(), forCaptureID: id)
        let second = try CaptureSidecarStore(directory: dir,
                                             keyProvider: InMemoryStoreKeyProvider(key: key))
        XCTAssertEqual(try second.loadImage(forCaptureID: id).width, 32,
                       "a fresh instance over the same directory + store key reads the sidecar back")
    }

    func test_stats_countsRecordsAndCiphertextBytes() throws {
        let store = try tempStore()
        XCTAssertEqual(store.stats().count, 0)
        try store.put(try cropJPEG(), forCaptureID: UUID())
        try store.put(try cropJPEG(), forCaptureID: UUID())
        let (count, bytes) = store.stats()
        XCTAssertEqual(count, 2)
        XCTAssertGreaterThan(bytes, 0, "stats reports the on-disk ciphertext size")
    }
}
