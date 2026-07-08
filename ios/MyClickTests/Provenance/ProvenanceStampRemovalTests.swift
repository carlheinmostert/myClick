import XCTest
@testable import MyClick

final class ProvenanceStampRemovalTests: XCTestCase {

    private func stamp(removed: Int) -> ProvenanceStamp {
        ProvenanceStamp(mode: .capture, style: "mosaic.square", clickIDs: [],
                        kept: 1, obscured: 1, timestamp: Date(timeIntervalSince1970: 0),
                        appVersion: "1532 · dev", removed: removed)
    }

    func testRemovedEncodesAndRoundTrips() throws {
        let token = try stamp(removed: 2).encode()
        XCTAssertTrue(token.contains("\"removed\":2"), token)
        let back = try XCTUnwrap(ProvenanceStamp(token: token))
        XCTAssertEqual(back.removed, 2)
    }

    func testZeroRemovedOmitsKey() throws {
        let token = try stamp(removed: 0).encode()
        XCTAssertFalse(token.contains("removed"), token)
        let back = try XCTUnwrap(ProvenanceStamp(token: token))
        XCTAssertEqual(back.removed, 0)
    }

    func testLegacyTokenWithoutRemovedDecodesAsZero() throws {
        // A pre-removal token (no "removed" key) must decode as removed == 0, never "tampered".
        let legacy = "{\"app\":\"9 · dev\",\"clicks\":[],\"kept\":0,\"mode\":\"c\",\"obscured\":1,\"style\":\"mosaic.square\",\"ts\":\"1970-01-01T00:00:00Z\",\"v\":1}"
        let back = try XCTUnwrap(ProvenanceStamp(token: legacy))
        XCTAssertEqual(back.removed, 0)
    }

    func testFromRecordCountsRemovedFacesNotObscured() {
        let removedFace = FaceRecord(rect: .zero, isMatch: false, isHidden: false,
                                     source: "detected", shape: "rect", isRemoved: true)
        let obscuredFace = FaceRecord(rect: .zero, isMatch: false, isHidden: true,
                                      source: "detected", shape: "rect")
        let keptFace = FaceRecord(rect: .zero, isMatch: true, isHidden: false,
                                  source: "detected", shape: "rect", name: "Mia")
        let record = PocketRecord(id: UUID(), state: .stamped, createdAt: Date(timeIntervalSince1970: 0),
                                  decidedAt: nil, savedToPhotos: false, wrappedContentKey: Data(),
                                  originalBlob: "", renderBlob: "",
                                  faces: [removedFace, obscuredFace, keptFace])
        let s = ProvenanceStamp.from(record: record, appVersion: "1532 · dev")
        XCTAssertEqual(s.removed, 1)     // the removed face
        XCTAssertEqual(s.obscured, 1)    // only the hidden face — the removed one is NOT double-counted
        XCTAssertEqual(s.kept, 1)
    }
}
