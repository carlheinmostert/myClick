import Foundation

/// Progress reported by `VideoRenderWorker` while a `.rendering` pocket item is being analysed /
/// obscured — or **waiting** on a D13 governance gate. Overlay UI only — never written into the
/// saved movie. Pass 1 and Pass 2 each run 0…1 within their own phase; `overallFraction` weights
/// them equally so the strip placeholder can show a continuous bar. `.waiting` has no fraction
/// (honest spinner + reason) so a deferred clip never looks like a hung mid-pass render.
struct VideoRenderProgress: Equatable, Sendable {
    enum Phase: String, Sendable {
        case analysing
        case rendering
        /// D13 gate blocked the worker (thermal / LPM / memory / capture-live). Item stays
        /// `.rendering` until the gate clears — never a silent forever spinner with no copy.
        case waiting
    }

    let phase: Phase
    /// Frames completed in the current phase (0-based count of frames already processed).
    /// Zero while `.waiting`.
    let completedFrames: Int
    /// Total frames in the clip when known (nil until the first pass has counted / estimated).
    /// Nil while `.waiting`.
    let totalFrames: Int?
    /// Short human reason when `phase == .waiting` (e.g. thermal state + defer threshold).
    /// Never invents a °C reading — iOS only exposes `ProcessInfo.ThermalState`.
    let waitingReason: String?

    init(phase: Phase, completedFrames: Int, totalFrames: Int?, waitingReason: String? = nil) {
        self.phase = phase
        self.completedFrames = completedFrames
        self.totalFrames = totalFrames
        self.waitingReason = waitingReason
    }

    /// Convenience for a D13 defer — strip shows "Waiting…" + reason, not a fake Analysing %.
    static func waiting(_ reason: VideoRenderGovernance.BlockReason) -> VideoRenderProgress {
        VideoRenderProgress(phase: .waiting, completedFrames: 0, totalFrames: nil,
                            waitingReason: reason.userFacingLabel)
    }

    var phaseLabel: String {
        switch phase {
        case .analysing: return "Analysing"
        case .rendering: return "Rendering"
        case .waiting:   return "Waiting"
        }
    }

    /// 0…1 within the current phase, or nil when total is unknown / waiting.
    var fractionCompleted: Double? {
        guard phase != .waiting, let totalFrames, totalFrames > 0 else { return nil }
        return min(1, Double(completedFrames) / Double(totalFrames))
    }

    /// Integer percent within the current phase, or nil when total is unknown / waiting.
    var percent: Int? {
        guard let fractionCompleted else { return nil }
        return Int((fractionCompleted * 100).rounded(.down))
    }

    /// Overall 0…1 across both passes (Pass 1 = first half, Pass 2 = second half). Nil while waiting.
    var overallFraction: Double? {
        guard let fractionCompleted else { return nil }
        switch phase {
        case .analysing: return fractionCompleted * 0.5
        case .rendering: return 0.5 + fractionCompleted * 0.5
        case .waiting:   return nil
        }
    }
}

extension VideoRenderGovernance.BlockReason {
    /// Short strip copy. Thermal lines name the real `ProcessInfo.ThermalState` case and the
    /// hard-defer threshold — never a fake °C (iOS does not expose numeric temperature to apps).
    var userFacingLabel: String {
        switch self {
        case .captureLive:       return "camera is busy"
        // Soft band only — gate no longer hard-defers at `.serious`. Label kept for mid-clip /
        // override paths that still emit this reason.
        case .thermalSerious:    return "thermal: serious · defer at critical"
        case .thermalCritical:   return "thermal: critical · defer at critical"
        case .lowPowerOnBattery: return "Low Power Mode"
        case .memoryPressure:    return "freeing memory"
        }
    }
}
