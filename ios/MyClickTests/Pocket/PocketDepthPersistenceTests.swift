import XCTest
import CryptoKit
import CoreGraphics
@testable import MyClick

/// Mode A encrypted capture-depth sidecar (PROTOCOL §8.8 / design §4).
final class PocketDepthPersistenceTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pocket-depth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func blank(_ side: Int = 16) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func depthPayload(side: Int = 16) -> Data {
        var samples = [Float](repeating: 1.5, count: side * side)
        samples[0] = 2.0
        return CaptureDepthMap(width: side, height: side, format: .disparityFloat32,
                               samples: samples).encode()
    }

    func test_putUndecided_withoutDepth_hasNilDepthBlob() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putUndecided(original: blank(), render: blank(), faces: [])
        let items = try store.loadAll()
        XCTAssertEqual(items.first?.id, id)
        XCTAssertFalse(items.first?.hasDepth ?? true)
        XCTAssertNil(try store.decryptDepthMap(id))
    }

    func test_putUndecided_withDepth_roundTripsDecrypt() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let payload = depthPayload()
        let id = try store.putUndecided(original: blank(), render: blank(), faces: [],
                                        depthPayload: payload)
        let items = try store.loadAll()
        XCTAssertTrue(try XCTUnwrap(items.first { $0.id == id }).hasDepth)
        let map = try XCTUnwrap(store.decryptDepthMap(id))
        XCTAssertEqual(map.encode(), payload)
        // Sealed file exists under the store directory.
        let depthURL = dir.appendingPathComponent("\(id).depth.enc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: depthURL.path))
    }

    func test_putUndecided_invalidDepth_sealsWithoutDepthLoud() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putUndecided(original: blank(), render: blank(), faces: [],
                                        depthPayload: Data([0xDE, 0xAD]))
        XCTAssertFalse(try XCTUnwrap(store.loadAll().first { $0.id == id }).hasDepth)
        XCTAssertNil(try store.decryptDepthMap(id))
    }

    func test_shred_removesDepthBlob() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putUndecided(original: blank(), render: blank(), faces: [],
                                        depthPayload: depthPayload())
        let depthURL = dir.appendingPathComponent("\(id).depth.enc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: depthURL.path))
        try store.shred(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: depthURL.path))
    }

    func test_legacySidecar_withoutDepthBlob_decodes() throws {
        let id = UUID()
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: Date(timeIntervalSince1970: 1),
            decidedAt: nil, savedToPhotos: false, wrappedContentKey: Data([1, 2, 3]),
            originalBlob: "\(id).orig", renderBlob: "\(id).render", faces: [])
        var dict = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        dict.removeValue(forKey: "depthBlob")
        dict.removeValue(forKey: "dofTier")
        let data = try JSONSerialization.data(withJSONObject: dict)
        let decoded = try JSONDecoder().decode(PocketRecord.self, from: data)
        XCTAssertNil(decoded.depthBlob)
        XCTAssertNil(decoded.dofTier)
    }
}
