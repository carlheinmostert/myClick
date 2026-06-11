import CoreGraphics

/// The strip-render machinery for the laser-curtain cut (issue #153 items 4/24). The cut feeds a negative UP
/// through the laser curtain; above the beam the picture is rendered as the vertical shred crops that peel off
/// and fly clear (the rendering lives in `LaserCurtainCut`). This namespace owns the one piece both the
/// hand-driven and Reduce-Motion cut paths share: cropping the whole-plate snapshot into those shreds.
///
/// THE KERF (issue #153 item 24, Carl 2026-06-11). The crop is NO LONGER a fixed 16-flush-column split — it is
/// driven by the laser kerf geometry: 12 edge-inset beams each vaporise a channel, leaving 13 PHYSICALLY
/// NARROWER shreds between/outside them. The shred rects are computed in plate-POINT space by `Kerf.shredRects`
/// and passed in here; we map each to the source render's PIXEL space (the render is the same plate at screen
/// scale, so the map is a uniform `imageWidth/plateWidth` factor) and crop. The channel pixels are simply never
/// cropped — that is the kerf the laser removed.
///
/// The crop is a pure function of the fixed source render + the rects, so the parent (`LightTableView`) calls
/// `shreds(of:plateWidth:rects:)` ONCE when a cut mounts and passes the result down — never per SwiftUI
/// animation tick.
enum ShredStrips {
    /// Crop the source render into the kerf SHRED images, ONCE per cut. `rects` are the shred rects in
    /// plate-POINT space (from `Kerf.shredRects`); `plateWidth` is the plate's point width, so the pixel scale
    /// is `image.width / plateWidth`. The source is the WHOLE-PLATE snapshot (rebate bands + punched holes +
    /// photo), so each shred carries the film frame, not just the bare picture — the whole negative
    /// disintegrates into narrower-than-clean slices, nothing intact is left behind. A nil entry stands in for a
    /// degenerate (zero-width) shred so the caller's index alignment with `rects` is preserved.
    static func shreds(of image: CGImage, plateWidth: CGFloat, rects: [CGRect]) -> [CGImage?] {
        guard plateWidth > 0, image.width > 0 else { return Array(repeating: nil, count: rects.count) }
        let scale = CGFloat(image.width) / plateWidth                 // points → source pixels
        let h = image.height
        return rects.map { rect in
            let x = Int((rect.minX * scale).rounded())
            let maxX = Int((rect.maxX * scale).rounded())
            let cropW = maxX - x
            guard cropW > 0, x >= 0, maxX <= image.width else { return nil }
            return image.cropping(to: CGRect(x: x, y: 0, width: cropW, height: h))
        }
    }
}
