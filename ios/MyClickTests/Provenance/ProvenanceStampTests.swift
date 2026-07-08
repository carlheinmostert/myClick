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

    /// The stamp carries the obscure-style vocabulary token and round-trips it.
    func test_style_roundTrips() throws {
        let stamp = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                                    kept: 1, obscured: 2, timestamp: Date(), appVersion: "1")
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try stamp.encode()))
        XCTAssertEqual(decoded.style, "mosaic.square")
    }

    /// A PRE-STYLES token (no "style" key) decodes as the legacy Gaussian — old photos keep a name.
    func test_absentStyle_decodesAsLegacyGaussian() throws {
        let legacy = """
        {"app":"1","clicks":[],"kept":1,"mode":"c","obscured":0,"ts":"2026-06-01T10:00:00Z","v":1}
        """
        let decoded = try XCTUnwrap(ProvenanceStamp(token: legacy))
        XCTAssertEqual(decoded.style, "gaussian")
        XCTAssertEqual(decoded.style, ProvenanceStamp.legacyStyleToken)
    }

    /// Assembly from a pocket record: styleToken flows through; a legacy nil token stamps legacy.
    func test_fromRecord_styleTokenFlows_nilIsLegacy() {
        var record = PocketRecord(
            id: UUID(), state: .undecided, createdAt: Date(), decidedAt: nil, savedToPhotos: false,
            wrappedContentKey: Data(), originalBlob: "o", renderBlob: "r", thumbnailBlob: nil,
            faces: [], displayOrder: nil, mode: "c", clickRefs: nil)
        XCTAssertEqual(ProvenanceStamp.from(record: record, appVersion: "1").style, "gaussian")
        record.styleToken = "sticker.heart"
        XCTAssertEqual(ProvenanceStamp.from(record: record, appVersion: "1").style, "sticker.heart")
    }

    // MARK: depth-of-field vocabulary (Obscure Styles spec section 10 ripple 1)

    /// `dof` round-trips when on; an absent key (every pre-DoF stamp) decodes as off.
    func test_dof_roundTrips_andAbsentKeyDecodesOff() throws {
        let stamp = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                                    kept: 1, obscured: 2,
                                    timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                                    appVersion: "test", dof: true)
        let decoded = try XCTUnwrap(ProvenanceStamp(token: try stamp.encode()))
        XCTAssertTrue(decoded.dof)
        let legacy = try XCTUnwrap(ProvenanceStamp(token:
            #"{"v":1,"mode":"c","kept":0,"obscured":0,"ts":"2026-07-08T00:00:00Z","app":"x"}"#))
        XCTAssertFalse(legacy.dof)
    }

    /// The key is OMITTED when the option is off — pre-DoF readers and golden tokens see an
    /// unchanged schema (the ADR-0014 additive-field pattern; no schema-version bump).
    func test_encode_omitsDoFKeyWhenOff() throws {
        let stamp = ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                                    kept: 0, obscured: 0, timestamp: Date(), appVersion: "test")
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(stamp.encode().utf8)) as? [String: Any])
        XCTAssertNil(obj["dof"])
    }

    /// Develop-time assembly reads the sidecar flag (nil-safe: a legacy record stamps off).
    func test_fromRecord_readsTheDoFFlag() {
        let record = PocketRecord(id: UUID(), state: .stamped, createdAt: Date(), decidedAt: nil,
                                  savedToPhotos: false, wrappedContentKey: Data(),
                                  originalBlob: "o", renderBlob: "r", thumbnailBlob: nil,
                                  faces: [], displayOrder: nil, mode: "c", clickRefs: nil,
                                  styleToken: "mosaic.square", dof: true)
        XCTAssertTrue(ProvenanceStamp.from(record: record, appVersion: "x").dof)
        var legacy = record
        legacy.dof = nil
        XCTAssertFalse(ProvenanceStamp.from(record: legacy, appVersion: "x").dof)
    }
}
