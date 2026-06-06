// MyClick/Review/AppSettings.swift
import SwiftUI

/// How the next card arrives in review. Review standardises on `expose` (issue #71): `deck` is kept in
/// the enum so the `CardStackBackground` switch stays exhaustive, but it is no longer user-selectable.
enum CardAdvanceStyle: String, CaseIterable, Identifiable {
    case deck, expose
    var id: String { rawValue }
    var label: String { self == .deck ? "Deck" : "Exposé" }
}

/// App-level settings. UserDefaults-backed and injectable for tests.
final class AppSettings: ObservableObject {
    private let defaults: UserDefaults
    private static let captureDebugKey = "showCaptureDebug"
    private static let shutterLatencyKey = "showShutterLatency"

    /// The review next-card style. Standardised on Exposé (issue #71): the "Next-card style" setting was
    /// removed, so this is now a fixed value rather than a stored/user-selectable preference.
    let cardAdvanceStyle: CardAdvanceStyle = .expose

    /// Developer-only: show the per-capture quality breakdown and set summary during enrolment. The UI that
    /// reads this is itself compiled out of release builds (`#if MYCLICK_DEVELOPER`), so this only gates the
    /// readout inside an internal build. Default OFF.
    @Published var showCaptureDebug: Bool {
        didSet { defaults.set(showCaptureDebug, forKey: Self.captureDebugKey) }
    }

    /// Developer-only: append the shutter latency (e.g. "120ms") to the viewfinder build readout. A
    /// timing diagnostic, not an end-user feature, so it defaults OFF and the build readout shows the
    /// build number alone unless this is turned on (issue #71). A fuller developer panel is parked in #102.
    @Published var showShutterLatency: Bool {
        didSet { defaults.set(showShutterLatency, forKey: Self.shutterLatencyKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.showCaptureDebug = defaults.bool(forKey: Self.captureDebugKey)   // absent key -> false
        self.showShutterLatency = defaults.bool(forKey: Self.shutterLatencyKey) // absent key -> false
    }
}
