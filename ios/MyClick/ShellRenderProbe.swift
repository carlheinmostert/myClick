// MyClick/ShellRenderProbe.swift
//
// AF99c — the instrument that makes SwiftUI NAME the cause of the ring drag stutter.
//
// WHY THIS AND NOT A FOURTH GUESS. A rhythmic, position-independent stutter while dragging a ring bean handle
// has now survived three confident code-readings: a gesture-code cause (AF52's `@GestureState` move helped, did
// not cure), `MemoryWatchdog` (exonerated — default-OFF on the stuttering build 1919), and the periodic-ticker
// inventory (all four disablers off on build 1921 made it WORSE). Each was a mechanism proposed from reading and
// falsified on glass, so this file deliberately proposes NOTHING. It measures.
//
// THE CLUE IT IS BUILT AROUND. `RingNavShell.beanVerticalOffset`'s doc comment names the mechanism class from
// the last time this was cured: the handle resolves each drag tick off its OWN `@GestureState` "so tracking the
// finger never invalidates this shell's body (the camera plus both overlay surfaces); that whole-shell re-render
// per tick is what made the drag stutter instead of track". The shell wraps ALL THREE surfaces, which is exactly
// why the stutter feels identical on each of them. AF52 removed one source of that per-tick invalidation. If
// another remains, this instrument catches it in the act — and if the shell body is quiet during a drag, that
// kills the whole hypothesis class and the next session looks somewhere else. Either answer is progress; the
// point is that Carl reads it off the glass in one drag instead of anyone reasoning about it again.
//
// WHAT IT REPORTS.
//   * HOW OFTEN `RingNavShell.body` re-evaluates, in a rolling 5-second window, plus the worst one-second burst.
//   * WHO CAUSED IT: every `ObservableObject` the shell observes is subscribed at its `objectWillChange`, which
//     IS the signal SwiftUI invalidates the body on, and the readout ranks them. Re-evaluations with no
//     publisher behind them are reported as "state/parent" — `@State`, the `@Binding`, or an ancestor
//     re-rendering us — which is itself a distinguishing answer.
//   * `Self._printChanges()`, SwiftUI's own change reporting, to the console for property-level detail when a
//     Mac is attached. The on-screen readout is the primary surface precisely because the console is not
//     readable on a device mid-drag.
//
// GUARD: `#if DEBUG`, NOT `#if MYCLICK_DEVELOPER`. `_printChanges()` is private SwiftUI API and must be
// incapable of reaching a shipped build, and `MYCLICK_DEVELOPER` is defined in Release (ADR-0047) so it would
// not stop it. Device installs build `-configuration Debug`, so DEBUG still reaches Carl's iPhone.
//
// COST WHEN OFF (the property the last rig broke). Disarmed, this class subscribes to nothing, schedules
// nothing, publishes nothing and mounts nothing. The shell body's two probe lines collapse to a read of the
// static `armed` Bool. The one live registration — the switch observer — is on
// `AppSettings.diagnosticSwitchDidChange`, a channel posted only when a human flips a switch;
// `NotificationCenter` does work only on `post`, so an idle drag pays nothing for it. That is the exact bug
// this file's own predecessor had: the tick rig's liveness rode `UserDefaults.didChangeNotification`, which
// every defaults write in the app posts on main, so the instrument was one of the costs it was measuring.

#if DEBUG
import SwiftUI
import Combine

@MainActor
final class ShellRenderProbe: ObservableObject {

    static let shared = ShellRenderProbe()

    /// THE HOT-PATH READ, and the reason it is a plain stored `Bool` rather than a `@Published` or a
    /// `UserDefaults` hit: `RingNavShell.body` touches it on EVERY evaluation, including the ones during a drag
    /// that this probe exists to count. It must cost one memory read and nothing else, or the instrument taxes
    /// its own measurement. Kept in sync by `apply()`, which runs only on an actual switch flip.
    private(set) static var armed = false

    /// The rendered readout, or `nil` while disarmed / before the first sample. `ShellRenderReadout` is the ONLY
    /// view that observes this object, so publishing here re-renders that one small label and never the shell —
    /// the shell does not observe the probe, deliberately, or the instrument would invalidate the body it counts.
    @Published private(set) var readout: String?

    /// The rolling window every reported figure is computed over. Five seconds is the length of the drag Carl
    /// is being asked to do, so the number he reads off at the end covers exactly that drag.
    private static let window: CFTimeInterval = 5

    /// Body-evaluation timestamps inside the window, oldest first.
    private var bodyTimes: [CFTimeInterval] = []
    /// `objectWillChange` timestamps inside the window, tagged with the source that fired.
    private var sourceTimes: [(name: String, at: CFTimeInterval)] = []
    /// Body evaluations attributed to no publisher — `@State`, the `@Binding`, or an ancestor re-render.
    private var unattributedTimes: [CFTimeInterval] = []
    /// The source that fired most recently, consumed by the next body evaluation. Nil once consumed, which is
    /// what makes an evaluation with no publisher behind it count as unattributed rather than mis-blamed.
    private var pendingSource: String?
    /// Worst one-second burst since arming — a rhythm that a 5-second average would flatten out.
    private var peakPerSecond = 0

    /// Readout publish throttle. The summary is recomputed from the events themselves (never from a timer — a
    /// stutter hunt does not get to add a periodic tick to the main thread), at most this often.
    private static let publishInterval: CFTimeInterval = 0.5
    private var lastPublish: CFTimeInterval = 0

    private var cancellables: [AnyCancellable] = []
    /// The shell's re-subscription closure, replayed whenever the probe arms. The shell owns the list of things
    /// it observes; the probe owns when to subscribe to them.
    private var binder: ((ShellRenderProbe) -> Void)?
    private var switchObserver: NSObjectProtocol?

    private init() {}

    // MARK: - Lifecycle

    /// Wire the probe up. Idempotent — the shell calls this from `onAppear`, which can run more than once.
    /// `bind` names every `ObservableObject` the shell observes; it is stored and replayed on each arm, so
    /// flipping the switch mid-session subscribes without needing the shell to appear again.
    func activate(bind: @escaping (ShellRenderProbe) -> Void) {
        binder = bind
        if switchObserver == nil {
            switchObserver = NotificationCenter.default.addObserver(
                forName: AppSettings.diagnosticSwitchDidChange, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { ShellRenderProbe.shared.apply() }
            }
        }
        apply()
    }

    /// Re-read the switch and make the probe match it. Idempotent both ways, so a flip of a NEIGHBOURING
    /// diagnostic switch (they share one announcement channel) settles to a compare.
    private func apply() {
        let want = AppSettings.storedShellRenderProbe()
        guard want != Self.armed else { return }
        Self.armed = want
        if want { arm() } else { disarm() }
    }

    /// Arming publishes the ZERO summary, not a "probe armed" placeholder. That matters: the most valuable
    /// outcome of this whole instrument is a drag that produces NO shell re-render, which kills the
    /// whole-shell-invalidation hypothesis. A placeholder would leave "0 renders" and "probe not working"
    /// looking identical on the glass; a rendered zero cannot be misread.
    private func arm() {
        reset()
        binder?(self)
        readout = summary()
    }

    /// Disarm means DROP THE WORK, not hide the readout — the `showPeakMemory` lesson this codebase already
    /// paid for once. Cancelling the subscriptions is what makes "off" cost nothing.
    private func disarm() {
        cancellables.removeAll()
        reset()
        readout = nil
    }

    private func reset() {
        bodyTimes.removeAll(keepingCapacity: true)
        sourceTimes.removeAll(keepingCapacity: true)
        unattributedTimes.removeAll(keepingCapacity: true)
        pendingSource = nil
        peakPerSecond = 0
        lastPublish = 0
    }

    /// Subscribe to one observed object's `objectWillChange` under a human-readable name. Called only from the
    /// shell's `bind` closure, only while armed. `objectWillChange` fires immediately BEFORE the change that
    /// invalidates the body, so the most recent one is attributed to the evaluation that follows.
    ///
    /// THE HONEST LIMIT, stated rather than discovered: that attribution is a HEURISTIC, not a proof. SwiftUI
    /// coalesces invalidations, so when two objects publish inside one runloop turn the second gets the blame
    /// for a body evaluation both contributed to. It is reliable for what it is being asked here — finding the
    /// one publisher that fires RHYTHMICALLY, dozens of times, during a drag — and `_printChanges()` on the
    /// console is the property-level cross-check when a Mac is attached.
    func watch<O: ObservableObject>(_ name: String, _ object: O) {
        guard Self.armed else { return }
        object.objectWillChange
            .sink { _ in
                MainActor.assumeIsolated { ShellRenderProbe.shared.noteSource(name) }
            }
            .store(in: &cancellables)
    }

    // MARK: - Recording

    /// Called from `RingNavShell.body`. THE hot path — one static `Bool` compare when disarmed, and nothing else.
    func noteBodyEvaluation() {
        guard Self.armed else { return }
        let now = CACurrentMediaTime()
        bodyTimes.append(now)
        if let source = pendingSource {
            sourceTimes.append((name: source, at: now))
            pendingSource = nil
        } else {
            unattributedTimes.append(now)
        }
        trim(before: now - Self.window)
        // Walk back from the newest only as far as one second — `bodyTimes` is sorted, so this touches the
        // last second's entries and stops, rather than filtering the whole window on every evaluation.
        var lastSecond = 0
        var i = bodyTimes.count - 1
        while i >= 0, bodyTimes[i] > now - 1 { lastSecond += 1; i -= 1 }
        peakPerSecond = max(peakPerSecond, lastSecond)
        publishIfDue(now)
    }

    /// Called from an observed object's `objectWillChange`. Held (not counted) until the body evaluation it
    /// causes lands, so a publish that SwiftUI coalesces away is not reported as a render.
    private func noteSource(_ name: String) {
        guard Self.armed else { return }
        pendingSource = name
    }

    private func trim(before cutoff: CFTimeInterval) {
        if let i = bodyTimes.firstIndex(where: { $0 >= cutoff }) {
            if i > 0 { bodyTimes.removeFirst(i) }
        } else {
            bodyTimes.removeAll(keepingCapacity: true)
        }
        sourceTimes.removeAll { $0.at < cutoff }
        unattributedTimes.removeAll { $0 < cutoff }
    }

    // MARK: - Readout

    private func publishIfDue(_ now: CFTimeInterval) {
        guard now - lastPublish >= Self.publishInterval else { return }
        lastPublish = now
        readout = summary()
    }

    /// The line Carl reads off the glass. Deliberately plain English — the point of the instrument is that it
    /// answers without needing the brief that produced it.
    private func summary() -> String {
        let renders = bodyTimes.count
        var tally: [String: Int] = [:]
        for entry in sourceTimes { tally[entry.name, default: 0] += 1 }
        if !unattributedTimes.isEmpty { tally["state/parent"] = unattributedTimes.count }
        let ranked = tally
            .sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
            .prefix(3)
        let blame = ranked.isEmpty
            ? "no trigger recorded"
            : ranked.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        return "shell re-rendered \(renders)x in 5s (worst second: \(peakPerSecond))\ncause: \(blame)"
    }
}

// MARK: - The on-screen readout

/// The live readout, mounted by `RingNavShell`. A SEPARATE view on purpose: it is the only thing that observes
/// `ShellRenderProbe`, so a probe publish invalidates this small label and NEVER the shell body — an instrument
/// that re-rendered the view it counts would manufacture its own signal.
///
/// Renders literally nothing while disarmed (`readout == nil`), so an un-armed build carries a view that
/// evaluates once to `EmptyView` and is never invalidated again.
struct ShellRenderReadout: View {
    @ObservedObject private var probe = ShellRenderProbe.shared

    var body: some View {
        if let readout = probe.readout {
            Text(readout)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(.black.opacity(0.72)))
                .allowsHitTesting(false)
                .accessibilityIdentifier("shell-render-readout")
        }
    }
}
#endif
