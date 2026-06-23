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
