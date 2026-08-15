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

    /// Read a stored `Double`, falling back to `fallback` when the key is ABSENT.
    ///
    /// `UserDefaults.double(forKey:)` returns 0.0 for a missing key, which is indistinguishable from a real
    /// stored zero and is a live value for every dial in here — a 0.0 gain kills the pinch, a 0.0 handle width
    /// makes the scrubber invisible. The `object(forKey:) == nil` probe is the only honest absence test, so it
    /// lives in ONE place rather than being re-derived at each seed.
    private static func seeded(_ defaults: UserDefaults, _ key: String, _ fallback: Double) -> Double {
        defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key)
    }
    private static let captureDebugKey = "showCaptureDebug"
    private static let shutterLatencyKey = "showShutterLatency"
    private static let cameraDiagnosticKey = "showCameraDiagnostic"
    private static let captureThresholdKey = "captureThreshold"
    private static let acknowledgedResponsibilityVersionKey = "acknowledgedResponsibilityVersion"
    private static let lastSeenReleaseVersionKey = "lastSeenReleaseVersion"
    private static let pauseDetectionDuringBurstKey = "pauseDetectionDuringBurst"
    /// Renamed from the retired `showPeakMemory` (which gated only the HUD while the sampler ran regardless).
    /// A NEW key deliberately: the old one's stored value meant "show the readout", not "run the instrument",
    /// so carrying it over would have silently armed the watchdog for anyone who had once wanted the HUD.
    private static let memoryWatchdogKey = "memoryWatchdog"
    /// Master switch for the DEBUG/MYCLICK_DEVELOPER lens DECISION LEDGER (`LensDecisionLedger`). Ungated (not
    /// behind `#if MYCLICK_DEVELOPER`) so the ledger's construction-free reader can gate its file writes — its
    /// records carry typed display names, so it must stay OFF unless a developer explicitly arms it.
    private static let lensDecisionLedgerKey = "lt.lensDecisionLedger"
    private static let orientationDiagnosticsKey = "orientationDiagnostics"
    // TICKS (AF99b) — one key per periodic ticker, all defaulting ON (current behaviour). See the
    // "Ticks" MARK below for why these exist and what each one disarms.
    private static let tickViewTimeSamplerKey = "ticks.viewTimeSampler"
    private static let tickLightTableModalLinkKey = "ticks.lightTableModalLink"
    private static let tickStreamPerfProbeKey = "ticks.streamPerfProbe"
    private static let tickStreamAutoScrollKey = "ticks.streamAutoScroll"
    private static let tickObscureCostProbeKey = "ticks.obscureCostProbe"
    /// Master switch for the DEBUG-only shell render probe (`ShellRenderProbe`) — the instrument that reports
    /// WHY `RingNavShell`'s body re-evaluates during a drag. Ungated (not behind `#if DEBUG`) so the property
    /// compiles in every build exactly like `memoryWatchdogKey`; only the probe and its Settings row are DEBUG.
    private static let shellRenderProbeKey = "dev.shellRenderProbe"
    private static let pillRestsKey = "pillRests"
    private static let beanHandlePositionsKey = "beanHandlePositions"
    /// Collapsed vs expanded floating toolbar, keyed by `PillCollapseGroup.rawValue` (viewfinder / lightTable / stream).
    private static let pillCollapsedKey = "pillCollapsed"
    private static let spokenPosePromptsKey = "spokenPosePrompts"
    private static let showZoomPillKey = "showZoomPill"
    private static let micKey = "micEnabled"
    private static let obscureStyleKey = "obscureStyle"
    #if MYCLICK_DEVELOPER
    private static let matchThresholdOverrideKey = "matchThresholdOverride"
    private static let minFaceRatioOverrideKey = "minFaceRatioOverride"
    private static let lensDecisionOverlayKey = "lt.lensDecisionOverlay"
    #endif

    /// The default composite capture threshold (0...1) on the enrolment harvest score — literally
    /// `EnrolmentModel.defaultCaptureThreshold`, the single definition site of the number (DUPC-5), so the
    /// two can never drift. An absent UserDefaults key seeds from this so a first run never reads the
    /// nonsense 0.0 that `UserDefaults.double` returns for a missing key.
    static let captureThresholdDefault: Double = EnrolmentModel.defaultCaptureThreshold

    /// The intended-fix default for the live-detection burst suspend (wave-suspend-detect). DEFAULT TRUE:
    /// pausing the live preview overlay detection while a capture burst is being obscured is the lever, so a
    /// fresh install gets it ON. Turning it OFF restores the old every-burst-runs-detection behaviour (the
    /// A/B baseline). A constant so the default lives in one place and the "absent key" seed below matches it.
    static let pauseDetectionDuringBurstDefault: Bool = true

    /// The default for spoken pose prompts during guided enrolment. DEFAULT TRUE: the voice is most needed
    /// exactly where the screen is useless — front-camera self-enrolment, where the operator can't see the
    /// instruction while their head turns — so a fresh install gets it ON. The coordinator further defers
    /// to VoiceOver (never doubles the system screen reader) at runtime; this is only the user-facing
    /// preference. A constant so the default lives in one place and the "absent key" seed below matches it.
    static let spokenPosePromptsDefault: Bool = true

    /// Settings › Viewfinder › Show zoom pill. DEFAULT TRUE: the zoom factor capsule stays on the
    /// viewfinder so the current factor is always readable. Off hides it at rest; it may still appear
    /// while the user is actively dragging/pinching to zoom (variant G).
    static let showZoomPillDefault: Bool = true

    // MARK: - Developer-toggle defaults (AF84)
    //
    // The shipped default for each Settings > Developer toggle, named ONCE so `FeelToggle` can display it and
    // reset to it from a single source (the AF73/AF84 shape — the displayed default and the reset target can
    // never disagree because there is one constant). Each of these currently seeds the matching stored property
    // to `false` on a fresh install (an absent `UserDefaults` bool reads back false), so naming the constant
    // `false` restates nothing — it gives the runtime-hidden Developer menu an honest "Default: Off" to show.
    // The two TRUE-defaulting levers keep their existing `default*` constants above; FeelToggle reads those.
    static let showCaptureDebugDefault: Bool = false
    static let showCameraDiagnosticDefault: Bool = false
    static let showOrientationDiagnosticsDefault: Bool = false
    static let showShutterLatencyDefault: Bool = false
    static let showStreamBeansDiagnosticDefault: Bool = false
    static let lensDecisionOverlayDefault: Bool = false
    static let lensDecisionLedgerDefault: Bool = false
    static let memoryWatchdogDefault: Bool = false

    // The TICK disablers (AF99b) all default TRUE — ON is today's behaviour, so an untouched install is
    // bit-identical and the switch is a deliberate DEVIATION from shipped behaviour, exactly like
    // `pauseDetectionDuringBurst`. A TRUE default means the absent-key seed must be explicit everywhere:
    // `UserDefaults.bool(forKey:)` reads a missing key as FALSE, which would silently disarm every ticker on
    // a fresh install — the opposite of the intent — so each reader probes `object(forKey:) == nil` first.
    static let tickViewTimeSamplerDefault: Bool = true
    static let tickLightTableModalLinkDefault: Bool = true
    static let tickStreamPerfProbeDefault: Bool = true
    static let tickStreamAutoScrollDefault: Bool = true

    /// The viewfinder obscure-cost probe (`ObscureCostProbe`) — DEFAULT FALSE, a deliberate deviation
    /// from the ticks convention above (Carl's ruling, 2026-08-15). The other ticks default ON because
    /// ON is the shipped behaviour they disarm; this one is a permanent measuring instrument that,
    /// armed, appends a diag line for every ~5 s of open camera — on TestFlight phones that is a
    /// resident file-write cost nobody asked for. So it stays OFF until deliberately armed for a
    /// measurement. A FALSE default also means the absent-key seed matches `UserDefaults.bool`'s
    /// missing-key false, unlike its TRUE-defaulting siblings.
    static let tickObscureCostProbeDefault: Bool = false

    /// The shell render probe (AF99c) defaults OFF — it is an instrument armed for one measurement, not a
    /// resident. Off it subscribes to nothing and counts nothing; see `ShellRenderProbe`.
    static let shellRenderProbeDefault: Bool = false

    /// The OPACITY of the dark card surface (the `translucentCardList` rows). 0.65, i.e. 35% see-through
    /// (Carl's chosen default): the content panels read as solid-enough dark-grey boxes for legibility
    /// while the frosted backdrop still shows a touch through them. This is now the FIXED, designed value —
    /// the user-facing "Card transparency" control was removed, so `cardOpacity` is pinned here. It
    /// multiplies the solid panel's opacity in `Theme.swift` (the `CardSurfacePalette.panel` fill + the
    /// white rim/sheen); the backdrop transparency is separate and stays.
    static let cardOpacityDefault: Double = 0.65

    /// The valid range for the card-surface opacity. FULL 0.0...1.0 — at 0.0 the glass plate (material +
    /// sheen + rim + shadow) is FULLY transparent, so only the row content floats over the frosted
    /// backdrop; at 1.0 it is the solid appearance. The user-facing transparency control was removed, so
    /// this no longer backs a slider; it is retained only as the clamp `Theme.swift` applies to the
    /// `cardSurfaceOpacity` environment value, so a rig/preview injecting an out-of-range opacity can
    /// never escape `0...1`.
    static let cardOpacityRange: ClosedRange<Double> = 0.0...1.0

    /// The review next-card style. Standardised on Exposé (issue #71): the "Next-card style" setting was
    /// removed, so this is now a fixed value rather than a stored/user-selectable preference.
    let cardAdvanceStyle: CardAdvanceStyle = .expose

    /// Developer-only: show the per-capture quality breakdown and set summary during enrolment. The UI that
    /// reads this is gated on `#if MYCLICK_DEVELOPER`, which ships in Release (ADR-0047), so this is present in
    /// the public build but HIDDEN AT RUNTIME behind the triple-tap-on-Build reveal — not compiled out. Default OFF.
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
    /// capture-quality readout. The UI that reads this is gated on `#if MYCLICK_DEVELOPER`, which ships in
    /// Release (ADR-0047), so the line is present in the public build but HIDDEN AT RUNTIME behind the
    /// triple-tap-on-Build reveal — not compiled out. Default OFF.
    @Published var showCameraDiagnostic: Bool {
        didSet { defaults.set(showCameraDiagnostic, forKey: Self.cameraDiagnosticKey) }
    }

    /// The live composite capture threshold (0...1) the enrolment harvest loop uses to decide whether a
    /// frame is good enough to fill a slot. Surfaced as a slider in Settings > Developer (dev builds only),
    /// but the value itself is NOT compiled out: `EnrolmentModel` (a production file) reads it every run,
    /// defaulting to `captureThresholdDefault` (0.5) when the key is unset. UserDefaults-backed so it
    /// survives relaunch, and `@Published` so the enrolment view can mirror live drags onto the model
    /// without a re-arm. The Developer slider ships in Release (ADR-0047) but is hidden at runtime behind the
    /// triple-tap reveal, so on a public build this simply stays at 0.5 unless a developer surfaced the panel
    /// and moved it — acceptable, because the public default is the constant.
    @Published var captureThreshold: Double {
        didSet { defaults.set(captureThreshold, forKey: Self.captureThresholdKey) }
    }

    /// The `ResponsibilityNote.version` the user last acknowledged on the enrolled-people list. `0` (the
    /// UserDefaults default for a missing key) means never acknowledged, so the first enrol attempt forces
    /// the acknowledgment sheet. When the note wording materially changes and `ResponsibilityNote.version`
    /// is bumped past this stored value, the gate re-fires. Not dev-gated — this is a production consent
    /// gate that ships in every build. UserDefaults-backed so it survives relaunch.
    @Published var acknowledgedResponsibilityVersion: Int {
        didSet { defaults.set(acknowledgedResponsibilityVersion, forKey: Self.acknowledgedResponsibilityVersionKey) }
    }

    /// The marketing version whose "What's New" the user last saw (opened the timeline, or dismissed the
    /// launch announcement). `nil` (a fresh install) means never seen, so the Settings row shows an unread
    /// dot and the first launch announces the latest release. Stamped to `latest.version` when the user
    /// opens the timeline or acknowledges the modal/toast. Not dev-gated — this ships in every build (it
    /// drives a user-facing surface). UserDefaults-backed so it survives relaunch.
    @Published var lastSeenReleaseVersion: String? {
        didSet { defaults.set(lastSeenReleaseVersion, forKey: Self.lastSeenReleaseVersionKey) }
    }

    /// The live-detection burst suspend lever (wave-suspend-detect, the rapid-fire MEMORY fix). When TRUE
    /// (the default), the live PREVIEW overlay detect -> embed -> match pass is SKIPPED while a capture
    /// burst is in flight (`processingCount > 0`), so its Vision + MobileFaceNet working set is freed for
    /// the obscure pass that is tipping the process over the Jetsam ceiling. The preview IMAGE keeps
    /// drawing (framing is unaffected); only the recognition OVERLAY pauses, and the overlay boxes are
    /// cleared so no stale box floats over a moving scene. When FALSE, behaviour is exactly as before (the
    /// A/B baseline). NOT dev-gated as a property — the camera reads it in every build (mirrored to the
    /// camera queue via `ViewfinderModel`), exactly like `captureThreshold`; only its Settings UI is
    /// MYCLICK_DEVELOPER-gated so it can be A/B tested on an internal build. It NEVER affects capture-time
    /// obscuring: every captured photo still gets the full detection + obscure pass (fail-closed). Seeds
    /// from `pauseDetectionDuringBurstDefault` (TRUE) on a fresh install. UserDefaults-backed (survives
    /// relaunch) and `@Published` so a live flip applies without a re-arm.
    @Published var pauseDetectionDuringBurst: Bool {
        didSet { defaults.set(pauseDetectionDuringBurst, forKey: Self.pauseDetectionDuringBurstKey) }
    }

    /// Developer-only: the MASTER SWITCH for the DEBUG memory watchdog — the whole instrument, not its face.
    /// When ON, `MemoryWatchdog` samples the process `phys_footprint` (the metric the system scores for a
    /// memory kill) on a ~0.5s background timer, tracks the session peak, persists it so the value survives a
    /// kill, AND rides a live "current / peak" readout on the bottom-left of the viewfinder and the Light
    /// Table. When OFF the watchdog's timer is not scheduled at all: no sampling, no VM walks, no file writes,
    /// no HUD. Gated on this toggle AND `#if DEBUG` (the watchdog is DEBUG-only).
    ///
    /// ONE SWITCH, DELIBERATELY. The retired `showPeakMemory` gated only the HUD, so the sampler ran for
    /// everyone forever to serve a readout that was off by default — an off switch for the picture with none
    /// for the work. Splitting the two back apart would let them disagree ("off" meaning two things); the
    /// instrument and its readout arm together.
    ///
    /// Default OFF: this is a diagnostic Carl arms when hunting a leak, not a permanent resident. Flipping it
    /// live starts/stops the sampler without a relaunch (`MemoryWatchdog` observes the defaults change), and
    /// the peak persisted by the last armed session is preserved across the flip — see `MemoryWatchdog.start`.
    @Published var memoryWatchdog: Bool {
        didSet { setDiagnosticSwitch(memoryWatchdog, forKey: Self.memoryWatchdogKey) }
    }

    // MARK: - The diagnostic-switch announcement channel (AF99c)
    //
    // WHY THIS EXISTS, AND WHAT IT REPLACES. The instruments below are LIVE — a flip must land mid-session, with
    // no relaunch, because they are judged by feel against a drag that is already under way. The first cut bought
    // that liveness with `UserDefaults.didChangeNotification`, and that was a measurement error, not a style
    // choice: that notification fires on EVERY defaults write anywhere in the app, delivered on the MAIN QUEUE.
    // A dragged bean handle persists its height, the pill persists its rest position, the Light Table persists
    // its toggles — so the rig was adding main-thread handler dispatches to the very path it existed to measure.
    // That is why "all four disablers off" read WORSE than the baseline on build 1921: the instrument was one of
    // the costs. An instrument that perturbs its own measurement cannot falsify anything.
    //
    // THE REPLACEMENT IS A CHANNEL NOBODY ELSE POSTS ON. One private notification name, posted ONLY by
    // `setDiagnosticSwitch` below — i.e. only when a human actually flips one of these switches in Settings.
    // `NotificationCenter` does work only on `post`; an observer registered against a name that is never posted
    // costs nothing at all — no timer, no poll, no per-write dispatch. So while a finger is down and no switch
    // is being flipped, the entire rig is free, which is the property it needed in the first place.
    //
    // Liveness is UNCHANGED: every observer that used to watch the firehose now watches this, and a flip still
    // arrives on the same turn it always did.

    /// The ONLY channel the live developer switches announce on. Posted exclusively by `setDiagnosticSwitch`.
    static let diagnosticSwitchDidChange = Notification.Name("myclick.diagnosticSwitchDidChange")

    /// Write one developer diagnostic switch AND announce it, in that order. THE SINGLE WRITER SEAM for every
    /// switch an instrument watches live: the shipping writers are this type's `didSet`s, and tests write the
    /// same `UserDefaults.standard` keys the instruments read, so both go through here and neither can write a
    /// switch without the watcher hearing about it. Announcing from the writer (rather than observing every
    /// defaults key) is what makes an idle drag cost zero — see the MARK above.
    static func setDiagnosticSwitch(_ value: Bool, forKey key: String, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: diagnosticSwitchDidChange, object: nil)
    }

    /// Instance-side shorthand so a `didSet` reads as one line and can never write without announcing.
    private func setDiagnosticSwitch(_ value: Bool, forKey key: String) {
        Self.setDiagnosticSwitch(value, forKey: key, defaults: defaults)
    }

    // MARK: - Ticks (AF99b) — the periodic-ticker A/B rig
    //
    // WHY THESE EXIST. A rhythmic, position-independent stutter shows up while dragging a ring bean handle, at
    // BOTH slow and fast drag speeds — the signature of a PERIODIC tick landing on main mid-gesture, not of a
    // per-sample cost (which would scale with drag speed) or of a layout bug (which would move with position).
    // `MemoryWatchdog` was the obvious suspect, was blamed, was fixed — and was EXONERATED: it is default-OFF,
    // so on the build that stutters it never schedules at all. Two mechanisms have now been falsified, so this
    // is deliberately NOT a third guess. It is an INSTRUMENT: one switch per periodic ticker in the tree, each
    // defaulting ON (exactly today's behaviour), each DISARMING that one ticker when flipped. Carl flips them
    // one at a time while dragging, and the culprit names itself — the same shape as the `memoryWatchdog`
    // master switch and the Feel dials, both of which have already settled an argument that analysis could not.
    //
    // THE ONE RULE THESE MUST OBEY. Off must STOP THE WORK, never merely hide the output. That is the entire
    // lesson of the retired `showPeakMemory`, which gated the readout while the sampler kept sampling: an
    // early-returning tick body has ALREADY paid for the wakeup that called it, so gating the picture measures
    // nothing. Every reader below is consulted where the timer is SCHEDULED, and every owning instrument
    // re-reads it on `diagnosticSwitchDidChange` (NOT `UserDefaults.didChangeNotification` — see the AF99c MARK
    // above for why that firehose was itself a cost) so a flip lands mid-session with no relaunch — which is
    // the whole point here, unlike a preference where next-launch is fine.
    //
    // NOT DEV-GATED AS PROPERTIES. The instruments that read these (`ViewTimeSampler`,
    // `LightTableOverlayHitGate`, the Stream paint auto-scroll) are production files, so the readers must
    // compile in every build — exactly like `storedMemoryWatchdog`. Only the Settings UI is
    // MYCLICK_DEVELOPER-gated. Every default is TRUE, so an untouched install behaves bit-identically.

    /// The Stream's ~1 Hz ViewTime sampler (`ViewTimeSampler`) — its `DispatchSourceTimer` on the MAIN queue
    /// AND the ~1 Hz CoreMotion feed that drives the flat gate. THE PRIME SUSPECT: unlike the watchdog (whose
    /// timer runs on a private queue and publishes nothing), this one ticks ON MAIN and each tick calls
    /// `onTick` -> `refreshViewTimes()` -> a `@Published` republish -> a SwiftUI invalidation. Off cancels the
    /// timer source and stops device-motion updates; on re-arms both if the four gates still hold.
    @Published var tickViewTimeSampler: Bool {
        didSet { setDiagnosticSwitch(tickViewTimeSampler, forKey: Self.tickViewTimeSamplerKey) }
    }

    /// The Light Table's modal-presence `CADisplayLink` (`PresentationPresenceView` in
    /// `LightTableOverlayHitGate`) — 4 Hz, added to the MAIN runloop in `.common` mode, so it fires DURING
    /// TRACKING (the exact property that made the old main-runloop watchdog land inside drags). Each tick walks
    /// the window's presented-view-controller chain and may hop a `DispatchQueue.main.async` to write a
    /// `@State` binding. Off invalidates the link; on re-adds it while the view is in a window.
    @Published var tickLightTableModalLink: Bool {
        didSet { setDiagnosticSwitch(tickLightTableModalLink, forKey: Self.tickLightTableModalLinkKey) }
    }

    /// The Stream grid's gesture perf probe (`StreamScrollPerfProbe`) — a `CADisplayLink` on the main runloop
    /// in `.common` mode, begun on EVERY grid scroll and EVERY pinch, plus a file append per gesture. Off makes
    /// `begin` a no-op, so no link is ever created; live by construction (the switch is re-read at each
    /// gesture start).
    @Published var tickStreamPerfProbe: Bool {
        didSet { setDiagnosticSwitch(tickStreamPerfProbe, forKey: Self.tickStreamPerfProbeKey) }
    }

    /// The Stream's paint-sweep edge auto-scroll `Timer.scheduledTimer` — both the eager `StreamView` copy and
    /// the `StreamGridView` collection-view copy, which are the same feature and so share one switch. Only ever
    /// alive while a select-mode paint sweep parks a finger in an edge band. Off means the repeating timer is
    /// never scheduled (the sweep then simply does not auto-scroll); live by construction.
    @Published var tickStreamAutoScroll: Bool {
        didSet { setDiagnosticSwitch(tickStreamAutoScroll, forKey: Self.tickStreamAutoScrollKey) }
    }

    /// The live viewfinder's obscure-cost probe (`ObscureCostProbe`) — per-frame timing of the camera
    /// queue's obscure work, one summary line per ~5 s window to its own diag file. Re-read at every
    /// frame begin, so a flip lands on the next frame; DEFAULT OFF (see `tickObscureCostProbeDefault`
    /// for the ruling) — off, the probe reads no clock, accumulates nothing and writes nothing.
    @Published var tickObscureCostProbe: Bool {
        didSet { setDiagnosticSwitch(tickObscureCostProbe, forKey: Self.tickObscureCostProbeKey) }
    }

    /// AF99c — the DEBUG-only shell render probe (`ShellRenderProbe`). ON makes `RingNavShell`'s body report
    /// every re-evaluation: a live on-screen count, the attributed source, and `Self._printChanges()` to the
    /// console. OFF (the default) subscribes to nothing, counts nothing and mounts no readout — the body's two
    /// probe lines collapse to a static `Bool` read. Applies live via `diagnosticSwitchDidChange`.
    @Published var shellRenderProbe: Bool {
        didSet { setDiagnosticSwitch(shellRenderProbe, forKey: Self.shellRenderProbeKey) }
    }

    /// Developer-only: the LIVE-PREVIEW orientation diagnosis harness (item 5). When ON, the camera stands up a
    /// diagnostic-only `RotationCoordinator` and logs the live preview angle alongside the orientation actually
    /// applied, continuously as the phone rotates (`os_log`, category "session"), so the correct landscape mapping
    /// can be read from device evidence. It also reveals the "Cycle preview orientation" probe in Settings, which
    /// pins the live preview to each of the four candidate orientations in turn. Drives NOTHING by default — the
    /// preview orientation is unchanged until the probe is used. Gated on this toggle AND `#if MYCLICK_DEVELOPER`,
    /// which ships in Release (ADR-0047), so the UI is present in the public build but hidden at runtime behind
    /// the triple-tap reveal — not compiled out. Default OFF.
    @Published var showOrientationDiagnostics: Bool {
        didSet { defaults.set(showOrientationDiagnostics, forKey: Self.orientationDiagnosticsKey) }
    }

    /// The FLOATING TOOL PILL's resting position PER SURFACE (the draggable, edge-snapping adjustments pill —
    /// see `FloatingToolPill`). Keyed by `PillSurface.rawValue`, each entry a normalized `PillRest` (anchor +
    /// snapped edge). One combined dictionary persisted under a single key (JSON-encoded), so adding a fourth
    /// surface later doesn't add another UserDefaults key. Each surface remembers where its pill rests
    /// INDEPENDENTLY — moving the strip pill never touches the loupe pill. Absent / un-decodable -> an empty
    /// dictionary, and `pillRest(for:)` then falls back to `PillRest.defaultRest(for:)` (no nil / zero leak).
    @Published var pillRests: [String: PillRest] {
        didSet { defaults.set(try? JSONEncoder().encode(pillRests), forKey: Self.pillRestsKey) }
    }

    /// Floating toolbar collapsed flag per collapse group (model v14/v15). Absent key → expanded (`false`).
    @Published var pillCollapsed: [String: Bool] {
        didSet { defaults.set(pillCollapsed, forKey: Self.pillCollapsedKey) }
    }

    /// The default resting height for a ring bean handle, as a normalised fraction UP FROM THE BOTTOM of the
    /// available height (0 = bottom edge, 1 = top edge). 30% drops the handles into the lower third, clear of
    /// the busy working area, and is the DOUBLE-TAP reset baseline. See `docs/design/bean-handle-placement.md`.
    static let beanHandleDefaultFromBottom: Double = 0.30

    /// The ring bean handles' per-surface + per-edge vertical positions, each a normalised fraction UP FROM THE
    /// BOTTOM (0…1). Keyed by "<surface>|<edge>" (e.g. "stream|leading", "camera|trailing") — one combined
    /// dictionary persisted under a single key (JSON-encoded), so the six handles remember their heights
    /// INDEPENDENTLY and dragging one never moves another (mirrors `pillRests`). Absent / un-decodable → an
    /// empty dictionary, and `beanHandlePosition(key:)` then falls back to `beanHandleDefaultFromBottom` (0.30),
    /// so a first run shows every handle at 30%-up rather than at a zero-leak (0 = the bottom edge).
    @Published var beanHandlePositions: [String: Double] {
        didSet { defaults.set(try? JSONEncoder().encode(beanHandlePositions), forKey: Self.beanHandlePositionsKey) }
    }

    /// The stored normalised height (fraction up from the bottom) for one bean handle, or the 0.30 default when
    /// this handle has never been dragged. Never returns nil / zero for an unset handle.
    func beanHandlePosition(key: String) -> Double {
        beanHandlePositions[key] ?? Self.beanHandleDefaultFromBottom
    }

    /// Persist a dragged height for ONE bean handle (clamped to 0…1). Mutating the `@Published` dictionary fires
    /// the `didSet` writer, so the position survives relaunch; only THIS surface+edge entry changes — every
    /// other handle is untouched.
    func setBeanHandlePosition(_ value: Double, key: String) {
        beanHandlePositions[key] = min(1, max(0, value))
    }

    /// Reset ONE bean handle to the 0.30 default (double-tap). Removing the entry lets `beanHandlePosition(key:)`
    /// fall back to `beanHandleDefaultFromBottom`, so "reset" and "never dragged" are the same stored state.
    func resetBeanHandlePosition(key: String) {
        beanHandlePositions.removeValue(forKey: key)
    }

    /// Spoken pose prompts during guided enrolment. When TRUE (the default), the on-device voice reads each
    /// guided-capture prompt aloud — the pose nudge, the "Find <name> again" subject-lost line, and the
    /// get-ready countdown — so the instruction lands by ear when the operator's head is turned away from the
    /// screen (especially front-camera self-enrolment). Output-only, fully on-device (`AVSpeechSynthesizer`),
    /// no network, nothing persisted; the coordinator additionally stays silent whenever VoiceOver is running
    /// so the system screen reader is never doubled. Applies to the WHOLE guided sweep — initial enrolment and
    /// recapture, both cameras — off the same prompt stream. A production setting (ships in every build).
    /// Seeds from `spokenPosePromptsDefault` (TRUE) on a fresh install; UserDefaults-backed (survives relaunch)
    /// and `@Published` so a live flip mutes/unmutes the voice without leaving and re-entering enrolment.
    @Published var spokenPosePrompts: Bool {
        didSet { defaults.set(spokenPosePrompts, forKey: Self.spokenPosePromptsKey) }
    }

    /// Settings › Viewfinder › Show zoom pill. When TRUE (the default), the zoom factor capsule stays
    /// visible on the viewfinder. When FALSE, chrome may hide it at rest — it can still appear while
    /// the user is actively zooming (drag/pinch). A production setting (ships in every build). Seeds
    /// from `showZoomPillDefault` (TRUE) on a fresh install; UserDefaults-backed and `@Published` so a
    /// live flip reaches the camera without relaunch.
    @Published var showZoomPill: Bool {
        didSet { defaults.set(showZoomPill, forKey: Self.showZoomPillKey) }
    }

    /// The OPACITY of the app's dark-glass card surface (the `translucentCardList` rows used across
    /// Settings, Clicks, the roster, premises and the hub). PINNED to `cardOpacityDefault` — the designed
    /// default — and no longer user-settable: the Settings "Appearance" section that exposed it as a "Card
    /// transparency" slider was removed, so there is no surface left to change it (and no stored value to
    /// read back). A fixed `let` rather than a stored/`@Published` property, so every reader
    /// (`Theme.swift`'s `cardSurfaceOpacity` environment value, fed from this at the app root) keeps
    /// compiling and renders the cards at the one designed look. `cardOpacityRange` still backs the clamp
    /// in `Theme.swift`, so a rig/preview injecting an out-of-range opacity can never escape `0...1`.
    let cardOpacity: Double = AppSettings.cardOpacityDefault

    #if MYCLICK_DEVELOPER
    /// Developer-only: a live override for the recognition match cut-off, surfaced as a slider in
    /// Settings > Developer. Lets Carl tune the threshold on-device without a rebuild. UserDefaults-backed
    /// so it survives relaunch; an unset key seeds `Matcher.defaultThreshold` (the single canonical
    /// operating point, 0.47 as of AF87), so a fresh developer build starts exactly ON the production
    /// operating point and the slider is a live DEVIATION from it, not a separate second constant.
    /// (Before AF87 a second `matchThresholdDevDefault` = 0.50 seeded this, creating a 0.40/0.50/0.47
    /// three-way split; that constant is deleted — there is now ONE number.)
    /// This property is gated on `#if MYCLICK_DEVELOPER`, which ships in Release (ADR-0047), so it is present
    /// in the public build — NOT compiled out — but its slider is hidden at runtime behind the triple-tap
    /// reveal, so on a public build the value stays at the `Matcher.defaultThreshold` seed unless a developer
    /// surfaced the panel and moved it. Sourced into the pipeline via `effectiveMatchThreshold` at
    /// camera-open / next-capture construction (not per-frame live).
    @Published var matchThresholdOverride: Double {
        didSet { defaults.set(matchThresholdOverride, forKey: Self.matchThresholdOverrideKey) }
    }

    /// The match threshold the recognition pipeline should actually use. This symbol exists wherever
    /// `MYCLICK_DEVELOPER` is defined — which now includes Release (ADR-0047) — and returns the live slider
    /// override. A build compiled WITHOUT the flag has no such symbol and its call sites fall back to the
    /// `Matcher.defaultThreshold` constant directly. Centralising the choice here keeps the production
    /// guarantee legible: there is exactly one place the value can diverge from the constant, and on a public
    /// build that divergence is only reachable via the runtime-hidden Developer panel.
    var effectiveMatchThreshold: Double { matchThresholdOverride }

    /// The single canonical operating point a fresh (unset) dev slider seeds to, and the reset target in
    /// Settings > Developer: `Matcher.defaultThreshold`. There is exactly ONE constant now — no separate
    /// dev-default. The slider deviates from this and resets back to it.
    static var matchThresholdDevSeed: Double { Matcher.defaultThreshold }

    /// Developer-only: a live override for the still path's tiled-detector `minFaceRatioInTile` floor
    /// (issue #130 / closing #51), surfaced as a slider in Settings > Developer. Lets Carl tune the
    /// small-face recall floor on-device without a rebuild. UserDefaults-backed so it survives relaunch;
    /// defaults to `TiledFaceDetector.defaultMinFaceRatioInTile` (0.06). This property is gated on
    /// `#if MYCLICK_DEVELOPER`, which ships in Release (ADR-0047), so it is present in the public build — NOT
    /// compiled out — but its slider is hidden at runtime behind the triple-tap reveal, so a public build stays
    /// on the constant unless a developer surfaced the panel and moved it. Sourced into the capture pipeline via
    /// the camera's `start()` re-source, so it applies on the next camera open (same as the match-threshold slider).
    @Published var minFaceRatioOverride: Double {
        didSet { defaults.set(minFaceRatioOverride, forKey: Self.minFaceRatioOverrideKey) }
    }

    /// Developer-only: badge each face region in an ACTIVE destination lens with its compact verdict tag
    /// (e.g. "L: no-mem -> obscure" / "L: member -> keep" / "L: id? -> obscure") — the on-glass companion to
    /// the lens decision ledger (build-1513 verdict-nondeterminism root-cause). The badges read the SAME
    /// pure `DestinationRender.verdicts` the pixels are produced from, over the SAME live inputs, so a badge
    /// that disagrees with what the eye sees means the presented render was computed from DIFFERENT inputs
    /// than the current ones. Monochrome, tiny, dev-only (the UI reading this is `#if MYCLICK_DEVELOPER`).
    /// Default OFF. UserDefaults-backed so it survives relaunch.
    @Published var lensDecisionOverlay: Bool {
        didSet { defaults.set(lensDecisionOverlay, forKey: Self.lensDecisionOverlayKey) }
    }

    /// Construction-free reader for the lens-decision-overlay toggle, so the Light Table (which does NOT
    /// hold an `AppSettings` instance) can gate the overlay — the same idiom as `storedShowMarkers`.
    /// Absent key -> false (overlay OFF by default).
    static func storedLensDecisionOverlay(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: lensDecisionOverlayKey)
    }

    /// Developer-only: the MASTER SWITCH for the lens DECISION LEDGER file (`LensDecisionLedger`), distinct
    /// from the on-screen overlay above. When OFF (its DEFAULT) the ledger writes NOTHING — no display name
    /// ever reaches disk. This exists because the ledger's records include typed names and `MYCLICK_DEVELOPER`
    /// ships in Release (ADR-0047), so the instrument must be armed deliberately, exactly like `memoryWatchdog`.
    /// Reading it stays construction-free (`storedLensDecisionLedger`) since the ledger holds no `AppSettings`.
    @Published var lensDecisionLedger: Bool {
        didSet { defaults.set(lensDecisionLedger, forKey: Self.lensDecisionLedgerKey) }
    }
    #endif

    /// Construction-free reader for the lens-decision-LEDGER master switch, so `LensDecisionLedger` (which
    /// holds no `AppSettings`) can gate its file writes — the same idiom as `storedMemoryWatchdog`. Ungated so
    /// the ledger, compiled under DEBUG || MYCLICK_DEVELOPER, can read it either way. Absent key ->
    /// `lensDecisionLedgerDefault` (T1 — read the SAME constant the menu shows as "Default", not a hardcoded
    /// false, so flipping the constant can never make the menu and a fresh install disagree). The constant is
    /// false today (a diagnostic that records typed names must not run unasked).
    static func storedLensDecisionLedger(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: lensDecisionLedgerKey) == nil { return lensDecisionLedgerDefault }
        return defaults.bool(forKey: lensDecisionLedgerKey)
    }

    // NOTE (2026-07-03): `streamUseCollectionViewGrid` is GONE — the UICollectionView grid IS the Stream and
    // the legacy eager grid + its Developer toggle were retired (a device stuck on a persisted `false` was how
    // the F10 pinch fixes silently missed their target). The stored key is simply no longer read.

    /// The Stream ZOOM-FEEL GAIN (#606) — the one dial left on the log-linear pinch ramp: how many ladder rungs
    /// a finger-distance doubling advances. Higher = snappier, lower = calmer/wider column stops. Surfaced as a
    /// Settings > Developer slider so Carl tunes the feel on glass; writes through to the live
    /// `StreamZoomScale.cumulativeGain` immediately (no Stream re-open needed) and persists across relaunch. It
    /// drives the LIVE grid pinch (the incremental `tunedPinchFactor` the Coordinator runs every tick), so moving
    /// the slider moves the actual on-glass feel. A pure on-device feel dial — never a server seam, never a
    /// protocol value.
    @Published var streamZoomGain: Double {
        didSet {
            defaults.set(streamZoomGain, forKey: Self.streamZoomGainKey)
            StreamZoomScale.cumulativeGain = CGFloat(streamZoomGain)
        }
    }

    /// The default zoom-feel gain — Carl's on-glass pick (2026-07-15): tuned live to 4.0 (snappier than the
    /// earlier 2.0, which was still under-responsive). The Developer > Feel "Stream zoom gain" slider tunes from
    /// here, and its reset button DERIVES its label from this constant — see `FeelSlider` (AF73).
    static let defaultStreamZoomGain: Double = 4.0

    // MARK: - Feel values (AF80) — the persisted overrides behind Settings > Developer > Feel
    //
    // WHY PERSISTED, not in-memory rig state. A feel value's real question is "can I live with it?", and a
    // slider that resets on every force-quit can only answer "does it look right for the next thirty seconds".
    // Gain 4.0 got settled because Carl LIVED with it between launches; that is the precedent these copy.
    //
    // THE SHAPE MIRRORS `streamZoomGain` EXACTLY: a `Double` here (UserDefaults' native currency), seeded from
    // the observable's own `default*` constant when the key is absent, writing through to the live shared
    // observable on every change so the next render reads it with no re-open. The tuning observables' in-code
    // defaults are untouched, so an install where Carl has never opened Feel renders bit-identically to before.
    //
    // NEVER RESTATE A DEFAULT HERE. Each seed reads `GlazeTuning.default*` / `SpineHandleTuning.default*`, the
    // single home for those numbers. AF73 is what a second home costs.

    /// The STREAMS glaze's blur radius — how FUZZY the Light Table's publish band goes when it recedes.
    /// Writes through to `GlazeTuning.shared.blur`, which the real `PublishBandRack` renders from.
    @Published var glazeBlur: Double {
        didSet {
            defaults.set(glazeBlur, forKey: Self.glazeBlurKey)
            GlazeTuning.shared.blur = CGFloat(glazeBlur)
        }
    }

    /// The STREAMS glaze's dim opacity — how DARK the band's black wash goes.
    /// Writes through to `GlazeTuning.shared.dim`.
    @Published var glazeDim: Double {
        didSet {
            defaults.set(glazeDim, forKey: Self.glazeDimKey)
            GlazeTuning.shared.dim = glazeDim
        }
    }

    /// A92 — the Light Table face markers' at-rest smoothing floor. LOWER IS CALMER. Writes through to
    /// `MarkerSmoothingTuning.shared.floor`, which both marker surfaces (strip and loupe — they share one
    /// smoother per clip surface) read at every tick, so the slider applies mid-playback.
    @Published var ltMarkerFloor: Double {
        didSet {
            defaults.set(ltMarkerFloor, forKey: Self.ltMarkerFloorKey)
            MarkerSmoothingTuning.shared.floor = ltMarkerFloor
        }
    }

    /// The Stream scrubber handle's WIDTH in points. Writes through to `SpineHandleTuning.shared.width`, which
    /// the real `ScrubberHandle` renders from. Capped at the 46pt gutter by the slider's range — past that the
    /// spine's `.clipped()` eats the thumb's edges and the dial would be lying about what it set.
    @Published var spineHandleWidth: Double {
        didSet {
            defaults.set(spineHandleWidth, forKey: Self.spineHandleWidthKey)
            SpineHandleTuning.shared.width = CGFloat(spineHandleWidth)
        }
    }

    /// The Stream scrubber handle's FILL — white's opacity at rest. Writes through to `SpineHandleTuning.shared`.
    @Published var spineHandleFill: Double {
        didSet {
            defaults.set(spineHandleFill, forKey: Self.spineHandleFillKey)
            SpineHandleTuning.shared.fill = spineHandleFill
        }
    }

    /// The Stream scrubber handle's RIM weight in points. Writes through to `SpineHandleTuning.shared`.
    @Published var spineHandleRim: Double {
        didSet {
            defaults.set(spineHandleRim, forKey: Self.spineHandleRimKey)
            SpineHandleTuning.shared.rim = CGFloat(spineHandleRim)
        }
    }

    /// The Stream scrubber handle's GLOSS — the specular face's white at the top edge. Writes through to
    /// `SpineHandleTuning.shared`.
    @Published var spineHandleGloss: Double {
        didSet {
            defaults.set(spineHandleGloss, forKey: Self.spineHandleGlossKey)
            SpineHandleTuning.shared.gloss = spineHandleGloss
        }
    }

    /// The Stream scrubber handle's SHADOW — black's opacity in the outer shadow. Writes through to
    /// `SpineHandleTuning.shared`.
    @Published var spineHandleShadow: Double {
        didSet {
            defaults.set(spineHandleShadow, forKey: Self.spineHandleShadowKey)
            SpineHandleTuning.shared.shadow = spineHandleShadow
        }
    }

    /// How long the fit-to-content STREAMS panel's top edge takes to ease to its new stop, in seconds. Writes
    /// through to `StreamsPanelTuning.shared.edgeDuration`.
    @Published var streamsEdgeDuration: Double {
        didSet {
            defaults.set(streamsEdgeDuration, forKey: Self.streamsEdgeDurationKey)
            StreamsPanelTuning.shared.edgeDuration = streamsEdgeDuration
        }
    }

    /// How long an arriving STREAMS chip takes to fade in, in seconds. Writes through to
    /// `StreamsPanelTuning.shared.chipFade`.
    @Published var streamsChipFade: Double {
        didSet {
            defaults.set(streamsChipFade, forKey: Self.streamsChipFadeKey)
            StreamsPanelTuning.shared.chipFade = streamsChipFade
        }
    }

    /// How long an arriving STREAMS chip waits after the edge starts opening, in seconds. Writes through to
    /// `StreamsPanelTuning.shared.chipDelay`.
    @Published var streamsChipDelay: Double {
        didSet {
            defaults.set(streamsChipDelay, forKey: Self.streamsChipDelayKey)
            StreamsPanelTuning.shared.chipDelay = streamsChipDelay
        }
    }

    /// Developer-only: on-screen HUD on the Stream tab showing `streamBeansHidden` and its inputs (E2/E7/E10
    /// third-failure debug). Also logs every flip to os_log (subsystem camera.myclick, category stream-beans).
    /// Default OFF. Takes effect when you next open the Stream (or immediately if already on Stream).
    @Published var showStreamBeansDiagnostic: Bool {
        didSet { defaults.set(showStreamBeansDiagnostic, forKey: Self.streamBeansDiagnosticKey) }
    }

    /// AF72 — the user-facing Stream grid-AUTOPLAY preference. DEFAULT ON. When OFF, motion cells in the Stream
    /// GRID stop auto-playing (an explicit tap still plays one; 1-up is unaffected). A real end-user preference,
    /// not a dev dial. Persisted via the same key `StreamViewModel` seeds from.
    ///
    /// TAKES EFFECT ON THE NEXT APP LAUNCH, not on the next Stream open (AF99). The older claim here — "the next
    /// time the Stream grid resolves its slots" — did not survive a device test: on build 1919 a flip did not
    /// reach the running session at all. Carl tested it, accepted the behaviour, and explicitly declined a live
    /// binding, so the Settings footer now STATES the restart instead of the comment overstating the wiring.
    @Published var streamAutoplay: Bool {
        didSet { Self.storeStreamAutoplay(streamAutoplay, defaults: defaults) }
    }

    /// Whether the microphone is claimed. Defaults to FALSE (muted): the camera then uses a polite
    /// mixing audio session so other apps' audio (music, YouTube, podcasts) keeps playing while the
    /// camera is open. The viewfinder mic toggle drives this; ViewfinderView applies it to the camera.
    @Published var micEnabled: Bool {
        didSet { defaults.set(micEnabled, forKey: Self.micKey) }
    }

    /// The APP-DEFAULT obscure style (Obscure Styles v2, spec section 5 layer 2) — what strangers look
    /// like in every render unless a photo carries its own Light Table override. Persisted as the
    /// vocabulary token string. A production setting (ships in every build); the Settings picker shows
    /// live-rendered swatches, never a dropdown of words. Factory default: mosaic square — Gaussian is
    /// retired and cannot be selected or stored.
    @Published var obscureStyle: ObscureStyle {
        didSet { defaults.set(obscureStyle.token, forKey: Self.obscureStyleKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.showCaptureDebug = defaults.bool(forKey: Self.captureDebugKey)   // absent key -> false
        self.showShutterLatency = defaults.bool(forKey: Self.shutterLatencyKey) // absent key -> false
        self.showCameraDiagnostic = defaults.bool(forKey: Self.cameraDiagnosticKey) // absent key -> false
        self.memoryWatchdog = Self.storedMemoryWatchdog(defaults: defaults) // absent key -> memoryWatchdogDefault
        self.showOrientationDiagnostics = defaults.bool(forKey: Self.orientationDiagnosticsKey) // absent key -> false
        // The TICK disablers (AF99b). Seeded through the SAME static readers the instruments themselves use,
        // so the menu switch and the scheduling gate can never read a different value for the same key. Each
        // absent key -> its TRUE default (never the `bool(forKey:)` false, which would disarm every ticker).
        self.tickViewTimeSampler = Self.storedTickViewTimeSampler(defaults: defaults)
        self.tickLightTableModalLink = Self.storedTickLightTableModalLink(defaults: defaults)
        self.tickStreamPerfProbe = Self.storedTickStreamPerfProbe(defaults: defaults)
        self.tickStreamAutoScroll = Self.storedTickStreamAutoScroll(defaults: defaults)
        self.tickObscureCostProbe = Self.storedTickObscureCostProbe(defaults: defaults) // absent key -> OFF (the ruled deviation)
        self.shellRenderProbe = Self.storedShellRenderProbe(defaults: defaults)   // absent key -> OFF
        self.showStreamBeansDiagnostic = defaults.bool(forKey: Self.streamBeansDiagnosticKey) // absent key -> false
        self.streamAutoplay = Self.storedStreamAutoplay(defaults: defaults) // absent key -> true (default ON)
        // Absent key -> `defaultStreamZoomGain` (UserDefaults.double returns 0.0 for a missing key, which would
        // kill the pinch entirely), so seed explicitly. Push the seeded value onto the live gain too — property
        // observers don't fire during init, and the pinch math reads the static.
        let seededZoomGain = Self.seeded(defaults, Self.streamZoomGainKey, Self.defaultStreamZoomGain)
        self.streamZoomGain = seededZoomGain
        StreamZoomScale.cumulativeGain = CGFloat(seededZoomGain)

        // The Feel values (AF80) — same seed-then-push shape as the gain above, for the same two reasons: a
        // missing key reads 0.0 (which would ship an invisible handle and an unblurred glaze), and `didSet`
        // never fires during init, so the live observables have to be pushed by hand. Each fallback reads the
        // observable's OWN constant, so there is exactly one home per default.
        let seededGlazeBlur = Self.seeded(defaults, Self.glazeBlurKey, Double(GlazeTuning.defaultBlur))
        let seededGlazeDim = Self.seeded(defaults, Self.glazeDimKey, GlazeTuning.defaultDim)
        let seededHandleWidth = Self.seeded(defaults, Self.spineHandleWidthKey, Double(SpineHandleTuning.defaultWidth))
        let seededHandleFill = Self.seeded(defaults, Self.spineHandleFillKey, SpineHandleTuning.defaultFill)
        let seededHandleRim = Self.seeded(defaults, Self.spineHandleRimKey, Double(SpineHandleTuning.defaultRim))
        let seededHandleGloss = Self.seeded(defaults, Self.spineHandleGlossKey, SpineHandleTuning.defaultGloss)
        let seededHandleShadow = Self.seeded(defaults, Self.spineHandleShadowKey, SpineHandleTuning.defaultShadow)
        let seededStreamsEdge = Self.seeded(defaults, Self.streamsEdgeDurationKey,
                                            StreamsPanelTuning.defaultEdgeDuration)
        let seededStreamsChipFade = Self.seeded(defaults, Self.streamsChipFadeKey,
                                                StreamsPanelTuning.defaultChipFade)
        let seededStreamsChipDelay = Self.seeded(defaults, Self.streamsChipDelayKey,
                                                 StreamsPanelTuning.defaultChipDelay)
        let seededLtMarkerFloor = Self.seeded(defaults, Self.ltMarkerFloorKey,
                                              MarkerSmoothingTuning.defaultFloor)
        self.glazeBlur = seededGlazeBlur
        self.glazeDim = seededGlazeDim
        self.spineHandleWidth = seededHandleWidth
        self.spineHandleFill = seededHandleFill
        self.spineHandleRim = seededHandleRim
        self.spineHandleGloss = seededHandleGloss
        self.spineHandleShadow = seededHandleShadow
        self.streamsEdgeDuration = seededStreamsEdge
        self.streamsChipFade = seededStreamsChipFade
        self.streamsChipDelay = seededStreamsChipDelay
        self.ltMarkerFloor = seededLtMarkerFloor
        GlazeTuning.shared.blur = CGFloat(seededGlazeBlur)
        GlazeTuning.shared.dim = seededGlazeDim
        SpineHandleTuning.shared.width = CGFloat(seededHandleWidth)
        SpineHandleTuning.shared.fill = seededHandleFill
        SpineHandleTuning.shared.rim = CGFloat(seededHandleRim)
        SpineHandleTuning.shared.gloss = seededHandleGloss
        SpineHandleTuning.shared.shadow = seededHandleShadow
        StreamsPanelTuning.shared.edgeDuration = seededStreamsEdge
        StreamsPanelTuning.shared.chipFade = seededStreamsChipFade
        StreamsPanelTuning.shared.chipDelay = seededStreamsChipDelay
        MarkerSmoothingTuning.shared.floor = seededLtMarkerFloor
        // Absent / un-decodable key -> an empty map; `pillRest(for:)` then falls back to the per-surface
        // default, so a first run shows the pill at its sensible resting edge rather than at (0,0).
        if let data = defaults.data(forKey: Self.pillRestsKey),
           let decoded = try? JSONDecoder().decode([String: PillRest].self, from: data) {
            self.pillRests = decoded
        } else {
            self.pillRests = [:]
        }
        // Absent / un-decodable key -> an empty map; `beanHandlePosition(key:)` then falls back to the 0.30
        // default, so a first run shows every ring bean handle at 30%-up rather than at the bottom edge.
        if let data = defaults.data(forKey: Self.beanHandlePositionsKey),
           let decoded = try? JSONDecoder().decode([String: Double].self, from: data) {
            self.beanHandlePositions = decoded
        } else {
            self.beanHandlePositions = [:]
        }
        if let map = defaults.dictionary(forKey: Self.pillCollapsedKey) as? [String: Bool] {
            self.pillCollapsed = map
        } else {
            self.pillCollapsed = [:]
        }
        // Absent key -> use the 0.5 default (UserDefaults.double returns 0.0 for a missing key, which would
        // mean "capture every frame"), so seed explicitly from the constant on first run.
        if defaults.object(forKey: Self.captureThresholdKey) == nil {
            self.captureThreshold = Self.captureThresholdDefault
        } else {
            self.captureThreshold = defaults.double(forKey: Self.captureThresholdKey)
        }
        // Absent key -> 0 ("never acknowledged"), which is exactly the state that forces the first-enrol
        // acknowledgment, so the integer default is correct here with no explicit seeding.
        self.acknowledgedResponsibilityVersion = defaults.integer(forKey: Self.acknowledgedResponsibilityVersionKey)
        // Absent key -> nil ("never seen"), which is exactly the state that shows the unread dot and fires the
        // first-launch announcement, so the optional default is correct here with no explicit seeding.
        self.lastSeenReleaseVersion = defaults.string(forKey: Self.lastSeenReleaseVersionKey)
        // Absent key -> the TRUE default (UserDefaults.bool returns false for a missing key, which would
        // ship the lever OFF on every fresh install — the opposite of the intended fix), so seed explicitly
        // from the constant on first run.
        if defaults.object(forKey: Self.pauseDetectionDuringBurstKey) == nil {
            self.pauseDetectionDuringBurst = Self.pauseDetectionDuringBurstDefault
        } else {
            self.pauseDetectionDuringBurst = defaults.bool(forKey: Self.pauseDetectionDuringBurstKey)
        }
        // Absent key -> the TRUE default (UserDefaults.bool returns false for a missing key, which would
        // ship the voice OFF on every fresh install — the opposite of the intended default), so seed
        // explicitly from the constant on first run.
        if defaults.object(forKey: Self.spokenPosePromptsKey) == nil {
            self.spokenPosePrompts = Self.spokenPosePromptsDefault
        } else {
            self.spokenPosePrompts = defaults.bool(forKey: Self.spokenPosePromptsKey)
        }
        // Absent key -> the TRUE default (UserDefaults.bool returns false for a missing key, which would
        // hide the zoom pill on every fresh install — the opposite of the intended default).
        if defaults.object(forKey: Self.showZoomPillKey) == nil {
            self.showZoomPill = Self.showZoomPillDefault
        } else {
            self.showZoomPill = defaults.bool(forKey: Self.showZoomPillKey)
        }
        // cardOpacity is pinned to its designed default (a fixed `let`); the user-facing Appearance
        // control was removed, so there is no stored value to seed or clamp here.
        #if MYCLICK_DEVELOPER
        // Absent key -> seed the single canonical operating point (`Matcher.defaultThreshold`, 0.47) so a
        // fresh developer build starts exactly ON the production cut-off; the slider is a live deviation.
        // (UserDefaults.double also returns 0.0 for a missing key — a nonsense threshold — so seed explicitly.)
        if defaults.object(forKey: Self.matchThresholdOverrideKey) == nil {
            self.matchThresholdOverride = Self.matchThresholdDevSeed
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
        // Absent key -> false (the lens decision overlay is a diagnostic; the default lens stays clean).
        self.lensDecisionOverlay = defaults.bool(forKey: Self.lensDecisionOverlayKey)
        // Absent key -> lensDecisionLedgerDefault: the lens decision LEDGER (which writes typed names to disk)
        // stays OFF unarmed while that constant is false; reading it through the same seam as the menu default
        // keeps them from drifting (T1).
        self.lensDecisionLedger = Self.storedLensDecisionLedger(defaults: defaults)
        #endif
        // Absent key -> muted, so a fresh install never seizes the audio channel.
        self.micEnabled = (defaults.object(forKey: Self.micKey) as? Bool) ?? false
        // Absent / unknown / legacy ("gaussian") token -> the factory default. Gaussian is retired:
        // a stored legacy token can never resurrect as a live style.
        if let raw = defaults.string(forKey: Self.obscureStyleKey),
           let style = ObscureStyle(token: raw) {
            self.obscureStyle = style
        } else {
            self.obscureStyle = .factoryDefault
        }
    }

    /// Reader for the live-detection burst-suspend lever for call sites without an `AppSettings` instance in
    /// hand — the `ViewfinderModel` re-sources it at camera-open (`start()`) the same way it re-sources the
    /// threshold. NOT dev-gated: the camera honours this lever in every build (only its Settings UI is
    /// MYCLICK_DEVELOPER-gated). Reads the persisted value from `UserDefaults.standard`, falling back to the
    /// TRUE default when unset (an absent key must not read back as `false`, which would ship the lever OFF).
    static func storedPauseDetectionDuringBurst(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: pauseDetectionDuringBurstKey) == nil { return pauseDetectionDuringBurstDefault }
        return defaults.bool(forKey: pauseDetectionDuringBurstKey)
    }

    /// Construction-free reader for Settings › Viewfinder › Show zoom pill. Absent key seeds the TRUE
    /// default — `UserDefaults.bool` would otherwise read missing as false and hide the pill on a fresh install.
    static func storedShowZoomPill(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: showZoomPillKey) == nil { return showZoomPillDefault }
        return defaults.bool(forKey: showZoomPillKey)
    }

    /// Construction-free reader for the memory-watchdog master switch, for call sites that hold no
    /// `AppSettings` — the Light Table's HUD, and `MemoryWatchdog` itself, which reads this to decide whether
    /// to schedule its timer at all. NOT dev-gated: `MemoryWatchdog` is `#if DEBUG` but not
    /// `#if MYCLICK_DEVELOPER`, so its gate cannot live behind the developer flag (only the Settings UI does).
    /// Absent key -> `memoryWatchdogDefault` (T1 — read the SAME constant the menu shows as "Default", not a
    /// hardcoded false, so flipping the constant can never make the menu and a fresh install disagree). The
    /// constant is false today — the watchdog is OFF on a fresh install and stays off until armed.
    static func storedMemoryWatchdog(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: memoryWatchdogKey) == nil { return memoryWatchdogDefault }
        return defaults.bool(forKey: memoryWatchdogKey)
    }

    // MARK: - Ticks — construction-free readers (AF99b)
    //
    // Each instrument consults its own switch WHERE IT SCHEDULES, and none of them holds an `AppSettings`
    // (they are a sampler, a UIView and two gesture handlers), so these mirror `storedMemoryWatchdog`'s idiom:
    // a static read of `UserDefaults.standard`, seeded from the SAME `tick*Default` constant the Settings menu
    // displays, so a flipped constant can never make the menu and a fresh install disagree (T1).

    /// Whether the ~1 Hz `ViewTimeSampler` (main-queue timer + CoreMotion feed) may run. Absent key -> ON.
    static func storedTickViewTimeSampler(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: tickViewTimeSamplerKey) == nil { return tickViewTimeSamplerDefault }
        return defaults.bool(forKey: tickViewTimeSamplerKey)
    }

    /// Whether the Light Table's 4 Hz modal-presence `CADisplayLink` may run. Absent key -> ON.
    static func storedTickLightTableModalLink(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: tickLightTableModalLinkKey) == nil { return tickLightTableModalLinkDefault }
        return defaults.bool(forKey: tickLightTableModalLinkKey)
    }

    /// Whether the Stream grid's per-gesture perf-probe `CADisplayLink` may run. Absent key -> ON.
    static func storedTickStreamPerfProbe(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: tickStreamPerfProbeKey) == nil { return tickStreamPerfProbeDefault }
        return defaults.bool(forKey: tickStreamPerfProbeKey)
    }

    /// Whether the Stream paint sweep's edge auto-scroll timer may be scheduled. Absent key -> ON.
    static func storedTickStreamAutoScroll(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: tickStreamAutoScrollKey) == nil { return tickStreamAutoScrollDefault }
        return defaults.bool(forKey: tickStreamAutoScrollKey)
    }

    /// Whether the viewfinder obscure-cost probe may measure and append. Absent key -> OFF (the one
    /// tick that deliberately defaults false — see `tickObscureCostProbeDefault`). Consulted by
    /// `ObscureCostProbe.beginFrame` on every camera frame, so a flip is live without a relaunch.
    static func storedTickObscureCostProbe(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: tickObscureCostProbeKey) == nil { return tickObscureCostProbeDefault }
        return defaults.bool(forKey: tickObscureCostProbeKey)
    }

    /// Whether the DEBUG shell render probe is armed. Absent key -> OFF. Construction-free because
    /// `ShellRenderProbe` is a singleton that holds no `AppSettings` — the same idiom as the watchdog.
    static func storedShellRenderProbe(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: shellRenderProbeKey) == nil { return shellRenderProbeDefault }
        return defaults.bool(forKey: shellRenderProbeKey)
    }

    /// Construction-free reader for the app-default obscure style, for call sites without an
    /// `AppSettings` instance in hand — the `ImageObscuring` compatibility extension, the capture
    /// path, Mode B, and the Light Table session. Absent / unknown / legacy token -> factory default.
    static func storedObscureStyle(defaults: UserDefaults = .standard) -> ObscureStyle {
        guard let raw = defaults.string(forKey: obscureStyleKey),
              let style = ObscureStyle(token: raw) else { return .factoryDefault }
        return style
    }

    // MARK: - Light Table toggle persistence (AH11)

    private static let manualObscureKey = "lt.manualObscureMode"
    private static let showMarkersKey = "lt.showMarkers"
    private static let showProvenanceKey = "lt.showProvenance"

    /// The Light Table's Blur (manual-obscure) toggle, persisted so it survives a kill (AH11). Absent key ->
    /// OFF (never start in placement mode — the browse-safe default).
    static func storedManualObscureMode(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: manualObscureKey)
    }
    static func storeManualObscureMode(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: manualObscureKey)
    }

    /// The Light Table's Face Markers toggle, persisted (AH11). Absent key -> ON (the sticky default — an
    /// absent key must NOT read back as `false`, which would hide the markers on a first run).
    static func storedShowMarkers(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: showMarkersKey) == nil { return true }
        return defaults.bool(forKey: showMarkersKey)
    }
    static func storeShowMarkers(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: showMarkersKey)
    }

    /// The Light Table's provenance pill is an opt-in review presentation (As Taken–style chrome). It never
    /// affects developed pixels, so an absent key deliberately reads as OFF.
    static func storedShowProvenance(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: showProvenanceKey)
    }
    static func storeShowProvenance(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: showProvenanceKey)
    }

    // MARK: - Floating tool pill rest (per-surface position persistence)

    /// The persisted resting position for one surface's pill IN A GIVEN ORIENTATION (item 13), falling back to
    /// the surface's layout-safe default when nothing is stored for that surface+orientation yet. Keyed by the
    /// composite `PillRestKey`, so portrait and landscape remember independent positions. The viewfinder reads
    /// this through its live `AppSettings` instance.
    func pillRest(for surface: PillSurface, orientation: PillOrientation) -> PillRest {
        pillRests[PillRestKey.make(surface: surface, orientation: orientation)] ?? .defaultRest(for: surface)
    }

    /// Persist a new resting position for one surface's pill IN A GIVEN ORIENTATION (item 13). Mutating the
    /// `@Published` dictionary fires the `didSet` writer, so the rest survives relaunch; only THIS
    /// surface+orientation entry changes (the other orientation, and other surfaces, are untouched).
    func setPillRest(_ rest: PillRest, for surface: PillSurface, orientation: PillOrientation) {
        pillRests[PillRestKey.make(surface: surface, orientation: orientation)] = rest
    }

    /// Construction-free reader for a surface's pill rest IN A GIVEN ORIENTATION (item 13), so the Light Table
    /// (which does NOT hold an `AppSettings` instance, and whose view is `.id`-reminted on every surface change)
    /// can read the same store the viewfinder writes. Decodes the combined dictionary straight from UserDefaults;
    /// an absent / un-decodable key, or a missing surface+orientation entry, falls back to
    /// `PillRest.defaultRest(for:)`.
    static func storedPillRest(for surface: PillSurface, orientation: PillOrientation,
                               defaults: UserDefaults = .standard) -> PillRest {
        guard let data = defaults.data(forKey: pillRestsKey),
              let decoded = try? JSONDecoder().decode([String: PillRest].self, from: data),
              let rest = decoded[PillRestKey.make(surface: surface, orientation: orientation)] else {
            return .defaultRest(for: surface)
        }
        return rest
    }

    /// Construction-free writer for a surface's pill rest IN A GIVEN ORIENTATION (item 13) — the Light Table's
    /// `onRestChanged` calls this on every snap. Reads the combined dictionary, patches this surface+orientation
    /// entry, and re-encodes, so it agrees byte-for-byte with the instance `setPillRest` path (same composite
    /// key, same `[String: PillRest]` shape).
    static func storedSetPillRest(_ rest: PillRest, for surface: PillSurface, orientation: PillOrientation,
                                  defaults: UserDefaults = .standard) {
        var map: [String: PillRest] = [:]
        if let data = defaults.data(forKey: pillRestsKey),
           let decoded = try? JSONDecoder().decode([String: PillRest].self, from: data) {
            map = decoded
        }
        map[PillRestKey.make(surface: surface, orientation: orientation)] = rest
        defaults.set(try? JSONEncoder().encode(map), forKey: pillRestsKey)
    }

    // MARK: - Floating tool pill collapse (per collapse-group memory)

    /// Whether the floating toolbar is collapsed for this surface's collapse group. Default expanded.
    func isPillCollapsed(for surface: PillSurface) -> Bool {
        pillCollapsed[surface.collapseGroup.rawValue] ?? false
    }

    func setPillCollapsed(_ collapsed: Bool, for surface: PillSurface) {
        pillCollapsed[surface.collapseGroup.rawValue] = collapsed
    }

    /// Construction-free reader — Light Table / Stream remint without an `AppSettings` instance.
    static func storedIsPillCollapsed(for surface: PillSurface,
                                      defaults: UserDefaults = .standard) -> Bool {
        let map = defaults.dictionary(forKey: pillCollapsedKey) as? [String: Bool] ?? [:]
        return map[surface.collapseGroup.rawValue] ?? false
    }

    static func storedSetPillCollapsed(_ collapsed: Bool, for surface: PillSurface,
                                       defaults: UserDefaults = .standard) {
        var map = defaults.dictionary(forKey: pillCollapsedKey) as? [String: Bool] ?? [:]
        map[surface.collapseGroup.rawValue] = collapsed
        defaults.set(map, forKey: pillCollapsedKey)
    }

    // MARK: - Stream filters (direction / zoom / hidden Clicks) — survive full app relaunch (Task C)
    //
    // The Stream's `side` (Inbound|Outbound), `zoom` (Feed/5-min/30-min/Day) and `hiddenClicks` display
    // filter persist across a kill, mirroring the `storedPillRest` / `pillRest` construction-free idiom.
    // `StreamViewModel.init` seeds from these and writes back on change (the `side` didSet, `setZoom`,
    // `toggleHidden`). Stored as the enum raw values (String / Int) + an array of UUID strings; an absent /
    // un-decodable key falls back to the model's own default (Inbound / Feed / nothing hidden).

    private static let streamSideKey = "stream.side"
    private static let streamZoomKey = "stream.zoom"
    private static let streamHiddenClicksKey = "stream.hiddenClicks"
    private static let streamHeartFilterKey = "stream.heartFilter"
    private static let streamShowHiddenPhotosKey = "stream.showHiddenPhotos"
    private static let streamUnseenFilterKey = "stream.unseenFilter"
    private static let streamZoomGainKey = "stream.zoomGain"
    private static let streamBeansDiagnosticKey = "stream.showBeansDiagnostic"
    private static let streamAutoplayKey = "stream.autoplay"

    /// The default for the Stream grid-autoplay preference (AF72). ON — motion cells autoplay in the grid unless
    /// the user turns it off. An absent key reads as this default.
    static let streamAutoplayDefault = true

    // The Feel values (AF80). Namespaced `feel.*` — they are on-device taste dials, never a server seam and
    // never a protocol value.
    private static let glazeBlurKey = "feel.glazeBlur"
    private static let glazeDimKey = "feel.glazeDim"
    private static let spineHandleWidthKey = "feel.spineHandleWidth"
    private static let spineHandleFillKey = "feel.spineHandleFill"
    private static let spineHandleRimKey = "feel.spineHandleRim"
    private static let spineHandleGlossKey = "feel.spineHandleGloss"
    private static let spineHandleShadowKey = "feel.spineHandleShadow"
    private static let streamsEdgeDurationKey = "feel.streamsEdgeDuration"
    private static let streamsChipFadeKey = "feel.streamsChipFade"
    private static let streamsChipDelayKey = "feel.streamsChipDelay"
    private static let ltMarkerFloorKey = "feel.ltMarkerFloor"

    /// The persisted Stream direction (`StreamSide.rawValue` String). Absent / unrecognised -> `.both`
    /// (item 5 — the merged inbound+outbound feed is the default the direction button rests on). `.both` is a
    /// client display state only; it round-trips through here exactly like the two concrete directions.
    static func storedStreamSide(defaults: UserDefaults = .standard) -> StreamSide {
        guard let raw = defaults.string(forKey: streamSideKey), let s = StreamSide(rawValue: raw) else {
            return .both
        }
        return s
    }
    static func storeStreamSide(_ side: StreamSide, defaults: UserDefaults = .standard) {
        defaults.set(side.rawValue, forKey: streamSideKey)
    }

    /// The persisted Stream zoom level (`StreamZoom.rawValue` Int). Absent / unrecognised -> `.feed` (the
    /// model's default — the actual-photos level). An absent key reads `0` from `integer(forKey:)`, which
    /// IS `.feed`, but guard the decode anyway so an out-of-range stored Int can never crash the rawValue.
    static func storedStreamZoom(defaults: UserDefaults = .standard) -> StreamZoom {
        guard defaults.object(forKey: streamZoomKey) != nil,
              let z = StreamZoom(rawValue: defaults.integer(forKey: streamZoomKey)) else {
            return .feed
        }
        return z
    }
    static func storeStreamZoom(_ zoom: StreamZoom, defaults: UserDefaults = .standard) {
        defaults.set(zoom.rawValue, forKey: streamZoomKey)
    }

    /// AS7 — whether the coarse Stream zoom bridge has EVER been persisted. `storedStreamZoom` reads `.feed` on
    /// an absent key, so its value cannot distinguish a fresh first run (seed 2 across) from a user who has set
    /// a coarse zoom; the key's presence can. Read only by the width-aware zoom seed.
    static func hasStoredStreamZoom(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: streamZoomKey) != nil
    }

    private static let streamColumnsKey = "stream.columns"

    /// AS7 — the persisted EXACT Stream grid column count (how many photos sit across a row). Absent -> nil (no
    /// preference yet — the model then seeds the 2-across first-run default). Unlike `storedStreamZoom` (a coarse
    /// 4-bucket bridge), this is the precise column count the user's last pinch rested on, so a relaunch resumes
    /// at exactly that grid density rather than the nearest coarse bucket.
    static func storedStreamColumns(defaults: UserDefaults = .standard) -> Int? {
        guard defaults.object(forKey: streamColumnsKey) != nil else { return nil }
        return defaults.integer(forKey: streamColumnsKey)
    }
    static func storeStreamColumns(_ columns: Int, defaults: UserDefaults = .standard) {
        defaults.set(columns, forKey: streamColumnsKey)
    }
    /// AS7 — forget the exact column count. A coarse/rung zoom path (the pill segment tap or the legacy snap) set
    /// the size instead, so the coarse `storedStreamZoom` bridge is the fresher intent; clearing this lets the
    /// width-aware seed fall back to that bridge rather than resume a stale pinch column count.
    static func clearStreamColumns(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: streamColumnsKey)
    }

    /// The persisted set of hidden-Click ids (the OFF display-filter pills), stored as an array of UUID
    /// strings under one key. Absent / un-decodable -> empty (nothing hidden — the model's default).
    static func storedStreamHiddenClicks(defaults: UserDefaults = .standard) -> Set<ClickID> {
        guard let data = defaults.data(forKey: streamHiddenClicksKey),
              let raw = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(raw.compactMap(UUID.init(uuidString:)))
    }
    static func storeStreamHiddenClicks(_ clicks: Set<ClickID>, defaults: UserDefaults = .standard) {
        let raw = clicks.map { $0.uuidString }
        defaults.set(try? JSONEncoder().encode(raw), forKey: streamHiddenClicksKey)
    }

    /// The persisted Stream HEART display-filter state (Heart Slice A). Absent -> false (show all — the model's
    /// default). A pure on-device display filter, like the hidden-Click pills; never synced.
    static func storedStreamHeartFilter(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: streamHeartFilterKey)
    }
    static func storeStreamHeartFilter(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: streamHeartFilterKey)
    }

    /// The persisted Stream "show hidden photos" toggle (Row E). Absent -> false (hidden photos stay out of the
    /// timeline). When true, hidden photos reappear dimmed so the user can unhide them. ON-DEVICE ONLY.
    static func storedStreamShowHiddenPhotos(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: streamShowHiddenPhotosKey)
    }
    static func storeStreamShowHiddenPhotos(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: streamShowHiddenPhotosKey)
    }

    /// The persisted Stream UNSEEN display-filter state (notification accumulation #51). Absent -> false
    /// (show all). When true, the feed shows only inbound photos that are still unseen.
    static func storedStreamUnseenFilter(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: streamUnseenFilterKey)
    }
    static func storeStreamUnseenFilter(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: streamUnseenFilterKey)
    }

    static func storedStreamBeansDiagnostic(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: streamBeansDiagnosticKey)
    }

    /// The persisted Stream grid-AUTOPLAY preference (AF72). DEFAULT ON — a user-facing standing preference
    /// (Settings, not the toolbar), globally persisted, survives launches. When OFF, motion cells in the GRID
    /// stop auto-playing (an explicit tap still plays one, and 1-up is unaffected). Because the default is ON,
    /// an ABSENT key must read `true`, so this reads the raw object and only treats a stored `false` as off —
    /// `defaults.bool` alone can't tell "absent" from "stored false".
    static func storedStreamAutoplay(defaults: UserDefaults = .standard) -> Bool {
        (defaults.object(forKey: streamAutoplayKey) as? Bool) ?? streamAutoplayDefault
    }
    static func storeStreamAutoplay(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: streamAutoplayKey)
    }

    // MARK: - Home (family) Click — the self-enrolment target + first-Click idempotency stamp

    /// The persisted **home (family) Click** id PER ACCOUNT. Stored as a `[accountID: clickID]`
    /// string→string map under one key, so adding a second account never adds another UserDefaults
    /// key. Keyed by account so the stamp can never bleed across a sign-out + sign-in as a different
    /// person.
    ///
    /// **What it is (recognition-union spec §8).** The account's family Click — the self-enrolment
    /// target (a freshly-enrolled person is opted into it) and the first-Click idempotency stamp
    /// (`AccountProvisioner.ensureFirstClick` reads it to know it already minted the family Click and
    /// skips a second). A v1 BRIDGE, to be replaced by a server-side list-my-clicks read (backlog).
    ///
    /// **What it is NOT (any more).** It is NO LONGER the camera's recognition context. Recognition
    /// is the premises-scoped UNION of all the photographer's `can_capture` Clicks, computed
    /// automatically (`BackendRosterProvider`), which does not read this store. The UserDefaults KEY
    /// is unchanged (`activeClickIDsByAccount`) so a persisted id survives the rename — only the name
    /// and intent changed. Deliberately simple so it cannot silently mask a divergence (no silent
    /// fallbacks).
    private static let homeClickIDsKey = "activeClickIDsByAccount"

    /// The stored home (family) Click id for an account, or `nil` if none has been minted yet.
    /// Absent / un-decodable map, or a missing account entry, reads back as `nil`.
    static func storedHomeClickID(forAccount accountID: UUID, defaults: UserDefaults = .standard) -> UUID? {
        guard let map = decodeHomeClickMap(defaults),
              let raw = map[accountID.uuidString] else { return nil }
        return UUID(uuidString: raw)
    }

    /// Persist the home (family) Click id for an account (the first-Click stamp + self-enrolment
    /// target). Patches only this account's entry; other accounts' entries are untouched.
    /// Idempotent: re-writing the same id is a no-op in effect.
    static func storeHomeClickID(_ clickID: UUID, forAccount accountID: UUID, defaults: UserDefaults = .standard) {
        var map = decodeHomeClickMap(defaults) ?? [:]
        map[accountID.uuidString] = clickID.uuidString
        defaults.set(try? JSONEncoder().encode(map), forKey: homeClickIDsKey)
    }

    private static func decodeHomeClickMap(_ defaults: UserDefaults) -> [String: String]? {
        guard let data = defaults.data(forKey: homeClickIDsKey),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        return decoded
    }

    // MARK: - Account display name (server-blind names, migration 0027) — the LOCAL plaintext source

    /// The account's OWN display name, PER ACCOUNT, stored as a `[accountID: name]` string→string map
    /// under one key (the same idiom as the home-Click stamp). This is the device-local plaintext
    /// SOURCE the account edits in the "Your name" field — the owner's own datum, exactly like the
    /// local roster holds plaintext names it enrolled. It is sealed (under the vault key for self, and
    /// under each Click group key for co-members) BEFORE any RPC; a plaintext name NEVER leaves the
    /// device. Holding it locally lets the field show the last-saved value across launches and lets
    /// the create-Click / invite flows seal it without a server round-trip. Keyed by account so it
    /// can never bleed across a sign-out + sign-in as a different person.
    private static let displayNamesKey = "displayNamesByAccount"

    /// The stored display name for an account, or `nil` if the account has not set one yet.
    static func storedDisplayName(forAccount accountID: UUID, defaults: UserDefaults = .standard) -> String? {
        guard let map = decodeDisplayNameMap(defaults),
              let name = map[accountID.uuidString], !name.isEmpty else { return nil }
        return name
    }

    /// Persist the display name for an account (the "Your name" field's local source). Patches only
    /// this account's entry; other accounts' entries are untouched. Idempotent in effect.
    static func storeDisplayName(_ name: String, forAccount accountID: UUID, defaults: UserDefaults = .standard) {
        var map = decodeDisplayNameMap(defaults) ?? [:]
        map[accountID.uuidString] = name
        defaults.set(try? JSONEncoder().encode(map), forKey: displayNamesKey)
    }

    private static func decodeDisplayNameMap(_ defaults: UserDefaults) -> [String: String]? {
        guard let data = defaults.data(forKey: displayNamesKey),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        return decoded
    }

    // MARK: - Link-carried PENDING Click name (ITEM 1 — server-blind, on-device)

    /// The friendly Click name carried IN AN INVITE LINK (`&c=`), stashed locally when the user asks to
    /// join, keyed by Click id. Stored as a `[clickID: name]` string→string map under one key (the same
    /// idiom as the home-Click + display-name stamps), so adding more pending joins never adds a
    /// UserDefaults key.
    ///
    /// **Why it exists (ITEM 1).** A PENDING Click (asked-to-join, not yet admitted) holds no group key,
    /// so its name ciphertext can never decrypt — the "Awaiting approval" row would otherwise read the
    /// opaque id-stub `Click 6E6A`. But the invite LINK already told the joiner the real name
    /// (server-blind — the inviter set `&c=` from its own cleartext; see `InviteLinks` / `JoinViewModel.
    /// linkClickName`). Persisting that name at join time lets the pending row render the real name
    /// instead of the stub, with NO server lookup (it never touched our server, so this stays
    /// server-blind). Pruned when the Click resolves a real (decrypted) name — once admitted, the group
    /// key decrypts the canonical name and this local stash is redundant.
    private static let pendingClickNamesKey = "pendingClickNamesByClick"

    /// The locally-stashed link-carried name for a pending Click, or `nil` if none was carried (an old
    /// token-only link, or never joined via a named link). Absent / un-decodable map reads back `nil`.
    static func storedPendingClickName(forClick clickID: UUID, defaults: UserDefaults = .standard) -> String? {
        guard let map = decodePendingClickNameMap(defaults),
              let name = map[clickID.uuidString]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    /// Persist the link-carried Click name for a pending Click (set at join time from
    /// `JoinViewModel.linkClickName`). Patches only this Click's entry; others are untouched. A blank /
    /// whitespace-only name is ignored (we never stash an empty stub). Idempotent in effect.
    static func storePendingClickName(_ name: String, forClick clickID: UUID, defaults: UserDefaults = .standard) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var map = decodePendingClickNameMap(defaults) ?? [:]
        map[clickID.uuidString] = trimmed
        defaults.set(try? JSONEncoder().encode(map), forKey: pendingClickNamesKey)
    }

    /// Drop the stashed pending name for a Click — called once the Click resolves a real decrypted name
    /// (admitted; the group key now serves the canonical name, so the local stash is redundant). A no-op
    /// when there is nothing to drop.
    static func clearPendingClickName(forClick clickID: UUID, defaults: UserDefaults = .standard) {
        guard var map = decodePendingClickNameMap(defaults), map[clickID.uuidString] != nil else { return }
        map[clickID.uuidString] = nil
        defaults.set(try? JSONEncoder().encode(map), forKey: pendingClickNamesKey)
    }

    private static func decodePendingClickNameMap(_ defaults: UserDefaults) -> [String: String]? {
        guard let data = defaults.data(forKey: pendingClickNamesKey),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        return decoded
    }

    // MARK: - Local-roster import stamp (Slice 4 — the ONE-TIME legacy import)

    /// The set of accounts that have already run the one-time "bring my saved people into my Click"
    /// import (Slice 4), persisted PER ACCOUNT in the SAME idiom as the active-Click stamp above: a
    /// JSON-encoded list of account-id strings under a single key, so adding accounts never adds
    /// UserDefaults keys. Keyed by account so the offer is presented once PER account — a sign-out +
    /// sign-in as a different person is still offered the import for their own legacy roster.
    ///
    /// This stamp is set ONLY on a FULLY-successful import run (nothing failed); a partial-failure run
    /// leaves it unset so the user can retry the failed remainder (the writer is idempotent on
    /// `person.id`, so a retry re-sends only what didn't land). It is a plain "already offered + done"
    /// marker — never a silent fallback: with it set, the affordance simply doesn't appear (the people
    /// are in the Click), and re-running enrolment + dual-write is the path for anyone added later.
    private static let importedLocalRosterAccountsKey = "importedLocalRosterAccounts"

    /// Whether the one-time local-roster import has already completed for this account. Absent key /
    /// missing entry / un-decodable list reads back as `false` (NOT yet imported), so a first run is
    /// offered the import.
    static func hasImportedLocalRoster(forAccount accountID: UUID, defaults: UserDefaults = .standard) -> Bool {
        decodeImportedAccounts(defaults).contains(accountID.uuidString)
    }

    /// Stamp the one-time local-roster import as done for this account. Patches only this account's
    /// entry; other accounts' entries are untouched. Idempotent: re-marking is a no-op in effect.
    static func markLocalRosterImported(forAccount accountID: UUID, defaults: UserDefaults = .standard) {
        var accounts = decodeImportedAccounts(defaults)
        accounts.insert(accountID.uuidString)
        defaults.set(try? JSONEncoder().encode(Array(accounts)), forKey: importedLocalRosterAccountsKey)
    }

    private static func decodeImportedAccounts(_ defaults: UserDefaults) -> Set<String> {
        guard let data = defaults.data(forKey: importedLocalRosterAccountsKey),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(decoded)
    }

    #if MYCLICK_DEVELOPER
    /// Construction-time reader for call sites that build the recognition pipeline before an `AppSettings`
    /// instance is in hand (the app root creates the `ViewfinderModel` `@StateObject` alongside settings).
    /// Reads the persisted override straight from `UserDefaults.standard`, falling back to the single
    /// canonical operating point (`Matcher.defaultThreshold`, 0.47) when unset. Dev-only — release builds
    /// never compile this and use the `Matcher.defaultThreshold` constant directly and unchanged.
    static func storedEffectiveMatchThreshold(defaults: UserDefaults = .standard) -> Double {
        if defaults.object(forKey: matchThresholdOverrideKey) == nil { return matchThresholdDevSeed }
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
    #endif

    /// THE ONE PLACE the operating recognition match threshold is resolved (DUPC-7). Every consumer —
    /// `ViewfinderModel.currentThreshold()` (stills + the AF87 live video-threshold closure),
    /// `ViewfinderView.rosterMatchThreshold`, `RingNavShell.ringRosterMatchThreshold` — routes through
    /// here; none of them carries its own flag branch any more. Ungated: the symbol exists in every
    /// build, and the sole remaining `#if MYCLICK_DEVELOPER` for match-threshold resolution lives in its
    /// body. Dev flag present (which includes Release, ADR-0047): the persisted Settings > Developer
    /// slider override via `storedEffectiveMatchThreshold(defaults:)`, seeding `Matcher.defaultThreshold`
    /// when unset. Flag absent (no current build config compiles this branch — verify when an App Store
    /// config drops the flag): the calibrated `RecognitionConfig.default.matchThreshold` constant,
    /// unconditionally. Parity is regression-pinned in `AppSettingsTests`.
    static func operatingMatchThreshold(defaults: UserDefaults = .standard) -> Double {
        #if MYCLICK_DEVELOPER
        return storedEffectiveMatchThreshold(defaults: defaults)
        #else
        return RecognitionConfig.default.matchThreshold
        #endif
    }

    /// Instance delegate to `operatingMatchThreshold(defaults:)`, reading THIS instance's backing suite —
    /// the live per-render read the SwiftUI consumers (`ViewfinderView` / `RingNavShell`) use, so a test
    /// constructing `AppSettings` on a seeded suite observes the same resolution the views do. Value-equal
    /// to the dev-gated `effectiveMatchThreshold`: the `matchThresholdOverride` didSet persists
    /// synchronously and the absent-key seed is the same `matchThresholdDevSeed` on both paths.
    var operatingMatchThreshold: Double { Self.operatingMatchThreshold(defaults: defaults) }
}
