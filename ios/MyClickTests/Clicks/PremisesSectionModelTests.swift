import XCTest
import Combine
@testable import MyClick

/// A fake `PremisesApi` that records calls and returns a seeded `list_my_premises` read, so
/// `PremisesSectionModel` is testable without a live `SupabaseClient`. Mirrors the `Fake*Api`
/// pattern in the Clicks model tests.
private final class FakePremisesApi: PremisesApi, @unchecked Sendable {
    var listResult: Result<[PremisesRow], Error> = .success([])
    private(set) var addCalls: [(clickID: UUID, label: String, polygon: GeoJSONPolygon)] = []
    private(set) var addEventCalls: [(clickID: UUID, label: String, startAt: Date, endAt: Date, notifyCopy: String?)] = []
    private(set) var updateCalls: [(premisesID: UUID, label: String?, polygon: GeoJSONPolygon?)] = []
    private(set) var extendCalls: [(premisesID: UUID, newEndAt: Date)] = []
    private(set) var updateWindowCalls: [(premisesID: UUID, startsAt: Date, endsAt: Date)] = []
    private(set) var deleteCalls: [UUID] = []
    /// What the NEXT `listMyPremises()` returns after a mutator (so the model's refresh is observable).
    var listAfterMutation: [PremisesRow]?
    /// How many times `listMyPremises()` has been called — lets a test assert the in-place editor path
    /// does NOT trigger a reload (the after-drop re-render bug).
    private(set) var listCallCount = 0

    func listMyPremises() async throws -> [PremisesRow] {
        listCallCount += 1
        if let next = listAfterMutation { listResult = .success(next); listAfterMutation = nil }
        return try listResult.get()
    }
    func addPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon) async throws -> UUID {
        addCalls.append((clickID, label, polygon)); return UUID()
    }
    func addEventPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon,
                          startAt: Date, endAt: Date, notifyCopy: String?) async throws -> UUID {
        addEventCalls.append((clickID, label, startAt, endAt, notifyCopy)); return UUID()
    }
    func extendEvent(premisesID: UUID, newEndAt: Date) async throws {
        extendCalls.append((premisesID, newEndAt))
    }
    func updateEventWindow(premisesID: UUID, startsAt: Date, endsAt: Date) async throws {
        updateWindowCalls.append((premisesID, startsAt, endsAt))
    }
    private(set) var setWindowCalls: [(premisesID: UUID, startsAt: Date?, endsAt: Date?)] = []
    func setPremisesWindow(premisesID: UUID, startsAt: Date?, endsAt: Date?) async throws {
        setWindowCalls.append((premisesID, startsAt, endsAt))
    }
    /// When set, the next `updatePremises` throws — to exercise the editor-commit fail-loud path.
    var updateShouldThrow = false
    func updatePremises(premisesID: UUID, label: String?, polygon: GeoJSONPolygon?) async throws {
        if updateShouldThrow { throw URLError(.timedOut) }
        updateCalls.append((premisesID, label, polygon))
    }
    func deletePremises(premisesID: UUID) async throws { deleteCalls.append(premisesID) }
}

@MainActor
final class PremisesSectionModelTests: XCTestCase {

    private let clickA = UUID()
    private let clickB = UUID()

    private func square(_ clickID: UUID, kind: PremisesKind = .permanent) -> PremisesRow {
        PremisesRow(premisesID: UUID(), clickID: clickID, kind: kind, label: "Grounds",
                    polygon: GeoJSONPolygon(coordinates: [[[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]]),
                    startAt: nil, endAt: nil)
    }

    func test_load_filtersToThisClickOnly() async {
        let api = FakePremisesApi()
        api.listResult = .success([square(clickA), square(clickB), square(clickA)])
        let m = PremisesSectionModel(clickID: clickA, api: api)

        await m.load()

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 2, "only clickA's premises, never clickB's")
        XCTAssertTrue(rows.allSatisfy { $0.clickID == clickA })
    }

    func test_load_failure_failsLoud() async {
        let api = FakePremisesApi()
        api.listResult = .failure(URLError(.notConnectedToInternet))
        let m = PremisesSectionModel(clickID: clickA, api: api)

        await m.load()
        guard case .failed = m.state else { return XCTFail("expected failed") }
    }

    func test_add_callsAddPremises_thenRefreshes() async {
        let api = FakePremisesApi()
        api.listResult = .success([])
        let m = PremisesSectionModel(clickID: clickA, api: api)
        await m.load()

        let polygon = GeoJSONPolygon(coordinates: [[[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]])
        api.listAfterMutation = [square(clickA)]   // the row the refresh should now see
        await m.add(label: "Main campus", polygon: polygon)

        XCTAssertEqual(api.addCalls.count, 1)
        XCTAssertEqual(api.addCalls.first?.clickID, clickA)
        XCTAssertEqual(api.addCalls.first?.label, "Main campus")
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 1, "the list refreshed after the add")
    }

    func test_addEvent_callsAddEventPremises_withWindowAndCopy() async {
        let api = FakePremisesApi()
        let m = PremisesSectionModel(clickID: clickA, api: api)
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(3600)
        let polygon = GeoJSONPolygon(coordinates: [[[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]])

        await m.addEvent(label: "Sports day", polygon: polygon, startAt: start, endAt: end, notifyCopy: "Photos today")

        XCTAssertEqual(api.addEventCalls.count, 1)
        XCTAssertEqual(api.addEventCalls.first?.notifyCopy, "Photos today")
        XCTAssertEqual(api.addEventCalls.first?.startAt, start)
    }

    // MARK: - #438: editable window + permanent⟷time-limited flip

    func test_updateWindow_callsUpdateEventWindow_withBothEnds() async {
        let api = FakePremisesApi()
        let m = PremisesSectionModel(clickID: clickA, api: api)
        let id = UUID()
        let start = Date(timeIntervalSince1970: 2_000_000)
        let end = start.addingTimeInterval(7200)

        await m.updateWindow(premisesID: id, startsAt: start, endsAt: end)

        XCTAssertEqual(api.updateWindowCalls.count, 1, "the start+end edit routes through update_event_window")
        XCTAssertEqual(api.updateWindowCalls.first?.premisesID, id)
        XCTAssertEqual(api.updateWindowCalls.first?.startsAt, start, "the START is editable, not just the end")
        XCTAssertEqual(api.updateWindowCalls.first?.endsAt, end)
    }

    func test_makeTimeLimited_callsSetPremisesWindow_withWindow() async {
        let api = FakePremisesApi()
        let m = PremisesSectionModel(clickID: clickA, api: api)
        let id = UUID()
        let start = Date(timeIntervalSince1970: 3_000_000)
        let end = start.addingTimeInterval(3600)

        await m.makeTimeLimited(premisesID: id, startsAt: start, endsAt: end)

        XCTAssertEqual(api.setWindowCalls.count, 1)
        XCTAssertEqual(api.setWindowCalls.first?.startsAt, start, "making it time-limited sends BOTH dates (⇒ event)")
        XCTAssertEqual(api.setWindowCalls.first?.endsAt, end)
    }

    func test_makePermanent_callsSetPremisesWindow_withNoDates() async {
        let api = FakePremisesApi()
        let m = PremisesSectionModel(clickID: clickA, api: api)
        let id = UUID()

        await m.makePermanent(premisesID: id)

        XCTAssertEqual(api.setWindowCalls.count, 1)
        XCTAssertNil(api.setWindowCalls.first?.startsAt, "making it permanent clears the window (both nil ⇒ permanent)")
        XCTAssertNil(api.setWindowCalls.first?.endsAt)
    }

    func test_updatePolygon_callsUpdatePremises_polygonOnly() async {
        let api = FakePremisesApi()
        let m = PremisesSectionModel(clickID: clickA, api: api)
        let id = UUID()
        let polygon = GeoJSONPolygon(coordinates: [[[0, 0], [2, 0], [2, 2], [0, 2], [0, 0]]])

        await m.updatePolygon(premisesID: id, polygon: polygon)

        XCTAssertEqual(api.updateCalls.count, 1)
        XCTAssertEqual(api.updateCalls.first?.premisesID, id)
        XCTAssertNil(api.updateCalls.first?.label, "a geometry edit leaves the label unchanged")
        XCTAssertNotNil(api.updateCalls.first?.polygon)
    }

    // MARK: - In-place editor commits (the after-drop re-render fix)
    // The editor auto-commits every vertex drop / label / window edit. Those must update the matching row
    // IN PLACE — same array, same count, no `.loading`, no `load()` — or the parent recreates the pushed
    // editor from scratch (Map remount / scroll-jump / zoom-out). These assert that contract directly.

    func test_updatePolygon_updatesRowInPlace_noReload() async {
        let api = FakePremisesApi()
        let existing = square(clickA)
        api.listResult = .success([existing])
        let m = PremisesSectionModel(clickID: clickA, api: api)
        await m.load()
        let loadsAfterInitialLoad = api.listCallCount

        // A sentinel the in-place path must NEVER consume: if `updatePolygon` reloaded, this would replace
        // the row and we'd detect it.
        api.listAfterMutation = [square(clickB)]
        let newPolygon = GeoJSONPolygon(coordinates: [[[0, 0], [5, 0], [5, 5], [0, 5], [0, 0]]])
        await m.updatePolygon(premisesID: existing.premisesID, polygon: newPolygon)

        XCTAssertEqual(api.updateCalls.count, 1, "the RPC still fires")
        XCTAssertEqual(api.listCallCount, loadsAfterInitialLoad, "an editor commit must NOT reload the list")
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 1, "the array count is stable — no row added/removed/replaced")
        XCTAssertEqual(rows.first?.premisesID, existing.premisesID, "the same row, edited in place")
        XCTAssertEqual(rows.first?.polygon, newPolygon, "only the edited row's polygon changed")
        XCTAssertEqual(rows.first?.label, existing.label, "untouched fields are preserved")
    }

    func test_updateLabel_updatesRowInPlace_noReload() async {
        let api = FakePremisesApi()
        let existing = square(clickA)
        api.listResult = .success([existing])
        let m = PremisesSectionModel(clickID: clickA, api: api)
        await m.load()
        let loadsAfterInitialLoad = api.listCallCount

        api.listAfterMutation = [square(clickB)]   // sentinel: must not be consumed
        await m.updateLabel(premisesID: existing.premisesID, label: "Renamed")

        XCTAssertEqual(api.updateCalls.count, 1)
        XCTAssertEqual(api.listCallCount, loadsAfterInitialLoad, "a label edit must NOT reload the list")
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.label, "Renamed", "the edited label is reflected in place")
        XCTAssertEqual(rows.first?.polygon, existing.polygon, "the polygon is preserved")
    }

    func test_updateWindow_updatesRowInPlace_noReload() async {
        let api = FakePremisesApi()
        let existing = square(clickA, kind: .event)
        api.listResult = .success([existing])
        let m = PremisesSectionModel(clickID: clickA, api: api)
        await m.load()
        let loadsAfterInitialLoad = api.listCallCount

        api.listAfterMutation = [square(clickB)]   // sentinel
        let start = Date(timeIntervalSince1970: 5_000_000)
        let end = start.addingTimeInterval(7200)
        await m.updateWindow(premisesID: existing.premisesID, startsAt: start, endsAt: end)

        XCTAssertEqual(api.updateWindowCalls.count, 1)
        XCTAssertEqual(api.listCallCount, loadsAfterInitialLoad, "a window edit must NOT reload the list")
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.startAt, start, "the edited window start is reflected in place")
        XCTAssertEqual(rows.first?.endAt, end)
    }

    func test_makePermanent_flipsKindInPlace_noReload() async {
        let api = FakePremisesApi()
        let existing = square(clickA, kind: .event)
        api.listResult = .success([existing])
        let m = PremisesSectionModel(clickID: clickA, api: api)
        await m.load()
        let loadsAfterInitialLoad = api.listCallCount

        api.listAfterMutation = [square(clickB)]   // sentinel
        await m.makePermanent(premisesID: existing.premisesID)

        XCTAssertEqual(api.setWindowCalls.count, 1)
        XCTAssertEqual(api.listCallCount, loadsAfterInitialLoad, "a kind flip must NOT reload the list")
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .permanent, "the kind flip is reflected in place")
        XCTAssertNil(rows.first?.startAt, "permanent clears the window")
        XCTAssertNil(rows.first?.endAt)
    }

    func test_editorCommit_doesNotPassThroughLoading() async {
        let api = FakePremisesApi()
        let existing = square(clickA)
        api.listResult = .success([existing])
        let m = PremisesSectionModel(clickID: clickA, api: api)
        await m.load()

        // Observe every State transition during the commit. The in-place path must go straight from one
        // `.loaded` to the next `.loaded` — NEVER through `.loading` (which would blank the parent and
        // recreate the editor).
        var sawLoading = false
        let cancellable = m.$state.sink { state in
            if case .loading = state { sawLoading = true }
        }
        defer { cancellable.cancel() }

        let newPolygon = GeoJSONPolygon(coordinates: [[[1, 1], [4, 1], [4, 4], [1, 4], [1, 1]]])
        await m.updatePolygon(premisesID: existing.premisesID, polygon: newPolygon)

        XCTAssertFalse(sawLoading, "an editor commit must never transition through .loading")
    }

    func test_editorCommit_failure_failsLoud_leavesRowUntouched() async {
        let api = FakePremisesApi()
        let existing = square(clickA)
        api.listResult = .success([existing])
        let m = PremisesSectionModel(clickID: clickA, api: api)
        await m.load()

        api.updateShouldThrow = true
        let newPolygon = GeoJSONPolygon(coordinates: [[[2, 2], [3, 2], [3, 3], [2, 3], [2, 2]]])
        await m.updatePolygon(premisesID: existing.premisesID, polygon: newPolygon)

        XCTAssertNotNil(m.mutationFailure, "a failed commit fails loud (no silent fallback)")
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.first?.polygon, existing.polygon, "on failure the row is left untouched")
    }

    func test_delete_callsDeletePremises_thenRefreshes() async {
        let api = FakePremisesApi()
        let existing = square(clickA)
        api.listResult = .success([existing])
        let m = PremisesSectionModel(clickID: clickA, api: api)
        await m.load()

        api.listAfterMutation = []   // empty after delete
        await m.delete(premisesID: existing.premisesID)

        XCTAssertEqual(api.deleteCalls, [existing.premisesID])
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(m.isUnrestricted, "no premises left => the Click recognises everywhere")
    }
}
