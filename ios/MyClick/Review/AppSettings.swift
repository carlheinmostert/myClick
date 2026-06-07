// MyClick/Review/AppSettings.swift
import SwiftUI
#if MYCLICK_DEVELOPER
import RecognitionKit
#endif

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
    #if MYCLICK_DEVELOPER
    private static let matchThresholdOverrideKey = "matchThresholdOverride"
    #endif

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

    #if MYCLICK_DEVELOPER
    /// Developer-only: a live override for the recognition match cut-off, surfaced as a slider in
    /// Settings > Developer. Lets Carl tune the threshold on-device without a rebuild. UserDefaults-backed
    /// so it survives relaunch; defaults to `Matcher.defaultThreshold` (the calibrated 0.40 constant).
    /// PRODUCTION NEVER READS THIS — the whole property is compiled out of release via MYCLICK_DEVELOPER,
    /// so the public build always uses the 0.40 constant. Sourced into the pipeline via
    /// `effectiveMatchThreshold` at camera-open / next-capture construction (not per-frame live).
    @Published var matchThresholdOverride: Double {
        didSet { defaults.set(matchThresholdOverride, forKey: Self.matchThresholdOverrideKey) }
    }

    /// The match threshold the recognition pipeline should actually use. In developer builds this is the
    /// live slider override; in release builds this symbol does not exist and call sites fall back to the
    /// `Matcher.defaultThreshold` constant directly. Centralising the choice here keeps the production
    /// guarantee legible: there is exactly one dev-only place the value can diverge from the constant.
    var effectiveMatchThreshold: Double { matchThresholdOverride }
    #endif

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.showCaptureDebug = defaults.bool(forKey: Self.captureDebugKey)   // absent key -> false
        self.showShutterLatency = defaults.bool(forKey: Self.shutterLatencyKey) // absent key -> false
        #if MYCLICK_DEVELOPER
        // Absent key -> use the calibrated default (UserDefaults.double returns 0.0 for a missing key,
        // which would be a nonsense threshold), so seed explicitly from the constant on first run.
        if defaults.object(forKey: Self.matchThresholdOverrideKey) == nil {
            self.matchThresholdOverride = Matcher.defaultThreshold
        } else {
            self.matchThresholdOverride = defaults.double(forKey: Self.matchThresholdOverrideKey)
        }
        #endif
    }

    #if MYCLICK_DEVELOPER
    /// Construction-time reader for call sites that build the recognition pipeline before an `AppSettings`
    /// instance is in hand (the app root creates the `ViewfinderModel` `@StateObject` alongside settings).
    /// Reads the persisted override straight from `UserDefaults.standard`, falling back to the calibrated
    /// default when unset. Dev-only — release builds never compile this and use the constant unchanged.
    static func storedEffectiveMatchThreshold(defaults: UserDefaults = .standard) -> Double {
        if defaults.object(forKey: matchThresholdOverrideKey) == nil { return Matcher.defaultThreshold }
        return defaults.double(forKey: matchThresholdOverrideKey)
    }
    #endif
}
