// MyClick/Enrolment/MatcherCropMarker.swift
import SwiftUI
import CoreGraphics

/// The shared matcher-crop marker: a dashed rectangle, single neutral stroke (no colour — the app
/// has no accent), drawn over a wide masked picture to show exactly where the tight aligned matcher
/// crop — the image recognition actually learned from — sits. Used by the in-session review grid
/// (`ReviewThumb`) and the roster gallery (cells, expanded looks, the contested two-up), so the
/// marker and its mapping math can never drift between the two surfaces.

/// Pure mapping from an image-pixel rect to display coordinates under SwiftUI's `scaledToFill` /
/// `scaledToFit`. Static and unit-tested.
enum MarkerTransform {
    /// Map `rect` (pixel coords in an image of `imageSize`) into a `displaySize` view that shows
    /// the image `scaledToFill` (fill = true: uniform max-scale + centre crop) or `scaledToFit`
    /// (fill = false: uniform min-scale + letterbox centring). nil for degenerate sizes.
    static func mapped(rect: CGRect, imageSize: CGSize, displaySize: CGSize, fill: Bool) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0,
              displaySize.width > 0, displaySize.height > 0 else { return nil }
        let sx = displaySize.width / imageSize.width
        let sy = displaySize.height / imageSize.height
        let scale = fill ? max(sx, sy) : min(sx, sy)
        let offsetX = (displaySize.width - imageSize.width * scale) / 2
        let offsetY = (displaySize.height - imageSize.height * scale) / 2
        return CGRect(x: rect.minX * scale + offsetX,
                      y: rect.minY * scale + offsetY,
                      width: rect.width * scale,
                      height: rect.height * scale)
    }
}

/// The dashed marker view. Place inside the SAME container the image fills (e.g. a ZStack over the
/// image inside a GeometryReader) so `displaySize` is the image's on-screen frame.
struct MatcherCropMarker: View {
    /// The matcher-crop extent, in the displayed image's pixel coordinates (top-left origin).
    let rect: CGRect
    /// The displayed image's pixel size.
    let imageSize: CGSize
    /// The on-screen size the image is drawn into.
    let displaySize: CGSize
    /// true when the image is shown `scaledToFill`, false for `scaledToFit`.
    let fill: Bool

    var body: some View {
        if let mapped = MarkerTransform.mapped(rect: rect, imageSize: imageSize,
                                               displaySize: displaySize, fill: fill) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .foregroundStyle(.white)
                .frame(width: mapped.width, height: mapped.height)
                .position(x: mapped.midX, y: mapped.midY)
        }
    }
}
