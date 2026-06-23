import XCTest
import CoreGraphics
@testable import MyClick

final class ProvenanceStampAssemblyTests: XCTestCase {

    private func face(match: Bool, hidden: Bool) -> FaceRecord {
        FaceRecord(rect: .zero, isMatch: match, isHidden: hidden, source: "detected", shape: "rect")
    }

    private func record(mode: String?, clickRefs: [UUID]?, faces: [FaceRecord]) -> PocketRecord {
        let id = UUID()
        return PocketRecord(id: id, state: .stamped, createdAt: Date(timeIntervalSince1970: 1_750_000_000),
                            decidedAt: nil, savedToPhotos: false, wrappedContentKey: Data(),
                            originalBlob: "o", renderBlob: "r", thumbnailBlob: nil, faces: faces,
                            displayOrder: 1, mode: mode, clickRefs: clickRefs)
    }

    func test_countsDerivedFromFinalFaceSet() {
        // 2 kept (matched + not hidden), 3 obscured (hidden) — mirrors keptYoursCount / hiddenCount.
        let faces = [face(match: true, hidden: false), face(match: true, hidden: false),
                     face(match: false, hidden: true), face(match: true, hidden: true),
                     face(match: false, hidden: true)]
        let stamp = ProvenanceStamp.from(record: record(mode: "i", clickRefs: [], faces: faces),
                                         appVersion: "734 · staging")
        XCTAssertEqual(stamp.kept, 2)
        XCTAssertEqual(stamp.obscured, 3)
        XCTAssertEqual(stamp.mode, .import)
        XCTAssertEqual(stamp.appVersion, "734 · staging")
    }

    func test_clickRefsCarryThrough_andTimestampIsCreatedAt() {
        let a = UUID(); let b = UUID()
        let stamp = ProvenanceStamp.from(record: record(mode: "c", clickRefs: [a, b], faces: []),
                                         appVersion: "x")
        XCTAssertEqual(stamp.mode, .capture)
        XCTAssertEqual(Set(stamp.clickIDs), Set([a, b]))
        XCTAssertEqual(stamp.timestamp.timeIntervalSince1970, 1_750_000_000, accuracy: 1.0)
    }

    func test_nilModeDefaultsToCapture_andNilClickRefsToEmpty() {
        let stamp = ProvenanceStamp.from(record: record(mode: nil, clickRefs: nil, faces: []),
                                         appVersion: "x")
        XCTAssertEqual(stamp.mode, .capture)   // legacy / unset mode is a capture
        XCTAssertTrue(stamp.clickIDs.isEmpty)
    }
}
