import Foundation

// MARK: - PublishSoundNotice — the honesty line at the moment a clip's sound leaves the phone (A80)
//
// AN4 Part 1 made a recorded clip carry an audio track, and this wave made PUBLISHING carry it too
// (`StreamVideoTrimmer` copies the audio through; `StreamVideoWire` measures and seals it). Sound is the one
// thing myClick deliberately does not protect: faces are obscured, voices are not.
//
// THERE IS ALREADY A LINE AT CAPTURE — `ToggleSpec.mic.onMeaning`, shown beside the mic chip in the Format
// sheet the moment the microphone is switched on. It is not a substitute for this one. At capture you are
// recording a room; at publish you are sending other people's voices to other people's phones. Same fact,
// different stakes, and the second moment is the one where it bites.
//
// PER CLIP, NEVER ONCE PER LIFETIME. A "you have seen this" flag would let the product claim consent on the
// strength of a sheet somebody read months ago, which is exactly the kind of claim this project does not make.
// The condition is the clip, not the reader: a parent who muted the microphone never sees this at all, and a
// parent who did not is told every single time, at the point it costs them something.
enum PublishSoundNotice {

    /// The sentence. Two clauses on purpose: the fact about this clip, then the limit that makes the fact
    /// matter. It never says "faces are safe" — it says what is obscured and what is not.
    static let line = "This clip has sound. Faces are obscured; voices aren't."

    /// THE THIRD CASE, and the one A80's first cut left silent.
    ///
    /// The probe is a tri-state and always was: `true`, `false`, and NOT YET — a clip whose surfaces have been
    /// torn down (viewing a destination lens does exactly that, which is precisely a moment somebody is about to
    /// publish) and whose session probe has not landed. On that third answer the clip published with its audio
    /// and the app said nothing at all. A sound-bearing clip going out in silence is the exact failure this
    /// notice exists to prevent, and "we were not sure" is not a reason to say nothing — it is the reason to say
    /// what we do know.
    ///
    /// IT DOES NOT CLAIM SOUND, which is what keeps A80's own rule intact: telling a parent who muted the
    /// microphone that their silent clip has voices is a false statement about their own recording and the
    /// surest way to teach them to ignore the line that matters. This asserts nothing about the clip and states
    /// the limit that holds either way.
    static let uncertainLine = "Couldn't check this clip for sound. If it has any, voices aren't obscured."

    /// The notice for a publish that is starting, or nil for "say nothing".
    ///
    /// `hasAudio` is the clip's OWN audio-track probe: `false` for a muted clip, `nil` when it has not resolved.
    /// `isVideo` is what separates "not resolved" from "there is nothing to resolve" — a photo carries no sound
    /// and must stay silent, and without this the two were the same `nil` and could not be told apart.
    ///
    /// Only a POSITIVE answer claims sound; an unresolved one names the uncertainty; a muted clip and a photo
    /// say nothing, because for them there is nothing true to say.
    static func message(hasAudio: Bool?, isVideo: Bool) -> String? {
        guard isVideo else { return nil }
        switch hasAudio {
        case .some(true):  return line
        case .some(false): return nil
        case .none:        return uncertainLine
        }
    }
}
