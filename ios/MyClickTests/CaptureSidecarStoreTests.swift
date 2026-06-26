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

    func test_put_thenLoadSidecar_roundTrips() throws {
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: nil)
        XCTAssertTrue(store.hasSidecar(forCaptureID: id))
        let sidecar = try store.loadSidecar(forCaptureID: id)
        XCTAssertEqual(sidecar.image.width, 32)
        XCTAssertEqual(sidecar.image.height, 32)
        XCTAssertNil(sidecar.matcherRect, "a bare-crop sidecar carries no matcher rect (legacy form)")
    }

    func test_put_withMatcherRect_roundTripsTheRect() throws {
        // The b2 form (stack item 10-B): the stored image is the masked context crop and the journal
        // carries the pixel rect of the aligned matcher crop within it.
        let store = try tempStore()
        let id = UUID()
        let rect = CGRect(x: 12, y: 8, width: 20, height: 20)
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: rect)
        let sidecar = try store.loadSidecar(forCaptureID: id)
        XCTAssertEqual(sidecar.matcherRect, rect, "the matcher rect round-trips through the journal")
        XCTAssertEqual(try store.loadForReEmbedding(forCaptureID: id).matcherRect, rect,
                       "the re-embedding seam reports the same rect (it reads that region)")
    }

    func test_rePut_canUpgradeALegacyEntry_withAMatcherRect() throws {
        // Re-putting the same capture id replaces the record wholesale, so a legacy bare-crop entry can
        // be upgraded to the masked-context form (and the rect can be cleared again by a nil re-put).
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: nil)
        XCTAssertNil(try store.loadSidecar(forCaptureID: id).matcherRect)
        let rect = CGRect(x: 2, y: 2, width: 10, height: 10)
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: rect)
        XCTAssertEqual(try store.loadSidecar(forCaptureID: id).matcherRect, rect)
    }

    func test_journalDecode_legacyRecordsWithoutMatcherRect_stayValid() throws {
        // Decode-compat with the PRE-B2 journal schema: a record JSON with NO matcherRect key — exactly
        // what every sidecar written before this wave looks like on disk — must decode leniently to a
        // valid record with matcherRect == nil, never throw. Pinned at the JSON level via the internal
        // decode seam so the on-disk schema can never silently lose its legacy entries.
        let legacyJSON = """
        [{"id":"\(UUID().uuidString)",
          "wrappedContentKey":"\(Data([1, 2, 3]).base64EncodedString())",
          "blob":"legacy.crop.enc",
          "createdAt":760000000}]
        """.data(using: .utf8)!
        let records = try CaptureSidecarStore.decodeRecords(legacyJSON)
        XCTAssertEqual(records.count, 1)
        XCTAssertNil(records[0].matcherRect, "a legacy record decodes with no matcher rect")
        XCTAssertEqual(records[0].blob, "legacy.crop.enc")
    }

    func test_blobOnDisk_isNotThePlaintextJPEG() throws {
        // The on-disk artefact is AES-GCM ciphertext, not a readable image: decoding the raw file bytes
        // must fail, and they must differ from the plaintext JPEG.
        let store = try tempStore()
        let id = UUID()
        let jpeg = try cropJPEG()
        try store.put(jpeg, forCaptureID: id, personID: UUID(), matcherRect: nil)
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
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: nil)
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: nil)
        XCTAssertEqual(store.stats().count, 1, "re-putting the same capture id replaces, never duplicates")
    }

    func test_loadForReEmbedding_namedSeamWorks() throws {
        // Decrypt-use (b): the named re-embedding seam returns the same crop. No production caller yet —
        // this pins the seam so the future model-upgrade path has a tested route.
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: nil)
        XCTAssertEqual(try store.loadForReEmbedding(forCaptureID: id).image.width, 32)
    }

    // MARK: - Crypto-shred

    func test_shred_removesImageAndFile() throws {
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: nil)
        try store.shred(captureIDs: [id])
        XCTAssertFalse(store.hasSidecar(forCaptureID: id))
        XCTAssertThrowsError(try store.loadSidecar(forCaptureID: id), "a shredded sidecar cannot be loaded")
        let blobURL = directories.last!.appendingPathComponent("\(id.uuidString).crop.enc")
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobURL.path), "the blob file is gone")
        XCTAssertEqual(store.stats().count, 0)
    }

    func test_shred_isIdempotent_andScoped() throws {
        let store = try tempStore()
        let doomed = UUID(), kept = UUID()
        try store.put(try cropJPEG(), forCaptureID: doomed, personID: UUID(), matcherRect: nil)
        try store.put(try cropJPEG(), forCaptureID: kept, personID: UUID(), matcherRect: nil)
        try store.shred(captureIDs: [doomed])
        try store.shred(captureIDs: [doomed])           // second shred: no-op, no throw
        try store.shred(captureIDs: [UUID()])           // unknown id: nothing to shred
        XCTAssertTrue(store.hasSidecar(forCaptureID: kept), "shred touches only the named ids")
        XCTAssertEqual(store.stats().count, 1)
    }

    /// #267 (fail loud): a shred that does NOT actually destroy the bytes must THROW, never silently
    /// report success. We simulate the silent-failure mode by making the blob undeletable — the
    /// directory holding the `.crop.enc` is locked read-only, so `FileManager.removeItem` cannot
    /// delete it and the verify step finds the bytes still present.
    func test_shred_throwsWhenTheBlobCannotBeRemoved() throws {
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: nil)
        let dir = directories.last!
        // Make the blob's directory non-writable so the file cannot be unlinked. Restore in defer so
        // tearDown can clean up regardless of the assertion outcome.
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }

        XCTAssertThrowsError(try store.shred(captureIDs: [id]),
                             "a shred that left the bytes on disk must fail loud, not report success") { error in
            guard case StoreError.shredIncomplete(let ids) = error else {
                return XCTFail("expected StoreError.shredIncomplete, got \(error)")
            }
            XCTAssertEqual(ids, [id], "the failed shred names the capture id whose bytes remain")
        }
    }

    // MARK: - Launch reconciliation (§4.8: no orphans)

    func test_reconcile_shredsOrphans_keepsLive() throws {
        let store = try tempStore()
        let live = UUID(), orphan = UUID()
        try store.put(try cropJPEG(), forCaptureID: live, personID: UUID(), matcherRect: nil)
        try store.put(try cropJPEG(), forCaptureID: orphan, personID: UUID(), matcherRect: nil)
        store.reconcile(liveCaptureIDs: [live])
        XCTAssertTrue(store.hasSidecar(forCaptureID: live), "a live capture's sidecar survives")
        XCTAssertFalse(store.hasSidecar(forCaptureID: orphan), "an orphan is crypto-shredded")
        let orphanBlob = directories.last!.appendingPathComponent("\(orphan.uuidString).crop.enc")
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanBlob.path))
    }

    func test_reconcile_prunesRecordsWithVanishedBlobs() throws {
        let store = try tempStore()
        let id = UUID()
        try store.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: nil)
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
        try store.put(try cropJPEG(), forCaptureID: live, personID: UUID(), matcherRect: nil)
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
        try store.put(try cropJPEG(), forCaptureID: UUID(), personID: UUID(), matcherRect: nil)
        try store.put(try cropJPEG(), forCaptureID: UUID(), personID: UUID(), matcherRect: nil)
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
        try first.put(try cropJPEG(), forCaptureID: id, personID: UUID(), matcherRect: nil)
        let second = try CaptureSidecarStore(directory: dir,
                                             keyProvider: InMemoryStoreKeyProvider(key: key))
        XCTAssertEqual(try second.loadSidecar(forCaptureID: id).image.width, 32,
                       "a fresh instance over the same directory + store key reads the sidecar back")
    }

    func test_stats_countsRecordsAndCiphertextBytes() throws {
        let store = try tempStore()
        XCTAssertEqual(store.stats().count, 0)
        try store.put(try cropJPEG(), forCaptureID: UUID(), personID: UUID(), matcherRect: nil)
        try store.put(try cropJPEG(), forCaptureID: UUID(), personID: UUID(), matcherRect: nil)
        let (count, bytes) = store.stats()
        XCTAssertEqual(count, 2)
        XCTAssertGreaterThan(bytes, 0, "stats reports the on-disk ciphertext size")
    }

    // MARK: - #473: server-store re-key round trip (seal → wrap-under-content-key → recover → decrypt)

    /// In-memory `EnrolmentCropMirroring` double: records uploads, serves them back, supports shred. The
    /// server holds only opaque ciphertext + the per-file key WRAPPED UNDER THE CONTENT KEY — never the
    /// content key itself, exactly as the real server (#473).
    private final class FakeCropMirror: EnrolmentCropMirroring, @unchecked Sendable {
        struct Stored { let personID: UUID; let cropCiphertext: Data; let wrappedFileKey: Data; let modelVersion: String? }
        private let lock = NSLock()
        private(set) var rows: [UUID: Stored] = [:]
        private(set) var uploadCount = 0
        private(set) var shredCount = 0

        func uploadCrop(captureID: UUID, personID: UUID, cropCiphertext: Data, wrappedFileKey: Data, modelVersion: String?) async throws {
            lock.lock(); defer { lock.unlock() }
            rows[captureID] = Stored(personID: personID, cropCiphertext: cropCiphertext,
                                     wrappedFileKey: wrappedFileKey, modelVersion: modelVersion)
            uploadCount += 1
        }
        func fetchAllCrops() async throws -> [ServerCropRow] {
            lock.lock(); defer { lock.unlock() }
            return rows.map { id, s in
                ServerCropRow(captureID: id, personID: s.personID, cropCiphertext: s.cropCiphertext,
                              wrappedFileKey: s.wrappedFileKey, modelVersion: s.modelVersion)
            }
        }
        func shredCrop(captureID: UUID) async throws {
            lock.lock(); defer { lock.unlock() }
            if rows.removeValue(forKey: captureID) != nil { shredCount += 1 }
        }
    }

    /// In-memory `PersonContentKeyRecovering` double: a fixed per-person content key (the value the
    /// person's embeddings + name are already sealed under in production). Recovers the SAME key every
    /// time, mirroring "one embedding, many locks". An unknown person throws (fail loud).
    private final class FakeContentKeyRecoverer: PersonContentKeyRecovering, @unchecked Sendable {
        struct Unknown: Error {}
        private let keys: [UUID: SymmetricKey]
        init(keys: [UUID: SymmetricKey]) { self.keys = keys }
        func recoverContentKey(personID: UUID) async throws -> SymmetricKey {
            guard let key = keys[personID] else { throw Unknown() }
            return key
        }
    }

    private func tempStore(key: SymmetricKey = SymmetricKey(size: .bits256),
                           contentKeys: PersonContentKeyRecovering?,
                           mirror: EnrolmentCropMirroring?) throws -> CaptureSidecarStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sidecars-" + UUID().uuidString, isDirectory: true)
        directories.append(dir)
        return try CaptureSidecarStore(directory: dir, keyProvider: InMemoryStoreKeyProvider(key: key),
                                       contentKeys: contentKeys, mirror: mirror, modelVersion: "mfn-vTEST")
    }

    /// The CORE re-key round trip the brief asks for: seal a crop under a per-file key → wrap that
    /// per-file key under the PERSON CONTENT KEY → (simulate a fresh-device recovery) unwrap with the
    /// recovered content key → decrypt → the original JPEG bytes + matcherRect come back. Exercised
    /// end-to-end through `put` (mirror upload) + a SECOND store with an EMPTY local cache
    /// (`rebuildCacheFromServer`) — the reinstall shape, modulo the real Enclave/RPC.
    func test_serverRekey_survivesAFreshLocalCache_recoveringViaContentKey() async throws {
        let personID = UUID()
        let captureID = UUID()
        let contentKey = SymmetricKey(size: .bits256)
        let recoverer = FakeContentKeyRecoverer(keys: [personID: contentKey])
        let mirror = FakeCropMirror()
        let rect = CGRect(x: 5, y: 6, width: 16, height: 16)
        let jpeg = try cropJPEG()

        // Device A: put → local cache + mirror upload (the upload re-wraps the per-file key under the
        // person content key). The mirror upload is async/detached, so poll until it lands.
        let deviceA = try tempStore(contentKeys: recoverer, mirror: mirror)
        try deviceA.put(jpeg, forCaptureID: captureID, personID: personID, matcherRect: rect)
        try await waitUntil { mirror.uploadCount == 1 }

        // The server row holds opaque ciphertext + the per-file key wrapped UNDER THE CONTENT KEY.
        let serverRow = try XCTUnwrap(mirror.rows[captureID])
        XCTAssertEqual(serverRow.personID, personID)
        XCTAssertEqual(serverRow.modelVersion, "mfn-vTEST")
        XCTAssertThrowsError(try ImageCodec.decode(serverRow.cropCiphertext),
                             "the server crop is sealed ciphertext, not a readable JPEG")
        // The wrapped file key opens ONLY with the content key (the server never holds it).
        let fileKey = try BlobCrypto.unwrap(serverRow.wrappedFileKey, under: contentKey)
        let payload = try BlobCrypto.open(serverRow.cropCiphertext, with: fileKey)
        let (recoveredJPEG, recoveredRect) = try SidecarPayloadCodec.unpack(payload)
        XCTAssertEqual(recoveredJPEG, jpeg, "the original crop bytes survive seal → wrap → unwrap → open")
        XCTAssertEqual(recoveredRect, rect, "the matcher rect travels inside the sealed payload")

        // Device B: a FRESH install — DIFFERENT device store key, EMPTY local cache. It must rebuild the
        // crop from the server by recovering the content key and unwrapping the per-file key.
        let deviceB = try tempStore(key: SymmetricKey(size: .bits256), contentKeys: recoverer, mirror: mirror)
        XCTAssertFalse(deviceB.hasSidecar(forCaptureID: captureID), "device B starts with an empty cache")
        await deviceB.rebuildCacheFromServer(liveCaptureIDs: [captureID])
        XCTAssertTrue(deviceB.hasSidecar(forCaptureID: captureID), "the crop is recovered into device B's cache")
        let sidecar = try deviceB.loadSidecar(forCaptureID: captureID)
        XCTAssertEqual(sidecar.image.width, 32, "the recovered crop decodes to the original image")
        XCTAssertEqual(sidecar.matcherRect, rect, "the recovered matcher rect matches the original")
    }

    /// TAMPER / negative: a server crop ciphertext whose bytes were altered must FAIL to recover (AES-GCM
    /// is authenticated), so the cold-start rebuild skips it (fail-closed) rather than yielding junk; and
    /// the WRONG content key cannot unwrap the per-file key.
    func test_serverRekey_tamperAndWrongKey_failClosed() async throws {
        let personID = UUID()
        let captureID = UUID()
        let contentKey = SymmetricKey(size: .bits256)
        let mirror = FakeCropMirror()
        let store = try tempStore(contentKeys: FakeContentKeyRecoverer(keys: [personID: contentKey]), mirror: mirror)
        try store.put(try cropJPEG(), forCaptureID: captureID, personID: personID, matcherRect: nil)
        try await waitUntil { mirror.uploadCount == 1 }
        let serverRow = try XCTUnwrap(mirror.rows[captureID])

        // 1. WRONG content key cannot unwrap the per-file key (the server is blind without it).
        XCTAssertThrowsError(try BlobCrypto.unwrap(serverRow.wrappedFileKey, under: SymmetricKey(size: .bits256)),
                             "a wrong content key must not unwrap the per-file key")

        // 2. A TAMPERED crop ciphertext fails the rebuild fail-closed: device B recovers the content key,
        //    unwraps the per-file key, but the altered ciphertext won't open — the capture stays absent.
        var tampered = serverRow.cropCiphertext
        tampered[tampered.count / 2] ^= 0xFF
        let tamperMirror = FakeCropMirror()
        try await tamperMirror.uploadCrop(captureID: captureID, personID: personID,
                                          cropCiphertext: tampered, wrappedFileKey: serverRow.wrappedFileKey,
                                          modelVersion: "mfn-vTEST")
        let deviceB = try tempStore(key: SymmetricKey(size: .bits256),
                                    contentKeys: FakeContentKeyRecoverer(keys: [personID: contentKey]),
                                    mirror: tamperMirror)
        await deviceB.rebuildCacheFromServer(liveCaptureIDs: [captureID])
        XCTAssertFalse(deviceB.hasSidecar(forCaptureID: captureID),
                       "a tampered server crop fails AES-GCM auth and is skipped (fail-closed), never decoded")
    }

    /// The local crypto-shred ALSO shreds the server copy (#473), keeping the 1:1 lifecycle across both.
    func test_shred_alsoShredsTheServerCopy() async throws {
        let personID = UUID()
        let captureID = UUID()
        let mirror = FakeCropMirror()
        let store = try tempStore(contentKeys: FakeContentKeyRecoverer(keys: [personID: SymmetricKey(size: .bits256)]),
                                  mirror: mirror)
        try store.put(try cropJPEG(), forCaptureID: captureID, personID: personID, matcherRect: nil)
        try await waitUntil { mirror.uploadCount == 1 }
        XCTAssertNotNil(mirror.rows[captureID], "the server holds the crop after put")

        try store.shred(captureIDs: [captureID])   // local shred is synchronous + fail-loud
        XCTAssertFalse(store.hasSidecar(forCaptureID: captureID), "the local copy is crypto-shredded")
        try await waitUntil { mirror.rows[captureID] == nil }   // the server shred is async/best-effort
        XCTAssertEqual(mirror.shredCount, 1, "the server copy is shred too (1:1 lifecycle)")
    }

    /// The legacy local journal record (pre-#473: no `personID` key) must still decode leniently to a
    /// valid record with `personID == nil` — never throw — so a warm cache from before this wave survives.
    func test_journalDecode_legacyRecordsWithoutPersonID_stayValid() throws {
        let legacyJSON = """
        [{"id":"\(UUID().uuidString)",
          "wrappedContentKey":"\(Data([1, 2, 3]).base64EncodedString())",
          "blob":"legacy.crop.enc",
          "createdAt":760000000}]
        """.data(using: .utf8)!
        let records = try CaptureSidecarStore.decodeRecords(legacyJSON)
        XCTAssertEqual(records.count, 1)
        XCTAssertNil(records[0].personID, "a pre-#473 record decodes with no personID")
        XCTAssertNil(records[0].matcherRect)
    }

    /// The payload codec round-trips the matcher-rect header + JPEG, and treats a BARE (header-less)
    /// payload as a legacy full-bleed JPEG with a nil rect — never throwing on the legacy shape.
    func test_payloadCodec_packsAndUnpacksMatcherRect_andToleratesBareJPEG() throws {
        let jpeg = try cropJPEG()
        let rect = CGRect(x: 3, y: 4, width: 9, height: 11)
        let packed = try SidecarPayloadCodec.pack(jpeg: jpeg, matcherRect: rect)
        let (unpackedJPEG, unpackedRect) = try SidecarPayloadCodec.unpack(packed)
        XCTAssertEqual(unpackedJPEG, jpeg)
        XCTAssertEqual(unpackedRect, rect)

        // A bare JPEG (no MCS1 magic) is the legacy form: returned as-is with a nil rect.
        let (bareJPEG, bareRect) = try SidecarPayloadCodec.unpack(jpeg)
        XCTAssertEqual(bareJPEG, jpeg)
        XCTAssertNil(bareRect)

        // nil matcherRect packs + unpacks to nil (still a valid header).
        let packedNil = try SidecarPayloadCodec.pack(jpeg: jpeg, matcherRect: nil)
        XCTAssertNil(try SidecarPayloadCodec.unpack(packedNil).matcherRect)
    }

    /// Poll a condition until it holds or a short timeout elapses — the detached mirror upload/shred
    /// tasks land asynchronously, so the assertions wait for them deterministically without sleeping.
    private func waitUntil(timeout: TimeInterval = 5,
                           file: StaticString = #filePath, line: UInt = #line,
                           _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)   // 20 ms
        }
        XCTFail("waitUntil timed out", file: file, line: line)
    }
}
