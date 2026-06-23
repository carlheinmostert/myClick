import CoreGraphics
import RecognitionKit

/// The single recognition call Mode B needs, so the importer can be unit-tested with a fake and the
/// production path reuses the camera's `CaptureProcessor` unchanged.
protocol StillRecognizing {
    func process(_ image: CGImage, roster: [EnrolledPerson]) -> ReviewItem?
}

extension CaptureProcessor: StillRecognizing {}
