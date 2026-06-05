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

    // MARK: - Thread safety

    func test_concurrentAdds_noDataRace_finalCountCorrect() throws {
        // Ten concurrent adds must all land: no crashes, no torn writes, final count == 10.
        let s = tempStore()
        let group = DispatchGroup()
        for i in 0..<10 {
            group.enter()
            DispatchQueue.global().async {
                try? s.add(self.person("P\(i)"))
                group.leave()
            }
        }
        group.wait()
        XCTAssertEqual(s.all().count, 10,
                       "all concurrent adds must land; a data race would lose some or crash")
    }

    // MARK: - Load error handling

    func test_missingFile_loadsEmpty_noLoadError() {
        // First launch: file doesn't exist yet. Roster must be empty and loadError must be nil
        // so the caller cannot mistake a clean start for a data-loss event.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        let s = RosterStore(fileURL: url)
        XCTAssertTrue(s.all().isEmpty, "missing file is a clean first launch — empty roster expected")
        XCTAssertNil(s.loadError, "missing file must NOT set loadError")
    }

    func test_corruptFile_setsLoadError_ratherThanSilentlyEmpty() throws {
        // Write a valid roster, then overwrite with garbage to simulate a truncated write.
        // On reload the store must set loadError so callers can distinguish data-loss from first-launch.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        let s1 = RosterStore(fileURL: url)
        try s1.add(person("Alice"))
        XCTAssertNil(s1.loadError)

        try Data("not-valid-json".utf8).write(to: url)

        let s2 = RosterStore(fileURL: url)
        XCTAssertNotNil(s2.loadError,
                        "a corrupt roster file must set loadError, not silently return an empty roster")
        XCTAssertTrue(s2.all().isEmpty,
                      "a corrupt roster still results in an empty in-memory roster (fail-closed)")
    }
}
