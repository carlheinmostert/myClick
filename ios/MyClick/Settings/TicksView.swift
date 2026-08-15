// MyClick/Settings/TicksView.swift
import SwiftUI

#if MYCLICK_DEVELOPER

// MARK: - TicksView — one switch per periodic ticker, so the stutter names itself (AF99b)

/// The dev "Ticks" screen: an A/B rig for a rhythmic, position-independent stutter felt while dragging a ring
/// bean handle — present at BOTH slow and fast drag speeds, and reported the same on all three ring surfaces.
///
/// WHAT THAT SIGNATURE MEANS, AND WHY THIS IS NOT A THIRD GUESS. A cost that scaled with drag speed would be
/// per-sample work; a cost that moved with position would be layout. Neither matches. A beat that holds its
/// rhythm regardless of what the finger does is a PERIODIC tick landing on the main thread mid-gesture. Two
/// candidate mechanisms have already been blamed, fixed and falsified on device — most recently `MemoryWatchdog`,
/// which turned out to be default-OFF on the stuttering build and therefore never scheduled at all. Guessing a
/// third mechanism and "fixing" it would repeat the pattern that has now cost two rounds.
///
/// So this screen is an INSTRUMENT, not a fix. Every periodic ticker in the tree gets one switch, defaulting ON
/// (exactly today's behaviour) and DISARMING that one ticker when flipped. Carl drags a bean handle, flips one
/// switch, drags again. The culprit names itself, in one session, with no build in between. It is the same shape
/// as the two instruments that have already settled arguments analysis could not: his own zero-build A/B, and the
/// Feel / watchdog dev toggles.
///
/// THE RULE EVERY SWITCH HERE OBEYS. Off STOPS THE WORK — it cancels or never schedules the timer — rather than
/// hiding the output. This is the retired `showPeakMemory` lesson exactly: that toggle gated the readout while
/// the sampler kept sampling, so "off" measured nothing, because a tick body that early-returns has already paid
/// for the wakeup that called it. Each switch is therefore consulted at the SCHEDULING point, never inside a tick.
///
/// AND EVERY SWITCH IS LIVE. A flip takes effect mid-session, with no relaunch — the instruments that own a
/// long-lived timer re-read the switch on `AppSettings.diagnosticSwitchDidChange`, and the ones armed
/// per-gesture re-read it at the next gesture. Liveness is the whole point here: the question is "does the
/// stutter change under my finger", which a next-launch preference could not answer.
///
/// AF99c — THAT LIVENESS USED TO COST SOMETHING, AND THAT IS WHY THIS SCREEN LIED ONCE. The observers watched
/// `UserDefaults.didChangeNotification`, which fires on EVERY defaults write anywhere in the app, on main. A
/// dragged bean handle persists its height; the pill persists its rest position. So the rig was adding
/// main-thread work to the drag it was measuring, which is the honest explanation for "all four off felt WORSE"
/// on build 1921. They now watch a channel posted only when a switch is actually flipped, so an idle drag pays
/// nothing — and the numbers this screen produces mean what they say.
///
/// AND THE SWITCHES ARE NO LONGER THE WHOLE STORY. Elimination narrows; it does not name. The "Shell render
/// probe" section above is the instrument that names — see `ShellRenderProbe`.
///
/// NOTHING HERE CHANGES PRODUCTION. Every default is ON, seeded from the `AppSettings.tick*Default` constants
/// this screen also displays, so an untouched install behaves bit-identically to the build before this rig.
///
/// WHAT IS DELIBERATELY ABSENT, and why a switch would have wasted an A/B round rather than earned one:
///   * the two memory HUDs (`ViewfinderView`, `LightTableView`) and the `MemoryWatchdog` sampler behind them —
///     ALREADY one switch, "Memory watchdog", and already default OFF. That is the exonerated suspect.
///   * `ShutterFeedbackRig`'s 10 Hz `Timer.publish` — constructed only under the `-ShutterFeedbackRig` launch
///     argument, which a device install cannot pass. It is not running on the build that stutters.
///   * the recording countdown HUD's 1 Hz `TimelineView` — mounted only while a video is actually recording.
///   * the premises editor's 0.5 s GPS-fix poll and the Clicks hub's 60 s clock — each mounted only on its own
///     screen, neither of which is up while a ring bean handle is being dragged.
struct TicksView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        List {
            howSection
            instrumentSection
            ticksSection
        }
        .translucentCardList()
        .navigationTitle("Ticks")
    }

    /// AF99c — the INSTRUMENT, above the switches, because it answers the question the switches only narrow.
    /// `#if DEBUG` inside a `#if MYCLICK_DEVELOPER` file: the probe calls `_printChanges()`, private SwiftUI
    /// API, so it must be incapable of compiling into a shipped Release — and MYCLICK_DEVELOPER ships in
    /// Release (ADR-0047), so it is not a sufficient guard. Device installs are `-configuration Debug`, so the
    /// row is present on Carl's iPhone and absent from anything that could reach the App Store.
    @ViewBuilder private var instrumentSection: some View {
        #if DEBUG
        Section {
            FeelToggle(title: "Shell render probe", isOn: $settings.shellRenderProbe,
                       defaultValue: AppSettings.shellRenderProbeDefault,
                       identifier: "dev-shell-render-probe")
            caption("Turn this on, go to any ring surface and drag a bean handle for about five seconds, then let go. A small black readout at the top of the screen tells you how many times the shell redrew in the last five seconds, the worst single second, and WHAT caused it. The number freezes when you stop dragging, so lift your finger and read it off. Turn it back off when you are done.")
            caption("If the count is near zero while you drag, the whole-screen redraw is NOT the stutter and the next look goes elsewhere. If it is high and rhythmic, the name after \"cause:\" is the thing to open next.")
        } header: {
            Text("The instrument")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Off it subscribes to nothing and counts nothing. Debug builds only.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
        #endif
    }

    /// The recipe, on the screen it belongs to — so the rig can be run without the brief that produced it.
    private var howSection: some View {
        Section {
            caption("Open a ring surface and drag a bean handle until you can feel the beat. Come back here, turn ONE switch off, and drag again. If the beat goes, that ticker is the culprit; if it does not, turn it back on before trying the next one. The four tickers are on by default, which is exactly how the app ships — an off switch is a deliberate deviation, and each row says so. (The viewfinder obscure probe at the bottom is the one exception: it is a measuring tool you arm, so it ships off.)")
            caption("Off genuinely stops the timer, not just its readout, and every switch applies immediately — you do not need to relaunch between tries.")
        } header: {
            Text("How to use this")
                .onFrostedBackdrop(.header)
        }
        .cardSurface()
    }

    private var ticksSection: some View {
        Section {
            // PRIME SUSPECT. Unlike the watchdog — whose timer runs on a private queue and publishes nothing —
            // this one is a `DispatchSourceTimer` on the MAIN queue, and every tick calls back into the view
            // model to republish `@Published` state, which invalidates SwiftUI. Its ~1 Hz CoreMotion feed rides
            // the same switch, because disarming half an instrument only half-answers the A/B.
            FeelToggle(title: "ViewTime sampler", isOn: $settings.tickViewTimeSampler,
                       defaultValue: AppSettings.tickViewTimeSamplerDefault,
                       identifier: "tick-viewtime-sampler")
            caption("The Stream's attention clock: once a second it adds up which photos are on screen, and once a second it reads the accelerometer to notice the phone lying flat. Both run on the main thread and each tick republishes state the Stream redraws from. Off stops both. The suspect to try first.")

            // Found during the sweep, not on the original candidate list. A `.common`-mode display link is the
            // exact property that made the OLD main-runloop watchdog land inside drags: `.common` includes the
            // tracking mode, so it fires WHILE A FINGER IS DOWN.
            FeelToggle(title: "Light Table modal watcher", isOn: $settings.tickLightTableModalLink,
                       defaultValue: AppSettings.tickLightTableModalLinkDefault,
                       identifier: "tick-lighttable-modal-link")
            caption("Four times a second, the Light Table checks whether a sheet or dialog is covering it, so taps do not fall through to the photos behind. It is wired to keep firing while your finger is down. Off stops the check — while it is off the Light Table can hold a stale answer about whether a sheet is open, so turn it back on when you are done.")

            FeelToggle(title: "Stream gesture perf probe", isOn: $settings.tickStreamPerfProbe,
                       defaultValue: AppSettings.tickStreamPerfProbeDefault,
                       identifier: "tick-stream-perf-probe")
            caption("A measuring tool that starts on every Stream grid scroll and every pinch: it watches each frame for dropped ones and writes a summary line to a file when the gesture ends. It was meant to be temporary and is still armed on every gesture. Off means it never starts.")

            FeelToggle(title: "Stream paint auto-scroll", isOn: $settings.tickStreamAutoScroll,
                       defaultValue: AppSettings.tickStreamAutoScrollDefault,
                       identifier: "tick-stream-autoscroll")
            caption("While you sweep a finger to select photos and hold it near the top or bottom edge, a repeating timer creeps the feed along so the sweep can reach past one screenful. It only exists during that sweep. Off means the sweep stays put instead of creeping.")

            // Unlike the four disablers above, this is a permanent measuring instrument you ARM, so it
            // deliberately defaults OFF (Carl's ruling 2026-08-15 — armed, it writes a line per ~5 s of
            // open camera, which is not an acceptable resident cost on TestFlight phones).
            FeelToggle(title: "Viewfinder obscure cost probe", isOn: $settings.tickObscureCostProbe,
                       defaultValue: AppSettings.tickObscureCostProbeDefault,
                       identifier: "tick-obscure-cost-probe")
            caption("A measuring tool for the live camera: while the camera is open it times what each frame pays to blur strangers — the whole frame, the blur composite, the full recognition pass, and the two full-frame bitmaps underneath — and writes a summary line to a file every five seconds. The one switch here that ships OFF: turn it on for a measurement, read the file, turn it off again.")
        } header: {
            Text("Periodic tickers")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Each switch turns off one repeating timer — the work itself, not just what it shows. The four tickers are on by default, which is how the app ships; the viewfinder probe is the deliberate exception and ships off.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
    }

    /// The same quiet footnote weight `SettingsView.devCaption` uses, so a Ticks row reads identically to a
    /// Developer row. Duplicated rather than hoisted because `devCaption` is a private member of that view;
    /// one small helper is cheaper than widening its surface for a second caller.
    @ViewBuilder private func caption(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .onFrostedBackdrop(.body)
    }
}

#endif
