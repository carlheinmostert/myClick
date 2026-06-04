import Foundation
import CoreImage
import CoreGraphics
import RecognitionKit

// MARK: - Engine driver
//
// The bench drives the SAME RecognitionEngine the phone app will run. There is
// no fabricated recognition logic here: detection, cropping, embedding, and
// matching all live inside RecognitionKit. This file only:
//   1. loads the raw image + its EXIF orientation,
//   2. builds the engine and the one-person dev roster,
//   3. runs the two paths (live = viewfinder, still = post-shutter),
//   4. maps each RecognizedFace to the bench's FaceResult.
//
// The threshold stays 0.7 to match RecognitionKit's Matcher default and the
// ground-truth verdicts already recorded against it.

let RECOGNITION_THRESHOLD: Double = 0.7

/// One shared CIContext for rasterising images (reused by the renderer).
let sharedCIContext = CIContext(options: nil)

enum PipelineError: Error {
    case cannotLoadImage(URL)
}

/// Builds the recognition engine for a run. One per photo is fine — the heavy
/// state (the CoreML embedder) is a shared singleton inside FaceEmbedder.
private func makeEngine() -> RecognitionEngine {
    RecognitionEngine(pipeline: DefaultRecognitionPipeline(threshold: RECOGNITION_THRESHOLD))
}

/// Builds the one-person dev roster from the loaded pose templates.
private func devRoster(_ devEmbedding: DevEmbedding) -> [EnrolledPerson] {
    [EnrolledPerson(name: "dev", templates: devEmbedding.embeddings)]
}

/// FAST path: `RecognitionEngine.recognizeLive`. Mirrors the live viewfinder.
func runViewfinderPipeline(
    imageURL: URL,
    devEmbedding: DevEmbedding
) throws -> [FaceResult] {
    guard let raw = loadRawCGImage(imageURL) else { throw PipelineError.cannotLoadImage(imageURL) }
    let orientation = exifOrientation(of: imageURL)
    let engine = makeEngine()
    guard let faces = engine.recognizeLive(in: raw, orientation: orientation,
                                           against: devRoster(devEmbedding)) else {
        // nil = detector failed (fail-closed). Surface it as a thrown error so the
        // caller skips the photo, matching the previous behaviour.
        throw PipelineError.cannotLoadImage(imageURL)
    }
    return faces.map { faceResult($0, in: raw, orientation: orientation) }
}

/// THOROUGH path: `RecognitionEngine.recognizeStill`. Mirrors the post-shutter still.
func runPostShutterPipeline(
    imageURL: URL,
    devEmbedding: DevEmbedding
) throws -> [FaceResult] {
    guard let raw = loadRawCGImage(imageURL) else { throw PipelineError.cannotLoadImage(imageURL) }
    let orientation = exifOrientation(of: imageURL)
    let engine = makeEngine()
    guard let faces = engine.recognizeStill(in: raw, orientation: orientation,
                                            against: devRoster(devEmbedding)) else {
        throw PipelineError.cannotLoadImage(imageURL)
    }
    return faces.map { faceResult($0, in: raw, orientation: orientation) }
}

/// Maps a `RecognizedFace` (PIXEL rect, top-left origin, in the UPRIGHT image) to
/// the bench's `FaceResult` (normalised [x,y,w,h], BOTTOM-LEFT origin — Vision space).
///
/// The conversion needs the UPRIGHT image's pixel size, which is the raw size with
/// width/height swapped when the EXIF orientation is a quarter turn. We derive it
/// from the raw image + orientation so we never have to re-render the upright pixels.
private func faceResult(_ face: RecognizedFace,
                        in raw: CGImage,
                        orientation: CGImagePropertyOrientation) -> FaceResult {
    let (uw, uh) = uprightSize(rawWidth: raw.width, rawHeight: raw.height, orientation: orientation)
    let W = CGFloat(uw), H = CGFloat(uh)
    let rect = face.rect
    let box: [Double] = [
        Double(rect.minX / W),
        Double(1 - rect.maxY / H),
        Double(rect.width / W),
        Double(rect.height / H)
    ]
    return FaceResult(box: box,
                      decision: face.isMatch ? "recognised" : "stranger",
                      score: face.similarity)
}

/// Upright pixel dimensions after applying `orientation` to a raw `rawWidth x rawHeight`
/// image. The eight EXIF orientations split into two groups: the four "quarter turn"
/// orientations swap width and height; the other four keep them.
func uprightSize(rawWidth: Int, rawHeight: Int,
                 orientation: CGImagePropertyOrientation) -> (width: Int, height: Int) {
    switch orientation {
    case .left, .right, .leftMirrored, .rightMirrored:
        return (rawHeight, rawWidth)   // 90 deg turn: dimensions swap
    case .up, .down, .upMirrored, .downMirrored:
        return (rawWidth, rawHeight)
    @unknown default:
        return (rawWidth, rawHeight)
    }
}
