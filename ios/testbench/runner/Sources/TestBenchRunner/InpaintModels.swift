import Foundation
import CoreML

// MARK: - Inpaint stage models (Stage 0 person-removal spike)
//
// Codable records for the opt-in `--inpaint` stage: per-photo sidecar telemetry
// plus the CLI options parsed in main.swift. All sidecar fields are OPTIONAL
// additions to the existing formats — older sidecars/manifests/feedback files
// must keep decoding unchanged.

/// CLI options for the inpaint stage (parsed in main.swift; nil = stage off).
struct InpaintOptions {
    /// Mask dilation radius in pixels AT THE 512x512 model scale.
    let dilatePx: Int
    /// The literal flag value ("all" | "cpugpu"), recorded in the sidecar so two
    /// runs can be A/B-compared for ANE-vs-GPU timing.
    let computeUnitsLabel: String
    let computeUnits: MLComputeUnits
}

/// One model's outcome for one photo.
struct InpaintModelResult: Codable {
    let ok: Bool
    /// Filename (relative to the run dir) of the composited full-res fill.
    let imagePath: String?
    let predictMs: Double?
    let compositeMs: Double?
    /// One-time costs, present only on the photo that triggered the model load.
    let compileMs: Double?
    let loadMs: Double?
    /// Why the model produced no fill (package missing, predict threw, ...).
    let reason: String?
}

struct InpaintResults: Codable {
    let lama: InpaintModelResult?
    let migan: InpaintModelResult?
}

struct InpaintTimings: Codable {
    /// VNGeneratePersonInstanceMaskRequest + per-stranger instance association.
    let segmentationMs: Double
    /// Union-mask generation, bbox scan, crop + 512 scale, binarise + dilate.
    let maskPrepMs: Double
}

/// The stranger-to-person-instance association for one stranger face, recorded
/// so a wrong union is diagnosable from the sidecar alone.
struct InpaintStrangerMatch: Codable {
    /// Index into the postshutter FaceResult array (stable left-to-right order).
    let faceIndex: Int
    /// Vision instance label the face was associated with; nil = no instance
    /// overlapped the face box (that stranger is honestly skipped, fail loud).
    let instance: Int?
    /// Fraction of the face box covered by the matched instance's mask (0-1).
    let coverage: Double
}

/// Optional `inpaint` object on the photo sidecar.
struct InpaintRecord: Codable {
    let strangerCount: Int
    /// Distinct person instances whose masks were unioned into the hole.
    let matchedInstances: Int
    /// Person instances Vision reported (the API caps at 4).
    let instanceCount: Int?
    /// True when Vision hit its 4-instance cap with more people in frame than
    /// instances — some strangers may have had no instance to match.
    let instanceLimitHit: Bool?
    let matches: [InpaintStrangerMatch]?
    /// Stranger face indices that matched no instance (noInstanceMatch).
    let unmatchedStrangerIndices: [Int]?
    /// Fraction of the 512x512 crop that is hole (after dilation).
    let maskAreaFraction: Double?
    /// Working crop [x, y, w, h] normalised in Vision space (origin bottom-left),
    /// same convention as FaceResult.box.
    let cropRect: [Double]?
    let dilatePx: Int
    let computeUnits: String
    let timings: InpaintTimings?
    let results: InpaintResults?
    let skipped: Bool?
    let reason: String?
}
