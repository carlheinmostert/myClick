import CoreHaptics
import Foundation

/// THE LASER-CUT HAPTIC ENGINE (issue #153 item 29, Carl: a prolonged buzz "to simulate the idea of lasers
/// cutting paper… as long as I'm sliding up, it needs to be felt. The moment I leave it, it could be stopped").
///
/// This is the IMPERATIVE seam under the pure `CutHaptics` decision math (`LightTableLayout.swift`). The Light
/// Table's feed gesture computes the per-tick `CutHaptics.Action` from the feed geometry + velocity and
/// dispatches it here; this owns the Core Haptics lifecycle — a SUSTAINED, continuously-modulated buzz, not a
/// string of one-shot impact ticks. Apple Core Haptics ONLY (no third-party SDKs — the project's hard rule);
/// the engine is created lazily on the first cut and fails SILENT everywhere it can't run (the simulator, and
/// any device without haptics), so the gesture is never blocked by an unavailable engine.
///
/// THE SEAM. `CutHapticsDriving` is the three-verb protocol the view talks to — `start(intensity:sharpness:)`,
/// `update(intensity:sharpness:)`, `stop()`, plus `prepare()` to warm the engine ahead of the cut. The view
/// never references the concrete engine, so a unit test pins the CALL SEQUENCE against a spy (the sim cannot
/// play haptics, so the seam IS the testable surface): start at beam contact, velocity updates while feeding,
/// stop on release, silent on pull-back. `NoOpCutHaptics` is the inert driver for previews / non-haptic builds.
///
/// REDUCE MOTION IS IRRELEVANT HERE. Haptics are an independent accessibility channel from animation; the
/// laser-cut buzz plays regardless of Reduce Motion (it is a tactile cue, not a visual one). The view wires it
/// UNGATED by `reduceMotion` for exactly that reason.

// MARK: - the seam

/// The protocol the Light Table feed gesture drives. Kept deliberately small (the four verbs the feed math
/// needs) so a test spy is trivial and the view's wiring is a thin forward from `CutHaptics.Action`.
protocol CutHapticsDriving: AnyObject {
    /// Warm the engine ahead of the cut (called when the up-drag arms the curtain), so first beam contact has
    /// no spin-up latency. Idempotent and fail-silent.
    func prepare()
    /// Pre-build AND start a SILENT continuous player (intensity 0) so a later `start`/`update` only MODULATES
    /// it — zero player-creation latency on the gesture (AH22 — the manual-mask handle buzz started late and
    /// trailed). Call when the editable element is selected; tear it down with `stop()` on deselect. Idempotent
    /// (no-op if already warm), fail-silent.
    func warm()
    /// Begin the continuous buzz at the given intensity/sharpness (0…1). Called at first beam contact while
    /// feeding up. A second `start` while already playing is treated as an `update` (no double-buzz).
    func start(intensity: Float, sharpness: Float)
    /// Modulate the in-flight buzz to a new intensity/sharpness as the feed velocity changes (faster = harder).
    /// A no-op if nothing is playing.
    func update(intensity: Float, sharpness: Float)
    /// Stop the buzz INSTANTLY — on finger release (commit or let-go), on the silent knit (feeding back down),
    /// or on gesture cancellation. Never trailing. A no-op if nothing is playing.
    func stop()
}

extension CutHapticsDriving {
    /// Dispatch a decided `CutHaptics.Action` straight into the driver — the one place the view's per-tick
    /// decision is turned into a driver call, so the wiring is a single forward and the spy records exactly the
    /// sequence the pure math produced.
    func apply(_ action: CutHaptics.Action) {
        switch action {
        case let .start(intensity, sharpness):  start(intensity: intensity, sharpness: sharpness)
        case let .update(intensity, sharpness): update(intensity: intensity, sharpness: sharpness)
        case .stop:                             stop()
        case .none:                             break
        }
    }
}

// MARK: - the inert driver

/// The no-op driver — previews, non-haptic builds, and any caller that wants the seam without a live engine.
/// Every verb is a silent no-op, so the gesture behaves identically with no haptics present.
final class NoOpCutHaptics: CutHapticsDriving {
    func prepare() {}
    func warm() {}
    func start(intensity: Float, sharpness: Float) {}
    func update(intensity: Float, sharpness: Float) {}
    func stop() {}
}

// MARK: - the Core Haptics engine

/// The real driver — a `CHHapticEngine` playing ONE continuous pattern via a `CHHapticAdvancedPatternPlayer`,
/// its intensity/sharpness re-sent as dynamic parameters every `update` so the buzz rides the feed velocity in
/// real time. Lazy, fail-silent, and self-healing across engine resets/stops.
final class CutHapticsEngine: CutHapticsDriving {
    /// The engine, created lazily on the first cut. nil (forever) where haptics are unsupported — every verb
    /// then no-ops, so the caller never has to special-case the sim.
    private var engine: CHHapticEngine?
    /// The in-flight continuous player; non-nil only while a buzz is playing. `stop()` clears it instantly.
    private var player: CHHapticAdvancedPatternPlayer?
    /// True once we've decided haptics are unsupported here, so we don't retry the (failing) engine creation on
    /// every tick. Set when `CHHapticEngine.capabilitiesForHardware().supportsHaptics` is false or creation
    /// throws.
    private var unsupported = false

    /// Is the buzz currently playing? Mirrors `player != nil` — the view also tracks its own `playing` flag for
    /// the pure decision, but this is the engine's own truth.
    var isPlaying: Bool { player != nil }

    // The continuous event spans a long-but-finite window; we never expect a cut to outlast it (a feed is at
    // most a second or two), and a continuous player started on it sustains until we explicitly stop. A finite
    // duration is required by Core Haptics; this is comfortably longer than any real feed.
    private let continuousEventDuration: TimeInterval = 30

    /// Lazily create (and start) the engine, returning it — or nil where haptics are unsupported / creation
    /// failed (then `unsupported` is latched so we don't retry). Installs reset/stopped handlers so a system
    /// interruption (a phone call, the engine being reclaimed) is recovered on the next use rather than leaving
    /// a dead engine. Fail-silent throughout.
    private func ensureEngine() -> CHHapticEngine? {
        if let engine { return engine }
        guard !unsupported else { return nil }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            unsupported = true
            return nil
        }
        do {
            let created = try CHHapticEngine()
            // Don't auto-shutdown while we might cut again mid-session; we manage the lifecycle ourselves.
            created.isAutoShutdownEnabled = false
            // If the engine is reset (reclaimed by the system), a fresh start is needed before the next play —
            // and any in-flight player is dead, so drop it so the next cut re-`start`s cleanly.
            created.resetHandler = { [weak self] in
                guard let self else { return }
                self.player = nil
                try? self.engine?.start()
            }
            // If the engine stops (e.g. interruption), drop the player so we re-create on the next cut.
            created.stoppedHandler = { [weak self] _ in
                self?.player = nil
            }
            try created.start()
            engine = created
            return created
        } catch {
            // Engine unavailable / failed to start — latch unsupported so we stop retrying, and stay silent.
            unsupported = true
            return nil
        }
    }

    func prepare() {
        // Warm the engine ahead of the cut so first beam contact has no spin-up latency. Just creating/starting
        // it is the warm-up; we don't pre-build the player (the start intensity isn't known until contact).
        _ = ensureEngine()
    }

    func warm() {
        // AH22 — build + start a player NOW, so the gesture's first `start` routes through `update` (the
        // `player != nil` branch) and the buzz ramps up with no makeAdvancedPlayer/start latency. No-op if
        // already warm (or unsupported).
        //
        // AH28 — the warm player is now built at FULL BASE INTENSITY (1.0) but held SILENT via a dynamic
        // intensityControl of 0, NOT at base intensity 0. Core Haptics intensity is MULTIPLICATIVE
        // (output = baseEventIntensity × intensityControl). A base-0 warm player can never be heard: a later
        // `start(0.8)` only modulates the dynamic control, and 0 × 0.8 = 0 — imperceptible (exactly the dead
        // buzz AH28 is fixing). Warming at base 1 means a later `update(0.8)` plays at 1 × 0.8 = 0.8, audible,
        // while the warm state itself (control 0) stays silent until the first drag tick modulates it up.
        if player == nil {
            startPlayer(baseIntensity: 1, baseSharpness: 1)        // a real player, held silent by control 0
            update(intensity: 0, sharpness: 0)                     // ride it down to silence until the drag begins
        }
    }

    func start(intensity: Float, sharpness: Float) {
        // Already buzzing OR warm — ride it to the new parameters rather than stacking a second player. Because a
        // warm player is built at FULL base intensity (AH28), this `update` actually reaches the requested level
        // (1 × intensity), not the old base-0 product of zero.
        if player != nil { update(intensity: intensity, sharpness: sharpness); return }
        // Cold start: build the player AT the requested intensity directly (the cut feed's path — never warm()'d,
        // which is why the cut buzz always worked). The base intensity carries the level here; `update` carries it
        // for a warm player. Either way the played output equals `intensity`.
        startPlayer(baseIntensity: intensity, baseSharpness: sharpness)
    }

    /// Build + start a fresh continuous player at the given BASE intensity/sharpness. Factored out of `start` so
    /// `warm` can build a FULL-base (then silenced) player and a cold `start` can build one at the live level —
    /// both through the same makeAdvancedPlayer path (AH28). No-op (silent) where haptics are unsupported.
    private func startPlayer(baseIntensity: Float, baseSharpness: Float) {
        guard let engine = ensureEngine() else { return }
        let event = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: clamped(baseIntensity)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: clamped(baseSharpness)),
            ],
            relativeTime: 0,
            duration: continuousEventDuration)
        do {
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let advanced = try engine.makeAdvancedPlayer(with: pattern)
            try advanced.start(atTime: CHHapticTimeImmediate)
            player = advanced
        } catch {
            // Any failure leaves us silent and player-less — the next tick's `update` no-ops and a later `start`
            // can retry. No throw escapes into the gesture.
            player = nil
        }
    }

    func update(intensity: Float, sharpness: Float) {
        guard let player else { return }
        let params = [
            CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: clamped(intensity),
                                     relativeTime: 0),
            CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: clamped(sharpness),
                                     relativeTime: 0),
        ]
        // Send the live parameters; a failure (e.g. the engine died) is swallowed and the buzz is left as-is —
        // the next `stop` clears it.
        try? player.sendParameters(params, atTime: CHHapticTimeImmediate)
    }

    func stop() {
        guard let player else { return }
        // INSTANT, never trailing (Carl: "The moment I leave it… stopped"). Drop our reference first so a
        // concurrent decision can't double-stop, then ask the player to stop immediately; swallow any error.
        self.player = nil
        try? player.stop(atTime: CHHapticTimeImmediate)
    }

    /// Clamp a parameter to Core Haptics' legal 0…1 range (the velocity mapping is already clamped, but a
    /// defensive clamp keeps a future tuning mistake from throwing).
    private func clamped(_ value: Float) -> Float { min(1, max(0, value)) }
}
