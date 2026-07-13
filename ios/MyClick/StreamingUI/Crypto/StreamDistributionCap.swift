import Foundation

/// PROTOCOL §11.2.1 Stream **distribution** cap — the single source of truth for the limits that apply ONLY
/// when a clip is published to a Click (E2EE, over the wire, to other people).
///
/// These are a DISTRIBUTION rule, never a capture or own-copy rule: recording is never cut, and the
/// Develop-to-Photos copy is always the full clip. The cap bites in exactly three places, and all three read
/// THIS type so a future bolt-on that lifts the cap is a single change (or a per-account override of `current`):
///   1. the recording HUD countdown + resolution badge (`RecordingCountdown`),
///   2. the publish gate + first-N-seconds trim (`StreamPublishGate` / `StreamVideoTrimmer`),
///   3. the publish validator (`StreamVideoWire.measureAndValidate`).
struct StreamDistributionCap: Equatable {
    /// Longest a published clip may be, in seconds. Past this the recording countdown crosses 0:00 into
    /// negative-red and the publish path offers the first-N-seconds gate.
    let maxDurationSeconds: Double
    /// Long-edge ceiling in pixels (the wider dimension). 1920 with `maxShortEdge` 1080 = "1080p".
    let maxLongEdge: Int
    /// Short-edge ceiling in pixels (the narrower dimension).
    let maxShortEdge: Int
    /// Encoded-byte ceiling for the whole published movie file.
    let maxEncodedBytes: Int

    /// The pinned free-tier §11.2.1 cap (founder-approved 2026-07-11). Changing these VALUES is a PROTOCOL.md
    /// §11.2.1 change, not a code tweak — the bolt-on that raises them ships that spec change alongside it.
    static let free = StreamDistributionCap(
        maxDurationSeconds: 10,
        maxLongEdge: 1920,
        maxShortEdge: 1080,
        maxEncodedBytes: EncryptedPocketStore.maxStreamVideoEncodedBytes)

    /// The cap in force for this account right now — the single hook a future per-account bolt-on overrides.
    /// Today it is always the free-tier cap.
    static var current: StreamDistributionCap { .free }

    /// The resolution badge shown beside the recording countdown, e.g. "1080p".
    var resolutionBadge: String { "\(maxShortEdge)p" }

    /// Fit a source recording resolution inside the cap, preserving aspect ratio, so capture is pinned to the
    /// free tier's honest "1080p". Dimensions already within the cap are returned unchanged (rounded down to
    /// even, which H.264 requires); larger ones are scaled down to fit both edges. Never returns below 2x2.
    func fittedRecordingDimensions(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (2, 2) }
        let longEdge = max(width, height)
        let shortEdge = min(width, height)
        if longEdge <= maxLongEdge, shortEdge <= maxShortEdge {
            return (Self.evenFloor(width), Self.evenFloor(height))
        }
        let scale = min(Double(maxLongEdge) / Double(longEdge), Double(maxShortEdge) / Double(shortEdge))
        return (Self.evenFloor(Int((Double(width) * scale).rounded(.down))),
                Self.evenFloor(Int((Double(height) * scale).rounded(.down))))
    }

    /// Round DOWN to the nearest even integer (H.264 requires even dimensions), never below 2.
    private static func evenFloor(_ n: Int) -> Int { max(2, n - (n % 2)) }
}
