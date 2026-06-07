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
    private static let cameraDiagnosticKey = "showCameraDiagnostic"
    private static let captureThresholdKey = "captureThreshold"
    #if MYCLICK_DEVELOPER
    private static let matchThresholdOverrideKey = "matchThresholdOverride"
    private static let minFaceRatioOverrideKey = "minFaceRatioOverride"
    private static let yuNetSecondaryEnabledKey = "yuNetSecondaryEnabled"
    #endif

    /// The default composite capture threshold (0...1) on the enrolment harvest score. Mirrors the
    /// `EnrolmentModel` default; an absent UserDefaults key seeds from this so a first run never reads the
    /// nonsense 0.0 that `UserDefaults.double` returns for a missing key.
    static let captureThresholdDefault: Double = 0.5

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

    /// Developer-only: show the live `cam` diagnostic line in the viewfinder (cached vs actual camera
    /// position, applied orientation, last camera-switch result). Its own toggle so the camera diagnostic
    /// can be turned on by name when a camera-flip issue recurs (issue #102), independent of the
    /// capture-quality readout. The UI that reads this is itself compiled out of release builds
    /// (`#if MYCLICK_DEVELOPER`), so this only gates the line inside an internal build. Default OFF.
    @Published var showCameraDiagnostic: Bool {
        didSet { defaults.set(showCameraDiagnostic, forKey: Self.cameraDiagnosticKey) }
    }

    /// The live composite capture threshold (0...1) the enrolment harvest loop uses to decide whether a
    /// frame is good enough to fill a slot. Surfaced as a slider in Settings > Developer (dev builds only),
    /// but the value itself is NOT compiled out: `EnrolmentModel` (a production file) reads it every run,
    /// defaulting to `captureThresholdDefault` (0.5) when the key is unset. UserDefaults-backed so it
    /// survives relaunch, and `@Published` so the enrolment view can mirror live drags onto the model
    /// without a re-arm. In a release build the slider is gone, so this simply stays at 0.5 unless a prior
    /// developer build wrote a different value — acceptable, because the public default is the constant.
    @Published var captureThreshold: Double {
        didSet { defaults.set(captureThreshold, forKey: Self.captureThresholdKey) }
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

    /// Developer-only: a live override for the still path's tiled-detector `minFaceRatioInTile` floor
    /// (issue #130 / closing #51), surfaced as a slider in Settings > Developer. Lets Carl tune the
    /// small-face recall floor on-device without a rebuild. UserDefaults-backed so it survives relaunch;
    /// defaults to `TiledFaceDetector.defaultMinFaceRatioInTile` (0.06). PRODUCTION NEVER READS THIS — the
    /// whole property is compiled out of release via MYCLICK_DEVELOPER, so the public build always uses
    /// the constant. Sourced into the capture pipeline via the camera's `start()` re-source, so it applies
    /// on the next camera open (same as the match-threshold slider).
    @Published var minFaceRatioOverride: Double {
        didSet { defaults.set(minFaceRatioOverride, forKey: Self.minFaceRatioOverrideKey) }
    }

    /// Developer-only: enable the YuNet secondary detector on the still path (profile / yaw-turned faces
    /// Vision misses — issue #130), surfaced as a toggle in Settings > Developer. DEFAULT OFF: YuNet is
    /// now functionally correct but shows no measured recall lift on the current bench and can over-blur
    /// non-face subjects (e.g. a pet), so it stays opt-in until validated on profile-heavy footage. A
    /// plain `UserDefaults.bool` (absent key -> false) gives the OFF default for free. PRODUCTION NEVER
    /// READS THIS — compiled out of release via MYCLICK_DEVELOPER, where the build uses
    /// `RecognitionConfig.default.secondaryDetectorEnabled` (also false). Re-sourced by the camera on its
    /// next open (see `ViewfinderModel.start`), like the two recall sliders.
    @Published var yuNetSecondaryEnabled: Bool {
        didSet { defaults.set(yuNetSecondaryEnabled, forKey: Self.yuNetSecondaryEnabledKey) }
    }
    #endif

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.showCaptureDebug = defaults.bool(forKey: Self.captureDebugKey)   // absent key -> false
        self.showShutterLatency = defaults.bool(forKey: Self.shutterLatencyKey) // absent key -> false
        self.showCameraDiagnostic = defaults.bool(forKey: Self.cameraDiagnosticKey) // absent key -> false
        // Absent key -> use the 0.5 default (UserDefaults.double returns 0.0 for a missing key, which would
        // mean "capture every frame"), so seed explicitly from the constant on first run.
        if defaults.object(forKey: Self.captureThresholdKey) == nil {
            self.captureThreshold = Self.captureThresholdDefault
        } else {
            self.captureThreshold = defaults.double(forKey: Self.captureThresholdKey)
        }
        #if MYCLICK_DEVELOPER
        // Absent key -> use the calibrated default (UserDefaults.double returns 0.0 for a missing key,
        // which would be a nonsense threshold), so seed explicitly from the constant on first run.
        if defaults.object(forKey: Self.matchThresholdOverrideKey) == nil {
            self.matchThresholdOverride = Matcher.defaultThreshold
        } else {
            self.matchThresholdOverride = defaults.double(forKey: Self.matchThresholdOverrideKey)
        }
        // Absent key -> the calibrated 0.06 default (UserDefaults.double returns 0.0 for a missing key,
        // which would mean "accept every in-tile detection"), so seed explicitly from the constant.
        if defaults.object(forKey: Self.minFaceRatioOverrideKey) == nil {
            self.minFaceRatioOverride = TiledFaceDetector.defaultMinFaceRatioInTile
        } else {
            self.minFaceRatioOverride = defaults.double(forKey: Self.minFaceRatioOverrideKey)
        }
        // Absent key -> false (OFF), the intended default for this opt-in experimental detector.
        self.yuNetSecondaryEnabled = defaults.bool(forKey: Self.yuNetSecondaryEnabledKey)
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

    /// Construction-time reader for the tiled-detector floor override, symmetric to
    /// `storedEffectiveMatchThreshold`. Reads the persisted override from `UserDefaults.standard`,
    /// falling back to `TiledFaceDetector.defaultMinFaceRatioInTile` when unset. Dev-only — release
    /// builds never compile this and use the constant unchanged.
    static func storedEffectiveMinFaceRatio(defaults: UserDefaults = .standard) -> Double {
        if defaults.object(forKey: minFaceRatioOverrideKey) == nil { return TiledFaceDetector.defaultMinFaceRatioInTile }
        return defaults.double(forKey: minFaceRatioOverrideKey)
    }

    /// Construction-time reader for the YuNet secondary-detector switch, symmetric to the two readers
    /// above. Absent key -> false (OFF). Dev-only — release builds never compile this and fall back to
    /// `RecognitionConfig.default.secondaryDetectorEnabled` (also false).
    static func storedYuNetSecondaryEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: yuNetSecondaryEnabledKey)
    }
    #endif
}
