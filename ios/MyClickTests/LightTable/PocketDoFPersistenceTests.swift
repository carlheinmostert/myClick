import XCTest
import CoreGraphics
@testable import MyClick

final class PocketDoFPersistenceTests: XCTestCase {
    private var storeDir: URL!
    private let key = InMemoryStoreKeyProvider()

    override func setUp() {
        super.setUp()
        storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pocket-dof-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: storeDir)
        super.tearDown()
    }

    private func blank(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    func test_freshCapture_defaultsDoFOff() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let img = blank(32)
        let id = try store.putUndecided(original: img, render: img, faces: [])
        let item = try XCTUnwrap(store.loadAll().first { $0.id == id })
        XCTAssertFalse(item.dof)
        XCTAssertFalse(LightTableFrame(item).dofApplied)
    }

    func test_update_setsKeeps_andClearsDoF() throws {
        let store = try EncryptedPocketStore(directory: storeDir, keyProvider: key)
        let img = blank(32)
        let id = try store.putUndecided(original: img, render: img, faces: [])
        try store.update(id, render: img, faces: [], dof: true)
        XCTAssertTrue(try XCTUnwrap(store.loadAll().first { $0.id == id }).dof)
        // A later update that does NOT mention dof leaves it unchanged (the styleToken rule).
        try store.update(id, render: img, faces: [])
        XCTAssertTrue(try XCTUnwrap(store.loadAll().first { $0.id == id }).dof)
        try store.update(id, render: img, faces: [], dof: false)
        XCTAssertFalse(try XCTUnwrap(store.loadAll().first { $0.id == id }).dof)
    }

    /// A pre-DoF sidecar (no "dof" key) must decode cleanly with the flag absent.
    func test_legacyRecord_decodesWithDoFAbsent() throws {
        let json = """
        {"id":"\(UUID().uuidString)","state":"undecided","createdAt":0,"savedToPhotos":false,\
        "wrappedContentKey":"","originalBlob":"a","renderBlob":"b","faces":[]}
        """
        let record = try JSONDecoder().decode(PocketRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.dof)
    }
}
