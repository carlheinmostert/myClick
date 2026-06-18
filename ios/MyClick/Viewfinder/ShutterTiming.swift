import Foundation

/// THE SHUTTER-FEEDBACK TIMING LAW (issue #153 item 55) — pure functions over a `ShutterEventLog` timeline,
/// so the synchronous-feedback contract is decided by math the rig and the unit tests share, not by a human
/// ear. Stateless namespace; takes the event list in, returns numbers/verdicts out. No app, audio, or haptic
/// state is touched, so it runs identically on the sim, in a unit test, and behind the live rig readout.
///
/// THE CONTRACT (Carl, locked): the shutter's press cue fires SYNCHRONOUSLY with the press — each
/// `feedbackFired` sits within `feedbackWindowMs` of its `shutterPressed` — exactly ONCE per press, and NEVER
/// trails: there is no `feedbackFired` after the last `shutterPressed` + the window. (Since the item-55 revert
/// the press cue is the HAPTIC, fired through the `ShutterFeedback` seam; the audible cue is iOS's own
/// `capturePhoto` shutter sound, which the model also grabs SYNCHRONOUSLY at the press, so it tracks the press
/// the same way and never trails.) The async pipeline (`pipelineCompleted`) is FREE to land whenever; it is the
/// background obscure work and is ignored here.
enum ShutterTiming {
    /// How close to its press a feedback fire must land to count as "synchronous with the finger". 150ms is
    /// the rig's assertion threshold from the brief — comfortably above any main-thread hop jitter, far below
    /// a perceptible lag. The cue is fired on the SAME synchronous call as the press, so real gaps are ~0;
    /// this is a generous ceiling, not a target.
    static let feedbackWindowMs: Double = 150

    /// The largest gap, in milliseconds, between any `feedbackFired` and the most-recent `shutterPressed` that
    /// precedes it. nil when there are no fires. A value over `feedbackWindowMs` — or a fire with NO preceding
    /// press (treated as +infinity) — is the trailing/desync bug. `at` is in seconds, so we scale to ms.
    static func worstFeedbackGapMs(in events: [ShutterEventLog.Event]) -> Double? {
        var lastPressAt: Double?
        var worst: Double?
        for event in events {
            switch event.kind {
            case .shutterPressed:
                lastPressAt = event.at
            case .feedbackFired:
                let gapMs: Double
                if let press = lastPressAt {
                    gapMs = (event.at - press) * 1000
                } else {
                    // A fire with no preceding press is a hard contract violation — surface it as the worst
                    // possible gap so any caller comparing against the window fails loud.
                    gapMs = .greatestFiniteMagnitude
                }
                worst = max(worst ?? 0, gapMs)
            case .pipelineCompleted:
                break   // the silent background work — never bears on feedback timing.
            }
        }
        return worst
    }

    /// True when every fire is within the window of its press AND no fire trails the last press. The complete
    /// per-burst verdict the rig asserts: counts match (one fire per press), the worst gap is within the
    /// window, and nothing fired after the last press + window. `pipelineCompleted` events are ignored — they
    /// may trail freely.
    static func isContractSatisfied(_ events: [ShutterEventLog.Event]) -> Bool {
        let presses = events.filter { $0.kind == .shutterPressed }
        let fires = events.filter { $0.kind == .feedbackFired }
        guard presses.count == fires.count else { return false }
        // Every fire close to a press.
        if let worst = worstFeedbackGapMs(in: events), worst > feedbackWindowMs { return false }
        // Nothing fired after the last press + window.
        guard let lastPressAt = presses.last?.at else { return fires.isEmpty }
        let cutoff = lastPressAt + feedbackWindowMs / 1000
        if fires.contains(where: { $0.at > cutoff }) { return false }
        return true
    }
}
