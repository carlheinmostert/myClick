import Foundation

/// Pure formatting for the VIDEO recording HUD countdown (spec: "Recording HUD"). The countdown reads the
/// distribution cap: it counts the cap's seconds down to `0:00`, then keeps going into NEGATIVE RED
/// (`-0:03`, `-0:12`, …). The clip is NEVER auto-stopped — a parent can film as long as they like; the red
/// only signals "past here it won't distribute in full".
enum RecordingCountdown {

    /// Whole seconds remaining until the distribution cap, from wall-clock `elapsed` since record start.
    /// Positive down to 0 at the cap, then negative once past it. `elapsed` is floored so the display ticks on
    /// whole seconds: at t=0 → 10, at t=10 → 0, at t=13 → -3 (for a 10s cap).
    static func remainingWholeSeconds(elapsed: TimeInterval, cap: StreamDistributionCap = .current) -> Int {
        Int(cap.maxDurationSeconds.rounded()) - Int(floor(max(0, elapsed)))
    }

    /// True once the clip has passed the distribution cap (the countdown has gone negative) — drives the RED.
    /// `0:00` (exactly at the cap) is NOT over-cap; the first 10 seconds still trim and distribute cleanly.
    static func isOverCap(remainingWholeSeconds seconds: Int) -> Bool { seconds < 0 }

    /// Format signed whole seconds as an `M:SS` countdown: 10 → "0:10", 0 → "0:00", -3 → "-0:03", -75 → "-1:15".
    static func label(remainingWholeSeconds seconds: Int) -> String {
        let sign = seconds < 0 ? "-" : ""
        let magnitude = abs(seconds)
        return "\(sign)\(magnitude / 60):" + String(format: "%02d", magnitude % 60)
    }
}
