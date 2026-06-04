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
    guard let ciImage = CIImage(contentsOf: imageURL) else {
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
                imageSize: CGSize(width: ciImage.extent.width, height: ciImage.extent.height),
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
