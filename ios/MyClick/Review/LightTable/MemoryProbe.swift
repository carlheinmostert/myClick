#if DEBUG
import Foundation
import Darwin

/// THE FOOTPRINT PROBE for the rig (issue #153 item 14, Lane A — the Jetsam fix instrumentation).
///
/// WHY THIS EXISTS. The handle-drag memory bug killed the app via Jetsam, not via a catchable exception: under a
/// continuous gesture the re-obscure allocated a fresh full-res CGImage every `onChanged` tick and the buffers
/// piled at finger speed until the OS executed the process (device JetsamEvent 2026-06-11, MyClick rpages
/// ~1.7GB). A unit test can pin the PURE deferral law (`MarkerDrag.shouldReObscure`) and the obscure-invocation
/// COUNT (`ObscureInvocationCounter`), but only a live footprint reading proves the fix holds end-to-end on the
/// rig: outline tracked across many ticks, the heavy pipeline ran once, and the peak resident footprint stayed
/// sane. This is that reading — `task_vm_info.phys_footprint`, the same number Jetsam scores against.
///
/// NUMBERS ONLY (never image content — privacy law), DEBUG + rig only. It is a passive reader: it allocates
/// nothing of consequence and never mutates app state, so sampling it mid-drag does not perturb the footprint
/// it measures. Note how narrow that claim is: FOOTPRINT-NEUTRAL IS NOT THE SAME AS FREE. `task_info` is one
/// Mach trap and genuinely cheap, but whoever calls it still pays for it, and a caller that reads the footprint
/// honestly can still tax FEEL by occupying the main thread — see `MemoryWatchdog`, which did precisely that for
/// months while this family of doc comments insisted it could not. (Real cost, since moved off main; NOT the
/// drag stutter, which persisted on build 1919 with the watchdog off. The exoneration is on that class.) Any
/// thread may read: the Mach call takes `mach_task_self_`, so it reads the TASK and returns the same number
/// from anywhere.
enum MemoryProbe {
    /// The process's current physical footprint in BYTES — `task_vm_info.phys_footprint`, the exact metric the
    /// kernel's Jetsam scorer reads. Returns `nil` if the Mach call fails (the probe stays honest: no reading
    /// rather than a fabricated zero). The rig samples this before a synthetic handle drag and at its peak, and
    /// asserts the delta stays within a sane band (a per-tick re-obscure would balloon it; the deferred path
    /// holds it near the single-render cost).
    static func physFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    /// The same reading in megabytes (binary MB) for human-readable rig logs / assertions. `nil` when the Mach
    /// call fails. Pure conversion — `bytes / 1024 / 1024` — kept here so callers don't re-derive the divisor.
    static func physFootprintMB() -> Double? {
        physFootprintBytes().map { Double($0) / 1024 / 1024 }
    }
}

/// THE PURE PEAK-TRACKING LOGIC for the session memory watchdog (wave-suspend-detect — the measurement
/// instrument). A tiny value type so the "peak only ever goes UP, a reset lowers it to the current footprint"
/// invariant can be unit-tested with NO timer, NO Mach call, and NO file IO — the watchdog below owns the
/// timer + persistence and defers the actual accounting to this. `mb` is binary MB (the unit `MemoryProbe`
/// reports), but the type is unit-agnostic: it only ever compares and stores the number it is handed.
struct MemoryPeakTracker: Equatable {
    /// The highest footprint seen since construction or the last `reset`. Read by the Settings readout.
    private(set) var peakMB: Double

    /// Seed the peak from the current footprint (typically the launch reading), so the first persisted value
    /// is honest rather than a fabricated zero.
    init(seed: Double = 0) {
        self.peakMB = seed
    }

    /// Record one footprint sample. The peak RISES to `mb` when `mb` is higher; a lower (or equal) sample
    /// leaves the peak untouched — the whole point is to remember the worst moment, which on a real run is
    /// the burst that Jetsam scores against. Returns true iff the peak actually changed (so the watchdog can
    /// skip a redundant file write).
    @discardableResult
    mutating func record(_ mb: Double) -> Bool {
        guard mb > peakMB else { return false }
        peakMB = mb
        return true
    }

    /// Reset the tracked peak DOWN to the current footprint (the Settings "Reset" button). The peak can only
    /// be lowered here — deliberately, so the developer can clear a stale high-water mark and start a fresh
    /// measurement from now. Unlike `record`, this assigns unconditionally (it may lower the peak).
    mutating func reset(to currentMB: Double) {
        peakMB = currentMB
    }
}

/// THE SESSION MEMORY WATCHDOG (wave-suspend-detect — the measurement instrument that finally lets the LIVE,
/// camera-on memory effect be measured, not just the synthetic `CaptureBurstProbe`).
///
/// WHAT IT DOES, WHEN ARMED. Samples `MemoryProbe.physFootprintMB()` (the `phys_footprint` metric Jetsam
/// scores) on a ~0.5s timer, tracks the SESSION PEAK via `MemoryPeakTracker`, and PERSISTS the peak to a small
/// JSON file in Documents on every change — so the value SURVIVES a Jetsam kill: after a crash, the
/// last-written peak is still readable on the next launch (the watchdog re-loads it at construction, so a
/// kill's high-water mark is not lost). `ViewfinderModel` calls `start()` at app launch.
///
/// IT IS NOT UNCONDITIONAL, AND THE GATE IS ON THE WORK. The Settings > Developer "Memory watchdog" toggle
/// (`AppSettings.memoryWatchdog`, DEFAULT OFF) decides whether the timer is SCHEDULED AT ALL — not whether its
/// output is displayed. `start()` honours it and keeps honouring it as it flips, so arming and disarming are
/// live. Disarmed, this class costs one construction (a file read and one Mach call) and nothing else: no
/// wakeups, no VM walks, no writes. That distinction is the whole point — an earlier design gated only the
/// viewfinder READOUT (`showPeakMemory`), which left the sampler running for everyone forever in order to
/// serve a HUD that was off by default. An off switch for the picture is not an off switch.
///
/// NUMBERS ONLY (never image content — privacy law), DEBUG only. A developer measurement aid surfaced
/// read-only in Settings > Developer, with a Reset button. The whole file is `#if DEBUG`, so none of what
/// follows ever shipped.
///
/// WHAT THIS DOC USED TO CLAIM, AND WHY THAT SENTENCE COST A DAY. It read: "The timer reads one number and
/// compares it; it allocates nothing of consequence, so the watchdog cannot itself perturb the footprint it
/// measures." Every clause about FOOTPRINT was true, and the sentence was still the reason nobody suspected
/// this file. A tick does far more than read one number: every 4th tick (~2s, `breakdownWriteEveryNTicks`) it
/// walks the ENTIRE VM map via `MemoryBreakdown.snapshot()` — one Mach trap per region, to the end of the
/// address space, which in a camera + Metal + CoreImage app is hundreds to thousands — then encodes
/// pretty-printed JSON and writes it synchronously. None of that perturbs the footprint. It taxed FEEL.
///
/// The channel was main-thread occupancy, NOT a re-render. This class is a plain `final class`: no
/// `ObservableObject`, no `@Published`, no `objectWillChange`. It invalidates no SwiftUI view — every consumer
/// reads it imperatively inside a `Text(...)`. There is no publish -> observe -> invalidate path to find, so
/// hunting one is chasing a ghost. The sampler simply sat on the main runloop in `.common` mode, which includes
/// `UITrackingRunLoopMode` — the mode main is in while a finger is down — and blocked head-of-line against an
/// 8.3ms frame budget. It now ticks on a private serial `.utility` queue (see `start()`): it costs a background
/// thread's time and none of the frame budget.
///
/// AND YET THIS CLASS WAS NOT THE STUTTER. Build 1919 settled it: the watchdog was default-OFF — nothing
/// scheduled, no wakeups, no VM walks — and the drag stuttered exactly as before. So everything above stands as
/// a description of real main-thread work that was worth moving off main and worth putting behind a switch, and
/// NONE of it stands as a diagnosis. Read the paragraphs above as "this was doing more than its doc admitted",
/// never as "this is why the drag stuttered" — that inference is what the measurement rules out. The stutter's
/// actual cause was in the drag itself (a `.local` coordinate space beneath the offset the drag drives; see
/// `PeanutHandle.dragCoordinateSpace`), not in any instrument observing it.
final class MemoryWatchdog {
    /// The shared instance the Settings readout reads and the app root starts. Lazily created on first
    /// access (the app root touches it at launch); a single watchdog per process is correct — there is one
    /// process footprint to measure.
    static let shared = MemoryWatchdog()

    /// The fixed filename written into Documents, so the persisted peak is found again on the next launch.
    /// Carries BOTH the peak number AND the at-peak VM-category breakdown (wave-membreakdown), so a Jetsam
    /// kill leaves the breakdown that explains the kill readable on relaunch.
    static let filename = "memory-peak.json"

    /// The companion file holding the CURRENT (latest-tick) VM-category breakdown (wave-membreakdown). After a
    /// rapid-fire burst + delete that does NOT crash, this file shows the still-stuck breakdown live — pulled
    /// off-device with `devicectl ... copy from` without a profiler. Rewritten periodically (see
    /// `breakdownWriteEveryNTicks`), not every tick, to keep the cost negligible.
    static let currentBreakdownFilename = "memory-current-breakdown.json"

    /// How often the watchdog samples the footprint. NOT "cheap (one Mach call + a compare) ... without
    /// measurable cost", as this line claimed for months. The bare footprint read is indeed one Mach trap, but
    /// every 4th tick (`breakdownWriteEveryNTicks`, ~2s of wall clock) adds a whole-VM-map walk + JSON encode +
    /// synchronous atomic write, and any new peak adds the same again. That is affordable only because the tick
    /// no longer runs on main (see `start()`); on main it was a periodic frame-budget hit, taken during drags
    /// among everything else — a real cost, but not the drag stutter (see the exoneration on the class doc).
    /// 0.5s remains fine-grained enough to catch a burst's peak.
    private let sampleInterval: TimeInterval = 0.5

    /// How many top categories the at-peak and current breakdowns persist. ~8 is enough to capture the
    /// dominant image/GPU buckets plus a couple of trailing lines, while staying a tiny JSON.
    private let breakdownTopN = 8

    /// Write the CURRENT breakdown every Nth tick rather than every tick — the VM walk is one Mach trap PER VM
    /// REGION until the address space ends (hundreds to thousands here, NOT the "few dozen Mach round-trips"
    /// this line used to assert; that unverified number is what made a per-2s main-thread call look free), plus
    /// a JSON encode and a synchronous atomic write. The current breakdown only needs to be roughly live — a
    /// stuck pile after a burst sits there for as long as the app is foregrounded. At 0.5s/tick, every 4th
    /// tick is ~2s.
    private let breakdownWriteEveryNTicks = 4

    /// Tick counter for the periodic current-breakdown write. Touched only on `queue` (the sampler's own serial
    /// queue), which is single-threaded, so it needs no lock of its own.
    private var tickCount = 0

    private var tracker: MemoryPeakTracker

    /// The sampler's timer — GCD's own periodic primitive rather than a `Timer` on the main runloop. The
    /// distinction IS this file's fix; `start()` carries the reasoning. NON-NIL IFF THE WATCHDOG IS ARMED:
    /// disarming CANCELS the source and drops it, rather than leaving it scheduled over a `sample()` that
    /// early-returns — a skipped body still pays for every wakeup, which is the cost the switch exists to
    /// remove. TOUCHED ONLY ON `queue` (`startTimerOnQueue` / `stopTimerOnQueue`), since a live toggle can
    /// arrive on any thread.
    private var timer: DispatchSourceTimer?

    /// The notification registration that makes the toggle LIVE — flipping the switch in Settings arms or
    /// disarms the sampler with no relaunch.
    ///
    /// AF99c CORRECTED THE CHANNEL. This watched `UserDefaults.didChangeNotification`, justified above as
    /// harmless because the handler was trivial. That reasoning was wrong in the way that matters here: the
    /// notification fires for EVERY defaults key (a pill drag writes its rest position on every tick), it is
    /// delivered synchronously on the writing thread — which for UI writes is MAIN — and "trivial" main-thread
    /// work is exactly what a stutter hunt cannot afford to add. Three instruments made the same registration,
    /// which is why the tick rig read WORSE with everything disabled. It now watches
    /// `AppSettings.diagnosticSwitchDidChange`, posted only by `AppSettings.setDiagnosticSwitch` — i.e. only
    /// when a human flips a switch. `AppSettings` still needs no knowledge that this class exists, and no
    /// writer can arm the watchdog without the watchdog noticing, because that funnel is the only writer.
    ///
    /// Touched only on `queue`. Never unregistered: `shared` is a process-lifetime singleton and `private init`
    /// makes another instance impossible, so there is no deinit to remove it from.
    private var settingObserver: NSObjectProtocol?

    /// The private serial queue the sampler ticks on, and the ONLY queue that writes either JSON file. Serial
    /// is load-bearing twice over. It keeps the sampler off main (the fix). And it orders the sampler's write
    /// against `reset()`'s write: `.atomic` prevents a TORN file but not last-writer-wins, and before the move
    /// off main those two writers only avoided each other by both happening to be on main — the serialisation
    /// was accidental, and moving the tick off main without this queue would have converted it into a race.
    /// `.utility` because a diagnostic sampler must never contend with the camera or the render path for CPU.
    private let queue = DispatchQueue(label: "app.myclick.memory-watchdog", qos: .utility)

    /// Serialises the TRACKER across the sampler queue and the Settings reset / readout (main). This guards the
    /// tracker ONLY — never the files. `queue` is what orders those.
    private let lock = NSLock()

    /// One persisted category line — a name and its resident MB. Numbers only (no image content). Shared by
    /// both the at-peak and current-breakdown files.
    private struct PersistedCategory: Codable {
        let name: String
        let mb: Double
    }

    /// The persisted peak shape — the peak number, a timestamp, the total resident at peak, and the top-N VM
    /// category breakdown AT THE MOMENT OF THE PEAK (wave-membreakdown). The breakdown is what survives a
    /// Jetsam kill: on the next launch the file still shows which bucket (IOSurface / CoreImage / malloc /
    /// CGImage ...) held the footprint when the kill scored, localising the leak. `breakdown` is optional so an
    /// older file written before this field existed still decodes.
    private struct Persisted: Codable {
        let peakMB: Double
        let updatedAt: String
        var totalResidentMB: Double?
        var breakdown: [PersistedCategory]?
    }

    /// The persisted CURRENT-breakdown shape (wave-membreakdown) — the latest-tick footprint, total resident,
    /// timestamp, and top-N category breakdown. Read after a burst + delete that did NOT crash to see the
    /// still-stuck breakdown. Numbers only.
    private struct PersistedCurrent: Codable {
        let footprintMB: Double
        let totalResidentMB: Double
        let updatedAt: String
        let breakdown: [PersistedCategory]
    }

    private init() {
        // Re-load any peak persisted by a PREVIOUS session (possibly one Jetsam killed): the high-water mark
        // a crash produced must not be lost on relaunch. Seed the tracker from the larger of that stored peak
        // and the current footprint, so a fresh launch starts honest either way.
        let stored = Self.loadPersistedPeak() ?? 0
        let current = MemoryProbe.physFootprintMB() ?? 0
        self.tracker = MemoryPeakTracker(seed: max(stored, current))
    }

    /// ARM the watchdog: honour the Settings > Developer "Memory watchdog" switch from now on, and keep
    /// honouring it as it flips. Idempotent — a second call re-applies the switch and registers nothing twice
    /// (the app root may touch `shared` more than once). `ViewfinderModel` calls this once at launch.
    ///
    /// THIS IS NOT "BEGIN SAMPLING". With the switch OFF — its default — arming schedules NOTHING and the
    /// process carries no sampler at all. The old shape started the timer unconditionally here and let a
    /// separate toggle decide whether anyone LOOKED at the result, which is how a diagnostic nobody had
    /// enabled still spent two wakeups a second (and, before the move off main, two frame-budget hits a
    /// second) in every session for months. The switch now reaches the work: `stopTimerOnQueue` cancels the
    /// source rather than letting `sample()` return early, because a body that early-returns has already paid
    /// for the wakeup that called it.
    ///
    /// LIVE, VIA THE DIAGNOSTIC-SWITCH CHANNEL. Registering the observer here (rather than only reading the
    /// switch once) is what makes the flip take effect without a relaunch — see `settingObserver`.
    func start() {
        // The whole lifecycle — `settingObserver` and `timer` — is confined to `queue`, so `start()` is safe
        // from any thread and the toggle's notification (which arrives on whichever thread wrote the key)
        // cannot race the launch call. `queue` is serial, so this block and every later `applyEnabledSetting`
        // are ordered against each other by construction, with no lock of their own.
        queue.async { [weak self] in
            guard let self else { return }
            if self.settingObserver == nil {
                self.settingObserver = NotificationCenter.default.addObserver(
                    forName: AppSettings.diagnosticSwitchDidChange, object: nil, queue: nil
                ) { [weak self] _ in self?.applyEnabledSetting() }
            }
            self.applyEnabledSettingOnQueue()
        }
    }

    /// Re-read the switch and make the sampler match it. Safe from ANY thread — it only hops to `queue`, where
    /// the timer lives. This is the notification handler, so it runs on whatever thread wrote a defaults key.
    private func applyEnabledSetting() {
        queue.async { [weak self] in self?.applyEnabledSettingOnQueue() }
    }

    /// The switch, applied. Both arms are idempotent, so a flip of a NEIGHBOURING diagnostic switch (they share
    /// one channel) settles to a compare. CALL ONLY FROM `queue`.
    private func applyEnabledSettingOnQueue() {
        if AppSettings.storedMemoryWatchdog() { startTimerOnQueue() } else { stopTimerOnQueue() }
    }

    /// Schedule the sampler. Idempotent. CALL ONLY FROM `queue` — it mutates `timer`.
    ///
    /// WHY A `DispatchSourceTimer` AND NOT A `Timer`. This was `Timer(timeInterval:repeats:)` +
    /// `RunLoop.main.add(t, forMode: .common)`, and the `.common` was deliberate — "so it keeps firing during
    /// scrolling". But `.common` includes `UITrackingRunLoopMode`, the mode the runloop is in WHILE A FINGER IS
    /// DOWN, so the tick's VM walk + JSON encode + synchronous atomic write landed on main during exactly the
    /// drags it was supposed to be an innocent bystander to.
    ///
    /// The obvious repair — drop `.common` — is WORSE than the bug. The sampler would fall silent during
    /// tracking, which is when a memory burst peaks: it would break the instrument to save the frame. A GCD
    /// timer on a private queue has no runloop mode at all, so it keeps firing during tracking AND stops
    /// coalescing (a main-runloop `Timer` silently drops ticks whenever main is busy — it was missing the very
    /// moments it exists to catch). Strictly better on both axes, and it is the framework's own periodic
    /// primitive rather than a hand-rolled scheduler. The METRIC IS UNCHANGED: the Mach calls take
    /// `mach_task_self_`, so they read the task and are identical from any thread. The VM walk was always a torn
    /// read anyway — the camera queue, CoreImage and the video worker all allocate concurrently — so going
    /// off-main adds one more mutator to an already-non-atomic read rather than breaking a guarantee.
    ///
    /// THE ONE ACCEPTED TRADE (founder-approved): an at-peak breakdown is now snapshotted a moment (sub-ms)
    /// after the read that detected the peak, rather than in the same main-thread turn. The PEAK NUMBER — the
    /// thing Jetsam actually scores — is unaffected; only the explanatory breakdown drifts by that sliver.
    private func startTimerOnQueue() {
        guard timer == nil else { return }
        persistArmPeakIfHigher()
        let t = DispatchSource.makeTimerSource(queue: queue)
        // Leeway lets the kernel align this wakeup with others it already has to make (battery). It shifts a
        // tick by up to 100ms; it never DROPS one, which is the only property a peak-catcher needs.
        t.schedule(deadline: .now() + sampleInterval, repeating: sampleInterval, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.sample() }
        // A fresh source is born SUSPENDED, so this `resume()` is the one that starts it. It is also the ONLY
        // resume this class ever issues, which is what keeps the lifecycle safe: `startTimerOnQueue` is
        // guarded on `timer == nil`, so a source is created, resumed once, and never resumed again.
        t.resume()
        timer = t
    }

    /// Stop the sampler DEAD — no wakeups, no VM walks, no writes. Idempotent. CALL ONLY FROM `queue`.
    ///
    /// THE `DispatchSourceTimer` CONTRACT, WHICH IS SHARP. `cancel()` + drop is the only safe disarm here, and
    /// the two adjacent shapes both crash libdispatch rather than misbehave quietly: releasing a SUSPENDED
    /// source traps ("BUG IN CLIENT OF LIBDISPATCH: Release of a suspended object"), and an unbalanced
    /// `resume()` on an already-running source traps too. Both are avoided by never suspending: this class
    /// resumes exactly once per source (in `startTimerOnQueue`, under the `timer == nil` guard) and disarms by
    /// cancelling. A cancelled source is spent — it cannot be re-scheduled — so re-arming builds a NEW one,
    /// which is why `timer` is nil'd here rather than parked for reuse.
    private func stopTimerOnQueue() {
        timer?.cancel()
        timer = nil
    }

    /// The current session peak in binary MB, for the Settings readout.
    var peakMB: Double {
        lock.lock(); defer { lock.unlock() }; return tracker.peakMB
    }

    /// The LIVE current footprint in binary MB (read fresh, one Mach call). Paired with `peakMB` in the HUD
    /// as "current / peak": if `current` keeps climbing and never falls between shots, the growth is a real
    /// retained-per-photo leak (not a transient spike the peak merely caught).
    var currentMB: Double { MemoryProbe.physFootprintMB() ?? 0 }

    /// The LIVE current VM-category breakdown (wave-membreakdown), walked fresh. Used by the Settings >
    /// Developer readout so the leak's category ("IOSurface 1180 MB / malloc 240 MB / CoreImage 95 MB ...") is
    /// visible on-device without a profiler. A fresh walk, not the persisted snapshot, so the readout's Refresh
    /// shows the current state. Numbers only.
    var currentBreakdown: MemoryBreakdown.Snapshot { MemoryBreakdown.snapshot() }

    /// One at-peak VM-category line for the Settings readout (name + binary MB). Mirrors what is persisted to
    /// `memory-peak.json` — numbers only, no image content.
    struct PeakBreakdownLine: Equatable, Identifiable {
        let name: String
        let mb: Double
        var id: String { name }
    }

    /// The VM-category breakdown captured AT THE SESSION PEAK — read back from the persisted `memory-peak.json`
    /// (so it survives a Jetsam kill and is identical to the file pulled off-device with devicectl). THIS is the
    /// breakdown that EXPLAINS the `peakMB` number, unlike `currentBreakdown`, which is a fresh live walk of the
    /// present (often-idle, post-relaunch) moment and so ranks completely differently. Returns [] when no peak
    /// file exists yet. The companion `peakTotalResidentMB` is the all-regions resident total at that peak.
    func peakBreakdown() -> [PeakBreakdownLine] {
        (Self.loadPersisted()?.breakdown ?? []).map { PeakBreakdownLine(name: $0.name, mb: $0.mb) }
    }

    /// The all-regions resident total (binary MB) captured at the session peak, as persisted. 0 if no peak file.
    func peakTotalResidentMB() -> Double { Self.loadPersisted()?.totalResidentMB ?? 0 }

    /// Reset the tracked peak DOWN to the current footprint (the Settings "Reset" button) and rewrite the
    /// file, so a stale high-water mark is cleared and a fresh measurement starts from now.
    ///
    /// The tracker mutation stays SYNCHRONOUS on the caller (main) so the Settings readout reflects the reset
    /// the instant the button is tapped; only the file write hops to `queue`, where it is ordered against the
    /// sampler's write instead of racing it.
    func reset() {
        let current = MemoryProbe.physFootprintMB() ?? 0
        lock.lock()
        tracker.reset(to: current)
        lock.unlock()
        // Capture the breakdown at the reset point so the peak file is never left with a stale breakdown that
        // outlives a peak the developer just cleared.
        persistCurrentPeak()
    }

    /// One sample: read the footprint, raise the peak if it grew, and persist only when it actually changed.
    /// On a NEW PEAK the at-peak VM-category breakdown is snapshotted into the peak file too, so a Jetsam kill
    /// leaves the AT-PEAK breakdown readable on relaunch (wave-membreakdown). On every Nth tick the CURRENT
    /// breakdown is written to its own file, so a burst + delete that did NOT crash still leaves the stuck
    /// breakdown on disk.
    ///
    /// RUNS ON `queue`, never on main — that is the whole point of `startTimerOnQueue`'s timer choice. Both
    /// writes below are therefore already on the serialising queue and go out INLINE: no further hop is
    /// needed, and a `queue.sync` from here would deadlock.
    ///
    /// NO ENABLED CHECK HERE, DELIBERATELY. The "Memory watchdog" switch is enforced by cancelling the timer
    /// (`stopTimerOnQueue`), not by returning early from its body: this method only ever runs while the
    /// watchdog is armed, because while it is disarmed nothing is scheduled to call it. A guard here instead
    /// would be the same bug in a smaller font — the wakeup is the cost, and it is paid before the first line
    /// of the body runs.
    private func sample() {
        guard let mb = MemoryProbe.physFootprintMB() else { return }
        lock.lock()
        let changed = tracker.record(mb)
        let peak = tracker.peakMB
        lock.unlock()

        // A new high-water mark: capture the breakdown at this peak (it is the moment Jetsam would score).
        if changed { Self.writePersistedPeak(peak, breakdown: MemoryBreakdown.snapshot()) }

        // Periodic current-breakdown write (every Nth tick), so the live stuck breakdown is on disk even with
        // no crash and no new peak.
        tickCount &+= 1
        if tickCount % breakdownWriteEveryNTicks == 0 {
            Self.writeCurrentBreakdown(footprintMB: mb,
                                       snapshot: MemoryBreakdown.snapshot(),
                                       topN: breakdownTopN)
        }
    }

    /// Persist the peak at ARM time — but ONLY when arming actually raised the high-water mark above what is
    /// already on disk. CALL ONLY FROM `queue` (it is called from `startTimerOnQueue`, already on it, so it
    /// writes inline rather than hopping).
    ///
    /// THIS GUARD IS WHAT PRESERVES A PREVIOUS SESSION'S PEAK ACROSS AN ARM. The peak NUMBER was never at
    /// risk: `init` seeds the tracker from `max(stored, current)`, so a disarmed spell, a relaunch, or a
    /// Jetsam kill all leave the high-water mark intact. The BREAKDOWN was. `writePersistedPeak` writes both,
    /// and an unconditional write here — which is what the old `start()` did on EVERY launch — replaced a true
    /// at-peak breakdown (walked mid-burst, quite possibly by the session a kill ended) with a fresh walk of a
    /// freshly-launched, idle app. The peak file kept the number and lost the only thing that explained it,
    /// while `peakBreakdown()` went on presenting the idle walk as "at peak". Adding a switch would have made
    /// that fire on every flip rather than once per launch.
    ///
    /// With the guard, the file's number and its breakdown always agree. If we write, the footprint we just
    /// read IS the new high-water mark, so a snapshot taken now IS its at-peak breakdown. If we don't, the
    /// file already holds a peak this arm cannot improve on, together with the walk that explains it — so the
    /// honest thing is to leave Carl's data alone.
    private func persistArmPeakIfHigher() {
        lock.lock(); let peak = tracker.peakMB; lock.unlock()
        guard peak > (Self.loadPersistedPeak() ?? 0) else { return }
        Self.writePersistedPeak(peak, breakdown: MemoryBreakdown.snapshot())
    }

    /// Write the current peak to disk (the Settings "Reset" button), with the breakdown captured now. Hops to
    /// `queue` so the write is ORDERED against the sampler's write rather than racing it, and so a caller on
    /// main never pays for the VM walk it triggers. Reset is the one caller that must write UNCONDITIONALLY —
    /// it deliberately LOWERS the peak, so `persistArmPeakIfHigher`'s "only if higher" guard would swallow
    /// exactly the write reset exists to make.
    ///
    /// The tracker is re-read INSIDE the block, deliberately. Reading it on the caller and shipping the value
    /// across the hop would make the queue's last-writer-wins a last-STALE-value-wins: a reset dispatched while
    /// a tick was already mid-flight could land after that tick's higher peak and silently overwrite it. Reading
    /// at write time on the serial queue makes the final file always the newest tracker state.
    private func persistCurrentPeak() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); let peak = self.tracker.peakMB; self.lock.unlock()
            Self.writePersistedPeak(peak, breakdown: MemoryBreakdown.snapshot())
        }
    }

    /// The Documents URL the peak is persisted to. `nil` only if Documents is somehow unavailable.
    private static func fileURL() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(filename)
    }

    /// The Documents URL the current-breakdown companion file is persisted to.
    private static func currentBreakdownURL() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(currentBreakdownFilename)
    }

    /// Map a `MemoryBreakdown.Snapshot`'s top-N categories to the persisted (rounded, numbers-only) shape.
    private static func persistedCategories(from snapshot: MemoryBreakdown.Snapshot, topN: Int) -> [PersistedCategory] {
        snapshot.top(topN).map { PersistedCategory(name: $0.name, mb: ($0.mb * 10).rounded() / 10) }
    }

    /// Persist the peak atomically, with the at-peak VM-category breakdown alongside it. Loud on failure
    /// (print) — a silent write failure would lose the survives-a-kill property without warning. Numbers only
    /// (category names + MB; never image content).
    ///
    /// CALL ONLY FROM `queue`. `.atomic` stops a reader seeing a half-written file; it does NOT stop two
    /// concurrent writers from resolving to whichever finished last. The serial queue is what makes the last
    /// write the newest one.
    private static func writePersistedPeak(_ peakMB: Double, breakdown: MemoryBreakdown.Snapshot) {
        guard let url = fileURL() else { return }
        // `Date().ISO8601Format()` rather than a fresh `ISO8601DateFormatter()` per write: same string, none of
        // the per-write formatter allocation (the old shape built and threw away a formatter every 2 seconds).
        let record = Persisted(peakMB: (peakMB * 10).rounded() / 10,
                               updatedAt: Date().ISO8601Format(),
                               totalResidentMB: (breakdown.totalMB * 10).rounded() / 10,
                               breakdown: persistedCategories(from: breakdown, topN: 8))
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // ADR-0005 scratch posture in ONE atomic write: numbers-only, but a Documents-dir file is backed up —
            // exclude it from iCloud and mark it complete-protection so no diagnostic file ever rides out, with no
            // create-then-protect window. P3. Loud on failure.
            try FileProtection.writeProtected(encoder.encode(record), to: url)
        } catch {
            print("[MemoryWatchdog] failed to persist peak: \(error)")
        }
    }

    /// Persist the CURRENT breakdown atomically to its companion file. Numbers only. Loud on failure. Call only
    /// from `queue` — see `writePersistedPeak` on why `.atomic` is not serialisation.
    private static func writeCurrentBreakdown(footprintMB: Double,
                                              snapshot: MemoryBreakdown.Snapshot,
                                              topN: Int) {
        guard let url = currentBreakdownURL() else { return }
        // `Date().ISO8601Format()` — same string, no per-write formatter allocation. See `writePersistedPeak`.
        let record = PersistedCurrent(footprintMB: (footprintMB * 10).rounded() / 10,
                                      totalResidentMB: (snapshot.totalMB * 10).rounded() / 10,
                                      updatedAt: Date().ISO8601Format(),
                                      breakdown: persistedCategories(from: snapshot, topN: topN))
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // ADR-0005 scratch posture in ONE atomic write — see `writePersistedPeak`. P3. Loud on failure.
            try FileProtection.writeProtected(encoder.encode(record), to: url)
        } catch {
            print("[MemoryWatchdog] failed to persist current breakdown: \(error)")
        }
    }

    /// Load the full peak record persisted by a previous session (possibly one a Jetsam kill produced), if any.
    /// Returns nil on a fresh install or an unreadable file. The peak number AND the at-peak breakdown are read
    /// from here, so the Settings readout shows the breakdown that explains the surviving peak.
    private static func loadPersisted() -> Persisted? {
        guard let url = fileURL(), let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(Persisted.self, from: data) else { return nil }
        return record
    }

    /// The persisted peak number alone, for seeding the tracker at launch.
    private static func loadPersistedPeak() -> Double? { loadPersisted()?.peakMB }
}

/// THE OBSCURE-INVOCATION COUNTER for the rig (issue #153 item 14, Lane A). Counts how many times the loupe's
/// re-obscure pipeline actually ran, so the rig can assert the Lane-A invariant directly: across a synthetic
/// handle drag of N continuous ticks, the count rises by EXACTLY ONE (the single `.end` render), never by N.
///
/// A process-global atomic-ish counter (a single-writer main-thread `@State`-free static) is enough: the loupe is
/// a single live surface and the gesture handler runs on the main thread, so there is no contention. The rig
/// resets it before a scenario and reads it after. DEBUG + rig only; the production path increments nothing.
enum ObscureInvocationCounter {
    /// Total re-obscure pipeline invocations since the last `reset()`. The rig reads this to prove "ran once".
    private(set) static var count: Int = 0

    /// Record one re-obscure invocation. Called from `LightTableInspectEditor.refreshDisplay` the instant it
    /// commits to running the heavy pipeline (after its own change-key guard), so the count tracks REAL renders,
    /// not skipped no-ops. No-op cost in release — the whole type is `#if DEBUG`.
    static func record() { count += 1 }

    /// Reset the counter to zero — the rig calls this at the start of a scenario so the post-drag read is the
    /// delta for that drag alone.
    static func reset() { count = 0 }
}
#endif
