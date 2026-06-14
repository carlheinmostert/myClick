import CoreGraphics

extension CGRect {
    /// Clamp this rect to the pixel boundary of an image.
    /// Equivalent to `.integral.intersection(CGRect(origin: .zero, size: imageSize))`.
    /// Returns the clamped rect; callers should guard against `.isEmpty` before use.
    func clampedToImageBounds(_ imageSize: CGSize) -> CGRect {
        integral.intersection(CGRect(origin: .zero, size: imageSize))
    }
}
