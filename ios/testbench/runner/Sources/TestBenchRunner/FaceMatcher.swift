import Foundation
import Vision
import CoreImage

// MARK: - Face matcher
//
// This matcher uses VNGenerateImageFeaturePrintRequest as a stand-in for a real
// MobileFaceNet CoreML embedding. VNGenerateImageFeaturePrintRequest produces an
// opaque feature vector whose dimension and encoding differ from a MobileFaceNet
// 2048-float embedding, so direct cosine similarity against the dev-account
// embedding is not meaningful here.
//
// The current implementation uses the normalised face bounding-box area as a
// deterministic placeholder score. This preserves the full regression machinery
// (score stored in sidecar, compared against ground-truth threshold) while
// making it obvious that the real model is not yet wired.
//
// TODO: wire real MobileFaceNet CoreML embedding
//   1. Add the MobileFaceNet .mlpackage to ios/testbench/runner/Resources/
//   2. Generate CoreML class: `xcrun coremlc generate MobileFaceNet.mlpackage ...`
//   3. Replace the placeholder score below with:
//        let embedding = try mobileFaceNet.predict(croppedFacePixelBuffer)
//        let score = cosineSimilarity(embedding.vector, devEmbedding.vector)
//   4. Keep the RECOGNITION_THRESHOLD at 0.7.

let RECOGNITION_THRESHOLD: Double = 0.7

struct MatchResult {
    let decision: String  // "recognised" | "stranger"
    let score: Double
}

func matchFace(
    observation: VNFaceObservation,
    imageSize: CGSize,
    devEmbedding: DevEmbedding
) -> MatchResult {
    // TODO: wire real MobileFaceNet CoreML embedding — replace this placeholder
    // The placeholder uses normalised bounding-box area as a fake deterministic score.
    // Area ranges 0–1; a face filling roughly 1/4 of the frame scores ~0.25 (stranger).
    let box = observation.boundingBox  // normalised, origin bottom-left
    let area = Double(box.width * box.height)
    // Clamp to [0, 1]
    let score = min(max(area, 0.0), 1.0)

    let decision = score >= RECOGNITION_THRESHOLD ? "recognised" : "stranger"
    return MatchResult(decision: decision, score: score)
}
