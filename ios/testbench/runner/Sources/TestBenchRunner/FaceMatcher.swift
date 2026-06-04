import Foundation
import Vision
import CoreImage
import CoreGraphics
import RecognitionKit

// MARK: - Face matcher
//
// The real recognition path: crop the detected face out of the source image,
// run it through RecognitionKit's MobileFaceNetEmbedder to get a 512-d
// L2-normalised Embedding, and compare against the dev-account embedding with
// cosine similarity. This is the identical embedder + Embedding type the iOS
// app ships, so a score here means the same thing it would on device.
//
// Threshold stays at 0.7 to match RecognitionKit's Matcher default and the
// ground-truth verdicts already recorded against it.

let RECOGNITION_THRESHOLD: Double = 0.7

struct MatchResult {
    let decision: String  // "recognised" | "stranger"
    let score: Double
}

// One embedder for the whole run (it lazily loads the CoreML model once).
private let benchEmbedder = FaceEmbedder()

/// Crop the face out of `image` (Vision-normalised box, bottom-left origin),
/// embed it, and score it against the dev embedding.
///
/// Fails closed: any failure to crop or embed yields a `stranger` verdict with
/// score 0 rather than a crash, matching the pipeline's fail-closed posture.
func matchFace(
    observation: VNFaceObservation,
    image: CGImage,
    devEmbedding: DevEmbedding
) -> MatchResult {
    guard let faceCrop = cropFace(observation.boundingBox, from: image) else {
        return MatchResult(decision: "stranger", score: 0.0)
    }

    let score: Double
    do {
        let faceEmbedding = try benchEmbedder.embed(face: faceCrop)
        // Match against the MAX similarity over all enrolment poses, exactly
        // like RecognitionKit's Matcher (a person is their best-matching pose).
        score = devEmbedding.embeddings
            .map { faceEmbedding.cosineSimilarity(to: $0) }
            .max() ?? 0.0
    } catch {
        FileHandle.standardError.write(
            Data("    embed failed (fail-closed -> stranger): \(error)\n".utf8)
        )
        return MatchResult(decision: "stranger", score: 0.0)
    }

    let decision = score >= RECOGNITION_THRESHOLD ? "recognised" : "stranger"
    return MatchResult(decision: decision, score: score)
}

/// Maps a Vision normalised bounding box (origin bottom-left, [0,1]) to a
/// pixel rect (origin top-left) and crops it out of the CGImage. Mirrors
/// RecognitionKit.FaceDetector's box mapping so crops are consistent with the
/// on-device pipeline.
private func cropFace(_ box: CGRect, from image: CGImage) -> CGImage? {
    let w = CGFloat(image.width)
    let h = CGFloat(image.height)
    let rect = CGRect(
        x: box.minX * w,
        y: (1 - box.maxY) * h,
        width: box.width * w,
        height: box.height * h
    )
    .integral
    .intersection(CGRect(x: 0, y: 0, width: w, height: h))

    guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return nil }
    return image.cropping(to: rect)
}
