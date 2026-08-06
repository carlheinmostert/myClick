import Foundation

// MARK: - StripVideoFocusPlayback — filmstrip plain-video focus play/pause (pure)
//
// AN35 / AN-T9: when a plain Video plate comes into filmstrip focus, autoplay the obscured
// render movie; pause when the plate scrolls out of focus; a tap on the focused plate toggles
// play/pause. Live Photos stay on long-press play-once (AN-T6) — this policy is plain-video only.
//
// Pure decisions for the Light Table host (`syncStripEmbeddedVideo` + plate tap). No AVFoundation.

enum StripVideoFocusPlayback {

    enum FocusAction: Equatable {
        /// Centred plain video is ready — start playback.
        case autoplay
        /// Focus left a loaded video (or the centred plate is no longer a playable video) — pause.
        case pause
        /// No transport change (still / Live / not ready / already playing on focus).
        case none
    }

    /// Decide play/pause when strip focus or surface readiness changes.
    ///
    /// - `focusedIsPlayablePlainVideo`: centred plate is video, not Live, not mid-render, motion allowed.
    /// - `surfaceReadyForFocusedFrame`: controller holds that frame and `isReady`.
    /// - `isPlaying`: current transport state.
    static func focusAction(focusedIsPlayablePlainVideo: Bool,
                            surfaceReadyForFocusedFrame: Bool,
                            isPlaying: Bool) -> FocusAction {
        if focusedIsPlayablePlainVideo, surfaceReadyForFocusedFrame {
            return isPlaying ? .none : .autoplay
        }
        // Not a focused playable video — pause if something is still playing (scroll-past / loupe / lens).
        return isPlaying ? .pause : .none
    }

    /// Whether a browse-mode single tap on the centred plate should toggle play/pause
    /// (after face / score / manual-obscure gates have declined the tap).
    ///
    /// C5 made this LOAD-BEARING. The control band's play/pause + scrubber row is gone (the loupe owns every
    /// transport), so this tap is the ONLY way to pause a playing strip video without opening the loupe. It
    /// survives C5 because it is a GESTURE on the photo, not chrome around it.
    ///
    /// `manualBlurAvailable` is the STILLS-ONLY answer for this plate (`StillOnlyEditAvailability`, founder
    /// decision 2026-07-27). Blur mode only pre-empts this tap where a mask can ACTUALLY be placed. Without
    /// that term, gating manual blur off video would have quietly killed the only strip pause control for any
    /// user who left Blur mode switched on: the tap was reserved for a placement that now always refuses, so it
    /// did nothing at all. Deliberately NOT defaulted — a new call site must state its answer rather than
    /// silently inherit "yes".
    static func shouldToggleOnPlateTap(focusedIsPlayablePlainVideo: Bool,
                                       surfaceReadyForFocusedFrame: Bool,
                                       manualObscureMode: Bool,
                                       manualBlurAvailable: Bool) -> Bool {
        // Blur-mode single tap places a mask — never steal that for play/pause, but only where it can place one.
        guard !(manualObscureMode && manualBlurAvailable) else { return false }
        return focusedIsPlayablePlainVideo && surfaceReadyForFocusedFrame
    }
}
