import XCTest
import RecognitionKit
@testable import MyClick

final class RosterStoreTests: XCTestCase {
    private func tempStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return RosterStore(fileURL: url)
    }
    private func person(_ name: String) -> EnrolledPerson {
        EnrolledPerson(name: name, templates: [Embedding(values: (0..<512).map { _ in 0.1 })])
    }

    func test_persistsAndReloads() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        let s1 = RosterStore(fileURL: url)
        try s1.add(person("A"))
        let s2 = RosterStore(fileURL: url)
        XCTAssertEqual(s2.all().map(\.name), ["A"])
    }

    func test_renameAndDelete() throws {
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        try s.rename(p.id, to: "Annie")
        XCTAssertEqual(s.all().first?.name, "Annie")
        try s.delete(p.id)
        XCTAssertTrue(s.all().isEmpty)
    }

    func test_replaceTemplates_overwritesInPlaceKeepingIdAndName() throws {
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        let fresh = (0..<6).map { i in Embedding(values: (0..<512).map { _ in Float(i) }) }
        try s.replaceTemplates(p.id, with: fresh)
        let stored = s.all().first
        XCTAssertEqual(stored?.id, p.id, "recapture keeps the same person id")
        XCTAssertEqual(stored?.name, "A", "recapture leaves the name untouched")
        XCTAssertEqual(stored?.templates.count, 6, "the templates were replaced wholesale")
    }

    func test_replaceTemplates_unknownIdIsNoOp() throws {
        let s = tempStore()
        try s.add(person("A"))
        // No exception-driven control flow: replacing an unknown id silently does nothing.
        try s.replaceTemplates(UUID(), with: [Embedding(values: (0..<512).map { _ in 0.2 })])
        XCTAssertEqual(s.all().count, 1)
        XCTAssertEqual(s.all().first?.templates.count, 1, "the existing person is untouched")
    }
}
