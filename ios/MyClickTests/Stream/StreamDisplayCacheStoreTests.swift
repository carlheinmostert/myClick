import XCTest
import CryptoKit
@testable import MyClick

/// Tests for the encrypted on-disk Stream DISPLAY cache (Part a, PROTOCOL.md §8.x). Uses
/// `InMemoryStoreKeyProvider` (no Keychain/Enclave), in the spirit of the pocket-store tests, so the crypto
/// + persistence + crypto-shred + reconcile logic is exercised purely.
@MainActor
final class StreamDisplayCacheStoreTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("displaycache-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeStore() throws -> StreamDisplayCacheStore {
        try StreamDisplayCacheStore(directory: dir, keyProvider: key)
    }
    /// A small distinct JPEG-ish blob. The cache stores opaque bytes, so any Data round-trips byte-identical.
    private func bytes(_ seed: UInt8, _ count: Int = 64) -> Data { Data(repeating: seed, count: count) }

    private func displayURL(_ id: BlobID) -> URL { dir.appendingPathComponent("\(id).display.enc") }
    private func metaURL(_ id: BlobID) -> URL { dir.appendingPathComponent("\(id).meta.enc") }

    // MARK: store/read round-trip (byte-identical)

    func test_store_thenRead_returnsByteIdenticalBytes() throws {
        let store = try makeStore()
        let id = UUID()
        let payload = bytes(0xAB, 200)
        try store.store(blobID: id, displayJPEG: payload, expiresAt: nil, version: 0)
        let read = try store.read(id)
        XCTAssertEqual(read, payload)   // byte-identical round trip through seal/open
    }

    func test_read_miss_returnsNil() throws {
        let store = try makeStore()
        XCTAssertNil(try store.read(UUID()))
    }

    // MARK: key-first crypto-shred

    func test_shred_dropsSidecarFirst_andBytesUnrecoverable() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x11), expiresAt: nil, version: 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL(id).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: displayURL(id).path))
        try store.shred(id)
        // Both files gone — the wrapped key (sidecar) is dropped first, so the blob is unrecoverable even
        // before its own deletion.
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL(id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: displayURL(id).path))
        XCTAssertNil(try store.read(id))
    }

    func test_shred_raisesShredIncomplete_whenABlobSurvives() throws {
        // Force the display blob to survive its delete so the verify-and-raise path fires: set the macOS
        // user-immutable flag (`uchg`) on the file, which makes `removeItem` throw and leaves the file in
        // place. The sidecar is removed first (key gone), the blob survives => `shredIncomplete` (fail-loud,
        // must-fix 2). Clear the flag in defer so teardown can clean up.
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x22), expiresAt: nil, version: 0)
        let blob = displayURL(id)
        try setImmutable(blob, true)
        defer { try? setImmutable(blob, false) }
        XCTAssertThrowsError(try store.shred(id)) { error in
            guard case StoreError.shredIncomplete(let ids) = error else {
                return XCTFail("expected shredIncomplete, got \(error)")
            }
            XCTAssertEqual(ids, [id])
        }
    }

    /// Toggle the macOS user-immutable flag (`uchg`) so a file can be made undeletable for the survivor test.
    private func setImmutable(_ url: URL, _ on: Bool) throws {
        try FileManager.default.setAttributes([.immutable: on], ofItemAtPath: url.path)
    }

    // MARK: TTL-on-read shred

    func test_read_expiredEntry_shredsAndReturnsNil() throws {
        let store = try makeStore()
        let id = UUID()
        let past = Date().addingTimeInterval(-3600)
        // Store with an explicit past expiry (the min() with cacheTTL keeps the past value).
        try store.store(blobID: id, displayJPEG: bytes(0x33), expiresAt: past, version: 0, now: Date().addingTimeInterval(-7200))
        XCTAssertNil(try store.read(id, now: Date()))                 // expired => miss
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL(id).path))   // and crypto-shredded
    }

    // MARK: version-stale (must-fix 4) on read

    func test_read_versionStale_shredsAndReturnsNil() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(0x44), expiresAt: nil, version: 1)
        // A later listing reports a DIFFERENT version (a re-blur supersede bumped it) => invalidate.
        XCTAssertNil(try store.read(id, liveVersion: 2))
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL(id).path))
        // The same version is a hit.
        let id2 = UUID()
        try store.store(blobID: id2, displayJPEG: bytes(0x45), expiresAt: nil, version: 7)
        XCTAssertNotNil(try store.read(id2, liveVersion: 7))
    }

    // MARK: reconcile — orphan blob / sidecar-without-blob / expired / version-stale / live kept

    func test_reconcile_sweepsOrphanBlob() throws {
        let store = try makeStore()
        // A torn write: a `.display.enc` with no sidecar.
        let orphan = dir.appendingPathComponent("\(UUID()).display.enc")
        try bytes(0x55).write(to: orphan)
        try store.reconcile(liveBlobIDs: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    func test_reconcile_dropsExpired_andKeepsLive() throws {
        let store = try makeStore()
        let live = UUID(), expired = UUID()
        try store.store(blobID: live, displayJPEG: bytes(1), expiresAt: Date().addingTimeInterval(3600), version: 0)
        try store.store(blobID: expired, displayJPEG: bytes(2), expiresAt: Date().addingTimeInterval(-1), version: 0,
                        now: Date().addingTimeInterval(-2))
        try store.reconcile(liveBlobIDs: [live, expired], now: Date())
        XCTAssertNotNil(try store.read(live))                         // live + unexpired kept
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL(expired).path))   // expired shredded
    }

    func test_reconcile_dropsVersionStale() throws {
        let store = try makeStore()
        let id = UUID()
        try store.store(blobID: id, displayJPEG: bytes(3), expiresAt: nil, version: 1)
        try store.reconcile(liveBlobIDs: [id], liveVersions: [id: 2])   // version bumped on the relay
        XCTAssertNil(try store.read(id))
    }

    // MARK: RECEIVER reconcile-against-live-list (must-fix 1)

    func test_reconcile_shredsCachedBlobAbsentFromLiveList() throws {
        // The PRIMARY receiver-side retract/expiry path: a blob no longer in the live listing (retracted by
        // its owner, who never told THIS receiver) is crypto-shredded from the cache.
        let store = try makeStore()
        let stillLive = UUID(), retracted = UUID()
        try store.store(blobID: stillLive, displayJPEG: bytes(4), expiresAt: nil, version: 0)
        try store.store(blobID: retracted, displayJPEG: bytes(5), expiresAt: nil, version: 0)
        // The fresh listing contains only `stillLive`.
        try store.reconcile(liveBlobIDs: [stillLive])
        XCTAssertNotNil(try store.read(stillLive))
        XCTAssertNil(try store.read(retracted))
        XCTAssertFalse(FileManager.default.fileExists(atPath: displayURL(retracted).path))
    }

    // MARK: Launch reconcile must NOT nuke the cache (the cold-relaunch re-download bug)

    func test_reconcile_nilLiveSet_keepsLiveEntries_acrossLaunch() throws {
        // REGRESSION: the LAUNCH reconcile runs before the first feed list, so the live set is UNKNOWN (nil).
        // It must drop only expired / orphan entries and KEEP everything else. Passing an empty Set here
        // (treating "unknown" as "nothing is live") nuked the whole cache on every cold open and forced a
        // full re-download — the bug this guards. With `nil`, live entries survive the relaunch.
        let store = try makeStore()
        let a = UUID(), b = UUID()
        try store.store(blobID: a, displayJPEG: bytes(6), expiresAt: nil, version: 0)
        try store.store(blobID: b, displayJPEG: bytes(7), expiresAt: nil, version: 0)
        try store.reconcile(liveBlobIDs: nil, now: Date())   // launch: live set not known yet
        XCTAssertNotNil(try store.read(a))   // survives the launch reconcile (was nuked before the fix)
        XCTAssertNotNil(try store.read(b))
    }

    // MARK: size-cap LRU eviction (must-fix 3)

    func test_sizeCap_evictsLeastRecentlyUsed_throughCryptoShred() throws {
        // A tiny injected cap so the store evicts deterministically. Each entry's on-disk footprint is the
        // sealed blob (~payload + GCM overhead) + the sealed sidecar (~hundreds of bytes); a 1500-byte cap
        // holds 2 of these ~700-byte-payload entries, so storing a 3rd evicts exactly one — the LRU.
        let cap = 1500
        let store = try StreamDisplayCacheStore(directory: dir, keyProvider: key, byteCap: cap)
        let a = UUID(), b = UUID(), c = UUID()
        try store.store(blobID: a, displayJPEG: bytes(1, 300), expiresAt: nil, version: 0, now: Date(timeIntervalSince1970: 100))
        try store.store(blobID: b, displayJPEG: bytes(2, 300), expiresAt: nil, version: 0, now: Date(timeIntervalSince1970: 200))
        // Touch `a` so it is most-recently-used; `b` becomes the LRU head.
        _ = try store.read(a, now: Date(timeIntervalSince1970: 250))
        // Storing `c` pushes over the cap => LRU eviction (must-fix 3) drops `b` first, through crypto-shred.
        try store.store(blobID: c, displayJPEG: bytes(3, 300), expiresAt: nil, version: 0, now: Date(timeIntervalSince1970: 300))
        XCTAssertFalse(store.allBlobIDs().contains(b))                // LRU evicted
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL(b).path))     // via crypto-shred, not bare delete
        XCTAssertFalse(FileManager.default.fileExists(atPath: displayURL(b).path))
        XCTAssertTrue(store.allBlobIDs().contains(a))                 // recently-used survives
        XCTAssertTrue(store.allBlobIDs().contains(c))                 // the just-stored survives
    }

    func test_enforceSizeCap_isNoOp_whenUnderCap() throws {
        let store = try makeStore()   // default 500MB cap
        let a = UUID(), b = UUID()
        try store.store(blobID: a, displayJPEG: bytes(1, 100), expiresAt: nil, version: 0)
        try store.store(blobID: b, displayJPEG: bytes(2, 100), expiresAt: nil, version: 0)
        try store.enforceSizeCap()
        XCTAssertEqual(store.allBlobIDs(), [a, b])   // within cap => nothing evicted
    }

    // MARK: orphan-key (wrong store key) swept not thrown

    func test_reconcile_orphanKeyEntry_sweptNotThrown() throws {
        // Write an entry under ONE key, then reconcile with a DIFFERENT store key (a fresh device / rotated
        // key). The sidecar won't open => it must be swept (both files deleted), NOT throw journalCorrupt.
        let keyA = InMemoryStoreKeyProvider()
        let storeA = try StreamDisplayCacheStore(directory: dir, keyProvider: keyA)
        let id = UUID()
        try storeA.store(blobID: id, displayJPEG: bytes(0x66), expiresAt: nil, version: 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL(id).path))

        let keyB = InMemoryStoreKeyProvider()   // a different key
        let storeB = try StreamDisplayCacheStore(directory: dir, keyProvider: keyB)
        XCTAssertNoThrow(try storeB.reconcile(liveBlobIDs: [id]))   // does NOT throw, does NOT brick
        // The unrecoverable entry's files are reclaimed.
        XCTAssertFalse(FileManager.default.fileExists(atPath: metaURL(id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: displayURL(id).path))
        XCTAssertNil(try storeB.read(id))
    }

    // MARK: persists across store instances (cold open)

    func test_cache_survivesAcrossStoreInstances() throws {
        let sharedKey = InMemoryStoreKeyProvider()
        let id = UUID()
        let payload = bytes(0x77, 128)
        let a = try StreamDisplayCacheStore(directory: dir, keyProvider: sharedKey)
        try a.store(blobID: id, displayJPEG: payload, expiresAt: nil, version: 3)
        // A FRESH instance over the same dir + key reads the cached copy (the cold-relaunch property).
        let b = try StreamDisplayCacheStore(directory: dir, keyProvider: sharedKey)
        XCTAssertEqual(try b.read(id, liveVersion: 3), payload)
    }

    // MARK: TTL ceiling — min(entry expiry, cachedAt + cacheTTL)

    func test_store_clampsExpiryToCacheTTL() throws {
        let store = try makeStore()
        let id = UUID()
        let now = Date()
        // A relay expiry FAR beyond the local TTL is clamped to cachedAt + cacheTTL.
        try store.store(blobID: id, displayJPEG: bytes(8), expiresAt: now.addingTimeInterval(365 * 24 * 3600),
                        version: 0, now: now)
        // Reading at now + cacheTTL + 1s must be a miss (the local ceiling applied).
        XCTAssertNil(try store.read(id, now: now.addingTimeInterval(StreamDisplayCacheStore.cacheTTL + 1)))
    }
}
