# Premises Management UI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to execute this plan. Each task below is an independent unit; dispatch tasks to sub-agents where they don't share mutable state, follow red→green TDD within each task, and verify before claiming completion. Every test runs on the `iPhone 17 Pro` simulator; run `cd ios && xcodegen generate` before building a task that adds a new file (the `.xcodeproj` is git-ignored and XcodeGen-generated, and a new `.swift` file is invisible to the build until you regenerate). Work on `staging` (this is app/engineering code, not docs).

**Goal:** Ship the admin-facing UI to author a Click's premises — the polygons that scope *where* its recognition is active. An address-search + polygon-draw map editor authors both permanent and time-bounded **event** premises; it lives in a new admin-only "Places" section in `ClickDetailView`; deleting the last premises (leaving a Click unrestricted/everywhere) requires an explicit confirmation. Entirely client-side, calling the seven premises RPCs that already exist. No new RPC, no schema change, no migration, no protocol/ADR deliverable (UI-only, no crypto/data-flow change).

**Architecture:** The premises backend (`premises` table, `event_exclusion` table, seven SECURITY DEFINER RPCs) and the on-device evaluator (`PremisesEvaluator`, pure point-in-polygon + event-window, fail-closed) already exist and are unit-tested. The client data layer (`PremisesRow`, `PremisesKind`, `GeoJSONPolygon`, the param types, and `ApiClient.listMyPremises/addPremises/addEventPremises/extendEvent/updatePremises/deletePremises`) exists with **zero UI callers today**. This slice adds: (1) a pure `PremisesGeometry` helper that converts the editor's coordinate list ⇄ `GeoJSONPolygon` and generates a non-degenerate starter polygon; (2) a `PremisesSectionModel` loader behind a narrow `PremisesApi` seam (mirrors the existing `RecognisedPeopleApi` / `OptInApprovalApi` pattern — `protocol PremisesApi: Sendable` + `extension ApiClient: PremisesApi {}`) so the loader is unit-testable with a fake; (3) a net-new `PremisesEditorView` (SwiftUI `Map` + monochrome polygon overlay + `MKLocalSearchCompleter` address search + tap-to-add / drag-to-move vertices) that auto-commits via the RPCs; (4) the "Places" section in `ClickDetailView`, gated `if !isFamily` / `if isAdmin` exactly like the existing governance sections; (5) the event-window controls (start/end pickers + extend + admin notification-copy field, copy captured, SEND deferred); (6) the unrestricted-scope confirmation gate. Pure logic (geometry, loader, gate) is unit-tested; the map-heavy views are sim-verified (the drag-refine feel is device-truth).

**Tech Stack:** Swift + SwiftUI, MapKit (`Map`, `MKLocalSearchCompleter`, `MKCoordinateRegion`), CoreLocation (`CLLocationManager` for live-location centring), CryptoKit-free (polygons are plaintext GeoJSON in v1). Tests: XCTest, `@testable import MyClick`. The map editor is net-new — the app has no existing MapKit UI. House rules: monochrome overlay/handles/controls over Apple's standard (coloured) tiles; never-blank-forms (mint-with-default + inline dashed-underline rename, no Save); fail-loud on every RPC failure; no emojis.

---

## File Structure

**Created:**
- `ios/MyClick/Clicks/Premises/PremisesGeometry.swift` — pure helper: coordinate list ⇄ `GeoJSONPolygon` (lon/lat order, ring closure) + `starterPolygon(around:metres:)`. No SwiftUI, no MapKit, no CoreLocation import — pure value math so it round-trips against `PremisesEvaluator`.
- `ios/MyClick/Clicks/Premises/PremisesSectionModel.swift` — the loadable view-model behind the "Places" section: a `PremisesApi` seam (+ `extension ApiClient: PremisesApi {}`), a `State` enum (`loading`/`loaded([PremisesRow])`/`failed(String)`), `load(clickID:)` filtering `listMyPremises()` to the one Click, and `add`/`addEvent`/`updateLabel`/`updatePolygon`/`extend`/`delete` mutators that call the RPC and refresh the list. Plus `isLastPremises(_:)` and `isUnrestricted` gate helpers.
- `ios/MyClick/Clicks/Premises/PremisesEditorView.swift` — net-new map editor: SwiftUI `Map`, monochrome polygon overlay + draggable vertex handles, `MKLocalSearchCompleter` address search, tap-to-add / drag-to-move vertices, converts via `PremisesGeometry`, auto-commits via the model. Hosts the event controls for an event premises.
- `ios/MyClick/Clicks/Premises/PremisesPlacesSection.swift` — the `if !isFamily`/`if isAdmin` "Places" Section view: lists the Click's premises (permanent + event with windows), "Add a place" / "Add an event" mint-with-default affordances that open the editor, inline dashed-underline label edit, delete, and the unrestricted-scope confirmation. Owns its own `@StateObject` `PremisesSectionModel` (mirrors `PendingMembersSection`).
- `ios/MyClick/Clicks/Premises/PremisesEventControls.swift` — start/end `DatePicker`s, an "Extend" control, and the admin notification-copy `TextField` (templated default, captured for the future send). Used by `PremisesEditorView` for event premises.
- `ios/MyClick/Clicks/Premises/PremisesLocationProvider.swift` — a thin `CLLocationManager` wrapper exposing the current coordinate (or `nil`) and a `PremisesGeometry`-friendly `GeoCoordinate`, plus an injectable protocol seam so the editor and starter-geometry path are testable without a device fix.

**Modified:**
- `ios/MyClick/Clicks/ClickDetailView.swift` — add the `PremisesPlacesSection(clickID:isAdmin:)` call inside the existing `if !isFamily { ... }` block, alongside the other `if isAdmin { ... }` governance sections.

**Tests created:**
- `ios/MyClickTests/Clicks/PremisesGeometryTests.swift`
- `ios/MyClickTests/Clicks/PremisesSectionModelTests.swift`
- `ios/MyClickTests/Clicks/PremisesUnrestrictedScopeGateTests.swift`

---

## Task 1 — Pure polygon ↔ GeoJSON conversion helper (+ starter polygon)

A pure value helper that converts the editor's coordinate list to/from `GeoJSONPolygon` (GeoJSON lon/lat axis order, exterior ring first, ring closed) and generates a small non-degenerate starter polygon around a centre. No SwiftUI / MapKit / CoreLocation import — pure so it round-trips against `PremisesEvaluator.isInside`.

**Files**
- Create: `ios/MyClick/Clicks/Premises/PremisesGeometry.swift`
- Test: `ios/MyClickTests/Clicks/PremisesGeometryTests.swift`

**Steps**

- [ ] **Step 1** — Write the failing test. Create `ios/MyClickTests/Clicks/PremisesGeometryTests.swift`. It uses `GeoCoordinate` (already defined in `PremisesEvaluator.swift`) as the editor's coordinate value type and asserts the conversion round-trips, the GeoJSON axis order is `[lon, lat]`, the ring is closed, the starter polygon is non-degenerate and accepted by `PremisesEvaluator`, and an inside/outside point agrees with `PremisesEvaluator.isInside`:

```swift
import XCTest
@testable import MyClick

/// Pure conversion between the editor's coordinate list and `GeoJSONPolygon`, round-tripped against
/// the already-built `PremisesEvaluator` so the geometry the UI writes is exactly what the on-device
/// recognition union later reads (GeoJSON `[lon, lat]`, exterior ring first, ring closed).
final class PremisesGeometryTests: XCTestCase {

    private func at(_ lon: Double, _ lat: Double) -> GeoCoordinate {
        GeoCoordinate(longitude: lon, latitude: lat)
    }

    // MARK: - coordinate list -> GeoJSONPolygon

    func test_polygon_emitsLonLatOrder_exteriorRingFirst() {
        let verts = [at(18.0, -33.0), at(18.1, -33.0), at(18.1, -33.1), at(18.0, -33.1)]
        let polygon = PremisesGeometry.polygon(from: verts)
        let ring = polygon.coordinates.first!
        // GeoJSON axis order is [longitude, latitude] — NOT [lat, lon].
        XCTAssertEqual(ring.first!, [18.0, -33.0])
        XCTAssertEqual(ring[1], [18.1, -33.0])
    }

    func test_polygon_closesTheRing() {
        let verts = [at(0, 0), at(10, 0), at(10, 10), at(0, 10)]
        let ring = PremisesGeometry.polygon(from: verts).coordinates.first!
        // A GeoJSON ring's last vertex equals its first (closed ring).
        XCTAssertEqual(ring.first!, ring.last!)
        // Four authored vertices + the closing repeat = five.
        XCTAssertEqual(ring.count, 5)
    }

    func test_polygon_roundTripsBackToVertices() {
        let verts = [at(0, 0), at(10, 0), at(10, 10), at(0, 10)]
        let back = PremisesGeometry.vertices(of: PremisesGeometry.polygon(from: verts))
        // The closing repeat is dropped on the way back; the authored vertices survive in order.
        XCTAssertEqual(back, verts)
    }

    // MARK: - agreement with the on-device evaluator

    func test_polygon_pointInside_agreesWithEvaluator() {
        let verts = [at(0, 0), at(10, 0), at(10, 10), at(0, 10)]
        let polygon = PremisesGeometry.polygon(from: verts)
        XCTAssertTrue(PremisesEvaluator.isInside(coordinate: at(5, 5), polygon: polygon))
        XCTAssertFalse(PremisesEvaluator.isInside(coordinate: at(50, 50), polygon: polygon))
    }

    // MARK: - starter polygon

    func test_starterPolygon_isNonDegenerate_andEvaluatorAccepts() {
        let centre = at(18.42, -33.92)   // Cape Town-ish
        let polygon = PremisesGeometry.starterPolygon(around: centre, metres: 150)
        let ring = polygon.coordinates.first!
        // A real polygon: at least 3 distinct vertices + the closing repeat, and the evaluator accepts it.
        XCTAssertGreaterThanOrEqual(ring.count, 4)
        XCTAssertEqual(ring.first!, ring.last!, "starter ring is closed")
        XCTAssertTrue(PremisesEvaluator.isInside(coordinate: centre, polygon: polygon),
                      "the centre is inside its own starter polygon")
    }

    func test_starterPolygon_isRoughlyTheRequestedSize() {
        let centre = at(0, 0)
        let polygon = PremisesGeometry.starterPolygon(around: centre, metres: 150)
        // A point well outside the ~150 m box is not inside; a point near the centre is.
        XCTAssertTrue(PremisesEvaluator.isInside(coordinate: GeoCoordinate(longitude: 0.0001, latitude: 0.0001),
                                                 polygon: polygon))
        XCTAssertFalse(PremisesEvaluator.isInside(coordinate: GeoCoordinate(longitude: 0.01, latitude: 0.01),
                                                  polygon: polygon))
    }
}
```

- [ ] **Step 2** — Run the test and confirm it FAILS (the type `PremisesGeometry` does not exist yet). First `cd ios && xcodegen generate` (a new test file must be in the project), then:

```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PremisesGeometryTests
```

Expected: FAIL — compile error, `cannot find 'PremisesGeometry' in scope`.

- [ ] **Step 3** — Write the minimal implementation. Create `ios/MyClick/Clicks/Premises/PremisesGeometry.swift`:

```swift
import Foundation

/// Pure conversion between the premises editor's working coordinate list and the `GeoJSONPolygon`
/// the premises RPCs carry — the one shape the on-device `PremisesEvaluator` later reads. No
/// SwiftUI, MapKit, or CoreLocation here: keeping it pure is what lets it round-trip against the
/// evaluator in a unit test (the geo half of the recognition union is the genuinely sim-testable
/// truth). GeoJSON axis order is `[longitude, latitude]`; the exterior ring is the first ring and
/// is CLOSED (its last vertex repeats its first).
enum PremisesGeometry {

    /// Build a closed-ring GeoJSON polygon from the editor's authored vertices (in order). The
    /// closing repeat is appended here so the editor never has to track it.
    static func polygon(from vertices: [GeoCoordinate]) -> GeoJSONPolygon {
        var ring = vertices.map { [$0.longitude, $0.latitude] }
        if let first = ring.first, ring.last != first {
            ring.append(first)   // close the ring (GeoJSON requirement)
        }
        return GeoJSONPolygon(coordinates: [ring])
    }

    /// Recover the editor's authored vertices from a polygon's exterior ring, dropping the closing
    /// repeat and any malformed pair (fail-soft — a malformed ring yields the usable subset, never a
    /// crash). The evaluator is the authority on what a malformed ring means for recognition; this
    /// is only for re-opening a saved polygon in the editor.
    static func vertices(of polygon: GeoJSONPolygon) -> [GeoCoordinate] {
        guard var ring = polygon.coordinates.first else { return [] }
        if ring.count >= 2, ring.first == ring.last { ring.removeLast() }   // drop the closing repeat
        return ring.compactMap { pair in
            pair.count >= 2 ? GeoCoordinate(longitude: pair[0], latitude: pair[1]) : nil
        }
    }

    /// A small square polygon centred on `centre`, roughly `metres` on a side, so the editor never
    /// opens on an empty map (never-blank-forms). One degree of latitude is ~111_320 m; longitude
    /// degrees shrink by cos(latitude). The result is a closed ring the evaluator accepts.
    static func starterPolygon(around centre: GeoCoordinate, metres: Double) -> GeoJSONPolygon {
        let half = metres / 2
        let metresPerDegLat = 111_320.0
        let dLat = half / metresPerDegLat
        let metresPerDegLon = max(1.0, metresPerDegLat * cos(centre.latitude * .pi / 180))
        let dLon = half / metresPerDegLon
        let corners = [
            GeoCoordinate(longitude: centre.longitude - dLon, latitude: centre.latitude - dLat),
            GeoCoordinate(longitude: centre.longitude + dLon, latitude: centre.latitude - dLat),
            GeoCoordinate(longitude: centre.longitude + dLon, latitude: centre.latitude + dLat),
            GeoCoordinate(longitude: centre.longitude - dLon, latitude: centre.latitude + dLat),
        ]
        return polygon(from: corners)
    }
}
```

- [ ] **Step 4** — Run the test and confirm it PASSES:

```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PremisesGeometryTests
```

Expected: PASS — all six `PremisesGeometryTests` green.

- [ ] **Step 5** — Commit:

```
git add ios/MyClick/Clicks/Premises/PremisesGeometry.swift ios/MyClickTests/Clicks/PremisesGeometryTests.swift
git commit -m "feat(premises): pure polygon<->GeoJSON conversion + starter polygon helper"
```

---

## Task 2 — Premises section view-model / loader (PremisesApi seam)

The loadable model behind the "Places" section. It loads `listMyPremises()` filtered to the one Click, exposes a `loading`/`loaded`/`failed` state, and provides mutators (`add`, `addEvent`, `updateLabel`, `updatePolygon`, `extend`, `delete`) that call the right RPC and refresh the list. The narrow `PremisesApi` seam mirrors the existing `RecognisedPeopleApi` pattern so it's unit-testable with a fake.

**Files**
- Create: `ios/MyClick/Clicks/Premises/PremisesSectionModel.swift`
- Test: `ios/MyClickTests/Clicks/PremisesSectionModelTests.swift`

**Steps**

- [ ] **Step 1** — Write the failing test. Create `ios/MyClickTests/Clicks/PremisesSectionModelTests.swift`. The fake conforms to the new `PremisesApi` protocol and records the calls so we assert the right RPC fires and the list refreshes. `PremisesRow` has a synthesized memberwise initializer (used the same way `PremisesEvaluatorTests` builds rows):

```swift
import XCTest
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
    private(set) var deleteCalls: [UUID] = []
    /// What the NEXT `listMyPremises()` returns after a mutator (so the model's refresh is observable).
    var listAfterMutation: [PremisesRow]?

    func listMyPremises() async throws -> [PremisesRow] {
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
    func updatePremises(premisesID: UUID, label: String?, polygon: GeoJSONPolygon?) async throws {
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
```

- [ ] **Step 2** — Run the test and confirm it FAILS (`PremisesApi` / `PremisesSectionModel` don't exist):

```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PremisesSectionModelTests
```

Expected: FAIL — `cannot find 'PremisesSectionModel' in scope` / `cannot find type 'PremisesApi' in scope`.

- [ ] **Step 3** — Write the minimal implementation. Create `ios/MyClick/Clicks/Premises/PremisesSectionModel.swift`. The seam exactly mirrors `RecognisedPeopleApi` (`protocol PremisesApi: Sendable` + `extension ApiClient: PremisesApi {}`); the conformance adds nothing because `ApiClient` already implements every method (the protocol's default-argument-free signatures match the existing methods, whose defaults the extension satisfies):

```swift
import Foundation

/// The narrow premises surface `PremisesSectionModel` depends on — the six premises RPCs the
/// "Places" UI calls — so the model is unit-testable with a fake instead of a live `SupabaseClient`
/// (mirrors `RecognisedPeopleApi` / `OptInApprovalApi`). `ApiClient` already implements all six, so
/// the conformance adds nothing to its behaviour. `event_exclude_person` is NOT here — the per-child
/// opt-out is deferred (design §Deferred).
protocol PremisesApi: Sendable {
    func listMyPremises() async throws -> [PremisesRow]
    func addPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon) async throws -> UUID
    func addEventPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon,
                          startAt: Date, endAt: Date, notifyCopy: String?) async throws -> UUID
    func extendEvent(premisesID: UUID, newEndAt: Date) async throws
    func updatePremises(premisesID: UUID, label: String?, polygon: GeoJSONPolygon?) async throws
    func deletePremises(premisesID: UUID) async throws
}

extension ApiClient: PremisesApi {}

/// The model behind `ClickDetailView`'s admin-only "Places" section (premises management UI, Slice 5).
/// It lists ONE Click's premises (filtered from the all-Clicks `list_my_premises` read) and runs the
/// add / edit / extend / delete mutators against the existing RPCs. The polygons are PLAINTEXT GeoJSON
/// (v1); this model only carries them — the conversion to/from the editor's vertices is `PremisesGeometry`.
///
/// Fail-loud on the network (CLAUDE.md "no silent fallbacks"): a failed list lands in `.failed`; a
/// failed mutator surfaces via `mutationFailure` and leaves the list as it was so the admin can retry.
@MainActor
final class PremisesSectionModel: ObservableObject {
    enum State: Equatable {
        case loading
        case loaded([PremisesRow])
        case failed(String)
    }

    @Published private(set) var state: State = .loading
    /// A failed add / edit / delete fails loud here; the caller shows it and the list is unchanged.
    @Published var mutationFailure: String?

    let clickID: UUID
    private let api: PremisesApi

    init(clickID: UUID, api: PremisesApi = Backend.api) {
        self.clickID = clickID
        self.api = api
    }

    /// This Click's loaded premises, or an empty array when not yet loaded / failed.
    var rows: [PremisesRow] {
        if case .loaded(let rows) = state { return rows }
        return []
    }

    /// A Click with ZERO premises recognises everywhere (the unrestricted case the resolver treats as
    /// always-applicable). The Places section uses this to show the stark "recognises everywhere" copy
    /// and to gate the last-premises-delete confirmation.
    var isUnrestricted: Bool { rows.isEmpty }

    /// Is `premisesID` the only premises left? Deleting it leaves the Click unrestricted — the gated
    /// case the confirmation guards.
    func isLastPremises(_ premisesID: UUID) -> Bool {
        rows.count == 1 && rows.first?.premisesID == premisesID
    }

    func load() async {
        state = .loading
        do {
            let all = try await api.listMyPremises()
            state = .loaded(all.filter { $0.clickID == clickID })
        } catch {
            state = .failed("Couldn't load this Click's places. Check your connection and try again.")
        }
    }

    func add(label: String, polygon: GeoJSONPolygon) async {
        await mutate { try await _ = self.api.addPremises(clickID: self.clickID, label: label, polygon: polygon) }
    }

    func addEvent(label: String, polygon: GeoJSONPolygon, startAt: Date, endAt: Date, notifyCopy: String?) async {
        await mutate {
            try await _ = self.api.addEventPremises(clickID: self.clickID, label: label, polygon: polygon,
                                                    startAt: startAt, endAt: endAt, notifyCopy: notifyCopy)
        }
    }

    func updateLabel(premisesID: UUID, label: String) async {
        await mutate { try await self.api.updatePremises(premisesID: premisesID, label: label, polygon: nil) }
    }

    func updatePolygon(premisesID: UUID, polygon: GeoJSONPolygon) async {
        await mutate { try await self.api.updatePremises(premisesID: premisesID, label: nil, polygon: polygon) }
    }

    func extend(premisesID: UUID, newEndAt: Date) async {
        await mutate { try await self.api.extendEvent(premisesID: premisesID, newEndAt: newEndAt) }
    }

    func delete(premisesID: UUID) async {
        await mutate { try await self.api.deletePremises(premisesID: premisesID) }
    }

    /// Run a mutator, then refresh the list so the section reflects the change. A failure fails loud
    /// (a visible message) and leaves the list untouched.
    private func mutate(_ body: @escaping () async throws -> Void) async {
        do {
            try await body()
            await load()
        } catch {
            mutationFailure = "Couldn't save that change right now. Try again in a moment."
        }
    }
}
```

- [ ] **Step 4** — Run the test and confirm it PASSES:

```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PremisesSectionModelTests
```

Expected: PASS — all `PremisesSectionModelTests` green.

- [ ] **Step 5** — Commit:

```
git add ios/MyClick/Clicks/Premises/PremisesSectionModel.swift ios/MyClickTests/Clicks/PremisesSectionModelTests.swift
git commit -m "feat(premises): PremisesSectionModel loader behind a PremisesApi seam"
```

---

## Task 3 — Unrestricted-scope confirmation gate (pure logic)

The decision the "Places" section enforces: leaving a Click premises-less (deleting the last premises, or never adding one) is the riskiest configuration, so it requires an explicit confirmation. Keep the gate as pure, unit-tested logic on the model (Task 2 already exposes `isUnrestricted` / `isLastPremises`); this task adds the copy + the "does this action need the confirmation" decision and tests it without the view.

**Files**
- Modify: `ios/MyClick/Clicks/Premises/PremisesSectionModel.swift`
- Test: `ios/MyClickTests/Clicks/PremisesUnrestrictedScopeGateTests.swift`

**Steps**

- [ ] **Step 1** — Write the failing test. Create `ios/MyClickTests/Clicks/PremisesUnrestrictedScopeGateTests.swift`:

```swift
import XCTest
@testable import MyClick

/// The unrestricted-scope gate: a Click with no premises recognises everywhere (the riskiest
/// configuration), so deleting the LAST premises must be confirmed, while deleting one of several
/// must not. Pure logic on the model — tested without the map view.
@MainActor
final class PremisesUnrestrictedScopeGateTests: XCTestCase {

    private let clickID = UUID()

    private func row(_ clickID: UUID) -> PremisesRow {
        PremisesRow(premisesID: UUID(), clickID: clickID, kind: .permanent, label: "P",
                    polygon: GeoJSONPolygon(coordinates: [[[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]]),
                    startAt: nil, endAt: nil)
    }

    private final class FakeApi: PremisesApi, @unchecked Sendable {
        var rows: [PremisesRow] = []
        func listMyPremises() async throws -> [PremisesRow] { rows }
        func addPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon) async throws -> UUID { UUID() }
        func addEventPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon, startAt: Date, endAt: Date, notifyCopy: String?) async throws -> UUID { UUID() }
        func extendEvent(premisesID: UUID, newEndAt: Date) async throws {}
        func updatePremises(premisesID: UUID, label: String?, polygon: GeoJSONPolygon?) async throws {}
        func deletePremises(premisesID: UUID) async throws {}
    }

    func test_noPremises_isReportedUnrestricted() async {
        let api = FakeApi(); api.rows = []
        let m = PremisesSectionModel(clickID: clickID, api: api)
        await m.load()
        XCTAssertTrue(m.isUnrestricted)
        XCTAssertTrue(m.deleteNeedsUnrestrictedConfirmation(UUID()) == false,
                      "with nothing to delete there is no delete to confirm")
    }

    func test_deletingTheOnlyPremises_needsConfirmation() async {
        let only = row(clickID)
        let api = FakeApi(); api.rows = [only]
        let m = PremisesSectionModel(clickID: clickID, api: api)
        await m.load()
        XCTAssertTrue(m.isLastPremises(only.premisesID))
        XCTAssertTrue(m.deleteNeedsUnrestrictedConfirmation(only.premisesID),
                      "deleting the last premises leaves the Click everywhere => confirm")
    }

    func test_deletingOneOfSeveral_noConfirmation() async {
        let a = row(clickID), b = row(clickID)
        let api = FakeApi(); api.rows = [a, b]
        let m = PremisesSectionModel(clickID: clickID, api: api)
        await m.load()
        XCTAssertFalse(m.isLastPremises(a.premisesID))
        XCTAssertFalse(m.deleteNeedsUnrestrictedConfirmation(a.premisesID),
                       "one of several still leaves a premises => no confirmation")
    }
}
```

- [ ] **Step 2** — Run the test and confirm it FAILS (`deleteNeedsUnrestrictedConfirmation` doesn't exist):

```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PremisesUnrestrictedScopeGateTests
```

Expected: FAIL — `value of type 'PremisesSectionModel' has no member 'deleteNeedsUnrestrictedConfirmation'`.

- [ ] **Step 3** — Write the minimal implementation. Add to `ios/MyClick/Clicks/Premises/PremisesSectionModel.swift` (inside the class) and the copy as static strings:

```swift
    /// Does deleting `premisesID` require the unrestricted-scope confirmation? True iff it is the LAST
    /// premises — deleting it leaves the Click recognising everywhere, the stark case design §Unrestricted
    /// scope demands an explicit confirmation for. Deleting one of several never needs it.
    func deleteNeedsUnrestrictedConfirmation(_ premisesID: UUID) -> Bool {
        isLastPremises(premisesID)
    }

    /// Plain, monochrome, no-alarm-red copy (the brand's honest-about-limits voice) for the
    /// unrestricted-scope states.
    static let unrestrictedBanner = "This Click recognises everywhere, with no place limit."
    static let deleteLastConfirmTitle = "Remove the last place?"
    static let deleteLastConfirmMessage =
        "With no places left, this Click recognises everywhere, always — the widest scope there is. You can add a place again any time."
```

- [ ] **Step 4** — Run the test and confirm it PASSES:

```
cd ios && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:MyClickTests/PremisesUnrestrictedScopeGateTests
```

Expected: PASS — all three gate tests green.

- [ ] **Step 5** — Commit:

```
git add ios/MyClick/Clicks/Premises/PremisesSectionModel.swift ios/MyClickTests/Clicks/PremisesUnrestrictedScopeGateTests.swift
git commit -m "feat(premises): unrestricted-scope confirmation gate logic + copy"
```

---

## Task 4 — Location provider seam (live-location centring)

A thin `CLLocationManager` wrapper behind a protocol so the editor can centre on "here" and the mint-with-default path can seed the starter polygon at the current location — and so both are testable / honest when location is unavailable (it still allows search-and-draw; it just can't centre on here). UI/system-integration code; no meaningful unit test for `CLLocationManager` itself, so this task delivers the seam + a tiny pure test of the fallback decision and is otherwise sim-verified inside Task 7.

**Files**
- Create: `ios/MyClick/Clicks/Premises/PremisesLocationProvider.swift`

**Steps**

- [ ] **Step 1** — No standalone red test (a `CLLocationManager` fix can't be unit-tested deterministically; the fallback decision is exercised by the editor in Task 7's sim run). Implement the seam directly. Create `ios/MyClick/Clicks/Premises/PremisesLocationProvider.swift`:

```swift
import Foundation
import CoreLocation

/// The current-location seam the premises editor centres on (and the mint path seeds the starter
/// polygon from). A protocol so the editor is honest when location is unavailable — it still allows
/// search-and-draw, it just can't centre on "here" — and so a rig can inject a fixed coordinate
/// without a device fix. The coordinate is `GeoCoordinate` so it flows straight into `PremisesGeometry`
/// and never imports CoreLocation upward into the pure layer.
protocol PremisesLocationProviding: AnyObject {
    /// The last known coordinate, or `nil` if location is denied / not yet fixed (the editor falls
    /// back to a neutral region and search).
    var currentCoordinate: GeoCoordinate? { get }
    /// Ask for when-in-use permission (no-op if already decided). The editor calls this on appear.
    func requestWhenInUse()
}

/// The production provider, backed by `CLLocationManager`. When-in-use only; the coordinate never
/// leaves the device (consistent with the on-device-only geo posture — point-in-polygon runs locally,
/// there is no server geo engine).
final class PremisesLocationProvider: NSObject, PremisesLocationProviding, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var currentCoordinate: GeoCoordinate?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        if let c = manager.location?.coordinate {
            currentCoordinate = GeoCoordinate(longitude: c.longitude, latitude: c.latitude)
        }
    }

    func requestWhenInUse() {
        manager.requestWhenInUseAuthorization()
        manager.requestLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        currentCoordinate = GeoCoordinate(longitude: c.longitude, latitude: c.latitude)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Fail-soft: leave `currentCoordinate` as-is; the editor falls back to search-and-draw.
    }

    /// The region the editor opens on: centred on the current fix if we have one, else a neutral
    /// default so the map is never blank (the admin can search or pan from there).
    func openingCentre(default fallback: GeoCoordinate) -> GeoCoordinate {
        currentCoordinate ?? fallback
    }
}
```

- [ ] **Step 2** — Build the test target to confirm it compiles (no new logic test; the fallback is covered in the sim run). Run:

```
cd ios && xcodegen generate && xcodebuild build-for-testing -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Expected: BUILD SUCCEEDED. (Ensure `Info.plist` carries `NSLocationWhenInUseUsageDescription`; if absent, add a plain-English string — "myClick centres the map on where you are when you draw a place. Your location never leaves your device." — in `ios/project.yml` under the app target's `info.properties`.)

- [ ] **Step 3** — Commit:

```
git add ios/MyClick/Clicks/Premises/PremisesLocationProvider.swift ios/project.yml
git commit -m "feat(premises): on-device location provider seam for editor centring"
```

---

## Task 5 — Event controls (start/end pickers, extend, notification-copy field)

The event-specific controls the editor shows for an event premises: start/end `DatePicker`s, an "Extend" affordance wired to `extendEvent`, and the admin notification-copy `TextField` (templated default, admin-editable, captured for the future send — SEND deferred). A SwiftUI view with no meaningful unit test; the wiring to `addEventPremises` / `extendEvent` is asserted by Task 2's model tests, and the controls are sim-verified in Task 7. This task builds the view in isolation so Task 7 can drop it in.

**Files**
- Create: `ios/MyClick/Clicks/Premises/PremisesEventControls.swift`

**Steps**

- [ ] **Step 1** — Implement the view directly (UI; no red test — the model RPC wiring is already covered by `PremisesSectionModelTests.test_addEvent_*`). Create `ios/MyClick/Clicks/Premises/PremisesEventControls.swift`:

```swift
import SwiftUI

/// The event-premises controls hosted inside `PremisesEditorView` when the premises is an `event`:
/// a start/end window and the admin notification-copy field. The notification COPY is captured now so
/// it's ready; the SEND (parent notifications) and the per-child opt-out are DEFERRED (design §Deferred)
/// — there is no send button here, only the text the future send will use. Monochrome; the binding
/// values auto-commit through the editor's model (no Save). Works in both orientations (a plain Form/List
/// section).
struct PremisesEventControls: View {
    @Binding var startAt: Date
    @Binding var endAt: Date
    @Binding var notifyCopy: String
    /// Whether this event already exists (so "Extend" is offered) vs is being authored fresh.
    let isExisting: Bool
    /// Called when the admin extends an existing event's end time.
    var onExtend: (Date) -> Void = { _ in }

    /// A plain, founder-voice default the admin can edit. Templated, not auto-sent.
    static func defaultNotifyCopy(clickName: String) -> String {
        "Photos are being taken at \(clickName) during this event. Only \(clickName) members will recognise your people; everyone else is obscured."
    }

    var body: some View {
        Section {
            DatePicker("Starts", selection: $startAt)
            DatePicker("Ends", selection: $endAt, in: startAt...)
            if isExisting {
                Button("Extend the end time by an hour") { onExtend(endAt.addingTimeInterval(3600)) }
            }
        } header: {
            Text("When")
        } footer: {
            Text("Recognition only fires inside this place, and only during this window. After it ends, the place stops recognising automatically.")
                .font(.caption)
        }

        Section {
            TextField("What parents see", text: $notifyCopy, axis: .vertical)
                .lineLimit(2...5)
        } header: {
            Text("Note for parents")
        } footer: {
            Text("We'll show parents this note when the event's notifications go out. Sending isn't switched on yet — for now this is saved with the event, ready for when it is.")
                .font(.caption)
        }
    }
}
```

- [ ] **Step 2** — Build the test target to confirm it compiles:

```
cd ios && xcodegen generate && xcodebuild build-for-testing -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 3** — Commit:

```
git add ios/MyClick/Clicks/Premises/PremisesEventControls.swift
git commit -m "feat(premises): event-window controls + captured (not-sent) parent notification copy"
```

---

## Task 6 — PremisesEditorView (net-new map editor)

The net-new map editor: a SwiftUI `Map` with a monochrome polygon overlay + draggable vertex handles, an `MKLocalSearchCompleter` address search that recentres the map, tap-to-add / drag-to-move vertices, conversion via `PremisesGeometry`, and auto-commit via `PremisesSectionModel`. Hosts `PremisesEventControls` for an event premises. UI-heavy — sim-verified (the drag-refine feel is device-truth, called out in Task 7).

**Files**
- Create: `ios/MyClick/Clicks/Premises/PremisesEditorView.swift`

**Steps**

- [ ] **Step 1** — Implement the view directly (UI; no red unit test — the pure conversion is Task 1, the RPC wiring is Task 2, both already green). Create `ios/MyClick/Clicks/Premises/PremisesEditorView.swift`. Key requirements baked into the implementation:
  - Holds a working `[GeoCoordinate]` vertex list (seeded from `PremisesGeometry.vertices(of:)` for an existing premises, or the just-minted starter polygon for a new one).
  - A `MKLocalSearchCompleter`-backed search field above the map; selecting a completion runs an `MKLocalSearch`, recentres the `Map` camera on the result, and does NOT change the polygon (locate-only).
  - The `Map` renders a `MapPolygon` filled/stroked in `.primary` (monochrome — never colour; tiles stay standard), with a draggable handle (`Annotation`) per vertex. Tapping the map appends a vertex; dragging a handle moves that vertex; a long-press / context action removes a vertex (keeping at least 3).
  - On every geometry change, convert via `PremisesGeometry.polygon(from:)` and auto-commit through the model (`model.updatePolygon(premisesID:polygon:)` for an existing premises; a new premises was already minted via `add`/`addEvent` on open, so edits are updates). Debounce is acceptable but not required; the commit is fire-and-forget with fail-loud surfacing via `model.mutationFailure`.
  - An inline dashed-underline label field at the top (mirrors `ClickDetailView`'s Name section: `TextField` + `DashedUnderline()` + `@FocusState`, auto-commit on submit / focus-loss via `model.updateLabel`, no Save button).
  - For an event premises, embed `PremisesEventControls` bound to local `@State` start/end/notifyCopy that auto-commit (extend via `model.extend`; window edits via re-issuing `addEvent` is NOT how update works — `update_premises` only carries label/polygon, so window edits beyond extend are out of scope this slice; the editor offers Extend for the end time and treats start/initial window as set-at-mint).
  - On appear, call the injected `PremisesLocationProviding.requestWhenInUse()`; if `currentCoordinate` is nil, open on a neutral region and rely on search (honest about no live centring).
  - Monochrome throughout; lay out so the search field, handles, and controls work in BOTH orientations (the edge-anchored search bar re-resolves against the current safe area; glyphs don't rotate).

Provide injectable seams in the initializer (`model: PremisesSectionModel`, `location: PremisesLocationProviding`, an optional seeded vertex list) so a DEBUG rig can mount it camera-less and the production caller (Task 7's section) passes the live model + `PremisesLocationProvider()`.

- [ ] **Step 2** — Build the test target to confirm it compiles:

```
cd ios && xcodegen generate && xcodebuild build-for-testing -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 3** — Commit:

```
git add ios/MyClick/Clicks/Premises/PremisesEditorView.swift
git commit -m "feat(premises): net-new PremisesEditorView (Map + address search + polygon draw)"
```

---

## Task 7 — "Places" section in ClickDetailView + full sim verification

The admin-only "Places" `Section` that lists the Click's premises (permanent + event with windows), mints a new one with a default label + starter polygon and opens the editor (never-blank-forms), edits the label inline, deletes (with the unrestricted-scope confirmation on the last one), shows the "recognises everywhere" banner when unrestricted, and is wired into `ClickDetailView` inside `if !isFamily` / `if isAdmin`. Then the full sim verification.

**Files**
- Create: `ios/MyClick/Clicks/Premises/PremisesPlacesSection.swift`
- Modify: `ios/MyClick/Clicks/ClickDetailView.swift`

**Steps**

- [ ] **Step 1** — Implement `PremisesPlacesSection`. Create `ios/MyClick/Clicks/Premises/PremisesPlacesSection.swift`, owning its own `@StateObject private var model: PremisesSectionModel` (mirrors `PendingMembersSection`), `.task { await model.load() }`, a loading/failed/loaded switch, an unrestricted banner (`PremisesSectionModel.unrestrictedBanner`) when `model.isUnrestricted`, a `ForEach(model.rows)` listing label + kind + (for events) the window, "Add a place" and "Add an event" buttons that mint-with-default (call `model.add` / `model.addEvent` with `PremisesGeometry.starterPolygon(around:)` at the location provider's current coordinate, then navigate to `PremisesEditorView`), swipe-to-delete that triggers the `deleteLastConfirmTitle`/`deleteLastConfirmMessage` confirmation when `model.deleteNeedsUnrestrictedConfirmation(id)` is true and otherwise deletes directly, and a fail-loud `.alert` bound to `model.mutationFailure`. Monochrome; both orientations. Expose an init taking `(clickID: UUID, isAdmin: Bool)` for the production caller and a DEBUG init taking a seeded model for a rig.

- [ ] **Step 2** — Wire it into `ClickDetailView`. In `ios/MyClick/Clicks/ClickDetailView.swift`, inside the existing `if !isFamily { ... }` block, alongside the other `if isAdmin { ... }` governance sections (after `PendingApprovalsSection`, before `dangerZone`), add:

```swift
                // Admin-only: the Click's PLACES — the polygons that scope WHERE it recognises
                // (premises management UI, Slice 5). A family Click has no premises concept (hence the
                // !isFamily guard above); CRUD is admin-gated exactly like the sections above.
                if isAdmin {
                    PremisesPlacesSection(clickID: clickID, isAdmin: isAdmin)
                }
```

- [ ] **Step 3** — Build the test target and run the FULL suite to confirm nothing regressed and the new files compile into the app:

```
cd ios && xcodegen generate && xcodebuild test -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Expected: PASS — the full `MyClickTests` suite green, including the three new test classes from Tasks 1-3.

- [ ] **Step 4** — Sim-verify the surface (UI tasks have no unit test; this is the verification). Boot the `iPhone 17 Pro` simulator, install + launch the app, drive to a non-family Click's detail as an admin, and confirm by screenshot / `ui_describe_all`:
  1. The "Places" section renders for an admin on a non-family Click, and is ABSENT for a non-admin / on the family Click (drive both — the gating is `if isAdmin` inside `if !isFamily`).
  2. "Add a place" mints a premises immediately (no blank form), opens `PremisesEditorView` with a non-empty starter polygon on the map, and the new premises appears back in the list (round-trip through `add_premises` against the staging backend).
  3. The address search recentres the map on a searched venue (e.g. a school name); the polygon is unchanged by the search (locate-only).
  4. A placed/edited polygon saves and re-opens with the same shape (round-trip through `update_premises`).
  5. "Add an event" mints an event premises with the default window and shows the start/end pickers + the notification-copy field (copy editable; no send button — SEND is deferred).
  6. Deleting the LAST premises shows the unrestricted-scope confirmation; confirming it leaves the section showing the "recognises everywhere" banner. Deleting one of several deletes without a confirmation.

- [ ] **Step 5** — Note the device-truth deferral for Carl: the drag-to-refine vertex feel and the live-location centring are device-only (the simulator's synthetic drag emits no intermediate moves, and the sim has no real GPS fix), to be verified on Carl's iPhone tomorrow. Do NOT claim the drag feel works from the sim run.

- [ ] **Step 6** — Commit:

```
git add ios/MyClick/Clicks/Premises/PremisesPlacesSection.swift ios/MyClick/Clicks/ClickDetailView.swift
git commit -m "feat(premises): admin-only Places section in ClickDetailView + sim verification"
```

---

## Coverage notes

- Pure, unit-tested tasks: 1 (geometry conversion + starter polygon), 2 (loader + RPC wiring via the `PremisesApi` seam), 3 (unrestricted-scope gate). These carry the load-bearing logic.
- UI-verified tasks (no meaningful unit test, sim-verified instead): 4 (location seam), 5 (event controls), 6 (map editor), 7 (Places section + the full sim round-trip).
- Every premises RPC the slice uses is asserted: `addPremises` / `addEventPremises` / `extendEvent` / `updatePremises` (label-only and polygon-only) / `deletePremises` in Task 2; `listMyPremises` filtering in Task 2; `event_exclude_person` is deliberately NOT wired (deferred, design §Deferred).
- No new RPC, no schema change, no migration, no protocol/ADR deliverable — confirmed UI-only.
