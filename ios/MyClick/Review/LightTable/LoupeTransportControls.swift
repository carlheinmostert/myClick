import SwiftUI

/// THE TRANSPORT — one control, used by video AND Live Photos (A59, Carl 2026-08-06).
///
/// His words: "I want the same toolbar to be used for both the live photo and the video, where the sound, the
/// play/pause button, and the scrubber control are in the bottom toolbar. They should be very consistent. They
/// should be the same control, in fact."
///
/// THEY WERE ALREADY ALMOST THE SAME AND THAT WAS THE PROBLEM. Two structs sat in the same seat with the same
/// capsule, the same slider and the same sound glyph — and disagreed about the details: the Live row carried a
/// play button and put sound on the RIGHT, the video row had no play button at all and put sound on the LEFT.
/// Two implementations kept in step by discipline drift; one implementation cannot.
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
    /// Resolved by the host from `LightTableSession.playbackSoundOn` + the controller's own audio probe.
    let soundState: PlaybackSoundState
    let onToggleSound: () -> Void
    var keyPhoto: KeyPhotoScrub?

    @State private var scrub: Double = 0
    @State private var isScrubbing = false

    private var isKeyPhotoMode: Bool { keyPhoto != nil }

    var body: some View {
        VStack(spacing: LoupeTransportRow.rowSpacing) {
            // ONE ORDER FOR BOTH: sound, play, scrubber. The two rows used to disagree about this and there is
            // no reason for a Live Photo's controls to sit in a different order from a video's.
            HStack(spacing: 10) {
                PlaybackSoundButton(state: soundState,
                                    accessibilityIdentifier: isKeyPhotoMode
                                        ? PlaybackSoundControlIdentifier.loupeLive
                                        : PlaybackSoundControlIdentifier.loupeVideo,
                                    onToggle: onToggleSound)
                // Disabled until the render movie is ready — honest, never a fake transport.
                BandPlayPauseButton(isPlaying: controller.isPlaying, surface: .loupe,
                                    onToggle: { controller.togglePlayPause() })
                    .disabled(!controller.isReady)
                    .opacity(controller.isReady ? 1 : 0.5)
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
        .padding(.horizontal, 12)
        .padding(.vertical, LoupeTransportRow.verticalPadding)
        .background(.black.opacity(0.5), in: Capsule())
        // C24, KNOWN LEAK #2 — the capsule OVERLAYS the picture rather than sitting in a reserved strip below
        // it, and it used to carry no swallow: a tap on the scrubber or play ALSO reached the photo through the
        // loupe's window-level tap observer, dropping a blur mask or opening the identity menu. The claim rides
        // the CAPSULE so the seat's transparent side padding still belongs to the picture.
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
