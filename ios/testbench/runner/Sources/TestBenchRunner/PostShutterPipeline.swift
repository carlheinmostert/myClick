import Foundation
import Vision
import CoreImage

// MARK: - Post-shutter pipeline
//
// Mirrors the precise, post-capture detection pass: uses
// VNDetectFaceLandmarksRequest, which analyses both geometry and landmarks
// and is used after the shutter fires.

func runPostShutterPipeline(
    imageURL: URL,
    devEmbedding: DevEmbedding
) throws -> [FaceResult] {
    // Apply EXIF orientation up front so detection + crop share the upright
    // space the renderer draws in (see Orientation.swift).
    guard let ciImage = loadOrientedCIImage(imageURL) else {
        throw PipelineError.cannotLoadImage(imageURL)
    }
    // Render once to a CGImage so the matcher can crop face regions out of it
    // and run them through the real MobileFaceNet embedder.
    guard let cgImage = sharedCIContext.createCGImage(ciImage, from: ciImage.extent) else {
        throw PipelineError.cannotLoadImage(imageURL)
    }

    var results: [FaceResult] = []
    let semaphore = DispatchSemaphore(value: 0)
    var visionError: Error?

    let request = VNDetectFaceLandmarksRequest { req, err in
        defer { semaphore.signal() }
        if let err = err { visionError = err; return }
        guard let observations = req.results as? [VNFaceObservation] else { return }
        for obs in observations {
            let box = obs.boundingBox
            let match = matchFace(
                observation: obs,
                image: cgImage,
                devEmbedding: devEmbedding
            )
            results.append(FaceResult(
                box: [box.origin.x, box.origin.y, box.width, box.height].map(Double.init),
                decision: match.decision,
                score: match.score
            ))
        }
    }

    let handler = VNImageRequestHandler(ciImage: ciImage, options: [:])
    try handler.perform([request])
    semaphore.wait()

    if let err = visionError { throw err }
    return results
}
