import CoreGraphics

/// The strip-render machinery for the laser-curtain cut (issue #153 item 4). The cut feeds a negative UP
/// through the laser curtain; above the beam the picture is rendered as 16 vertical column crops that peel
/// off and fly clear (the rendering lives in `LaserCurtainCut`). This namespace owns the one piece both the
/// hand-driven and Reduce-Motion cut paths share: cropping the whole-plate snapshot into those columns.
///
/// The crop is a pure function of the fixed source render, so the parent (`LightTableView`) calls
/// `columns(of:count:)` ONCE when a cut mounts and passes the result down — never per SwiftUI animation tick.
/// (The earlier self-playing `ShredStrips` View that tore the strips in the air was replaced wholesale by the
/// geographic `LaserCurtainCut`; only this crop helper survived the rework, since it is the seam both the new
/// cut and its Reduce-Motion fallback feed from.)
enum ShredStrips {
    /// Crop the source render into `count` vertical column images, ONCE per cut. The parent calls this when
    /// the cut starts and passes the result in as the strips, so the crop math doesn't run per tick. The
    /// source is the WHOLE-PLATE snapshot (rebate bands + punched holes + photo), so each column carries the
    /// film frame, not just the bare picture — the whole negative disintegrates, nothing intact is left behind.
    static func columns(of image: CGImage, count: Int) -> [CGImage?] {
        let w = image.width
        let h = image.height
        let colW = w / count
        guard colW > 0 else { return Array(repeating: nil, count: count) }
        return (0..<count).map { i in
            let x = i * colW
            let cropW = (i == count - 1) ? (w - x) : colW   // last column takes the remainder
            return image.cropping(to: CGRect(x: x, y: 0, width: cropW, height: h))
        }
    }
}
