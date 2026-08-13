import SwiftUI

/// THE TRANSPORT — one control, used by video AND Live Photos (A59, Carl 2026-08-06).
///
/// His words: "I want the same toolbar to be used for both the live photo and the video, where the sound, the
/// play/pause button, and the scrubber control are in the bottom toolbar. They should be very consistent. They
/// should be the same control, in fact."
///
/// THEY WERE ALREADY ALMOST THE SAME AND THAT WAS THE PROBLEM. Two structs sat in the same seat with the same
/// plate, the same slider and the same sound glyph — and disagreed about the details: the Live row carried a
/// play button and put sound on the RIGHT, the video row had no play button at all and put sound on the LEFT.
/// Two implementations kept in step by discipline drift; one implementation cannot.
///
/// A63 (Carl 2026-08-07) — IT IS NOT AN OBJECT ON THE PICTURE ANY MORE. The row used to sit inside a hard black
/// `Capsule`, which put two design languages a few points apart at the bottom of the same screen: the band below
/// it DISSOLVES (a soft gradient, no plate, no outline) and this sat ON the photo as a pill. The capsule is gone,
/// the row is seated to the PICTURE's edges like the band, and it carries the band's own text shadow plus a soft
/// shade of its own. Two rows, one language.
///
/// PLAY MOVES INTO THE ROW, which is what fixes A-T50. A plain video's play control used to be a disc in the
/// MIDDLE of the picture, so it physically covered faces — and a tap meant for a face played the clip instead.
/// Carl reported it three times across builds 2259, 2346 and 2349. The centre of the picture belongs to the
/// picture; the transport belongs in the transport.
///
/// WHAT STAYS DIFFERENT, DELIBERATELY: what the scrubber COMMITS. On a video it seeks playback. On a Live Photo
/// it chooses the key frame, and letting go OFFERS that choice rather than taking it (`onScrubEnded` raises the
/// prompt). Making those identical would not be consistency, it would be deleting a feature — so the control is
/// one control and the meaning of a scrub is the one thing it takes as configuration.
///
/// THE HEIGHT LAW: this row is EXACTLY `LoupeTransportRow.height` and nothing else goes in it. Its scar is that
/// a second stacked child once took it past that height, and seated by its bottom edge the surplus rode up over
/// the picture and lifted the row off the Provenance band. Two lines: controls, then times.
struct LoupeTransportControls: View {
    /// The Live-Photo mode's extra inputs. `nil` means plain-video playback.
    struct KeyPhotoScrub {
        /// The frame's current key time, so the bar opens on the existing pick.
        let currentTimeSeconds: Double?
        /// The key is the full-resolution shutter still rather than a movie frame — worth saying, because the
        /// difference is visible quality and a seconds reading would imply otherwise.
        let isFullResShutter: Bool
        /// The finger lifted. OFFERS the pick; it does not commit it.
        let onScrubEnded: (Double) -> Void
    }

    @ObservedObject var controller: EmbeddedRenderMovieController
    /// Resolved by the host from `LightTableSession.playbackSoundOn` (the app-wide `PlaybackSoundPreference`
    /// since A79) + the controller's own audio probe.
    let soundState: PlaybackSoundState
    let onToggleSound: () -> Void
    var keyPhoto: KeyPhotoScrub?

    @State private var scrub: Double = 0
    @State private var isScrubbing = false

    private var isKeyPhotoMode: Bool { keyPhoto != nil }

    var body: some View {
        VStack(spacing: LoupeTransportRow.rowSpacing) {
            // ONE ORDER FOR BOTH: sound, SCRUBBER, play. The two rows used to disagree about the order and there
            // is no reason for a Live Photo's controls to sit in a different order from a video's.
            //
            // A63 — THE SCRUBBER IS IN THE MIDDLE, which it was not. The order was sound, play, scrubber: two
            // 34pt glyphs on the left and nothing on the right, so the slider began a third of the way across and
            // ran to the edge. The times row DIRECTLY BELOW IT is symmetric (a left-aligned position and a
            // right-aligned duration), and it is that pairing — a lopsided bar over a balanced caption — that
            // read as broken rather than merely asymmetric. One glyph each side puts the slider's ends where the
            // two times sit.
            HStack(spacing: 10) {
                PlaybackSoundButton(state: soundState,
                                    accessibilityIdentifier: isKeyPhotoMode
                                        ? PlaybackSoundControlIdentifier.loupeLive
                                        : PlaybackSoundControlIdentifier.loupeVideo,
                                    onToggle: onToggleSound)
                ExclusiveScrubSlider(
                    value: $scrub,
                    range: 0...max(controller.durationSeconds, 0.01),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        controller.setScrubbing(editing)
                        // Scrub-END does not COMMIT a key photo. Scrubbing is looking; committing is a separate
                        // deliberate act, so the finger lifting only OFFERS. A silent commit here is what once
                        // latched the shutter-still pick and grew this row an extra button.
                        if !editing { keyPhoto?.onScrubEnded(scrub) }
                    },
                    onValueChanged: { controller.seek(to: $0) })
                    .frame(height: LoupeTransportRow.sliderHeight)
                // Disabled until the render movie is ready — honest, never a fake transport.
                BandPlayPauseButton(isPlaying: controller.isPlaying, surface: .loupe,
                                    onToggle: { controller.togglePlayPause() })
                    .disabled(!controller.isReady)
                    .opacity(controller.isReady ? 1 : 0.5)
            }

            HStack {
                Text(keyPhoto?.isFullResShutter == true && !isScrubbing
                     ? "Key · shutter"
                     : String(format: "%.1fs", scrub))
                Spacer()
                Text(String(format: "%.1fs", controller.durationSeconds))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.white.opacity(0.8))
        }
        .padding(.horizontal, LoupeTransportRow.horizontalPadding)
        .padding(.vertical, LoupeTransportRow.verticalPadding)
        // A63 — LEGIBILITY IS NOW THE ROW'S OWN JOB, in two layers, because the capsule used to do both.
        //
        // THE SHADOW is the band's, character for character. Its labels survive a blown-out sky on the scrim plus
        // this shadow; the transport never needed one only because a 50%-black pill sat behind every glyph. It is
        // applied BEFORE the shade so it darkens the controls and not the gradient behind them — the same
        // ordering, and the same reason, as the band's.
        .shadow(color: .black.opacity(0.65), radius: 2.5, y: 0.5)
        .background { LoupeTransportShade() }
        // C24, KNOWN LEAK #2 — the row OVERLAYS the picture rather than sitting in a reserved strip below it, and
        // it used to carry no swallow: a tap on the scrubber or play ALSO reached the photo through the loupe's
        // window-level tap observer, dropping a blur mask or opening the identity menu. The claim measures THIS
        // view — the padded row — and a `.background` never changes a view's size, so dropping the capsule left
        // the claimed rect byte-identical. (It used to be described as riding the capsule; it rode the thing the
        // capsule was drawn behind, which is what it still rides.)
        .claimsChromeTouches(isKeyPhotoMode ? "loupe.transport.live" : "loupe.transport.video")
        .accessibilityIdentifier(isKeyPhotoMode ? "loupe.live-key-photo-scrub" : "loupe.video.scrub")
        .onAppear { scrub = keyPhoto?.currentTimeSeconds ?? controller.currentSeconds }
        // Follow the play-head unless the finger currently owns the scrub.
        .onChange(of: controller.currentSeconds) { _, seconds in
            if !isScrubbing { scrub = seconds }
        }
        // A fresh render movie loaded (paged to a new frame): snap the bar to that frame's key, or to zero.
        .onChange(of: controller.loadedFrameID) { _, _ in
            scrub = keyPhoto?.currentTimeSeconds ?? 0
        }
        // Reflect an external pick change (the prompt's Reset) when the bar is idle; never while scrubbing or
        // mid-play, so it cannot fight the play-head.
        .onChange(of: keyPhoto?.currentTimeSeconds) { _, new in
            if isKeyPhotoMode, !isScrubbing, !controller.isPlaying { scrub = new ?? 0 }
        }
    }
}

/// THE TRANSPORT'S SOFT SHADE (A63) — what carries the row when the band's scrim cannot.
///
/// WHY IT IS UNCONDITIONAL. The band's gradient only paints where it lands ON the picture
/// (`LightTableBandScrimExtent`), and the loupe aspect-FITS: a 16:9 clip in the portrait loupe ends hundreds of
/// points above the screen floor, so the scrim's painted height is ZERO and the transport sits on the
/// `FrostedViewfinderBackdrop`. That is the NORMAL case for a video, not an edge case. With the capsule gone and
/// the scrim absent, the row would be white glyphs on frosted glass carried by a text shadow alone.
///
/// WHY IT IS NOT A PLATE, WHICH IS THE RULE IT HAS TO RESPECT. C3's "no plate, no outline" is about HARD EDGES —
/// the heavy black bar with a hairline stroke that used to cross the bottom of every frame. A blurred fill has
/// no edge to find: it fades out in every direction, so it can lie half on the picture and half on the backdrop
/// (which is exactly where it lands on a straddling shape) without drawing a seam across either. It is also why
/// the blur is on the SHAPE and not on what is behind it — a backdrop blur here would be a second material
/// competing with the frosted backdrop it is drawn over.
///
/// It stacks with the band's scrim on a full-bleed picture rather than replacing it, and that is intended: the
/// two together are roughly the density the capsule had, spread out instead of bounded.
private struct LoupeTransportShade: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(.black.opacity(0.30))
            .blur(radius: 14)
            // The band's scrim carries the same contract, for the same reason: this lies on the picture, and
            // anything here that takes a hit takes it from a face tap or a manual mask.
            .allowsHitTesting(false)
    }
}
