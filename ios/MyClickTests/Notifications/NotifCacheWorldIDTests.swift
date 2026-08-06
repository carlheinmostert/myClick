import NotificationCryptoKit
import XCTest
@testable import MyClick

/// ADR-0054 §5 — the NSE key cache carries the deployment world so the extension can run the same
/// cross-world check the app runs, and an entry written before that field existed degrades predictably.
///
/// These live in the app test target rather than beside `NotifCache` in the package, because the package's
/// own test target is not in the `MyClick` scheme (`ios/project.yml`) and therefore never runs in CI.
final class NotifCacheWorldIDTests: XCTestCase {

    /// A cache file written by a build before `worldID` existed (schema 1) must still decode, with the world
    /// ABSENT rather than defaulted. The extension reads `nil` and declines the thumbnail; it must never see
    /// a substituted world and run a cross-world check it did not actually perform.
    func test_schemaOneEntry_decodesWithNilWorld_ratherThanFailingOrDefaulting() throws {
        let clickID = UUID()
        let gkvID = UUID()
        let json = """
        {"schemaVersion":1,"entries":[{"clickID":"\(clickID.uuidString)",\
        "groupKeyVersionID":"\(gkvID.uuidString)","wrappedGroupKeyB64":"a1"}]}
        """
        let decoded = try JSONDecoder().decode(NotifCacheFile.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.entries.count, 1)
        XCTAssertEqual(decoded.entries.first?.clickID, clickID)
        XCTAssertEqual(decoded.entries.first?.groupKeyVersionID, gkvID)
        XCTAssertNil(decoded.entries.first?.worldID)
    }

    /// The world survives a write/read round trip, and new files are stamped schema 2 so a reader can tell a
    /// re-warmed file from a stale one.
    func test_worldID_roundTripsAtCurrentSchemaVersion() throws {
        let worldID = UUID()
        let entry = NotifCacheEntry(
            clickID: UUID(),
            groupKeyVersionID: UUID(),
            wrappedGroupKeyB64: "a1",
            clickNameCiphertextB64: nil,
            worldID: worldID)
        let file = NotifCacheFile(entries: [entry])
        XCTAssertEqual(file.schemaVersion, 2)
        XCTAssertEqual(NotifCacheFile.currentSchemaVersion, 2)

        let decoded = try JSONDecoder().decode(
            NotifCacheFile.self, from: JSONEncoder().encode(file))
        XCTAssertEqual(decoded, file)
        XCTAssertEqual(decoded.entries.first?.worldID, worldID)
    }
}
