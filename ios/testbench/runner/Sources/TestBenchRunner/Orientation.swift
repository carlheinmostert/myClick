import Foundation
import CoreImage
import ImageIO

// MARK: - Orientation
//
// iPhone photos are frequently stored with their pixels in the raw sensor
// orientation plus an EXIF orientation tag (e.g. landscape pixels flagged
// "rotate to portrait"). If detection runs on the raw pixels but the renderer
// draws on the EXIF-corrected image, the two coordinate spaces disagree and
// boxes land in the wrong place — and the face crop fed to the embedder is
// rotated. Applying the orientation up front puts detection, cropping, and
// rendering in one shared upright space.

/// Reads the EXIF orientation tag from an image file (defaults to `.up`).
func exifOrientation(of url: URL) -> CGImagePropertyOrientation {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let raw = props[kCGImagePropertyOrientation] as? UInt32,
          let orientation = CGImagePropertyOrientation(rawValue: raw)
    else { return .up }
    return orientation
}

/// Loads an image as a CIImage with its EXIF orientation already applied, so the
/// returned image is upright. Returns nil if the file can't be read.
func loadOrientedCIImage(_ url: URL) -> CIImage? {
    guard let ci = CIImage(contentsOf: url) else { return nil }
    return ci.oriented(exifOrientation(of: url))
}
