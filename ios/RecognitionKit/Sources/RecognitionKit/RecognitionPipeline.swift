import CoreGraphics

// MARK: - Role-segregated recognition seams (ISP, Refs #263)
//
// `RecognitionPipeline` was a fat protocol bundling three independent concerns —
// detect, embed, match. Most callers use only a slice (e.g. the correction-teach
// path embeds but never detects or matches; the enrolment flow detects + embeds but
// never matches), yet every one of them — and every test double — was forced to
// satisfy all three. These role protocols let a caller depend on exactly the slice it
// exercises. The composition below reconstitutes the original fat protocol unchanged,
// and `DefaultRecognitionPipeline` conforms to all of it, so behaviour is identical.

/// The embed seam: an aligned face crop in, a 2048-byte `Embedding` out.
/// (Distinct from the concrete `FaceEmbedder` struct, which is one conformer.)
public protocol FaceEmbedding {
    func embed(face: CGImage) throws -> Embedding
}

/// The match seam: an `Embedding` scored against a roster, yielding a `MatchResult`.
public protocol FaceMatching {
    func match(_ embedding: Embedding, against roster: [EnrolledPerson]) -> MatchResult
}

/// Convenience composition for the common "embed then match" consumer — the
/// recognition kernel that turns a face crop into a keep/hide verdict against a roster.
public protocol EmbedMatchPipeline: FaceEmbedding, FaceMatching {}

/// The shared-library seam: image in, recognition result out.
/// Knows nothing about cameras, app state, crypto, storage, or UI.
///
/// Now the composition of the three role protocols (the detect slice is the existing
/// `FaceDetecting` seam, reused rather than redeclared). A full pipeline IS a detector,
/// an embedder, and a matcher; a consumer that needs only one slice can declare that
/// narrower protocol instead and accept any conformer.
public protocol RecognitionPipeline: FaceDetecting, EmbedMatchPipeline {}

public struct DefaultRecognitionPipeline: RecognitionPipeline {
    private let detector: FaceDetector
    private let embedder: FaceEmbedder
    private let matcher: Matcher

    /// The occluded and corrected tier thresholds are plumbed through as configurable parameters
    /// (Refs #335) so a caller can tune them without bypassing this convenience API for a raw
    /// `Matcher`. Each defaults to its `Matcher` default, so existing call sites — which pass only
    /// `threshold` — are unaffected. The tuned VALUES remain a separate bench-calibration concern
    /// (#312); this only exposes the surface. `Matcher.init` still traps if a tier is set below the
    /// base (Refs #564), so an inverted configuration fails loud here too.
    public init(threshold: Double,
                occludedThreshold: Double = Matcher.defaultOccludedThreshold,
                correctedThreshold: Double = Matcher.defaultCorrectedThreshold) {
        self.detector = FaceDetector()
        self.embedder = FaceEmbedder()
        self.matcher = Matcher(threshold: threshold,
                               occludedThreshold: occludedThreshold,
                               correctedThreshold: correctedThreshold)
    }

    public func detectFaces(in image: CGImage) throws -> [FaceBox] { try detector.detectFaces(in: image) }
    public func embed(face: CGImage) throws -> Embedding { try embedder.embed(face: face) }
    public func match(_ e: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        matcher.match(e, against: roster)
    }
}
