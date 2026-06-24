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
