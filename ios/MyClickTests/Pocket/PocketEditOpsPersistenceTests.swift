import XCTest
import CryptoKit
import CoreGraphics
@testable import MyClick

/// ADR-0035 / PROTOCOL §8.9 — durable edit op-list on the pocket sidecar.
final class PocketEditOpsPersistenceTests: XCTestCase {
    private var dir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pocket-editops-\(UUID().uuidString)")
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

    func test_legacySidecar_withoutEditOps_loadsEmpty() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putUndecided(original: blank(), render: blank(), faces: [])
        let items = try store.loadAll()
        XCTAssertEqual(items.first?.id, id)
        XCTAssertEqual(items.first?.editOps, [])
    }

    func test_updateEditOps_roundTripsAcrossReload() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putUndecided(original: blank(), render: blank(), faces: [])
        let ops: [EditOp] = [
            .doF(id: UUID(), enabled: true),
            .style(id: UUID(), styleToken: "mosaic.square", previousStyleToken: nil),
            .removal(id: UUID(), faceID: UUID())
        ]
        try store.updateEditOps(id, editOps: ops)
        let reloaded = try store.loadAll().first { $0.id == id }
        XCTAssertEqual(reloaded?.editOps, ops)
    }

    func test_updateEditOps_emptyClearsField() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: key)
        let id = try store.putUndecided(original: blank(), render: blank(), faces: [])
        try store.updateEditOps(id, editOps: [.doF(id: UUID(), enabled: true)])
        try store.updateEditOps(id, editOps: [])
        let reloaded = try store.loadAll().first { $0.id == id }
        XCTAssertEqual(reloaded?.editOps, [])
    }

    func test_journal_legacyJSON_withoutEditOpsKey_decodes() throws {
        // Simulate a pre-ADR-0035 sidecar payload (no editOps key).
        let id = UUID()
        let record = PocketRecord(
            id: id, state: .undecided, createdAt: Date(timeIntervalSince1970: 1),
            decidedAt: nil, savedToPhotos: false, wrappedContentKey: Data([1, 2, 3]),
            originalBlob: "\(id).orig", renderBlob: "\(id).render", faces: [])
        var dict = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        dict.removeValue(forKey: "editOps")
        let data = try JSONSerialization.data(withJSONObject: dict)
        let decoded = try JSONDecoder().decode(PocketRecord.self, from: data)
        XCTAssertNil(decoded.editOps)
    }
}
