import XCTest
import CryptoKit
@testable import MyClick

final class StoreKeyTests: XCTestCase {
    func test_inMemoryProvider_returnsStableKey() throws {
        let provider = InMemoryStoreKeyProvider()
        let a = try provider.storeKey()
        let b = try provider.storeKey()
        XCTAssertEqual(a.rawBytes, b.rawBytes)   // same key across calls
    }

    func test_keychainProvider_persistsSameKeyAcrossInstances() throws {
        // Unique service per test run so the simulator keychain stays clean.
        let service = "test.myclick.store.\(UUID().uuidString)"
        let first = try KeychainStoreKeyProvider(service: service).storeKey()
        let second = try KeychainStoreKeyProvider(service: service).storeKey()
        XCTAssertEqual(first.rawBytes, second.rawBytes)
        try KeychainStoreKeyProvider(service: service).deleteForTesting()
    }
}

private extension SymmetricKey {
    var rawBytes: Data { withUnsafeBytes { Data($0) } }
}
