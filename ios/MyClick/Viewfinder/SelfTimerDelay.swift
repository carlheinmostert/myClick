// MyClick/Viewfinder/SelfTimerDelay.swift
//
// Viewfinder self-timer delay values (design 2026-07-23). Cold start is always `.off`;
// delay is not persisted across launches. Hand angles match mockup approach D.

import Foundation

/// Armed self-timer delay on the viewfinder floating toolbar (0 / 3 / 5 / 10 s).
enum SelfTimerDelay: Int, CaseIterable, Equatable, Codable, Sendable {
    case off = 0
    case three = 3
    case five = 5
    case ten = 10

    /// Whole seconds to wait before the shutter action runs.
    var seconds: Int { rawValue }

    /// True when a positive delay is selected (L1 shows filled well + badge).
    var isArmed: Bool { self != .off }

    /// Clockwise degrees from 12 o'clock for the approach-D hand (mockup locked angles).
    var handAngleDegrees: Double {
        switch self {
        case .off: return 0
        case .three: return 45
        case .five: return 120
        case .ten: return 240
        }
    }

    /// Yellow corner badge digit when armed; nil when off (no badge).
    var badgeText: String? {
        switch self {
        case .off: return nil
        case .three: return "3"
        case .five: return "5"
        case .ten: return "10"
        }
    }

    /// L2 tile caption.
    var shortLabel: String {
        switch self {
        case .off: return "Off"
        case .three: return "3s"
        case .five: return "5s"
        case .ten: return "10s"
        }
    }

    /// L2 status line (spec: Off → `reset`, armed → `delay`).
    var statusExample: String {
        switch self {
        case .off: return "reset"
        case .three, .five, .ten: return "delay"
        }
    }
}

/// Pure shutter-gate decisions for the self-timer (testable without AVFoundation).
enum SelfTimerShutterGate {
    /// Video stop while recording ignores the timer and stops immediately.
    static func ignoresTimer(isRecordingVideo: Bool, action: CaptureShutterAction) -> Bool {
        isRecordingVideo && action == .toggleVideoRecording
    }

    /// Armed delay starts a countdown unless one is already running (mid-countdown shutter is inert).
    static func shouldStartCountdown(delay: SelfTimerDelay, isCountingDown: Bool) -> Bool {
        delay.isArmed && !isCountingDown
    }
}
