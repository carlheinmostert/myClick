import Foundation
import CoreGraphics
import ImageIO

// MARK: - Orientation
//
// iPhone photos are frequently stored with their pixels in the raw sensor
// orientation plus an EXIF orientation tag (e.g. landscape pixels flagged
// "rotate to portrait"). The bench loads the RAW (un-oriented) CGImage plus its
// EXIF tag and hands BOTH to RecognitionEngine — the engine applies the
// orientation ONCE, so detection, cropping, and the rects it returns all live in
// one shared upright space. (The annotated renderer applies the same orientation
// when it loads the base image for drawing, so its boxes line up.)

/// Reads the EXIF orientation tag from an image file (defaults to `.up`).
func exifOrientation(of url: URL) -> CGImagePropertyOrientation {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let raw = props[kCGImagePropertyOrientation] as? UInt32,
          let orientation = CGImagePropertyOrientation(rawValue: raw)
    else { return .up }
    return orientation
}

/// Loads the RAW, un-oriented pixels of an image file as a CGImage. The EXIF
/// orientation is NOT applied here — read it separately with `exifOrientation`
/// and pass both to the engine, which does the orienting. Returns nil if the
/// file can't be decoded.
func loadRawCGImage(_ url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
    else { return nil }
    return cg
}
