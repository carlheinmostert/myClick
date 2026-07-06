import Foundation

/// Shared tuning constants for RecognitionKit's detection/merge pipeline.
///
/// These are calibration knobs that must stay consistent across the several code paths that
/// consume them. Keeping a single named source prevents the "magic literal duplicated across
/// files" drift where one call site is retuned and the others silently disagree (issue #566).
public enum RecognitionKitConstants {

    /// Intersection-over-union threshold at which two bounding boxes are treated as the SAME face
    /// and collapsed by non-maximum suppression. This is a tuning parameter: raise it to merge less
    /// aggressively (keep more near-duplicate boxes), lower it to merge more aggressively.
    ///
    /// Referenced by the three merge sites that must agree — `RecognitionEngine`'s NMS default,
    /// `BoxMerging.nonMaxSuppress`, and `TiledFaceDetector`'s tile-merge pass — so a future
    /// calibration change lands once here instead of in three files (issue #566).
    public static let defaultIoUMergeThreshold: Double = 0.4
}
