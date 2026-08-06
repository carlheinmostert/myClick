// MyClick/Review/LightTable/PlaybackSoundControl.swift
//
// THE THREE-STATE PLAYBACK SOUND CONTROL (workline AN4 Part 2).
//
// Until AN4 Part 1 no clip myClick recorded had an audio track, so no playback surface needed a sound
// control and most did not have one. The moment a mic-on clip exists, an unmutable player is a product
// defect — and an unmute offered on a clip that has no sound at all is a different one.
//
// This file is the WHOLE state machine: a pure function of two inputs (does the asset carry audio, has the
// user asked for sound) and the glyph names that go with it. It lives in one place precisely so the loupe's
// video transport, the loupe's Live key-photo scrub and the Stream cannot drift into showing different
// answers for the same clip.
//
// THERE WERE FOUR SURFACES; THERE ARE THREE. AN4 Part 2 put a glyph in the filmstrip band's plain-video
// transport row too, and C5 then took that whole row off the band (the filmstrip owns the SET, the loupe owns
// the PHOTO, including every transport). The strip's player still HONOURS the preference on every load — it
// simply no longer offers a control to change it.

import SwiftUI

/// What the sound control is currently saying. Derived, NEVER stored — see `resolve`.
enum PlaybackSoundState: Equatable {
    /// The user asked for sound and the clip has it.
    case on
    /// The clip has sound; the user silenced it. Every surface opens here (AN4 decision 2).
    case mutedByUser
    /// This clip carries no audio track at all. Dimmed and non-interactive: there is nothing to unmute.
    case noAudio
    /// We do not know yet — the asset's audio-track probe has not resolved. Dimmed and non-interactive,
    /// like `noAudio`, but deliberately a DIFFERENT shape (see `glyphName`).
    case unknown

    /// The entire three-state machine. `hasAudio == nil` means the probe is still in flight.
    ///
    /// The clip's audio comes FIRST: a clip with no sound offers nothing to unmute regardless of what the
    /// user last asked for, and the Light Table's sound preference is remembered for the run of the app
    /// (AN4 decision 5), so `userWantsSound` is routinely true while paging onto a silent clip.
    static func resolve(hasAudio: Bool?, userWantsSound: Bool) -> PlaybackSoundState {
        guard let hasAudio else { return .unknown }
        guard hasAudio else { return .noAudio }
        return userWantsSound ? .on : .mutedByUser
    }

    /// The SF Symbol. Monochrome throughout, per the house rule — the three states are separated by SHAPE
    /// and by dimming, never by colour.
    ///
    /// `noAudio` uses `waveform.slash`, a different shape rather than a dimmed mute glyph, because "you
    /// muted this" and "this clip has no sound" are precisely the two states a user will confuse and
    /// dimming alone does not separate them.
    ///
    /// `unknown` must NOT borrow that shape. `waveform.slash` is a POSITIVE CLAIM that the clip has no
    /// sound, and during the probe window we do not know that — asserting it and then contradicting it a
    /// beat later is exactly the flicker this control is supposed to avoid. It gets a plain `speaker.fill`
    /// instead: a speaker with neither waves nor a slash makes no claim in either direction, and dimmed +
    /// non-interactive it reads as "the sound control, not ready yet".
    var glyphName: String {
        switch self {
        case .on:          return "speaker.wave.2.fill"
        case .mutedByUser: return "speaker.slash.fill"
        case .noAudio:     return "waveform.slash"
        case .unknown:     return "speaker.fill"
        }
    }

    /// Whether tapping does anything. Both the no-audio and the not-yet-known states are inert — offering
    /// an unmute that cannot sound (or that we cannot honestly promise will) is the fake-transport failure
    /// this surface's play/pause has always refused.
    var isInteractive: Bool {
        switch self {
        case .on, .mutedByUser: return true
        case .noAudio, .unknown: return false
        }
    }

    /// Glyph opacity. The two inert states are dimmed to the same degree the surrounding transport controls
    /// dim when they are not ready (`opacity(0.5)` in `EmbeddedVideoPlaybackControls` / `LivePhotoKeyPhotoScrub`).
    var glyphOpacity: Double { isInteractive ? 1 : 0.5 }

    /// VoiceOver label. States the CLIP's condition for the inert cases rather than naming an action the
    /// control cannot perform.
    var accessibilityLabel: String {
        switch self {
        case .on:          return "Mute sound"
        case .mutedByUser: return "Unmute sound"
        case .noAudio:     return "This clip has no sound"
        case .unknown:     return "Checking for sound"
        }
    }
}

/// The Light Table's sound glyph, sized and styled as `BandPlayPauseButton`'s sibling — same 34pt frame,
/// same 15pt semibold symbol, same plain button style — so it seats into the loupe's video transport and the
/// loupe's Live key-photo scrub without touching either of their heights.
///
/// ORIENTATION: no counter-rotation, deliberately, matching `BandPlayPauseButton` and `ExclusiveScrubSlider`
/// beside it — these rows rotate WITH the interface, so a counter-rotated glyph here would be the only
/// thing in the row sitting at an angle. (The counter-rotation rule applies to glyphs pinned to a surface
/// that does NOT rotate; this row is not one.)
struct PlaybackSoundButton: View {
    let state: PlaybackSoundState
    let accessibilityIdentifier: String
    let onToggle: () -> Void

    var body: some View {
        Button(action: { guard state.isInteractive else { return }; onToggle() }) {
            Image(systemName: state.glyphName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(state.glyphOpacity))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Non-interactive states are disabled rather than merely ignoring the tap, so VoiceOver and the hit
        // test agree with the dimming instead of offering a control that silently does nothing.
        .disabled(!state.isInteractive)
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityLabel(state.accessibilityLabel)
    }
}

/// A stable per-surface identity for `AppAudioSession`'s demand set, for surfaces that are SwiftUI value
/// types and so have no `self` to key on.
///
/// The audio owner keys demands by OBJECT IDENTITY precisely so two players cannot cancel each other's
/// demand — the Stream's five-photo wheel can mount five video surfaces at once. A `View` struct cannot be
/// that key, so it holds one of these in `@State`: SwiftUI creates it once per view identity and keeps it for
/// the view's lifetime, which is exactly the demand's lifetime. Reference-typed and intentionally empty; the
/// instance IS the whole payload.
final class PlaybackSoundOwnerToken {}

/// The accessibility identifiers the Light Table sound glyphs carry, spelled out in one place so automation and
/// the views cannot disagree.
///
/// There were three. The filmstrip's went with the band's plain-video transport row (C5 — the filmstrip owns the
/// SET, the loupe owns the PHOTO, including every transport), so both remaining glyphs are the loupe's.
enum PlaybackSoundControlIdentifier {
    /// The loupe's plain-video transport row.
    static let loupeVideo = "loupe.video.sound"
    /// The loupe's Live key-photo scrub row (AN4 decision 8 — in scope, and it gets the same control).
    static let loupeLive = "loupe.live-key-photo.sound"
}
