import SwiftUI
import RecognitionKit

/// Stateless crop-rendering primitives shared by `PersonDetailView`'s compass grid and its expanded
/// look sheets. These were hand-rolled as private methods on `PersonDetailView`; they take only value
/// inputs (a `SidecarImage`, a score, an `EnrolmentPose`, sizes) and hold no view state, so they lift
/// out cleanly into this stateless namespace. Behaviour and rendering are byte-identical to the inline
/// versions they replace — this is a pure structural extraction (issue #344, phase 1).
///
/// Decrypt-use note: these render an already-decrypted `SidecarImage` (the decrypt happens in
/// `PersonDetailView.reloadCrops`, decrypt-use (a) of PROTOCOL §4.8) — nothing here reads, decrypts,
/// or persists anything.
enum SidecarCropViews {
    /// The standard crop card: the stored sidecar image clipped to the cell shape, neutral stroke. A
    /// wide masked sidecar (b2) carries a matcher rect, drawn as the shared dashed marker so even the
    /// small cell shows what recognition actually learned from; a legacy tight crop (nil rect) renders
    /// full-bleed with no marker, exactly as before.
    static func cropCard(_ sidecar: SidecarImage, side: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: sidecar.image, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                .frame(width: side, height: side)
                .clipped()
            if let rect = sidecar.matcherRect {
                MatcherCropMarker(rect: rect,
                                  imageSize: CGSize(width: sidecar.image.width,
                                                    height: sidecar.image.height),
                                  displaySize: CGSize(width: side, height: side),
                                  fill: true)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.25), lineWidth: 1)
        )
    }

    /// The per-look QUALITY-SCORE badge (item 2), mirroring the in-session review's `ReviewThumb` badge
    /// EXACTLY so the same number reads the same on both surfaces: a small neutral capsule — white
    /// monospaced 0-100, black at ~55% opacity — with NO colour scale (house rule: state via weight/shape,
    /// never colour). The score is the stored `QualityCapture.score` (0...1) of the seated capture for this
    /// cell; an en dash stands in for the `-1` unknown/legacy sentinel. Display-only — the score was
    /// already persisted at capture time; nothing here computes or stores anything.
    static func scoreBadge(_ score: Double) -> some View {
        Text(score100(score))
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(5)
    }

    /// A 0...1 score rendered as a 0-100 integer; "--" for the `-1` unknown/legacy sentinel
    /// (a capture migrated from the old unlabelled bag, or one Vision could not score). Mirrors
    /// `ReviewThumb.score100` so the two surfaces format the identical value identically.
    static func score100(_ s: Double) -> String {
        guard s >= 0 else { return "--" }   // two ASCII hyphens for unknown (-1), matching ReviewThumb
        return String(Int((s * 100).rounded()))
    }

    /// An expanded sidecar picture, scaled to fit a `maxSide` square: the stored image with the shared
    /// dashed matcher-crop marker over it when a matcher rect is on file (a wide masked b2 sidecar). A
    /// legacy tight crop (nil rect) renders full-bleed with no marker, exactly as before. The frame is
    /// computed explicitly (not `scaledToFit` in a flexible frame) so the marker's display mapping is
    /// exact.
    static func sidecarPicture(_ sidecar: SidecarImage, maxSide: CGFloat,
                               cornerRadius: CGFloat) -> some View {
        let imageSize = CGSize(width: sidecar.image.width, height: sidecar.image.height)
        let scale = maxSide / max(imageSize.width, imageSize.height, 1)
        let display = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return ZStack(alignment: .topLeading) {
            Image(decorative: sidecar.image, scale: 1, orientation: .up)
                .resizable()
                .interpolation(.medium)
                .frame(width: display.width, height: display.height)
            if let rect = sidecar.matcherRect {
                MatcherCropMarker(rect: rect, imageSize: imageSize, displaySize: display, fill: false)
            }
        }
        .frame(width: display.width, height: display.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// The expanded look's honest stored-picture line. A wide masked sidecar names the dashed box as
    /// the learned crop and says plainly that everything around it is blurred; a legacy tight crop (or
    /// no stored picture) keeps the established exact-crop wording. Founder voice — plain, warm, honest.
    ///
    /// `personName` is the only non-value input the inline version reached for (`person.name`); it is
    /// passed in here so the function stays stateless and its output is byte-identical to the original.
    static func storedPictureCopy(for sidecar: SidecarImage?, personName: String) -> String {
        if sidecar?.matcherRect != nil {
            return "The dashed box is what \(personName)'s recognition learned from. The rest of the picture is blurred and kept only for context. It is stored encrypted on this phone only."
        }
        return "This is the exact crop \(personName)'s recognition was learned from. It is stored encrypted on this phone only."
    }

    /// The dashed no-stored-crop affordance (pre-sidecar enrolment, or a never-filled cell).
    static func dashedCell(pose: EnrolmentPose, side: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                .foregroundStyle(.secondary)
            VStack(spacing: 2) {
                Image(systemName: pose.iconName).font(.footnote)
                Text(pose.label).font(.system(size: 8))
            }
            .foregroundStyle(.secondary)
        }
        .frame(width: side, height: side)
    }
}
