import Foundation

/// A geographic coordinate, the on-device point-in-polygon test's input. A plain value type
/// (longitude, latitude) so the evaluator is PURE — no `CoreLocation` import, no device, no
/// Enclave. That is what makes the geo half of the recognition union the one part that is
/// genuinely SIM-TESTABLE truth (the crypto half is device-only; data-model.md §5.1 /
/// recognition-union spec §10). `longitude`/`latitude` match the GeoJSON axis order
/// (`[lon, lat]`).
struct GeoCoordinate: Equatable, Sendable {
    let longitude: Double
    let latitude: Double

    init(longitude: Double, latitude: Double) {
        self.longitude = longitude
        self.latitude = latitude
    }
}

/// The on-device premises geofence evaluator — a PURE, deterministic, fully unit-testable
/// point-in-polygon test (recognition-union spec §5.1 / data-model.md §5.1: "Point-in-polygon
/// evaluation runs on-device; there is no server-side geo engine").
///
/// ## What it decides
///
/// `isInScope(coordinate:premises:now:)` answers: "for THIS Click's premises rows, is the device
/// inside scope right now?" A Click is in scope iff the coordinate is inside **any** of its ACTIVE
/// polygons — union semantics across that Click's own polygons (data-model.md §5.1). An `event`
/// polygon is active only within its `start_at…end_at` window; a `permanent` polygon is always
/// active. The caller passes the premises rows of ONE Click (the union's scope resolver groups by
/// Click first), so "any polygon matches" is the Click-level in-scope answer.
///
/// ## Fail-closed, never fail-open
///
/// Every malformed input resolves to "OUT of scope," never "inside" (recognition-union spec §9):
///   * an empty ring, or a ring with fewer than 3 vertices, never matches (it is not a polygon);
///   * a coordinate pair that is not exactly `[lon, lat]` is ignored (a degenerate ring → no match);
///   * an `event` premises outside its window never matches (and a malformed/absent window is
///     treated as never-active — we never assume an event is live);
///   * a Click with ZERO premises is NOT this evaluator's concern — that is the "unrestricted,
///     everywhere" case the union handles SEPARATELY (no premises ⇒ always applicable). A Click
///     with a *broken* premises row is fail-closed OUT here (the broken row never matches), which
///     is exactly the distinction the spec demands: "no premises" ≠ "premises that failed."
///
/// A `false` here means the device cannot be PROVEN inside, so the Click does not contribute —
/// the safe direction (everyone obscured) on every doubt.
enum PremisesEvaluator {

    /// Is the device inside the scope of this Click's premises right now?
    ///
    /// - Parameters:
    ///   - coordinate: the device's current coordinate (on-device only; never leaves the device).
    ///   - premises: the premises rows of ONE Click (zero rows ⇒ `false` here — the union treats
    ///     a no-premises Click as unrestricted SEPARATELY; this function only answers "inside a
    ///     polygon," so an empty list is "no polygon to be inside of").
    ///   - now: the instant to evaluate event windows against (injected for determinism in tests).
    /// - Returns: `true` iff the coordinate is inside at least one active polygon of `premises`.
    static func isInScope(coordinate: GeoCoordinate, premises: [PremisesRow], now: Date) -> Bool {
        for row in premises {
            // An event premises contributes only inside its window; a permanent one always does.
            if row.kind == .event, !isEventActive(row, now: now) { continue }
            if isInside(coordinate: coordinate, polygon: row.polygon) { return true }
        }
        return false
    }

    /// Is an `event` premises within its `[start_at, end_at]` window at `now`? An absent bound (a
    /// malformed event row missing its window) is fail-closed never-active — we never assume an
    /// event is live without both bounds. The window is inclusive at both ends (boundary instants
    /// count as inside — consistent with the on-edge geometry rule).
    static func isEventActive(_ row: PremisesRow, now: Date) -> Bool {
        guard let start = row.startAt, let end = row.endAt else { return false }
        return now >= start && now <= end
    }

    /// Point-in-polygon against a GeoJSON polygon's EXTERIOR ring (the first ring; holes are
    /// ignored — v1 does not author them). Ray-casting (even-odd / crossing-number) with an
    /// explicit on-edge check so a coordinate exactly on the boundary counts as INSIDE (the safe
    /// direction for recognition scope). A ring with fewer than 3 vertices, or coordinate pairs
    /// that are not `[lon, lat]`, never matches.
    static func isInside(coordinate: GeoCoordinate, polygon: GeoJSONPolygon) -> Bool {
        guard let exterior = polygon.coordinates.first else { return false }
        // Project the GeoJSON `[lon, lat]` pairs into vertices, dropping any malformed pair. A ring
        // with fewer than 3 usable vertices is not a polygon → never matches (fail-closed).
        let ring: [(x: Double, y: Double)] = exterior.compactMap { pair in
            pair.count >= 2 ? (x: pair[0], y: pair[1]) : nil
        }
        guard ring.count >= 3 else { return false }

        let px = coordinate.longitude
        let py = coordinate.latitude

        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let xi = ring[i].x, yi = ring[i].y
            let xj = ring[j].x, yj = ring[j].y

            // On-edge → inside (boundary counts as inside; the safe direction for scope).
            if isOnSegment(px: px, py: py, ax: xi, ay: yi, bx: xj, by: yj) { return true }

            // Ray-casting crossing test: does a ray from the point cross this edge?
            let intersects = ((yi > py) != (yj > py)) &&
                (px < (xj - xi) * (py - yi) / (yj - yi) + xi)
            if intersects { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Is point (px,py) on the closed segment (ax,ay)-(bx,by)? Used so a coordinate exactly on a
    /// polygon edge or vertex resolves to INSIDE. Collinear (zero cross product) AND within the
    /// segment's bounding box, with a small epsilon for floating-point slack.
    private static func isOnSegment(px: Double, py: Double,
                                    ax: Double, ay: Double,
                                    bx: Double, by: Double) -> Bool {
        let epsilon = 1e-12
        let cross = (px - ax) * (by - ay) - (py - ay) * (bx - ax)
        if abs(cross) > epsilon { return false }
        // Collinear — check the point lies within the segment's bounding box.
        let withinX = px >= min(ax, bx) - epsilon && px <= max(ax, bx) + epsilon
        let withinY = py >= min(ay, by) - epsilon && py <= max(ay, by) + epsilon
        return withinX && withinY
    }
}
