import XCTest
@testable import MyClick

final class EncryptedBlobStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pocket-test-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func test_writeThenRead_roundTrips() throws {
        let store = try EncryptedBlobStore(directory: dir)
        let bytes = Data([10, 20, 30, 40])
        try store.write(bytes, name: "a.blob")
        XCTAssertEqual(try store.read(name: "a.blob"), bytes)
    }

    func test_delete_removesFile() throws {
        let store = try EncryptedBlobStore(directory: dir)
        try store.write(Data([1]), name: "b.blob")
        XCTAssertTrue(store.exists(name: "b.blob"))
        try store.delete(name: "b.blob")
        XCTAssertFalse(store.exists(name: "b.blob"))
    }

    func test_read_missing_throws() throws {
        let store = try EncryptedBlobStore(directory: dir)
        XCTAssertThrowsError(try store.read(name: "nope.blob"))
    }

    func test_writtenFile_isExcludedFromBackup() throws {
        let store = try EncryptedBlobStore(directory: dir)
        try store.write(Data([1, 2]), name: "c.blob")
        let url = dir.appendingPathComponent("c.blob")
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }
}
