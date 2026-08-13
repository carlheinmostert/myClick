import SwiftUI
import AVFoundation

/// `LivePhotoKeyPhotoScrub` IS GONE (A59, Carl 2026-08-06). Its row and the video transport's row were two
/// implementations of the same control that disagreed about the details — the Live row carried a play button
/// and put sound on the right, the video row had no play button and put sound on the left. Carl: "They should
/// be the same control, in fact." They are now `LoupeTransportControls`, which takes the Live-specific
/// behaviour (the scrubber choosing a KEY FRAME, and a scrub-end OFFERING that pick rather than committing it)
/// as configuration rather than as a second view.
///
/// What remains in this file is the transient key-photo PROMPT, which was always a positioned SIBLING of the
/// row rather than a child of it — the separation that keeps the row exactly `LoupeTransportRow.height`.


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
