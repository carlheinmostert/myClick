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
// The threshold reads RecognitionKit's single source of truth — `Matcher.defaultThreshold`,
// the same value the app's `RecognitionConfig.matchThreshold` derives from — so the per-photo
// sidecar decision matches exactly what the phone app produces. (It was previously hardcoded to
// 0.7; the app now ships 0.30, and the bench must track the app, not a stale constant.) The
// threshold SWEEP is independent of this single value: it re-DECIDES each ground-truth face at a
// range of base thresholds using the per-face tier sufficient statistics (`Matcher.ClassBests` per
// roster person, recorded below via `TierRecordingPipeline`), which are threshold-independent —
// the per-capture occluded/corrected bars are applied at sweep time by the production
// `Matcher.decide`, so the sweep describes the shipped tier-aware matcher exactly.

let RECOGNITION_THRESHOLD: Double = Matcher.defaultThreshold

/// One shared CIContext for rasterising images (reused by the renderer).
let sharedCIContext = CIContext(options: nil)

enum PipelineError: Error {
    case cannotLoadImage(URL)
}

/// Builds the recognition engine for a run, with the bench's tier-telemetry recorder wrapped around
/// the production pipeline (recognition behaviour unchanged — every call delegates). One per photo
/// is fine — the heavy state (the CoreML embedder) is a shared singleton inside FaceEmbedder.
private func makeEngine(recorder: MatchTierRecorder) -> RecognitionEngine {
    RecognitionEngine(pipeline: TierRecordingPipeline(
        inner: DefaultRecognitionPipeline(threshold: RECOGNITION_THRESHOLD),
        recorder: recorder))
}

/// Why a run has no roster to recognise against. Fail-loud by design: a bench that quietly ran
/// with an empty roster would label every face a stranger — which reads as a broken pipeline in
/// batch mode, and would PASS an all-stranger ground-truth set in `--ci` for entirely the wrong
/// reason.
enum RosterLoadError: Error, CustomStringConvertible {
    /// Neither `fixtures/roster.json` nor the legacy `fixtures/embedding.json` could supply one.
    case noSource(rosterPath: String, rosterProblem: String?,
                  embeddingPath: String, embeddingProblem: String)

    var description: String {
        switch self {
        case let .noSource(rosterPath, rosterProblem, embeddingPath, embeddingProblem):
            return """
            no recognition roster to run against.
              \(rosterPath) — \(rosterProblem ?? "not found")
              \(embeddingPath) — \(embeddingProblem)
            Export a roster from the device (Settings -> Developer -> Export roster) into \
            ios/testbench/fixtures/, or copy fixtures/embedding.json.example to \
            fixtures/embedding.json and paste in a real dev-account embedding.
            """
        }
    }
}

/// Loads the recognition roster for a run.
///
/// Preferred source is `fixtures/roster.json` — the app's REAL device roster,
/// a JSON array of `EnrolledPerson` (each with `id`, `name`, and multi-pose
/// `captures`). RecognitionKit's `EnrolledPerson`/`Embedding` decode it
/// directly; `Embedding.init(from:)` re-normalises, which is fine.
///
/// `fixtures/embedding.json` is the LEGACY single-person fallback, from before the device could
/// export a roster at all. It is loaded LAZILY — only when `roster.json` is absent, empty, or
/// malformed. It used to be loaded EAGERLY by both callers, which turned a file the modern roster
/// path never reads into a hard precondition for every run: a roster-only fixture set could not run
/// `--ci` at all, and the standing workaround was to drop a zero-filled copy of
/// `embedding.json.example` next to a perfectly good roster. A fallback must not gate the path it
/// is a fallback for.
///
/// Throws when NEITHER source can supply a roster — see `RosterLoadError`.
func loadRoster(testbenchRoot: URL) throws -> [EnrolledPerson] {
    let fixtures = testbenchRoot.appendingPathComponent("fixtures")
    let rosterURL = fixtures.appendingPathComponent("roster.json")
    let embeddingURL = fixtures.appendingPathComponent("embedding.json")

    // Remembered so the fail-loud message can say WHY roster.json didn't serve, rather than
    // implying it was simply absent when it was actually present and unreadable.
    var rosterProblem: String?

    // Held rather than returned from inside the `do`, so the ambiguity check below sits OUTSIDE the
    // catch. Inside it, a thrown `RosterNameError` would have been caught as "could not be decoded"
    // and quietly demoted to the legacy fallback — an ambiguous roster is a BROKEN fixture, not an
    // absent one, and falling back would hide exactly what the check exists to surface.
    var decodedRoster: [EnrolledPerson]?

    if FileManager.default.fileExists(atPath: rosterURL.path) {
        do {
            let data = try Data(contentsOf: rosterURL)
            let roster = try JSONDecoder().decode([EnrolledPerson].self, from: data)
            if roster.isEmpty {
                rosterProblem = "decoded to an empty roster"
                fputs("[TestBench] WARN: fixtures/roster.json decoded to an empty roster — trying the legacy fixtures/embedding.json fallback.\n", stderr)
            } else {
                decodedRoster = roster
            }
        } catch {
            // Fail loud about the malformed sync, then TRY the legacy fallback. It is a try and not a
            // promise: when embedding.json is absent too, the throw below is the end of the run. Saying
            // "falling back to dev roster" here was a message the very next statement could contradict.
            rosterProblem = "could not be decoded: \(error)"
            fputs("[TestBench] WARN: could not decode fixtures/roster.json (\(error)) — trying the legacy fixtures/embedding.json fallback.\n", stderr)
        }
    }

    if let decodedRoster {
        // The precondition the case-insensitive ground-truth name compare rests on, checked at the one
        // place a real roster enters the bench — so a roster that cannot support the comparison stops
        // the run instead of quietly scoring the wrong person's face as expected.
        try assertRosterNamesAreUnambiguous(decodedRoster.map(\.name))
        return decodedRoster
    }

    // Legacy fallback — reached ONLY when roster.json could not serve, so its absence is not an
    // error on its own. One person named "dev", so it cannot collide with itself.
    let devEmbedding: DevEmbedding
    do {
        devEmbedding = try DevEmbedding(testbenchRoot: testbenchRoot)
    } catch {
        throw RosterLoadError.noSource(rosterPath: rosterURL.path,
                                       rosterProblem: rosterProblem,
                                       embeddingPath: embeddingURL.path,
                                       embeddingProblem: "\(error)")
    }
    // Wrap the dev embeddings as "legacy" QualityCaptures: the bench fixture carries only the math
    // vectors (no pose label/score/angle), and recognition reads the embeddings, never the score.
    let captures = devEmbedding.embeddings.map {
        QualityCapture(pose: "legacy", embedding: $0, score: -1, yaw: 0, pitch: 0)
    }
    return [EnrolledPerson(name: "dev", captures: captures)]
}

/// FAST path: `RecognitionEngine.recognizeLive`. Mirrors the live viewfinder.
func runViewfinderPipeline(
    imageURL: URL,
    roster: [EnrolledPerson]
) throws -> [FaceResult] {
    guard let raw = loadRawCGImage(imageURL) else { throw PipelineError.cannotLoadImage(imageURL) }
    let orientation = exifOrientation(of: imageURL)
    let recorder = MatchTierRecorder()
    let engine = makeEngine(recorder: recorder)
    guard let faces = engine.recognizeLive(in: raw, orientation: orientation,
                                           against: roster) else {
        // nil = detector failed (fail-closed). Surface it as a thrown error so the
        // caller skips the photo, matching the previous behaviour.
        throw PipelineError.cannotLoadImage(imageURL)
    }
    return facesInStableOrder(attachTierScores(faces, recorder: recorder).map {
        faceResult($0.face, tierScores: $0.tiers, poseScores: $0.poses, in: raw, orientation: orientation)
    })
}

/// THOROUGH path: `RecognitionEngine.recognizeStill`. Mirrors the post-shutter still.
func runPostShutterPipeline(
    imageURL: URL,
    roster: [EnrolledPerson]
) throws -> [FaceResult] {
    guard let raw = loadRawCGImage(imageURL) else { throw PipelineError.cannotLoadImage(imageURL) }
    let orientation = exifOrientation(of: imageURL)
    let recorder = MatchTierRecorder()
    let engine = makeEngine(recorder: recorder)
    guard let faces = engine.recognizeStill(in: raw, orientation: orientation,
                                            against: roster) else {
        throw PipelineError.cannotLoadImage(imageURL)
    }
    return facesInStableOrder(attachTierScores(faces, recorder: recorder).map {
        faceResult($0.face, tierScores: $0.tiers, poseScores: $0.poses, in: raw, orientation: orientation)
    })
}

/// Re-joins the recorded per-probe tier statistics to the engine's returned faces. The engine calls
/// `match()` once per face that embedded successfully, in face order; an embed-failed face never
/// reaches `match()` and gets `nil` here (it is a fail-closed stranger at EVERY threshold, which the
/// sweep already honours via its `-1` bestScore / missing tier stats).
private func attachTierScores(_ faces: [RecognizedFace],
                              recorder: MatchTierRecorder)
    -> [(face: RecognizedFace, tiers: [PersonTierScores]?, poses: [PoseScore]?)] {
    var next = 0
    return faces.map { face in
        if face.embedFailed { return (face, nil, nil) }
        guard next < recorder.calls.count else { return (face, nil, nil) }   // defensive; should not happen
        defer { next += 1 }
        let call = recorder.calls[next]
        return (face, call.tiers, call.poses)
    }
}

/// Maps a `RecognizedFace` (PIXEL rect, top-left origin, in the UPRIGHT image) to
/// the bench's `FaceResult` (normalised [x,y,w,h], BOTTOM-LEFT origin — Vision space).
///
/// The conversion needs the UPRIGHT image's pixel size, which is the raw size with
/// width/height swapped when the EXIF orientation is a quarter turn. We derive it
/// from the raw image + orientation so we never have to re-render the upright pixels.
private func faceResult(_ face: RecognizedFace,
                        tierScores: [PersonTierScores]?,
                        poseScores: [PoseScore]?,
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
                      name: face.personName,
                      bestPerson: face.bestPersonName,
                      bestScore: face.bestScore,
                      tierScores: tierScores,
                      poseScores: poseScores,
                      eyesAligned: face.eyesAligned)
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
