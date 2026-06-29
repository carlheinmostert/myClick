import SwiftUI
import Combine
import os

// MARK: - ViewTimeSampler — the gated, ~1 Hz, area-weighted ViewTime engine (ADR-0022 §2.6, Slice B)
//
// ViewTime is a per-photo ATTENTION duration in SECONDS. Each real second of ELIGIBLE time is split across
// the photos on screen by their share of screen area: a full-screen photo earns 1.0/sec; one of seven tiled
// earns ~1/7; a half-scrolled photo earns by its visible area. So ViewTime tracks how much of your attention
// a photo genuinely held, not merely whether it crossed the screen.
//
// GATING (all three must hold AT ONCE, else accrual PAUSES INSTANTLY — ADR-0022 §2.6):
//   - the Stream is ON-SCREEN, and
//   - the app is ACTIVE (foregrounded), and
//   - the device is UNLOCKED (protected data available).
//
// IMPLEMENTATION: a gated, low-frequency (~1 Hz) sampler. On each tick (only while all three gates hold) it
// asks its `areaShares` provider for the current on-screen photos' visible-area shares, multiplies each by
// the elapsed wall-clock interval since the previous accrued tick, and adds that into an IN-MEMORY
// accumulator. The accumulator is FLUSHED to the on-device store PERIODICALLY (every `flushEvery` accrued
// ticks), not on every tick. The hard pause + the 1 Hz cadence are the battery mitigation: the timer is
// torn down whenever a gate drops and rebuilt when all three are met again, so it is idle whenever the user
// is not actively looking at the Stream.
//
// PRIVACY (ADR-0022 §3, load-bearing): ViewTime is on-device-only attention data. The flush target is the
// on-device display-cache sidecar (`addViewTime`), which re-seals in place. There is NO sync, NO RPC, NO
// upload, NO aggregate, and it is NEVER written into a developed photo's EXIF/XMP. This file never touches a
// server seam.

/// One on-screen photo's visible-area share for a single tick: the blob and the fraction (0...1) of the
/// SCREEN area its visible portion covers this instant. The shares across all on-screen photos sum to at
/// most 1.0 (the rest of the screen is chrome / gaps), so a full-screen photo's share is ~1.0 and a tiled or
/// half-scrolled one is correspondingly smaller — exactly the ADR-0022 §2.6 area-weighting.
struct ViewTimeAreaShare: Equatable {
    let blobID: BlobID
    /// Fraction of the SCREEN's area this photo's VISIBLE portion covers right now (0...1).
    let share: Double
}

/// One on-screen BLOCK's visible-area share for a single tick (Item 7b — split accrual). A block is either a
/// single feed photo (Feed level, `members == [one id]`) or a WRAPPED zoomed-out bucket (`members ==` every
/// photo in the bucket). `share` is the fraction of the SCREEN area the block's visible portion covers; the
/// model splits it evenly across `members` so a bucket's dwell divides across the photos in it.
struct ViewTimeBlockShare: Equatable {
    /// Every photo the block covers (1 at the Feed level; the bucket size when zoomed out).
    let members: [BlobID]
    /// Fraction of the SCREEN's area this BLOCK's visible portion covers right now (0...1).
    let share: Double
    /// The block's FULL rendered height in points (must-fix 3) — the spine weights each mark by this so its
    /// height is a 1:1 vertical map of the wrapped feed, not a raw-photo-count weighting that drifts on a
    /// `LazyVGrid`. Defaulted so existing call sites (and the accrual maths, which never read it) compile
    /// unchanged.
    var height: CGFloat = 0
}

/// The pure area-weighting math (Slice B), factored out of the timer so it is unit-testable with no clock,
/// no SwiftUI, and no store. Given the eligible elapsed seconds for a tick and the on-screen photos' area
/// shares, it returns the per-photo seconds to accrue this tick.
enum ViewTimeAccrual {

    /// Split `elapsed` eligible seconds across `shares` by area. Each photo earns `share * elapsed`. A
    /// non-positive `elapsed` or an empty `shares` accrues nothing. A share is clamped to 0...1 defensively
    /// (the provider should already normalise, but a clamp keeps a single photo from ever earning > 1.0/sec).
    /// Returns a `[BlobID: Double]` of the seconds to ADD this tick (only positive entries).
    static func perPhotoSeconds(elapsed: Double, shares: [ViewTimeAreaShare]) -> [BlobID: Double] {
        guard elapsed > 0, !shares.isEmpty else { return [:] }
        var out: [BlobID: Double] = [:]
        for s in shares {
            let clamped = min(1, max(0, s.share))
            let secs = clamped * elapsed
            if secs > 0 { out[s.blobID, default: 0] += secs }
        }
        return out
    }

    /// SPLIT a single BLOCK's area share across its member photos (Item 7b — founder decision: a zoomed-out
    /// bucket's dwell divides EVENLY across the photos in it). Given a block covering `members` photos with a
    /// total on-screen `blockShare`, each member gets `blockShare / N`. At the Feed level a block is one photo
    /// (N == 1), so the single photo gets the full block share — byte-identical to the old per-photo path.
    /// Returns the per-photo `ViewTimeAreaShare`s the sampler then accrues exactly as before; an empty block
    /// or a non-positive share yields nothing.
    static func splitBlockShare(blockShare: Double, members: [BlobID]) -> [ViewTimeAreaShare] {
        guard blockShare > 0, !members.isEmpty else { return [] }
        let per = blockShare / Double(members.count)
        guard per > 0 else { return [] }
        return members.map { ViewTimeAreaShare(blobID: $0, share: per) }
    }

    /// Flatten an array of on-screen BLOCKS (each = a block area share + its member photos) into the per-photo
    /// `ViewTimeAreaShare`s the sampler accrues (Item 7b). Each block splits evenly across its members; a
    /// photo appearing in two blocks (it cannot, blocks partition the feed) would sum. This is what the model
    /// hands the sampler each layout so the SAME accrual maths drives both Feed and zoomed-out levels — and it
    /// closes the old "no glow when zoomed out" gap.
    static func perPhotoShares(fromBlocks blocks: [(share: Double, members: [BlobID])]) -> [ViewTimeAreaShare] {
        var byID: [BlobID: Double] = [:]
        for block in blocks {
            for s in splitBlockShare(blockShare: block.share, members: block.members) {
                byID[s.blobID, default: 0] += s.share
            }
        }
        return byID.map { ViewTimeAreaShare(blobID: $0.key, share: $0.value) }
    }
}

/// The three independent gate inputs (ADR-0022 §2.6). All three must be true for accrual to run.
struct ViewTimeGates: Equatable {
    /// The Stream surface is on-screen (the view is mounted / visible).
    var streamOnScreen: Bool
    /// The app is active (foregrounded) — `scenePhase == .active`.
    var appActive: Bool
    /// The device is unlocked — protected data is available (`UIApplication.isProtectedDataAvailable`).
    var deviceUnlocked: Bool

    /// Accrual is eligible iff ALL THREE hold (ADR-0022 §2.6 — pause instantly the moment any drops).
    var eligible: Bool { streamOnScreen && appActive && deviceUnlocked }
}

@MainActor
final class ViewTimeSampler {

    /// The sampler cadence (ADR-0022 §7 tunable, default ~1 Hz). Seconds granularity does not need a high
    /// tick rate; 1 Hz is ample and is the battery mitigation alongside the hard pause.
    static let defaultTickInterval: TimeInterval = 1.0

    /// Flush the in-memory accumulator to the on-device store every Nth accrued tick (ADR-0022 §7 tunable).
    /// Periodic, not per-tick (§2.6) — at ~1 Hz this flushes roughly every 10 s of eligible viewing.
    static let defaultFlushEvery: Int = 10

    private let tickInterval: TimeInterval
    private let flushEvery: Int

    /// Provides the CURRENT on-screen photos' visible-area shares (set by the Stream view on each layout /
    /// scroll). Returns `[]` when nothing eligible is on screen (the tick then accrues nothing).
    private let areaShares: () -> [ViewTimeAreaShare]

    /// The periodic flush sink — ADDS the accumulated per-photo deltas to the on-device store. Throwing so a
    /// failed persist surfaces (the caller logs loudly); the accumulator is only cleared for the ids that
    /// flushed cleanly, so a failed flush is retried on the next one (no lost seconds, no double-count).
    private let flush: ([BlobID: Double]) throws -> Void

    /// The LIVE-REPAINT hook (Item 1). Fired EVERY accrued tick (~1 Hz), AFTER the tick folds its deltas into
    /// the in-memory accumulator and INDEPENDENTLY of the periodic disk flush. The view-model uses it to
    /// re-merge the accumulator into the published `viewTimes` each second, so the heatmap + the per-photo
    /// labels update live while you dwell — WITHOUT touching disk (persistence stays on the `flushEvery`
    /// cadence; this is a pure in-memory→published repaint). Non-throwing: a repaint is best-effort UI and
    /// must never disturb accrual. `nil` = no live repaint (the default, and the mock/test path).
    private let onTick: (() -> Void)?

    /// The IN-MEMORY accumulator: seconds accrued since the last successful flush, per photo. Periodically
    /// drained into the on-device store. Never crosses a server boundary.
    private(set) var accumulator: [BlobID: Double] = [:]

    private var gates = ViewTimeGates(streamOnScreen: false, appActive: false, deviceUnlocked: false)
    private var timer: DispatchSourceTimer?
    /// The wall-clock instant of the previous ACCRUED tick — drives the real elapsed interval so a coalesced
    /// or delayed timer still accrues the true wall-clock time, not a fixed `tickInterval`. Reset whenever
    /// the gates open (so the first eligible tick after a pause does not accrue the paused gap).
    private var lastTickAt: Date?
    private var ticksSinceFlush = 0

    private static let log = Logger(subsystem: "camera.myclick", category: "viewtime-sampler")

    init(tickInterval: TimeInterval = ViewTimeSampler.defaultTickInterval,
         flushEvery: Int = ViewTimeSampler.defaultFlushEvery,
         areaShares: @escaping () -> [ViewTimeAreaShare],
         flush: @escaping ([BlobID: Double]) throws -> Void,
         onTick: (() -> Void)? = nil) {
        self.tickInterval = tickInterval
        self.flushEvery = max(1, flushEvery)
        self.areaShares = areaShares
        self.flush = flush
        self.onTick = onTick
    }

    // MARK: Gate updates (the view + app drive these)

    func setStreamOnScreen(_ on: Bool) { update { $0.streamOnScreen = on } }
    func setAppActive(_ active: Bool) { update { $0.appActive = active } }
    func setDeviceUnlocked(_ unlocked: Bool) { update { $0.deviceUnlocked = unlocked } }

    /// Apply a gate mutation and (re)build or tear down the timer to match. Pausing flushes whatever is
    /// pending so a backgrounding / lock does not strand accrued seconds in memory.
    private func update(_ mutate: (inout ViewTimeGates) -> Void) {
        let was = gates.eligible
        mutate(&gates)
        let now = gates.eligible
        guard was != now else { return }
        if now { startTimer() } else { stopTimer() }
    }

    // MARK: Timer lifecycle (built only while eligible — the hard pause)

    private func startTimer() {
        guard timer == nil else { return }
        // A fresh eligible window: do NOT accrue the paused gap — anchor the elapsed clock at now.
        lastTickAt = Date()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + tickInterval, repeating: tickInterval, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
        lastTickAt = nil
        // Flush whatever is pending so a pause never strands accrued seconds in memory (ADR-0022 §2.6 — the
        // accumulator is the in-memory half; a pause is a natural flush point).
        flushNow()
    }

    // MARK: The tick — the one place seconds accrue

    /// One sampler tick. Guards the gate again (a tick can be in flight as a gate drops), measures the TRUE
    /// elapsed wall-clock since the last accrued tick, splits it across the on-screen photos by area, and
    /// adds the result into the in-memory accumulator. Flushes every `flushEvery` accrued ticks.
    private func tick() {
        guard gates.eligible else { return }
        let now = Date()
        let elapsed = lastTickAt.map { now.timeIntervalSince($0) } ?? tickInterval
        lastTickAt = now
        // Defensive: a wildly large elapsed (e.g. a coalesced timer after a stall) is capped so one tick
        // cannot dump minutes of ViewTime; the gate-driven teardown should prevent this, but a cap keeps the
        // relative scale honest if the OS ever fires a long-coalesced tick while still eligible.
        let bounded = min(elapsed, tickInterval * 3)
        let deltas = ViewTimeAccrual.perPhotoSeconds(elapsed: bounded, shares: areaShares())
        guard !deltas.isEmpty else { return }
        for (id, secs) in deltas { accumulator[id, default: 0] += secs }
        // LIVE REPAINT (Item 1): re-merge the in-memory accumulator into the published heatmap EVERY tick,
        // decoupled from the disk flush below. Fires only on an ACCRUING tick (deltas non-empty), so a static
        // / off-screen view does not repaint needlessly. This is in-memory only — no disk write here.
        onTick?()
        ticksSinceFlush += 1
        if ticksSinceFlush >= flushEvery { flushNow() }
    }

    // MARK: Flush

    /// Drain the in-memory accumulator into the on-device store. Snapshots the pending deltas, hands them to
    /// the throwing `flush`, and clears the accumulator ONLY on success — a failed flush keeps the seconds
    /// in memory to retry on the next flush (no lost seconds, no double-count). Logs a failure loudly
    /// (no silent fallbacks).
    func flushNow() {
        guard !accumulator.isEmpty else { ticksSinceFlush = 0; return }
        let pending = accumulator
        do {
            try flush(pending)
            // Subtract exactly what we flushed (not a blanket clear) so any seconds that accrued BETWEEN the
            // snapshot and here (none on the main actor today, but correct regardless) survive.
            for (id, secs) in pending {
                let remaining = (accumulator[id] ?? 0) - secs
                if remaining > 0.0000001 { accumulator[id] = remaining } else { accumulator[id] = nil }
            }
            ticksSinceFlush = 0
            // LIVE REPAINT after the drain (Item 1 double-count fix): the `flush` sink only persists to disk —
            // it must NOT republish the heatmap, because at that instant the disk already holds `pending` AND
            // the accumulator still holds `pending` (the subtraction above runs AFTER `flush` returns), so a
            // mid-flush republish would read disk+accumulator = baseline + 2×pending for ~1 s until the next
            // accruing tick corrected it. Republishing HERE — after the accumulator is drained — publishes the
            // true disk+accumulator total once, with no transient double-count. In-memory only; no disk write.
            onTick?()
        } catch {
            Self.log.error("ViewTime flush failed (retried next flush): \(String(describing: error), privacy: .public)")
        }
    }

    /// DEV-ONLY (Item 4): drop every accrued-but-not-yet-flushed second from the in-memory accumulator and
    /// reset the flush counter, WITHOUT flushing (the caller has already zeroed the on-disk store, so flushing
    /// would re-add seconds we are deliberately discarding). The elapsed clock is re-anchored to now so the
    /// NEXT eligible tick does not back-fill the gap. Used by the secret double-tap reset; never on the
    /// production path.
    func clearAccumulator() {
        accumulator.removeAll()
        ticksSinceFlush = 0
        if timer != nil { lastTickAt = Date() }   // re-anchor so the next tick measures from now, not the past
    }

    deinit { timer?.cancel() }
}
