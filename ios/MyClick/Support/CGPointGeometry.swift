import CoreGraphics

/// Shared point-distance helpers (issue #189 util dedup). Two call sites computed the same
/// CGPoint distance inline — `ManualFaceCapture` (nearest detected box to a tap) and
/// `FaceStabilizer` (nearest previous-frame centre for identity continuity). Both now route
/// through here.
///
/// `squaredDistance(to:)` skips the square root: when you only need to compare or rank distances
/// (find the nearest), the squared metric gives the same ordering for less work. Use
/// `distance(to:)` only when the actual magnitude matters (e.g. comparing against a real-units
/// radius). Keep the squared-vs-not distinction at each call site — they are not interchangeable.
extension CGPoint {
    /// Euclidean distance to another point.
    func distance(to other: CGPoint) -> CGFloat {
        let dx = x - other.x, dy = y - other.y
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Squared Euclidean distance to another point (no square root). Cheaper, and order-preserving
    /// for nearest-point comparisons.
    func squaredDistance(to other: CGPoint) -> CGFloat {
        let dx = x - other.x, dy = y - other.y
        return dx * dx + dy * dy
    }
}
