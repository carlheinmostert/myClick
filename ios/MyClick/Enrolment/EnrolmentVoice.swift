// MyClick/Enrolment/EnrolmentVoice.swift
//
// The IMPURE coordinator for the spoken pose-prompt feature: it owns the `AVSpeechSynthesizer`, its
// audio-session DEMAND (raised on the app-wide `AppAudioSession` owner, not set on the shared session
// directly — AN4 Part 2), the VoiceOver gate, and the on/off setting — and it drives the pure `SpeechGate`
// decision (in EnrolmentSpeech.swift) to decide WHAT to say and WHEN.
//
// Everything spoken is on-device and ephemeral: `AVSpeechSynthesizer` is Apple's built-in, fully
// on-device text-to-speech (no third-party SDK, no network). Nothing spoken is persisted or leaves the
// phone — there is no audio file, no transcript, no log of the words.

import Foundation
import AVFoundation
import UIKit

/// Reads the live enrolment prompt stream aloud during guided capture.
///
/// Call `activate()` when the guided sweep becomes visible/armed, feed it every prompt-stream change via
/// `update(countdown:subjectLockLost:name:nudge:)`, and call `deactivate()` when the sweep is left or
/// stopped. The coordinator:
///   - resolves the three published prompt signals to a single `EnrolmentPrompt` (precedence-correct),
///   - runs them through the pure `SpeechGate` so a prompt is spoken ONCE per distinct change (no
///     per-frame babble), cancelling and replacing the prior utterance when a new pose is asked,
///   - speaks via `AVSpeechSynthesizer`, and
///   - raises an audio-session DEMAND that DUCKS (not kills) other audio so the camera's own posture and any
///     background audio coexist with the spoken prompt. The demand goes to `AppAudioSession`, the app-wide
///     owner, which resolves the union of every component's demand into one category (AN4 Part 2) — this
///     coordinator no longer sets a category on the shared session itself.
///
/// It is silent — does nothing at all — when the feature is toggled off OR when VoiceOver is running (so
/// the system screen reader, which already reads the on-screen labels, is never doubled up). The
/// activate/deactivate calls are idempotent and cheap, so the view can call them from lifecycle hooks
/// without bookkeeping.
///
/// @MainActor: all of `AVSpeechSynthesizer`, the setting read, and the VoiceOver check are main-thread
/// concerns, and the view drives this from main-thread lifecycle/onChange hooks.
@MainActor
final class EnrolmentVoice {
    /// Apple's on-device speech engine. Output-only; never records. Held for the object's life so a new
    /// utterance can cancel the prior one (replace-on-change) on the same synthesizer.
    private let synthesizer = AVSpeechSynthesizer()

    /// The pure dedupe gate. The coordinator is a thin shell around this: it just maps lifecycle + the
    /// prompt stream onto `gate.advance(...)` and turns `.speak` into an utterance.
    private var gate = SpeechGate()

    /// Whether the spoken-prompt feature is currently enabled (the persisted AppSettings toggle, possibly
    /// further gated by the camera facing). Pushed in by the view via `setEnabled`. When false the
    /// coordinator is inert: `update` never speaks and `activate` does not claim the audio session.
    private var isEnabled = false

    /// Whether we hold a raised audio-session demand we are responsible for dropping. Tracked so
    /// `deactivate()` only drops a demand we raised, and so re-activation is idempotent.
    private var sessionActive = false

    /// Injectable VoiceOver probe so the gate-vs-VoiceOver behaviour is testable without the accessibility
    /// stack. Production reads the live `UIAccessibility.isVoiceOverRunning`.
    private let isVoiceOverRunning: () -> Bool

    /// - Parameter isVoiceOverRunning: probe for whether the system screen reader is active. Defaults to
    ///   the live value; injectable for tests.
    init(isVoiceOverRunning: @escaping () -> Bool = { UIAccessibility.isVoiceOverRunning }) {
        self.isVoiceOverRunning = isVoiceOverRunning
    }

    // MARK: - Enablement

    /// Set whether the feature is on. Called on appear and whenever the toggle or the camera facing
    /// changes. Turning it OFF stops any in-flight utterance and releases the audio session immediately;
    /// turning it ON (while active) does nothing until the next prompt — we never speak a stale prompt on
    /// a toggle flip.
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if !enabled {
            stopSpeaking()
            tearDownSession()
            gate.reset()
        }
    }

    // MARK: - Lifecycle

    /// Begin a fresh speaking session: forget the last spoken prompt (so the first prompt after appearing
    /// always speaks) and claim the audio session. A no-op when the feature is off or VoiceOver is running.
    /// Idempotent.
    func activate() {
        gate.reset()
        guard shouldSpeak else { return }
        configureSessionIfNeeded()
    }

    /// End the speaking session: stop any in-flight utterance, release the audio session (restoring any
    /// audio we ducked), and forget the last prompt. Called from the view's `.onDisappear` and whenever the
    /// harvest stops. Idempotent and safe to call when nothing is active.
    func deactivate() {
        stopSpeaking()
        tearDownSession()
        gate.reset()
    }

    // MARK: - Prompt stream

    /// Feed the coordinator the model's three published prompt signals. Resolves them (precedence-correct)
    /// to one `EnrolmentPrompt`, runs the pure gate, and speaks the result if (and only if) the prompt
    /// changed. A no-op when the feature is off or VoiceOver is running — except it still advances the gate
    /// so the dedupe memory stays correct, so re-enabling mid-sweep does not re-speak a prompt that was
    /// "current" while muted. Call on every change to `countdown`, `subjectLockLost`, `name`, or `nudge`.
    func update(countdown: Int?, subjectLockLost: Bool, name: String, nudge: String?) {
        let prompt = EnrolmentPrompt.resolve(countdown: countdown,
                                             subjectLockLost: subjectLockLost,
                                             name: name,
                                             nudge: nudge)
        let action = gate.advance(prompt)
        guard shouldSpeak, case .speak(let phrase) = action else { return }
        speak(phrase)
    }

    // MARK: - Speaking

    /// Whether the coordinator should actually emit sound right now: the feature is enabled AND VoiceOver
    /// is NOT running. (When VoiceOver runs it already narrates the on-screen prompt labels, so a second
    /// voice would talk over it — house accessibility choice: defer entirely to VoiceOver.)
    private var shouldSpeak: Bool { isEnabled && !isVoiceOverRunning() }

    /// Cancel any in-flight utterance and speak `phrase`. Claims the audio session first (idempotent) so
    /// the very first prompt of a sweep ducks other audio before it starts. The cancel-then-speak is the
    /// replace-on-change behaviour: a new pose interrupts the old one mid-word rather than queueing behind it.
    private func speak(_ phrase: String) {
        configureSessionIfNeeded()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: phrase)
        // A touch under the default rate so a turning operator catches the whole instruction; the system
        // default voice for the device locale keeps it on-device with no asset download.
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        synthesizer.speak(utterance)
    }

    /// Stop any in-flight utterance immediately. Safe when nothing is speaking.
    private func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    // MARK: - Audio session (camera + speech coexistence)

    /// Configure and activate the audio session so spoken prompts coexist with the live `AVCaptureSession`
    /// and any background audio.
    ///
    /// CATEGORY `.playback` with options `.duckOthers` + `.mixWithOthers`:
    ///   - `.playback` is an OUTPUT-only category — the right posture, because enrolment capture is
    ///     video/photo frames only and this flow takes NO microphone input, so we never need a recording
    ///     category. (Justification for not using `.playAndRecord`: there is no audio capture anywhere in
    ///     the enrolment pipeline — `AVCaptureSession` here carries a video input for frames and no audio
    ///     input — so claiming a record-capable category would needlessly route the mic and risk fighting
    ///     the capture session for the input. `.playback` is strictly correct.)
    ///   - `.duckOthers` lowers (not silences) other audio — music, a podcast — while a prompt speaks, then
    ///     restores it, so the parent's background audio survives the sweep.
    ///   - `.mixWithOthers` lets our output sit alongside other sessions rather than interrupting them.
    ///
    /// Activated lazily on the first prompt (or on `activate()`), so a sweep with the feature off — or one
    /// where no prompt ever fires — never touches the shared audio session. Failures are logged loud, never
    /// silent (no-silent-fallbacks): a session that won't activate just means the prompt may not duck
    /// cleanly, which is non-fatal to enrolment, so we proceed to speak regardless rather than fail the sweep.
    ///
    /// AN4 Part 2 — this no longer sets the category itself. It raises a `.spokenPrompt` DEMAND on
    /// `AppAudioSession`, the app-wide owner, which is what stops this writer and the camera's microphone
    /// posture from silently overwriting each other. The posture above is unchanged: `AppAudioSessionPlan`'s
    /// spoken-prompt row is `.playback` / `.spokenAudio` / `[.duckOthers, .mixWithOthers]`, the exact category,
    /// mode and options this method used to set. That row exists BECAUSE of this writer — the four-row table
    /// AN4 Part 2 specified could not express "duck rather than interrupt", and folding this into the
    /// interrupting playback row would have silently turned "lower the parent's music while I read the prompt"
    /// into "stop the parent's music".
    private func configureSessionIfNeeded() {
        guard !sessionActive else { return }
        if AppAudioSession.shared.raise(.spokenPrompt, owner: self) {
            sessionActive = true
        } else {
            // Loud log lives in `AppAudioSession` (content-free — an audio-route state error carries no PII).
            // We do NOT abort the prompt: speech may still play on the default route; we just may not duck
            // cleanly. `sessionActive` stays false so the next prompt re-attempts.
            NSLog("EnrolmentVoice: audio session activate failed")
        }
    }

    /// Release the demand we raised, letting other sessions resume (un-duck). Only acts on a demand we
    /// actually raised, so this stays idempotent and safe to call when nothing is active.
    private func tearDownSession() {
        guard sessionActive else { return }
        sessionActive = false
        AppAudioSession.shared.drop(.spokenPrompt, owner: self)
    }
}
