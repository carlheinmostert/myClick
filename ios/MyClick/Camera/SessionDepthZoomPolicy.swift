import CoreGraphics
import Foundation

/// Decides whether Mode A depth delivery may stay armed on `AVCapturePhotoOutput` between shots.
///
/// Dual-wide phones (iPhone 12 / 12 mini) often collapse `minAvailableVideoZoomFactor`…
/// `maxAvailableVideoZoomFactor` to a point lock while depth delivery stays enabled on the photo
/// output. Variant G then looks interactive but every pinch / drag / chip is clamped — a no-op.
/// Newer multi-cam formats either allow continuous zoom with depth, or support zooming outside
/// depth ranges (depth suspends, zoom keeps working).
///
/// Pure policy — no AVFoundation — so unit tests can pin the iPhone-12 failure mode without hardware.
enum SessionDepthZoomPolicy {
    /// Smallest usable live-zoom span (hardware factor units). Below this, Variant G cannot move.
    static let minimumUsableZoomSpan: CGFloat = 0.05

    /// Whether to leave photo-output depth armed between shots (live preview / Variant G).
    ///
    /// - Parameters:
    ///   - zoomSpanWithDepthArmed: `maxAvailable − minAvailable` while depth delivery is enabled.
    ///   - outsideDepthRangesSupported: `activeFormat.zoomFactorsOutsideOfVideoZoomRangesForDepthDeliverySupported`
    ///     when known (`nil` on OS / formats that lack the API).
    ///   - hasContinuousDepthZoomRange: true when any
    ///     `supportedVideoZoomRangesForDepthDataDelivery` entry has `upper > lower`.
    static func keepSessionDepthArmed(
        zoomSpanWithDepthArmed: CGFloat,
        outsideDepthRangesSupported: Bool?,
        hasContinuousDepthZoomRange: Bool?
    ) -> Bool {
        if zoomSpanWithDepthArmed < minimumUsableZoomSpan {
            return false
        }
        if outsideDepthRangesSupported == true {
            return true
        }
        if hasContinuousDepthZoomRange == true {
            return true
        }
        // Known usable span but no positive continuous-range signal — still arm (Pro / older APIs).
        if outsideDepthRangesSupported == nil && hasContinuousDepthZoomRange == nil {
            return true
        }
        // Point-locked depth ranges (e.g. only `2...2`) with a non-zero overall span can still
        // refuse continuous drag — prefer zoom; arm depth only per-shot when in-range.
        if hasContinuousDepthZoomRange == false, outsideDepthRangesSupported == false {
            return false
        }
        return zoomSpanWithDepthArmed >= minimumUsableZoomSpan
    }

    /// Whether a per-shot depth request is safe at the current hardware zoom factor.
    static func canRequestDepthForCapture(
        currentHardwareZoom: CGFloat,
        depthZoomRanges: [(lower: CGFloat, upper: CGFloat)],
        outsideDepthRangesSupported: Bool?
    ) -> Bool {
        if outsideDepthRangesSupported == true { return true }
        if depthZoomRanges.isEmpty {
            // No range metadata — allow the opportunistic attempt (AVFoundation may still omit depth).
            return true
        }
        return depthZoomRanges.contains { currentHardwareZoom >= $0.lower && currentHardwareZoom <= $0.upper }
    }
}
