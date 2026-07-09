import Foundation

/// Front-and-centre dwell → auto-acknowledge attention (#668 course-correct).
///
/// Mirrors the streaming “seen” rule: bringing a photo to the film-strip centre
/// (and holding it there) counts as having looked at it — no tap on the badge
/// label required. A brief glance that pages away before the dwell completes
/// must NOT clear the badge.
///
/// Detection surface: `LightTableSession.currentIndex` on the negatives strip
/// (film-strip mode). The loupe pages the same index, so it shares this path.
enum AttentionDwellAck {
    /// Product: ≥1s front-and-centre clears; &lt;1s does not.
    static let defaultDwellNanoseconds: UInt64 = 1_000_000_000

    /// Overridable in tests so dwell round-trips don’t wait a full second.
    static var dwellNanoseconds: UInt64 = defaultDwellNanoseconds

    /// Whether a centred frame is eligible to start (or continue) a dwell timer.
    static func shouldSchedule(
        surfaceActive: Bool,
        centred: LightTableFrame?
    ) -> Bool {
        guard surfaceActive, let frame = centred else { return false }
        return frame.needsAttention
    }
}
