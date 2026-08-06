import SwiftUI
import AVFoundation

/// Loupe key-photo scrub for Live Photo items (#669 / D15). Appears ONLY for Live Photos.
/// Scrubs the OBSCURED render movie — never the sealed original. A pick stores movie-timeline
/// seconds (movie-res key still).
///
/// X34 (Carl 2026-07-14) — the scrubber is now backed by a REAL `EmbeddedRenderMovieController` (an
/// `AVPlayer` over the decrypted obscured render movie), EXACTLY like the working loupe VIDEO scrubber
/// (`EmbeddedVideoPlaybackControls`). The bar range is the movie's TRUE `durationSeconds` (loaded once from the
/// real asset — no more `@State duration = 1` placeholder with a silent `try?` fallback), the bar FOLLOWS the
/// controller's live `currentSeconds` play-head, and a drag SEEKS `controller.seek(to:)`. The play/pause button
/// drives the same controller, so pressing play SWEEPS the bar across the real ~1.5s timeline.
///
/// THE LIVE-SPECIFIC BEHAVIOUR layered on top of the video machinery: a scrub-END raises the transient
/// key-photo PROMPT (`LoupeKeyPhotoPrompt`), which is where committing and restoring both now live. The X5
/// press-and-hold `PHLivePhotoView` motion preview (`LivePhotoApertureController`) stays a SEPARATE Apple-style
/// tactile preview — only this scrubber + its play button ride the AVPlayer controller. Follows the repo "no
/// silent fallback / no fake transport" rule: the bar tracks a real player, and a decrypt failure surfaces via
/// the controller rather than clamping to a fake 1.0s.
///
/// WHAT THIS VIEW NO LONGER DOES, and why the row is exactly `LoupeTransportRow.height` again. It used to commit
/// on every scrub-end and carry a permanent "Use shutter still" button to undo that. The button was a SECOND
/// stacked child — it took the row ~19pt past `LoupeChromeStack.transportHeight`, which seats by the bottom
/// edge, so the row rode up over the picture and its bottom lifted off the Provenance band. Both device-reported
/// symptoms, one overflow. The row is now the capsule and NOTHING ELSE; the prompt that replaced the button is a
/// positioned sibling mounted by the host, so it can sit above the slider without growing this row.
struct LivePhotoKeyPhotoScrub: View {
    /// The real player over the obscured render movie. Drives the bar range (true duration), the play-head, and
    /// seeks. Loaded by the host (`loadLiveScrubSurface`) via the same off-main decrypt as the video surface.
    @ObservedObject var controller: EmbeddedRenderMovieController
    /// Current key time (nil = default full-res shutter / t≈0).
    let currentTimeSeconds: Double?
    let isFullResShutter: Bool
    /// SCRUB-END — the house convention, unchanged: `ExclusiveScrubSlider` fires `onEditingChanged(false)` from
    /// the UISlider's own `touchUpInside/Outside/Cancel`, which is what "the user stopped scrubbing" has always
    /// meant on this surface (and on the loupe's plain-video transport beside it — the strip's own scrub row was
    /// removed by C5, so the loupe is the only place a scrub ends). No debounce, no timer: the finger
    /// lifting IS the event. The host raises the prompt from here.
    let onScrubEnded: (Double) -> Void
    /// AN4 Part 2 / decision 8 — the loupe's Live key-photo scrub IS in scope for the three-state sound
    /// control, because it drives a REAL `AVPlayer` over the paired clip's obscured render, and a mic-on Live
    /// Photo's paired clip carries sound through the same path a plain video does. Resolved by the host from
    /// `LightTableSession.playbackSoundOn` + this controller's audio probe, so the strip, the loupe video
    /// transport and this row always agree. (The X5 press-and-hold `PHLivePhotoView` motion preview is a
    /// SEPARATE player and is out of scope — see `LivePhotoApertureView`.)
    let soundState: PlaybackSoundState
    let onToggleSound: () -> Void

    @State private var scrub: Double = 0
    @State private var isScrubbing = false

    var body: some View {
        // ONE child, deliberately. Anything stacked here grows the row past `LoupeChromeStack.transportHeight`
        // and re-creates the layout defect this view was rebuilt to remove — the prompt goes to the host as a
        // positioned sibling instead. See `LoupeTransportRow`.
        VStack(spacing: LoupeTransportRow.rowSpacing) {
            HStack(spacing: 10) {
                // Play/pause drives the SAME controller as the bar, so pressing play sweeps the play-head
                // (and the bar) across the movie's true duration. Disabled until the render movie is ready
                // (honest — never a fake transport).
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
                        // Scrub-END no longer COMMITS. Scrubbing is looking; committing is a separate
                        // deliberate act, so the finger lifting only OFFERS (`LoupeKeyPhotoPrompt`). The old
                        // silent commit here is what made one scrub latch `keyPhotoIsFullResShutter` and
                        // grow this row a permanent extra button.
                        if !editing { onScrubEnded(scrub) }
                    },
                    onValueChanged: { controller.seek(to: $0) })
                    .frame(height: LoupeTransportRow.sliderHeight)
                // The sound glyph is a TRAILING sibling on the SAME line, never a stacked child: this row's
                // whole scar is that a second stacked child took it past `LoupeChromeStack.transportHeight`
                // and rode up over the picture. A horizontal 34pt glyph inside a 36pt line adds no height.
                PlaybackSoundButton(state: soundState,
                                    accessibilityIdentifier: PlaybackSoundControlIdentifier.loupeLive,
                                    onToggle: onToggleSound)
            }

            HStack {
                Text(isFullResShutter && !isScrubbing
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
        // C24, KNOWN LEAK #2 — the Live half of the transport row. Same story as the video capsule
        // (`EmbeddedVideoPlaybackControls`): since the screen-bottom stack this capsule OVERLAYS the picture
        // instead of sitting in a reserved strip below it, and it carried no swallow — so a tap on the scrub bar
        // or its play button also reached the photo through the loupe's window-level tap observer. Claimed on the
        // capsule itself so the seat's 22pt of transparent side padding still belongs to the picture.
        .claimsChromeTouches("loupe.transport.live")
        .accessibilityIdentifier("loupe.live-key-photo-scrub")
        .onAppear {
            scrub = currentTimeSeconds ?? controller.currentSeconds
        }
        // Follow the play-head: while the controller plays (or settles onto its restored key position after the
        // real duration loads), the bar tracks `currentSeconds` — unless the finger currently owns the scrub.
        .onChange(of: controller.currentSeconds) { _, seconds in
            if !isScrubbing { scrub = seconds }
        }
        // A fresh render movie loaded (paged to a new Live frame): snap the bar to that frame's key.
        .onChange(of: controller.loadedFrameID) { _, _ in
            scrub = currentTimeSeconds ?? 0
        }
        // Reflect an external pick change (the prompt's Reset clearing the pick) when the bar is idle;
        // never while scrubbing or mid-play so it can't fight the play-head.
        .onChange(of: currentTimeSeconds) { _, new in
            if !isScrubbing, !controller.isPlaying {
                scrub = new ?? 0
            }
        }
    }
}

/// THE TRANSIENT KEY-PHOTO PROMPT — the two options a scrub-end raises, sitting just above the slider.
///
/// Mounted by the loupe as a POSITIONED SIBLING of the transport row (see `LoupeKeyPhotoPrompt.frame`), never as
/// a child of it. It sits over the picture, which is fine precisely because it is transient and deliberate; what
/// is not fine is adding height to the row, which is how the defect it replaces was born.
///
/// COLOUR. "Make Key Photo" carries the blue action accent (house rule: blue = actions). "Reset" is plain white
/// on the dark plate — it restores a default, it does not destroy anything, so it gets NO status colour. Red
/// means delete and green means verified; neither applies here.
struct LoupeKeyPhotoPromptView: View {
    let onMakeKeyPhoto: () -> Void
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onMakeKeyPhoto) {
                Text("Make Key Photo")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.accentColor, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("loupe.live-key-photo-prompt.make")

            Button(action: onReset) {
                Text("Reset")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.14), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("loupe.live-key-photo-prompt.reset")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        // The same dark plate + hairline the loupe's other floating chrome uses (the removal hint, the refusal
        // banner), so this reads as one family rather than a new surface.
        .background(.black.opacity(0.72), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        // C24 — the prompt joins the general mechanism. Its bespoke gate still runs FIRST and still owns the
        // OUTSIDE tap (`LoupeKeyPhotoPrompt.route` -> `.dismiss`, which the claim cannot express); what the claim
        // adds is the inside case stated once, in the same terms as every other drawn surface, so the prompt is
        // covered by the composition census rather than only by its own hand-written rect.
        .claimsChromeTouches("loupe.keyPhotoPrompt")
        .frame(width: LoupeKeyPhotoPrompt.size.width, height: LoupeKeyPhotoPrompt.size.height)
        .accessibilityIdentifier("loupe.live-key-photo-prompt")
    }
}
