import CoreGraphics

/// X38 — decide whether a GeometryReader glass measurement can be trusted before it is written into
/// `deviceScreenSize`. When a heavy ring overlay (Light Table / Stream) co-mounts over the live camera,
/// the camera's ViewfinderView is briefly measured as a COLLAPSED ~265pt column (or, historically, an
/// INFLATED ~655pt phantom). Writing that into `deviceScreenSize` re-frames the overlay and re-collapses
/// the viewfinder forever — a MainActor event-loop hang on bean->Light Table. This policy rejects any
/// measurement that is not near a REAL screen dimension, so the feedback loop cannot start.
enum DeviceGlassPolicy {
    /// Fraction a candidate width may deviate from a real screen dimension and still be adopted.
    static let tolerance: CGFloat = 0.12

    /// Returns the size to adopt, or nil to REJECT (keep the last good size). Orientation-safe: a
    /// candidate is accepted when its width is within `tolerance` of the portrait-min OR landscape-max
    /// screen dimension, OR of the last-known-good width. So portrait (~402) and landscape (~874) both
    /// adopt, while the ~265 collapse and ~655 inflation are rejected.
    static func adopt(candidate: CGSize, known: CGSize, screen: CGSize) -> CGSize? {
        guard candidate.width > 1, candidate.height > 1 else { return nil }
        let screenMin = min(screen.width, screen.height)
        let screenMax = max(screen.width, screen.height)
        func near(_ ref: CGFloat) -> Bool { ref > 1 && abs(candidate.width - ref) <= ref * tolerance }
        guard near(screenMin) || near(screenMax) || near(known.width) else { return nil }
        return candidate
    }
}
