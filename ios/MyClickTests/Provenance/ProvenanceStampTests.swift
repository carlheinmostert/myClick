import XCTest
@testable import MyClick

final class ProvenanceStampTests: XCTestCase {

    private let id1 = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let id2 = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    func test_roundTrip_preservesEveryField() throws {
        let ts = Date(timeIntervalSince1970: 1_750_000_000)   // a fixed ISO-8601-able instant
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [id1, id2],
                                    kept: 3, obscured: 2, timestamp: ts, appVersion: "734 · staging")
        let token = try stamp.encode()
        let decoded = try XCTUnwrap(ProvenanceStamp(token: token))
        XCTAssertEqual(decoded.schemaVersion, stamp.schemaVersion)
        XCTAssertEqual(decoded.mode, .capture)
        XCTAssertEqual(Set(decoded.clickIDs), Set([id1, id2]))   // the FULL set, order-independent
        XCTAssertEqual(decoded.kept, 3)
        XCTAssertEqual(decoded.obscured, 2)
        XCTAssertEqual(decoded.timestamp.timeIntervalSince1970, ts.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(decoded.appVersion, "734 · staging")
    }

    func test_importMode_andEmptyClickSet_roundTrip() throws {
        let stamp = ProvenanceStamp(mode: .import, clickIDs: [],
                                    kept: 0, obscured: 5, timestamp: Date(timeIntervalSince1970: 1),
                                    appVersion: "1 · staging")
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try stamp.encode()))
        XCTAssertEqual(decoded.mode, .import)   // encode() throws on serialization failure (#550); this test throws
        XCTAssertTrue(decoded.clickIDs.isEmpty)
        XCTAssertEqual(decoded.obscured, 5)
    }

    func test_schemaVersion_isFirst_soAnUnknownFutureVersionStillParsesKnownFields() throws {
        // The reader keys on `v`; a higher v with extra trailing fields must still surface what it knows.
        let stamp = ProvenanceStamp(mode: .capture, clickIDs: [id1], kept: 1, obscured: 0,
                                    timestamp: Date(timeIntervalSince1970: 2), appVersion: "x")
        var json = try JSONSerialization.jsonObject(with: Data(try stamp.encode().utf8)) as! [String: Any]
        json["v"] = 999            // a future schema
        json["sig"] = "deadbeef"   // a future field the current build does not know
        let future = String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        let decoded = try XCTUnwrap(ProvenanceStamp(token: future))
        XCTAssertEqual(decoded.schemaVersion, 999)
        XCTAssertEqual(decoded.kept, 1)
    }

    func test_malformedToken_decodesToNil() {
        XCTAssertNil(ProvenanceStamp(token: ""))
        XCTAssertNil(ProvenanceStamp(token: "not json"))
        XCTAssertNil(ProvenanceStamp(token: "{\"mode\":\"c\"}"))   // missing v and required fields
    }
}
