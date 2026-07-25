// MyClick/Enrolment/EnrolmentSpeech.swift
//
// The PURE decision layer for the spoken pose-prompt feature: WHAT to say and WHEN.
//
// During guided enrolment the on-screen instruction ("Slowly turn your head to the left", "Find Mia again…",
// the get-ready countdown) is useless the moment the operator's head turns — especially front-camera
// self-enrolment, where they cannot see the screen. A voice reads each prompt aloud so the pose
// instruction lands by ear.
//
// This file holds ONLY the pure, testable seam:
//   - `EnrolmentPrompt` — the distilled spoken-relevant state (countdown / find-subject / pose / silent),
//     derived from the model's published prompt stream WITHOUT any reference to AVFoundation.
//   - the phrasing MAP — on-screen text → natural spoken English ("Slowly turn left and tip your chin up" →
//     "Slowly turn to the left and tip your chin up"). This map never redefines the on-screen copy (that lives
//     on `EnrolmentPose.nudge`); it only supplies the spoken form, softened with the gentle words the ear expects.
//   - `SpeechGate` — the dedupe: speak a prompt ONLY when it CHANGES (speak-once-per-distinct-prompt),
//     and tell the caller to CANCEL/REPLACE the prior utterance when a new pose is asked. No per-frame
//     babble.
//
// The actual `AVSpeechSynthesizer` call, the audio-session juggling, and the VoiceOver gate live in
// `EnrolmentVoice` (the impure coordinator). Keeping the decision pure means the speak-once + phrasing
// logic is fully unit-tested without a speech engine, an audio route, or a simulator.

import Foundation

/// The spoken-relevant snapshot of the enrolment prompt stream, in PRECEDENCE order. The model surfaces
/// three overlapping on-screen lines — a get-ready countdown, a "Find <name> again…" subject-lock-lost
/// line, and a single pose nudge — and the view composes them with a fixed precedence (lock-lost beats
/// nudge; the countdown owns the screen before the harvest arms). This enum captures the ONE thing the
/// voice should be saying at a given instant, already resolved to that precedence, so the gate compares
/// like-for-like.
///
/// Equatable is the whole point: two prompts are "the same" (and so must NOT be re-spoken) exactly when
/// they are `==`. A pose that stays put frame after frame yields the same `.pose` value every time, so the
/// gate stays silent until the asked pose actually changes.
enum EnrolmentPrompt: Equatable {
    /// The one-time get-ready beat before the harvest arms: 3, then 2, then 1. Each distinct number is its
    /// own prompt, so the voice counts down out loud ("three… two… one") rather than repeating a number.
    case countdown(Int)
    /// The subject lock has been lost past its grace: ask for the subject back, by name. Carries the name
    /// so a rename (or a different person) re-speaks; the same name held across frames does not.
    case findSubject(name: String)
    /// A live pose nudge — the exact on-screen `EnrolmentPose.nudge` text (e.g. "Slowly turn your head to the left").
    /// The gate keys on this raw text; `spokenPhrase` maps it to its natural ear form. A nudge that holds
    /// across frames is the same `.pose` value, so it is spoken once and not repeated.
    case pose(onScreen: String)
    /// Nothing to say — a quiet screen (no face, an already-satisfied look, review, pre-arm). The voice
    /// says nothing AND forgets the last phrase, so the very next prompt always speaks even if it repeats a
    /// phrase said before the quiet gap.
    case silent

    /// Resolve the model's three published prompt signals into the single prompt the voice should speak,
    /// applying the SAME precedence the on-screen view uses (so the ear and the screen never disagree):
    ///   1. a running countdown owns everything (the harvest has not armed yet);
    ///   2. otherwise a lost subject lock beats any pose nudge (get the right child back first);
    ///   3. otherwise the live pose nudge, if any;
    ///   4. otherwise silence.
    ///
    /// - Parameters:
    ///   - countdown: the model's `countdown` (3/2/1, or nil when no beat is running).
    ///   - subjectLockLost: the model's `subjectLockLost` (the trigger is silent until re-acquired).
    ///   - name: the person's current name, for the "Find <name> again" line.
    ///   - nudge: the model's `nudge` (a pose instruction, or nil for a quiet screen).
    static func resolve(countdown: Int?, subjectLockLost: Bool, name: String, nudge: String?) -> EnrolmentPrompt {
        if let countdown { return .countdown(countdown) }
        if subjectLockLost { return .findSubject(name: name) }
        if let nudge, !nudge.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .pose(onScreen: nudge)
        }
        return .silent
    }

    /// The natural, spoken-English phrase for this prompt, or nil when there is nothing to say (`.silent`).
    /// This is the PHRASING MAP: the on-screen copy is terse and visual ("Turn left", "3"); the spoken form
    /// is a calm full sentence for the ear. The on-screen text is never altered — only this spoken form is.
    var spokenPhrase: String? {
        switch self {
        case .countdown(let n):
            // Spoken as a calm word, not a digit, so it reads as a count and not a label.
            return EnrolmentPrompt.countdownWord(n)
        case .findSubject(let name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Find them again." : "Find \(trimmed) again."
        case .pose(let onScreen):
            return EnrolmentPrompt.spokenPose(for: onScreen)
        case .silent:
            return nil
        }
    }

    /// A calm spoken word for a get-ready number. Beyond 3 (defensive) we just speak the digit.
    static func countdownWord(_ n: Int) -> String {
        switch n {
        case 3: return "Three."
        case 2: return "Two."
        case 1: return "One."
        case 0: return "Go."
        default: return "\(n)."
        }
    }

    /// Map a terse on-screen pose nudge to its natural spoken form. Keyed on the EXACT `EnrolmentPose.nudge`
    /// strings, so this stays in lockstep with the enum's copy; an unrecognised string falls through to the
    /// on-screen text unchanged (fail-soft — the operator still hears a sensible instruction, never silence
    /// where a prompt was wanted). The spoken forms add the gentle words a person uses out loud ("to the",
    /// "a little") that read as clutter on screen but land naturally by ear.
    static func spokenPose(for onScreen: String) -> String {
        if let mapped = poseSpeechMap[onScreen] { return mapped }
        return onScreen
    }

    /// The phrasing map: on-screen `EnrolmentPose.nudge` text → spoken-English phrase. Centralised so the
    /// test asserts every pose's nudge has (or deliberately lacks) a softened spoken form, and so a future
    /// copy change to a nudge is caught by the round-trip test rather than silently de-mapping.
    static let poseSpeechMap: [String: String] = [
        "Look straight at me":                      "Look straight at me.",
        "Slowly turn your head to the left":        "Slowly turn your head to the left.",
        "Slowly turn your head to the right":       "Slowly turn your head to the right.",
        "Slowly tip your head up":                  "Slowly tip your head up.",
        "Slowly tip your head down":                "Slowly tip your head down.",
        "Slowly turn left and tip your chin up":    "Slowly turn to the left and tip your chin up.",
        "Slowly turn right and tip your chin up":   "Slowly turn to the right and tip your chin up.",
        "Slowly turn left and tip your chin down":  "Slowly turn to the left and tip your chin down.",
        "Slowly turn right and tip your chin down": "Slowly turn to the right and tip your chin down.",
        "Look straight and smile":                  "Look straight at me, and smile.",
        // The re-centre beat between poses (snap -> confirm -> re-centre -> next): asked after a pose banks,
        // until the subject is frontal again. Keyed on `EnrolmentModel.recentrePrompt` so the model can write
        // that exact string into `nudge` and this map softens it for the ear.
        "Look straight at the camera":      "Look straight at the camera.",
    ]
}

/// The DEDUPE gate: speak a prompt ONLY when it changes. Holds the last prompt that was actually spoken
/// (not merely seen), and for each incoming prompt returns the action the coordinator should take.
///
/// "Changed" is value equality on `EnrolmentPrompt`: the same pose held across many frames is the same
/// value and so is spoken once; a new pose, a countdown tick, or the appearance of the find-subject line
/// is a different value and re-speaks (cancelling and replacing whatever was mid-utterance). `.silent`
/// speaks nothing and RESETS the memory, so a phrase repeated after a quiet gap is spoken afresh rather
/// than suppressed as a "duplicate" of something said before the screen went quiet.
///
/// A value type with `mutating` advance, so it is trivially testable with no engine: feed it a sequence of
/// prompts and assert the actions. The coordinator owns one instance and calls `advance` on each change.
struct SpeechGate {
    /// What the coordinator should do with an incoming prompt.
    enum Action: Equatable {
        /// Cancel any in-flight utterance and speak this phrase. Carries the spoken (mapped) phrase.
        case speak(String)
        /// Do nothing: this prompt is the same as the last one spoken (or it is silent with nothing to say).
        case stay
    }

    /// The last prompt that resulted in speech. nil at the start and after any `.silent`, so the next
    /// distinct (or even repeated-after-silence) prompt speaks.
    private(set) var lastSpoken: EnrolmentPrompt?

    init() {}

    /// Decide the action for `prompt` and update the memory. Pure aside from the in-struct state mutation.
    ///
    /// - `.silent` → never speak, and CLEAR the memory (a later repeat speaks afresh).
    /// - a prompt that has no spoken phrase (defensive) → never speak, memory unchanged.
    /// - a prompt equal to `lastSpoken` → `.stay` (the dedupe: speak-once-per-distinct-prompt).
    /// - anything else → `.speak(phrase)`, and record it as the last spoken prompt (so the coordinator
    ///   cancels/replaces the prior utterance with this one).
    mutating func advance(_ prompt: EnrolmentPrompt) -> Action {
        if prompt == .silent {
            lastSpoken = nil
            return .stay
        }
        guard let phrase = prompt.spokenPhrase else {
            // No phrase to speak (only `.silent` returns nil today; defensive for future cases). Leave the
            // memory untouched so a real prompt still speaks next.
            return .stay
        }
        if prompt == lastSpoken { return .stay }
        lastSpoken = prompt
        return .speak(phrase)
    }

    /// Forget the last spoken prompt without speaking — used when the voice is (re)activated or the screen
    /// is left, so the first prompt after a fresh start always speaks even if it matches the last one from
    /// a previous sitting.
    mutating func reset() {
        lastSpoken = nil
    }
}
