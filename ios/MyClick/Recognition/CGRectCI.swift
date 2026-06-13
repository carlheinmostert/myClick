import CoreGraphics

extension CGRect {
    /// Converts a rect from the top-left origin used by Vision/FaceBox to the
    /// bottom-left origin used by CoreImage, given the containing image height.
    ///
    /// Vision and FaceBox use top-left origin (y increases downward); CoreImage
    /// uses bottom-left origin (y increases upward). The transform is:
    ///   ciY = imageHeight - (topLeftY + rectHeight)
    func flippedVertically(imageHeight h: CGFloat) -> CGRect {
        CGRect(x: minX, y: h - maxY, width: width, height: height)
    }
}
