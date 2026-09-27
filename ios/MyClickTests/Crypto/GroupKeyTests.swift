import XCTest
import CryptoKit
@testable import MyClick

/// Tests for the group-key value types (PROTOCOL.md §6.1, §2).
final class GroupKeyTests: XCTestCase {

    /// §6.1: a group key is a fresh AES-256 symmetric key; two mints differ.
    func test_generate_isFreshAes256() {
        let a = GroupKey.generate()
        let b = GroupKey.generate()
        XCTAssertEqual(a.symmetricKey.rawBytes.count, 32)            // AES-256
        XCTAssertNotEqual(a, b)                                       // fresh each time
        // Three consecutive mints are distinct — not a degenerate constant.
        XCTAssertNotEqual(GroupKey.generate(), GroupKey.generate())
    }

    /// §2/§6.4: a version pairs the integer generation stamp with the key; the first
    /// installed version is 1.
    func test_version_carriesStampAndKey() {
        let key = GroupKey.generate()
        let v1 = GroupKeyVersion(version: GroupKeyVersion.initialVersion, key: key)
        XCTAssertEqual(v1.version, 1)
        XCTAssertEqual(v1.key, key)
        XCTAssertEqual(GroupKeyVersion.initialVersion, 1)
    }

    /// Equality is by version AND key material (so a stale-vs-fresh comparison is honest).
    func test_versionEquality() {
        let key = GroupKey.generate()
        XCTAssertEqual(GroupKeyVersion(version: 3, key: key),
                       GroupKeyVersion(version: 3, key: key))
        XCTAssertNotEqual(GroupKeyVersion(version: 3, key: key),
                          GroupKeyVersion(version: 4, key: key))
        XCTAssertNotEqual(GroupKeyVersion(version: 3, key: key),
                          GroupKeyVersion(version: 3, key: GroupKey.generate()))
    }
}
