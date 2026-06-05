import CoreImage
import CoreGraphics

/// Shared CoreImage context for all obscurer types.
/// CIContext creation allocates GPU/CPU resources; Apple recommends creating once and reusing.
/// CIContext is thread-safe per Apple's documentation and safe to share across struct instances.
let sharedObscurerContext = CIContext(options: [.workingColorSpace: NSNull()])

extension CGRect {
    /// Converts a top-left-origin pixel rect to CoreImage's bottom-left-origin coordinate
    /// system, given the image height. Used by all obscurers before passing rects to CoreImage.
    func flippedForCoreImage(imageHeight: CGFloat) -> CGRect {
        CGRect(x: minX, y: imageHeight - maxY, width: width, height: height)
    }
}
