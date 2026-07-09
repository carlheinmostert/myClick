import Foundation

/// Progress reported by `VideoRenderWorker` while a `.rendering` pocket item is being analysed /
/// obscured. Overlay UI only — never written into the saved movie. Pass 1 and Pass 2 each run
/// 0…1 within their own phase; `overallFraction` weights them equally so the strip placeholder
/// can show a continuous bar.
struct VideoRenderProgress: Equatable, Sendable {
    enum Phase: String, Sendable {
        case analysing
        case rendering
    }

    let phase: Phase
    /// Frames completed in the current phase (0-based count of frames already processed).
    let completedFrames: Int
    /// Total frames in the clip when known (nil until the first pass has counted / estimated).
    let totalFrames: Int?

    var phaseLabel: String {
        switch phase {
        case .analysing: return "Analysing"
        case .rendering: return "Rendering"
        }
    }

    /// 0…1 within the current phase, or nil when total is unknown.
    var fractionCompleted: Double? {
        guard let totalFrames, totalFrames > 0 else { return nil }
        return min(1, Double(completedFrames) / Double(totalFrames))
    }

    /// Integer percent within the current phase, or nil when total is unknown.
    var percent: Int? {
        guard let fractionCompleted else { return nil }
        return Int((fractionCompleted * 100).rounded(.down))
    }

    /// Overall 0…1 across both passes (Pass 1 = first half, Pass 2 = second half).
    var overallFraction: Double? {
        guard let fractionCompleted else { return nil }
        switch phase {
        case .analysing: return fractionCompleted * 0.5
        case .rendering: return 0.5 + fractionCompleted * 0.5
        }
    }
}
