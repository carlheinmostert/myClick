import SwiftUI

/// THE CONSENT READ-BACK GATE — a deliberate pause before a consequential, irreversible consent.
///
/// Bringing a child into a Click makes that child's face recognisable to every member of the Click,
/// and the grant is forward-only (you can opt back out later, but you can't reach into photos already
/// taken). That is exactly the kind of consequence the user should sit with for a beat before they can
/// say yes — not a one-tap "Accept" they fat-finger. So the Accept action is GATED behind a ~5s
/// progress the user watches fill while they read the consent copy; only when it completes does Accept
/// become tappable.
///
/// It mirrors `FloatingToolPill`'s stepped arm window exactly (the same `Task.sleep` + per-step
/// `withAnimation(.linear)` ramp, and the same `reduceMotion` static-full branch), so the feel is the
/// app's one consistent "this is deliberate" cue rather than a new animation idiom.
///
/// **Resets on any input change.** If the user changes WHAT they're consenting to mid-pause — picks a
/// different child, switches the target Click — the gate must reset to 0 and Accept must disable again,
/// because the read-back they were partway through was for the OLD choice. The view calls `restart()`
/// from `.onChange` of the inputs; the model guarantees a fresh, full pause.
///
/// The GATING logic (progress → enabled, reset → disabled, restart → re-pause) is in the model, with no
/// SwiftUI in the decision path, so it is unit-tested directly.
@MainActor
final class ConsentReadBackGate: ObservableObject {
    /// 0 → 1 read-back progress; the ring/bar fills to this. 0 at rest (and after a reset).
    @Published private(set) var progress: CGFloat = 0
    /// Whether Accept is unlocked — TRUE only once `progress` has reached 1 via a completed `start()`.
    /// A `reset()` or a fresh `start()` drops it back to false (Accept disabled again).
    @Published private(set) var isAccepted = false

    /// The read-back duration. ~5s — long enough to read the consent copy, short enough not to feel
    /// punitive. A constant so the value lives in one place (and a test can reference it).
    static let readBackSeconds: Double = 5.0

    /// How many discrete steps the ramp animates over (mirrors `FloatingToolPill`'s 60-step arm ramp),
    /// so the bar moves smoothly rather than snapping.
    private static let steps = 60

    private var task: Task<Void, Never>?
    private var reduceMotion: Bool

    /// - Parameter reduceMotion: the INITIAL value (the view re-supplies the live environment value on
    ///   each `start(reduceMotion:)`, so this is just the default before the first call).
    init(reduceMotion: Bool = false) {
        self.reduceMotion = reduceMotion
    }

    deinit { task?.cancel() }

    /// Begin (or RESTART) the read-back: cancel any in-flight pass, drop to 0 / disabled, then ramp the
    /// progress to 1 over `readBackSeconds`, enabling Accept on completion. Calling it again restarts
    /// cleanly from 0 — the load-bearing reset-on-input-change behaviour.
    ///
    /// - Parameter reduceMotion: when true, the gate does not animate the ramp — it holds the bar FULL
    ///   for the whole window and only flips `isAccepted` at the end (mirrors `FloatingToolPill`'s
    ///   reduce-motion branch). The view passes the live `accessibilityReduceMotion` here; `nil` keeps
    ///   whatever value the gate already held (the tests' no-arg path).
    func start(reduceMotion: Bool? = nil) {
        if let reduceMotion { self.reduceMotion = reduceMotion }
        let reduced = self.reduceMotion   // the resolved (non-optional) value the ramp branches on
        task?.cancel()
        isAccepted = false
        progress = reduced ? 1 : 0

        task = Task { @MainActor in
            if reduced {
                // Hold the bar full, wait out the window, then unlock — no per-step animation.
                try? await Task.sleep(for: .seconds(Self.readBackSeconds))
                guard !Task.isCancelled else { return }
                isAccepted = true
                return
            }
            let stepNanos = UInt64(Self.readBackSeconds / Double(Self.steps) * 1_000_000_000)
            for i in 1...Self.steps {
                try? await Task.sleep(nanoseconds: stepNanos)
                if Task.isCancelled { return }
                withAnimation(.linear(duration: Self.readBackSeconds / Double(Self.steps))) {
                    progress = CGFloat(i) / CGFloat(Self.steps)
                }
            }
            if !Task.isCancelled { isAccepted = true }
        }
    }

    /// Cancel the read-back and return to 0 / Accept-disabled. Called when the gated choice changes
    /// under the user (a different child / Click), or when the consent surface goes away.
    func reset() {
        task?.cancel()
        task = nil
        progress = 0
        isAccepted = false
    }

    #if DEBUG
    /// Test-only: force the gate to its completed state synchronously, so a view test can render the
    /// "Accept enabled" frame without waiting out the 5s window. Production never calls this.
    func completeForTesting() {
        task?.cancel()
        task = nil
        progress = 1
        isAccepted = true
    }
    #endif
}

/// The small visual the gate drives: a thin determinate bar that fills as the read-back progresses,
/// captioned with what is happening. Monochrome (a white fill on a faint track — no colour-coding),
/// upright in both orientations (a horizontal bar has no orientation cue to counter-rotate). Passive —
/// it owns no action; the host's Accept button reads `gate.isAccepted`.
struct ConsentReadBackBar: View {
    @ObservedObject var gate: ConsentReadBackGate

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.25))
                    Capsule().fill(.primary)
                        .frame(width: max(0, geo.size.width * gate.progress))
                }
            }
            .frame(height: 6)
            .accessibilityElement()
            .accessibilityLabel("Reading time")
            .accessibilityValue(gate.isAccepted ? "Ready" : "\(Int(gate.progress * 100)) percent")

            Text(gate.isAccepted
                 ? "You can bring them in now."
                 : "Take a moment to read this before you bring them in.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
