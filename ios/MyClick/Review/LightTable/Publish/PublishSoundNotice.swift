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

    /// The notice for a publish that is starting, or nil for "say nothing".
    ///
    /// `hasAudio` is the clip's OWN audio-track probe: `false` for a muted clip, `nil` for a still and for a
    /// clip whose probe has not resolved. Only a POSITIVE answer speaks. Saying it on `nil` would tell a parent
    /// who muted the microphone that their silent clip has sound — a false statement about their own recording,
    /// and the surest way to teach them to ignore the line that matters.
    static func message(hasAudio: Bool?) -> String? {
        hasAudio == true ? line : nil
    }
}
