import Foundation
import Vision
import CoreImage

// MARK: - Viewfinder pipeline
//
// Mirrors the realtime face-detection pass: uses VNDetectFaceRectanglesRequest,
// which is the fast, low-latency request used in the live viewfinder.

func runViewfinderPipeline(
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

    let request = VNDetectFaceRectanglesRequest { req, err in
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

enum PipelineError: Error {
    case cannotLoadImage(URL)
}

/// Reused across pipeline passes to rasterise the source CIImage to a CGImage
/// for face cropping. A single context avoids re-allocating GPU/CPU state per
/// photo.
let sharedCIContext = CIContext(options: nil)
