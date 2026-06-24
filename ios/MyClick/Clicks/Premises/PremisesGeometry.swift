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

    // MARK: - Handle-based editing helpers (pure, unit-testable)
    //
    // The handle-based editor (item 16) needs three derived points that are pure geometry and so live
    // here, not in the view: the centroid (the whole-boundary move handle), each edge midpoint (the "+"
    // birth-a-corner handle), and a uniform translation of every vertex (dragging the centre handle
    // moves the whole boundary across the map). Keeping them here lets a unit test assert them against
    // the evaluator's coordinates without MapKit.

    /// The simple average of the vertices — the centre move-handle's coordinate. Empty in ⇒ `nil`.
    /// (A vertex average, not a true area centroid: a school-sized convex-ish polygon's average sits
    /// inside it, and it is cheap and stable while corners drag.)
    static func centroid(of vertices: [GeoCoordinate]) -> GeoCoordinate? {
        guard !vertices.isEmpty else { return nil }
        let lon = vertices.reduce(0.0) { $0 + $1.longitude } / Double(vertices.count)
        let lat = vertices.reduce(0.0) { $0 + $1.latitude } / Double(vertices.count)
        return GeoCoordinate(longitude: lon, latitude: lat)
    }

    /// The midpoint of each EDGE (vertex i → vertex i+1, wrapping the last back to the first), paired
    /// with the index of the edge's FIRST vertex. Dragging the midpoint at index `i` inserts a new
    /// corner AFTER vertex `i` (see `inserting(after:)`). Fewer than 2 vertices ⇒ no edges.
    static func edgeMidpoints(of vertices: [GeoCoordinate]) -> [(edgeStart: Int, point: GeoCoordinate)] {
        guard vertices.count >= 2 else { return [] }
        return vertices.indices.map { i in
            let next = vertices[(i + 1) % vertices.count]
            let here = vertices[i]
            let mid = GeoCoordinate(longitude: (here.longitude + next.longitude) / 2,
                                    latitude: (here.latitude + next.latitude) / 2)
            return (edgeStart: i, point: mid)
        }
    }

    /// Insert `vertex` immediately AFTER index `edgeStart`, returning the new vertex list. Used when an
    /// edge "+" handle births a corner. An out-of-range index appends (fail-soft, never crash).
    static func inserting(_ vertex: GeoCoordinate, after edgeStart: Int,
                          into vertices: [GeoCoordinate]) -> [GeoCoordinate] {
        var out = vertices
        let at = min(max(edgeStart + 1, 0), out.count)
        out.insert(vertex, at: at)
        return out
    }

    /// Translate every vertex by a (longitude, latitude) delta — the whole-boundary move. Pure; the
    /// caller computes the delta from the centre handle's drag.
    static func translating(_ vertices: [GeoCoordinate],
                            byLongitude dLon: Double, byLatitude dLat: Double) -> [GeoCoordinate] {
        vertices.map { GeoCoordinate(longitude: $0.longitude + dLon, latitude: $0.latitude + dLat) }
    }

    /// The axis-aligned bounding box of the vertices as a `(centre, spanLongitude, spanLatitude)`
    /// tuple — the pure inputs the reset-zoom button turns into a map region that FRAMES the whole
    /// polygon with a little breathing room. Empty in ⇒ `nil`. A degenerate (zero-extent) box gets a
    /// small floor span so the camera never zooms to an infinite point. Pure: no MapKit here.
    static func boundingBox(of vertices: [GeoCoordinate])
        -> (centre: GeoCoordinate, spanLongitude: Double, spanLatitude: Double)? {
        guard !vertices.isEmpty else { return nil }
        let lons = vertices.map(\.longitude)
        let lats = vertices.map(\.latitude)
        let minLon = lons.min()!, maxLon = lons.max()!
        let minLat = lats.min()!, maxLat = lats.max()!
        let centre = GeoCoordinate(longitude: (minLon + maxLon) / 2,
                                   latitude: (minLat + maxLat) / 2)
        // Pad by 60% so the polygon doesn't touch the map edges; floor a degenerate box.
        let spanLon = max((maxLon - minLon) * 1.6, 0.002)
        let spanLat = max((maxLat - minLat) * 1.6, 0.002)
        return (centre, spanLon, spanLat)
    }
}
