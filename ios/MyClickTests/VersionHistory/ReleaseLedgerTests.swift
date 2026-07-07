// MyClickTests/VersionHistory/ReleaseLedgerTests.swift
import XCTest
@testable import MyClick

/// The ledger decoder is the runtime contract for `releases.json`. It must decode the committed shape,
/// preserve order, fall back safely on unknown enum values (forward-compat with a future channel /
/// significance the app doesn't know yet), and THROW a catchable error on a malformed blob rather than
/// trapping — the screen fails soft to an empty state, never a crash.
final class ReleaseLedgerTests: XCTestCase {

    private let twoReleases = """
    {
      "schemaVersion": 1,
      "releases": [
        {
          "version": "0.3",
          "build": 1312,
          "date": "2026-06-28",
          "channel": "testflight",
          "significance": "minor",
          "new": ["Stream photos into a Click.", "Live notifications."],
          "fixed": ["Landscape no longer stretches."]
        },
        {
          "version": "0.1",
          "build": 355,
          "date": "2026-06-14",
          "channel": "closed-beta",
          "significance": "major",
          "headline": "The first myClick",
          "new": ["A private camera."],
          "fixed": []
        }
      ]
    }
    """

    func test_decodesTwoReleases_inOrder_withAllFields() throws {
        let ledger = try ReleaseLedger.decode(Data(twoReleases.utf8))
        XCTAssertEqual(ledger.schemaVersion, 1)
        XCTAssertEqual(ledger.releases.count, 2)

        let first = ledger.releases[0]
        XCTAssertEqual(first.version, "0.3")
        XCTAssertEqual(first.build, 1312)
        XCTAssertEqual(first.date, "2026-06-28")
        XCTAssertEqual(first.channel, .testflight)
        XCTAssertEqual(first.significance, .minor)
        XCTAssertNil(first.headline)
        XCTAssertEqual(first.new, ["Stream photos into a Click.", "Live notifications."])
        XCTAssertEqual(first.fixed, ["Landscape no longer stretches."])
        XCTAssertEqual(first.id, "0.3")

        let second = ledger.releases[1]
        XCTAssertEqual(second.version, "0.1")
        XCTAssertEqual(second.channel, .closedBeta)
        XCTAssertEqual(second.significance, .major)
        XCTAssertEqual(second.headline, "The first myClick")
        XCTAssertTrue(second.fixed.isEmpty)
    }

    func test_unknownChannel_fallsBackToTestflight() throws {
        let json = """
        {"schemaVersion": 1, "releases": [
          {"version": "0.9", "build": 900, "date": "2026-07-01",
           "channel": "carrier-pigeon", "significance": "minor", "new": [], "fixed": []}
        ]}
        """
        let ledger = try ReleaseLedger.decode(Data(json.utf8))
        XCTAssertEqual(ledger.releases[0].channel, .testflight)
    }

    func test_unknownSignificance_fallsBackToMinor() throws {
        let json = """
        {"schemaVersion": 1, "releases": [
          {"version": "0.9", "build": 900, "date": "2026-07-01",
           "channel": "appstore", "significance": "seismic", "new": [], "fixed": []}
        ]}
        """
        let ledger = try ReleaseLedger.decode(Data(json.utf8))
        XCTAssertEqual(ledger.releases[0].significance, .minor)
    }

    func test_optionalSha_decodesWhenPresent() throws {
        let json = """
        {"schemaVersion": 1, "releases": [
          {"version": "0.1", "build": 355, "date": "2026-06-14", "sha": "abc123",
           "channel": "closed-beta", "significance": "major", "new": [], "fixed": []}
        ]}
        """
        let ledger = try ReleaseLedger.decode(Data(json.utf8))
        XCTAssertEqual(ledger.releases[0].sha, "abc123")
    }

    func test_malformedBlob_throws_doesNotTrap() {
        let garbage = Data("{ this is not json ".utf8)
        XCTAssertThrowsError(try ReleaseLedger.decode(garbage))
    }
}
