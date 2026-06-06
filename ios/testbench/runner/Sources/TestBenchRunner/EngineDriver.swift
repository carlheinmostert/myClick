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
//   2. builds the engine and the recognition roster,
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

/// Loads the recognition roster for a run.
///
/// Preferred source is `fixtures/roster.json` — the app's REAL device roster, a
/// JSON array of people. The loader is tolerant of BOTH on-device schemas (see
/// `RosterDecoding.swift`): the OLD `templates: [Embedding]` form and the NEW
/// pose-aware `captures: [{ embedding, pose, score, yaw, pitch }]` form. Either
/// way the embeddings land in `EnrolledPerson.templates`, which is what the
/// engine's matcher reads — the matching math is identical regardless of source.
///
/// Fail-loud, no silent fallbacks (a broken sync must STOP the run, not quietly
/// degrade to a one-face dev roster):
///   - File ABSENT  → fall back to the single-person dev roster built from
///                    `fixtures/embedding.json` (the documented "bench runs
///                    without a sync" path).
///   - File PRESENT but decodes as NEITHER schema → ERROR + exit(1).
///   - File PRESENT, decodes, but is empty OR any person has zero embeddings
///                    → ERROR + exit(1).
///
/// On success it prints one plain-text enrolment-quality line per person so a
/// reader can see what was loaded (count, schema, poses, quality) before the
/// pose/quality metadata is discarded by the map to `EnrolledPerson`.
func loadRoster(testbenchRoot: URL, devEmbedding: DevEmbedding) -> [EnrolledPerson] {
    let rosterURL = testbenchRoot
        .appendingPathComponent("fixtures")
        .appendingPathComponent("roster.json")

    // File ABSENT: this is the supported no-sync path — keep the dev fallback.
    guard FileManager.default.fileExists(atPath: rosterURL.path) else {
        return [EnrolledPerson(name: "dev", templates: devEmbedding.embeddings)]
    }

    // File PRESENT: from here on a problem is a broken sync, so we fail loud.
    let people: [PersonDTO]
    do {
        let data = try Data(contentsOf: rosterURL)
        people = try JSONDecoder().decode([PersonDTO].self, from: data)
    } catch {
        fputs("""
        [TestBench] ERROR: fixtures/roster.json is present but matches NEITHER the \
        old `templates` schema NOR the new pose-aware `captures` schema. This is a \
        broken sync — refusing to fall back to the one-face dev roster. \
        Decode error: \(error)

        """, stderr)
        exit(1)
    }

    // Decoded, but empty: a synced-but-empty roster is also a broken sync.
    if people.isEmpty {
        fputs("[TestBench] ERROR: fixtures/roster.json decoded to an EMPTY roster — broken sync, refusing the dev fallback.\n", stderr)
        exit(1)
    }

    // Decoded, but someone carried no usable embedding in either schema.
    if let empty = people.first(where: { $0.hasNoEmbeddings }) {
        fputs("[TestBench] ERROR: roster person \"\(empty.name)\" (\(empty.id)) has zero embeddings (no `templates` and no `captures`) — broken sync, refusing the dev fallback.\n", stderr)
        exit(1)
    }

    // Print the enrolment-quality summary BEFORE mapping, while the DTO still
    // carries the pose/quality metadata that EnrolledPerson does not retain.
    for dto in people {
        print(rosterSummaryLine(for: dto))
    }

    return people.map { EnrolledPerson(id: $0.id, name: $0.name, templates: $0.embeddings) }
}

/// FAST path: `RecognitionEngine.recognizeLive`. Mirrors the live viewfinder.
func runViewfinderPipeline(
    imageURL: URL,
    roster: [EnrolledPerson]
) throws -> [FaceResult] {
    guard let raw = loadRawCGImage(imageURL) else { throw PipelineError.cannotLoadImage(imageURL) }
    let orientation = exifOrientation(of: imageURL)
    let engine = makeEngine()
    guard let faces = engine.recognizeLive(in: raw, orientation: orientation,
                                           against: roster) else {
        // nil = detector failed (fail-closed). Surface it as a thrown error so the
        // caller skips the photo, matching the previous behaviour.
        throw PipelineError.cannotLoadImage(imageURL)
    }
    return facesInStableOrder(faces.map { faceResult($0, in: raw, orientation: orientation) })
}

/// THOROUGH path: `RecognitionEngine.recognizeStill`. Mirrors the post-shutter still.
func runPostShutterPipeline(
    imageURL: URL,
    roster: [EnrolledPerson]
) throws -> [FaceResult] {
    guard let raw = loadRawCGImage(imageURL) else { throw PipelineError.cannotLoadImage(imageURL) }
    let orientation = exifOrientation(of: imageURL)
    let engine = makeEngine()
    guard let faces = engine.recognizeStill(in: raw, orientation: orientation,
                                            against: roster) else {
        throw PipelineError.cannotLoadImage(imageURL)
    }
    return facesInStableOrder(faces.map { faceResult($0, in: raw, orientation: orientation) })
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
                      score: face.similarity,
                      name: face.personName)
}

/// Orders detected faces by position so a face's array index is a STABLE identity
/// for the SAME physical face across both pipelines. The engine returns faces in
/// detection order, which differs between the live and still passes (e.g. the left
/// face is index 0 in one pass and index 1 in the other) — that crosses up the
/// index-keyed verdicts/notes in the bench. Order left-to-right by the box's x,
/// tie-broken top-to-bottom (Vision's origin is bottom-left, so higher y is higher
/// in the image).
private func facesInStableOrder(_ faces: [FaceResult]) -> [FaceResult] {
    faces.sorted { lhs, rhs in
        if lhs.box[0] != rhs.box[0] { return lhs.box[0] < rhs.box[0] }
        return lhs.box[1] > rhs.box[1]
    }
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
