import Foundation

/// Pure publish-time gate decision (spec: "Publish gate"). The §11.2.1 caps bite ONLY on the Stream publish
/// path; this decides whether a clip about to be published to a Click needs the honest first-N-seconds gate or
/// can publish as-is. It reads the same `StreamDistributionCap` as the recording countdown and the validator.
enum StreamPublishGate {

    enum Decision: Equatable {
        /// Within the distribution cap — publish the whole clip normally.
        case publishAsIs
        /// Over the duration cap — present the honest gate (publish the first N seconds, or upgrade, or back out).
        case gateOverDuration
    }

    /// Decide from a measured clip duration. A duration strictly greater than the cap gates; exactly at the cap
    /// publishes (the first-N-seconds window is inclusive of the boundary, matching the validator's `<= cap`).
    ///
    /// Fail-OPEN only for a non-finite / failed measurement: an unknown duration publishes as-is, leaving the
    /// seal-time validator (`StreamVideoWire.measureAndValidate`) as the honest rare fallback — never a silent
    /// block on a duration we could not read.
    static func decision(videoDurationSeconds seconds: Double,
                         cap: StreamDistributionCap = .current) -> Decision {
        guard seconds.isFinite, seconds > 0 else { return .publishAsIs }
        return seconds > cap.maxDurationSeconds ? .gateOverDuration : .publishAsIs
    }
}
