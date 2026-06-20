import XCTest
@testable import MyClick

/// Tests for `PremisesEvaluator` — the PURE point-in-polygon geofence test, the one part of the
/// recognition union that is genuinely SIM-TESTABLE truth (the crypto half is device-only). Covers
/// inside / outside / on-edge / on-vertex, union across a Click's polygons, the `event` time-window
/// gate, and every malformed/empty input fail-closing to OUT (recognition-union spec §5 / §10).
final class PremisesEvaluatorTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_000_000)

    /// A square from (0,0) to (10,10), closed exterior ring.
    private func square() -> GeoJSONPolygon {
        GeoJSONPolygon(coordinates: [[[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]])
    }
    private func permanent(_ polygon: GeoJSONPolygon, clickID: UUID = UUID()) -> PremisesRow {
        PremisesRow(premisesID: UUID(), clickID: clickID, kind: .permanent, label: "p",
                    polygon: polygon, startAt: nil, endAt: nil)
    }
    private func event(_ polygon: GeoJSONPolygon, from start: Date, to end: Date, clickID: UUID = UUID()) -> PremisesRow {
        PremisesRow(premisesID: UUID(), clickID: clickID, kind: .event, label: "e",
                    polygon: polygon, startAt: start, endAt: end)
    }
    private func at(_ lon: Double, _ lat: Double) -> GeoCoordinate {
        GeoCoordinate(longitude: lon, latitude: lat)
    }

    // MARK: - inside / outside

    func test_insidePolygon_isInScope() {
        XCTAssertTrue(PremisesEvaluator.isInScope(coordinate: at(5, 5), premises: [permanent(square())], now: now))
    }

    func test_outsidePolygon_notInScope() {
        XCTAssertFalse(PremisesEvaluator.isInScope(coordinate: at(50, 50), premises: [permanent(square())], now: now))
        XCTAssertFalse(PremisesEvaluator.isInScope(coordinate: at(-1, 5), premises: [permanent(square())], now: now))
        XCTAssertFalse(PremisesEvaluator.isInScope(coordinate: at(5, 11), premises: [permanent(square())], now: now))
    }

    // MARK: - on-edge / on-vertex (boundary counts as INSIDE — the safe direction)

    func test_onEdge_isInside() {
        XCTAssertTrue(PremisesEvaluator.isInside(coordinate: at(5, 0), polygon: square()), "bottom edge")
        XCTAssertTrue(PremisesEvaluator.isInside(coordinate: at(0, 5), polygon: square()), "left edge")
        XCTAssertTrue(PremisesEvaluator.isInside(coordinate: at(10, 5), polygon: square()), "right edge")
    }

    func test_onVertex_isInside() {
        XCTAssertTrue(PremisesEvaluator.isInside(coordinate: at(0, 0), polygon: square()))
        XCTAssertTrue(PremisesEvaluator.isInside(coordinate: at(10, 10), polygon: square()))
    }

    // MARK: - union across a Click's own polygons

    func test_union_insideEitherOfTwoPolygons_isInScope() {
        let near = square()
        let far = GeoJSONPolygon(coordinates: [[[100, 100], [110, 100], [110, 110], [100, 110], [100, 100]]])
        let click = UUID()
        let premises = [permanent(near, clickID: click), permanent(far, clickID: click)]
        XCTAssertTrue(PremisesEvaluator.isInScope(coordinate: at(5, 5), premises: premises, now: now), "inside the near one")
        XCTAssertTrue(PremisesEvaluator.isInScope(coordinate: at(105, 105), premises: premises, now: now), "inside the far one")
        XCTAssertFalse(PremisesEvaluator.isInScope(coordinate: at(50, 50), premises: premises, now: now), "inside neither")
    }

    // MARK: - the event time-window gate

    func test_event_insideWindow_andInside_isInScope() {
        let start = now.addingTimeInterval(-3600)
        let end = now.addingTimeInterval(3600)
        XCTAssertTrue(PremisesEvaluator.isInScope(coordinate: at(5, 5),
                                                  premises: [event(square(), from: start, to: end)], now: now))
    }

    func test_event_beforeWindow_notInScope() {
        let start = now.addingTimeInterval(3600)   // window is in the future
        let end = now.addingTimeInterval(7200)
        XCTAssertFalse(PremisesEvaluator.isInScope(coordinate: at(5, 5),
                                                   premises: [event(square(), from: start, to: end)], now: now))
    }

    func test_event_afterWindow_notInScope() {
        let start = now.addingTimeInterval(-7200)  // window already ended
        let end = now.addingTimeInterval(-3600)
        XCTAssertFalse(PremisesEvaluator.isInScope(coordinate: at(5, 5),
                                                   premises: [event(square(), from: start, to: end)], now: now))
    }

    func test_event_windowBoundary_isInclusive() {
        // At exactly start and exactly end, the event is active (inclusive window).
        let start = now
        let end = now.addingTimeInterval(3600)
        XCTAssertTrue(PremisesEvaluator.isEventActive(event(square(), from: start, to: end), now: start))
        XCTAssertTrue(PremisesEvaluator.isEventActive(event(square(), from: start, to: end), now: end))
    }

    /// An event-kind row missing a window bound is fail-closed never-active (we never assume an event is live).
    func test_event_missingWindow_neverActive() {
        let broken = PremisesRow(premisesID: UUID(), clickID: UUID(), kind: .event, label: "e",
                                 polygon: square(), startAt: nil, endAt: nil)
        XCTAssertFalse(PremisesEvaluator.isEventActive(broken, now: now))
        XCTAssertFalse(PremisesEvaluator.isInScope(coordinate: at(5, 5), premises: [broken], now: now))
    }

    // MARK: - malformed / empty ⇒ OUT (fail-closed; distinct from "no premises ⇒ everywhere")

    func test_emptyPremisesList_notInScope() {
        // Note: "no premises ⇒ everywhere" is the UNION's rule, handled OUTSIDE the evaluator. The
        // evaluator only answers "inside a polygon," so an empty list is "no polygon to be inside of."
        XCTAssertFalse(PremisesEvaluator.isInScope(coordinate: at(5, 5), premises: [], now: now))
    }

    func test_emptyRing_notInScope() {
        let empty = GeoJSONPolygon(coordinates: [[]])
        XCTAssertFalse(PremisesEvaluator.isInside(coordinate: at(5, 5), polygon: empty))
    }

    func test_noRings_notInScope() {
        let none = GeoJSONPolygon(coordinates: [])
        XCTAssertFalse(PremisesEvaluator.isInside(coordinate: at(5, 5), polygon: none))
    }

    func test_degenerateRing_fewerThanThreeVertices_notInScope() {
        let line = GeoJSONPolygon(coordinates: [[[0, 0], [10, 10]]])   // two points: not a polygon
        XCTAssertFalse(PremisesEvaluator.isInside(coordinate: at(5, 5), polygon: line))
    }

    func test_malformedCoordinatePairs_droppedToFalse() {
        // A ring whose pairs are not [lon, lat] (here, single-element) collapses to fewer than 3 usable
        // vertices ⇒ never matches.
        let malformed = GeoJSONPolygon(coordinates: [[[0], [10], [10], [0]]])
        XCTAssertFalse(PremisesEvaluator.isInside(coordinate: at(5, 5), polygon: malformed))
    }
}
