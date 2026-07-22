import SwiftUI

/// Variant G zoom factor presentation — tone, colors, and number formatting for
/// the capsule and the shutter readout. Pure; no Settings / AVFoundation.
enum ZoomFactorTone: Equatable {
    /// Within epsilon of a device optical stop — gold.
    case opticalStop
    /// Between optical stops, not digital — default (white on dark / dark on white disc).
    case between
    /// Past optical max — red. Wins over optical-stop when both could apply.
    case digital
}

enum ZoomFactorChrome {
    static let opticalStopColor = Color(red: 0xFB / 255, green: 0xBF / 255, blue: 0x24 / 255) // #fbbf24
    static let digitalColor = Color(red: 0xFF / 255, green: 0x45 / 255, blue: 0x3A / 255) // #ff453a
    /// Between-stops on dark glass (capsule).
    static let capsuleBetweenColor = Color.white
    /// Between-stops on the white shutter disc.
    static let shutterBetweenColor = Color(red: 0x11 / 255, green: 0x11 / 255, blue: 0x11 / 255) // #111

    /// Priority: digital > on-lens > between.
    static func tone(isDigital: Bool, isOnOpticalStop: Bool) -> ZoomFactorTone {
        if isDigital { return .digital }
        if isOnOpticalStop { return .opticalStop }
        return .between
    }

    static func capsuleForeground(_ tone: ZoomFactorTone) -> Color {
        switch tone {
        case .opticalStop: return opticalStopColor
        case .digital: return digitalColor
        case .between: return capsuleBetweenColor
        }
    }

    static func shutterForeground(_ tone: ZoomFactorTone) -> Color {
        switch tone {
        case .opticalStop: return opticalStopColor
        case .digital: return digitalColor
        case .between: return shutterBetweenColor
        }
    }

    /// Capsule: one decimal, e.g. `1.0×`, `2.4×`.
    static func formatCapsule(_ factor: CGFloat) -> String {
        let rounded = (factor * 10).rounded() / 10
        return String(format: "%.1f×", rounded)
    }

    /// Pull-expand optical preset chip — compact, no × (mock: `0.5` / `1` / `2`).
    static func formatPresetChip(_ factor: CGFloat) -> String {
        let rounded = (factor * 10).rounded() / 10
        if rounded == floor(rounded) {
            return String(format: "%.0f", rounded)
        }
        return String(format: "%.1f", rounded)
    }

    /// Shutter disc: compact, e.g. `1×`, `2.4×`, `10×`.
    static func formatShutter(_ factor: CGFloat) -> String {
        let rounded = (factor * 10).rounded() / 10
        if rounded == floor(rounded) {
            return String(format: "%.0f×", rounded)
        }
        return String(format: "%.1f×", rounded)
    }
}
