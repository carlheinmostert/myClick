import CoreImage
import CoreGraphics

/// A DEVICE-SHAPED test/rig image — the exact pixel SHAPE the camera persists for a portrait capture, built
/// the way `CameraSession.cgImage(from photo:)` does: a SENSOR-NATIVE wide frame, then `.oriented(.right)`
/// (portrait's upright orientation) materialised through a `CIContext`. The result is a TALL portrait whose
/// aspect (3:4) diverges hard from the loupe's portrait aperture, so a FIT vs FILL render is unambiguous —
/// the shape the wave-5 rig's near-square seed never produced (issue #153 item 22, the loupe fill-crop class).
///
/// Pure pixels, no app state. Reused by the dev rig (`LoupeShapeReproHarness`) and the loupe geometry tests so
/// "device-shaped" means ONE thing everywhere.
enum DeviceShapedImage {
    /// A tall portrait (3024 x 4032) carrying an upright scene with distinct LEFT and RIGHT flanks and a bright
    /// centre subject. Built from a wide 4032 x 3024 sensor frame oriented `.right`, exactly the camera path:
    /// full-width sensor stripes at the sensor's top/bottom map to portrait full-HEIGHT stripes on the LEFT/RIGHT
    /// — the flanks a height-FILL crops and a width-FIT keeps.
    static func portrait() -> CGImage {
        let sensorW = 4032, sensorH = 3024
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: sensorW, height: sensorH, bitsPerComponent: 8,
                            bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Dark ground.
        ctx.setFillColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: sensorW, height: sensorH))
        // Full-WIDTH sensor stripes at top/bottom -> portrait full-HEIGHT LEFT/RIGHT flanks after `.right`.
        let stripe = sensorH / 12
        ctx.setFillColor(red: 0.20, green: 0.85, blue: 0.30, alpha: 1)   // one portrait flank
        ctx.fill(CGRect(x: 0, y: 0, width: sensorW, height: stripe))
        ctx.setFillColor(red: 0.90, green: 0.25, blue: 0.20, alpha: 1)   // the other portrait flank
        ctx.fill(CGRect(x: 0, y: sensorH - stripe, width: sensorW, height: stripe))
        // Centred bright "subject" so the middle is obviously present in both fit and fill.
        ctx.setFillColor(red: 0.95, green: 0.95, blue: 0.90, alpha: 1)
        ctx.fill(CGRect(x: sensorW / 2 - 700, y: sensorH / 2 - 500, width: 1400, height: 1000))
        let sensor = ctx.makeImage()!

        // The camera's exact materialisation: orient to upright for portrait (`.right`), then createCGImage.
        let ci = CIImage(cgImage: sensor).oriented(.right)
        return CIContext().createCGImage(ci, from: ci.extent)!
    }
}
