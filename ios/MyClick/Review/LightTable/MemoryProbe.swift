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
/// nothing of consequence and never mutates app state, so sampling it mid-drag cannot itself perturb the
/// footprint it measures.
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
/// WHAT IT DOES. Samples `MemoryProbe.physFootprintMB()` (the `phys_footprint` metric Jetsam scores) on a
/// ~0.5s timer for the app's whole lifetime, tracks the SESSION PEAK via `MemoryPeakTracker`, and PERSISTS
/// the peak to a small JSON file in Documents on every change — so the value SURVIVES a Jetsam kill: after a
/// crash, the last-written peak is still readable on the next launch (the watchdog re-loads it at start, so a
/// kill's high-water mark is not lost). Started at app launch from the `ViewfinderModel` init.
///
/// NUMBERS ONLY (never image content — privacy law), DEBUG only. The timer reads one number and compares it;
/// it allocates nothing of consequence, so the watchdog cannot itself perturb the footprint it measures. It
/// is a developer measurement aid surfaced read-only in Settings > Developer, with a Reset button.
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

    /// How often the watchdog samples the footprint. Cheap (one Mach call + a compare), so 0.5s is plenty
    /// fine-grained to catch a burst's peak without measurable cost.
    private let sampleInterval: TimeInterval = 0.5

    /// How many top categories the at-peak and current breakdowns persist. ~8 is enough to capture the
    /// dominant image/GPU buckets plus a couple of trailing lines, while staying a tiny JSON.
    private let breakdownTopN = 8

    /// Write the CURRENT breakdown every Nth tick rather than every tick — the VM walk is a few dozen Mach
    /// round-trips, cheap but not free, and the current breakdown only needs to be roughly live (a stuck pile
    /// after a burst sits there for as long as the app is foregrounded). At 0.5s/tick, every 4th tick is ~2s.
    private let breakdownWriteEveryNTicks = 4

    /// Tick counter for the periodic current-breakdown write. Touched only on the timer (main runloop).
    private var tickCount = 0

    private var tracker: MemoryPeakTracker
    private var timer: Timer?
    /// Serialises the tracker + the file write across the timer (main-runloop) and the Settings reset (main
    /// thread). Both are main-thread today, but the lock keeps the peak honest if a reader is ever moved off.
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

    /// Start the lifetime sampler. Idempotent — a second call is a no-op (the app root may touch `shared`
    /// more than once). Scheduled on the main runloop in common modes so it keeps firing during scrolling.
    func start() {
        guard timer == nil else { return }
        // Persist the launch reading immediately so even a watchdog that is killed before its first tick has
        // a value on disk.
        persistCurrentPeak()
        let t = Timer(timeInterval: sampleInterval, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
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
    func reset() {
        let current = MemoryProbe.physFootprintMB() ?? 0
        lock.lock()
        tracker.reset(to: current)
        let peak = tracker.peakMB
        lock.unlock()
        // Capture the breakdown at the reset point so the peak file is never left with a stale breakdown that
        // outlives a peak the developer just cleared.
        Self.writePersistedPeak(peak, breakdown: MemoryBreakdown.snapshot())
    }

    /// One sample: read the footprint, raise the peak if it grew, and persist only when it actually changed.
    /// On a NEW PEAK the at-peak VM-category breakdown is snapshotted into the peak file too, so a Jetsam kill
    /// leaves the AT-PEAK breakdown readable on relaunch (wave-membreakdown). On every Nth tick the CURRENT
    /// breakdown is written to its own file, so a burst + delete that did NOT crash still leaves the stuck
    /// breakdown on disk.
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

    /// Write the current peak to disk (used at start and on reset), with the breakdown captured now.
    private func persistCurrentPeak() {
        lock.lock(); let peak = tracker.peakMB; lock.unlock()
        Self.writePersistedPeak(peak, breakdown: MemoryBreakdown.snapshot())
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
    private static func writePersistedPeak(_ peakMB: Double, breakdown: MemoryBreakdown.Snapshot) {
        guard let url = fileURL() else { return }
        let record = Persisted(peakMB: (peakMB * 10).rounded() / 10,
                               updatedAt: ISO8601DateFormatter().string(from: Date()),
                               totalResidentMB: (breakdown.totalMB * 10).rounded() / 10,
                               breakdown: persistedCategories(from: breakdown, topN: 8))
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(record).write(to: url, options: .atomic)
        } catch {
            print("[MemoryWatchdog] failed to persist peak: \(error)")
        }
    }

    /// Persist the CURRENT breakdown atomically to its companion file. Numbers only. Loud on failure.
    private static func writeCurrentBreakdown(footprintMB: Double,
                                              snapshot: MemoryBreakdown.Snapshot,
                                              topN: Int) {
        guard let url = currentBreakdownURL() else { return }
        let record = PersistedCurrent(footprintMB: (footprintMB * 10).rounded() / 10,
                                      totalResidentMB: (snapshot.totalMB * 10).rounded() / 10,
                                      updatedAt: ISO8601DateFormatter().string(from: Date()),
                                      breakdown: persistedCategories(from: snapshot, topN: topN))
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(record).write(to: url, options: .atomic)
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
