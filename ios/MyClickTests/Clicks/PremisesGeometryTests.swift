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

    // MARK: - Handle anchors (item 16) — the pure geometry the screen-projected handles ride on
    //
    // The on-device fix for item 16 re-projects each handle's COORDINATE to a screen point against the
    // live map camera on every pan/zoom (MapKit; device-only). The coordinates those handles are anchored
    // TO are pure geometry derived from the live vertices — centroid (centre move-handle), edge midpoints
    // (the "+" handles), insertion (birthing a corner), and a whole-boundary translate (centre drag).
    // These tests pin that the anchors stay correctly derived as the polygon changes, so the screen
    // re-projection always has the right coordinate to convert.

    func test_centroid_isTheVertexAverage() {
        let verts = [at(0, 0), at(4, 0), at(4, 4), at(0, 4)]
        let c = PremisesGeometry.centroid(of: verts)
        XCTAssertEqual(c, at(2, 2), "the centre handle sits at the vertex average")
    }

    func test_edgeMidpoints_oneePerEdge_atTheMidpoint() {
        let verts = [at(0, 0), at(4, 0), at(4, 4), at(0, 4)]
        let mids = PremisesGeometry.edgeMidpoints(of: verts)
        XCTAssertEqual(mids.count, 4, "one + handle per edge, wrapping the last edge to the first vertex")
        // Edge 0 (v0 -> v1) midpoint is (2, 0); the wrapping edge 3 (v3 -> v0) midpoint is (0, 2).
        XCTAssertEqual(mids[0].point, at(2, 0))
        XCTAssertEqual(mids[3].point, at(0, 2))
    }

    func test_inserting_birthsACornerAfterTheEdgeStart() {
        let verts = [at(0, 0), at(4, 0), at(4, 4), at(0, 4)]
        // Dragging the + on edge 0 births a corner at that midpoint, AFTER vertex 0.
        let out = PremisesGeometry.inserting(at(2, 0), after: 0, into: verts)
        XCTAssertEqual(out.count, 5)
        XCTAssertEqual(out[1], at(2, 0), "the new corner lands immediately after the edge's first vertex")
    }

    func test_translating_movesEveryVertexByTheSameDelta_centroidFollows() {
        let verts = [at(0, 0), at(4, 0), at(4, 4), at(0, 4)]
        let moved = PremisesGeometry.translating(verts, byLongitude: 1.0, byLatitude: -2.0)
        // The whole boundary slides by the drag delta — so every handle anchor (and the centroid) tracks.
        XCTAssertEqual(moved, [at(1, -2), at(5, -2), at(5, 2), at(1, 2)])
        XCTAssertEqual(PremisesGeometry.centroid(of: moved), at(3, 0),
                       "the centre move-handle anchor follows the translated boundary")
    }

    // MARK: - Bounding box (reset-zoom — frame the polygon)

    func test_boundingBox_centresOnTheBox_andPadsTheSpan() {
        let verts = [at(0, 0), at(4, 0), at(4, 2), at(0, 2)]
        let box = PremisesGeometry.boundingBox(of: verts)!
        // The centre is the box centre; the span is the extent padded by 60% so the shape doesn't touch
        // the map edges (the reset-zoom framing).
        XCTAssertEqual(box.centre, at(2, 1))
        XCTAssertEqual(box.spanLongitude, 4 * 1.6, accuracy: 1e-9)
        XCTAssertEqual(box.spanLatitude, 2 * 1.6, accuracy: 1e-9)
    }

    func test_boundingBox_degenerateBox_getsAFloorSpan_notZero() {
        // A single repeated point has zero extent — the reset-zoom must not zoom to an infinite point.
        let box = PremisesGeometry.boundingBox(of: [at(5, 5), at(5, 5)])!
        XCTAssertEqual(box.centre, at(5, 5))
        XCTAssertGreaterThan(box.spanLongitude, 0)
        XCTAssertGreaterThan(box.spanLatitude, 0)
    }

    func test_boundingBox_emptyVertices_isNil() {
        XCTAssertNil(PremisesGeometry.boundingBox(of: []))
    }
}
