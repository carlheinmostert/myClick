import CoreGraphics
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

    /// Longest-side bound (px) for the DOWNSCALED input of video develop's cheap per-frame localiser
    /// (`RecognitionEngine.locateFaces`, PROTOCOL §8.14 change sensor). Detection input is shrunk to this
    /// so the every-frame "where are the faces" pass is cheap; the full-res pixels are still what Pass 2
    /// blurs, and full-res faces the shrink misses are caught by the sampled `recognizeStill` audit +
    /// backtrack. This is the one localiser dial with a fail-closed cost (too small ⇒ tiny faces missed on
    /// the cheap pass), so it is BENCH-GATED (spec D3): start at 960, drop toward 720 only while the bench
    /// recall gate stays green. `0` disables downscaling (detect at full res).
    public static let defaultVideoLocaliseLongestSide: CGFloat = 960
}
