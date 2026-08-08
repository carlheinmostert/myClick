import CoreGraphics
import Foundation
import RecognitionKit

/// Per-frame recognition used by Pass 1. Production uses `RecognitionEngine`; tests inject fixed faces.
/// Not `Sendable`: `RecognitionEngine` is a value type holding non-Sendable Vision collaborators; the
/// worker runs Pass 1 on a single serial queue, so concurrent access is not required.
protocol VideoFrameRecognizing {
    /// Fail-closed: `nil` means "cannot decide" (Pass 1 synthesises a whole-frame obscure).
    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]?
}

extension RecognitionEngine: VideoFrameRecognizing {
    func recognize(in image: CGImage, against roster: [EnrolledPerson]) -> [RecognizedFace]? {
        recognizeStill(in: image, orientation: .up, against: roster)
    }
}

/// Pass 1 of the video render pipeline (PROTOCOL §8.14–8.15): stream frames once to detect faces,
/// associate them into person-tracks, match each observation against the roster, then produce one
/// whole-clip keep-or-obscure verdict per track with provisional-obscure + backtrack correction.
///
/// Writes ONLY a compact `VideoTrackTimeline` — no pixels. Pass 2 consumes the timeline to render.
///
/// Association is geometric (IoU continuity), mirroring enrolment's subject-track gate. Crossing /
/// near-tie IoU is marked `associationAmbiguous` and stays provisionally obscured until a later
/// confident match on the same track re-establishes identity; `finalize` then backtrack-corrects
/// earlier ambiguous frames so the whole-clip keep verdict applies.
struct VideoTrackAnalyser {
    /// Minimum IoU to continue an existing track. Same ballpark as enrolment's subject-track gate
    /// (`EnrolmentModel.subjectTrackIoU = 0.3`); tune on device / bench if needed.
    static let continueIoU: Double = 0.3
    /// When the top two candidate tracks are within this IoU margin of each other, association is
    /// ambiguous (crossing) — the detection is still attached to the best track but flagged so those
    /// frames stay provisionally obscured until identity re-establishes.
    static let ambiguityMargin: Double = 0.08

    private let recognizer: any VideoFrameRecognizing
    private var openTracks: [MutableTrack] = []
    private var nextFrameIndex = 0

    /// A70 SIZING — how many frames took the fail-closed branch of `ingest`, i.e. the detector returned nil
    /// and the whole frame was put on a synthetic obscure track. Instrumentation only: nothing reads it back
    /// and a non-zero value alters no code path.
    ///
    /// It is the number that most cheaply distinguishes two clips whose obscure cost differs 3x with nothing
    /// else to explain it. A whole-frame box is the WIDEST box the obscurer can be handed, and the feather
    /// radius scales with box width, so a clip that fails closed often is paying for two full-resolution
    /// morphology + Gaussian chains on nearly every frame while one that never does may not even enter the
    /// obscurer (`SegmentationObscurer.render` early-returns on an empty box set).
    private(set) var failClosedFrames = 0

    init(recognizer: any VideoFrameRecognizing = RecognitionEngine(
        pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold))) {
        self.recognizer = recognizer
    }

    /// Convenience for production: wrap a `RecognitionEngine`.
    init(engine: RecognitionEngine) {
        self.init(recognizer: engine)
    }

    /// Ingest one upright frame. Fail-closed: a detector throw (`nil`) records a whole-frame obscure
    /// observation on a synthetic track so Pass 2 blurs the entire frame.
    mutating func ingest(frame: CGImage, roster: [EnrolledPerson]) {
        let frameIndex = nextFrameIndex
        nextFrameIndex += 1

        guard let recognized = recognizer.recognize(in: frame, against: roster) else {
            failClosedFrames += 1        // A70 sizing only — the fail-closed behaviour below is unchanged
            var synthetic = MutableTrack(id: UUID())
            synthetic.observations.append(VideoTrackObservation(
                frameIndex: frameIndex,
                rect: CGRect(x: 0, y: 0, width: frame.width, height: frame.height),
                isMatch: false,
                similarity: -1,
                personID: nil,
                personName: nil,
                associationAmbiguous: false))
            openTracks.append(synthetic)
            return
        }

        var trackTaken = Set<UUID>()
        var detectionTaken = Set<Int>()
        var pairs: [(det: Int, trackIdx: Int, iou: Double)] = []
        for (di, face) in recognized.enumerated() {
            for (ti, track) in openTracks.enumerated() {
                guard let last = track.observations.last else { continue }
                let overlap = BoxMerging.iou(face.rect, last.rect)
                if overlap >= Self.continueIoU {
                    pairs.append((di, ti, overlap))
                }
            }
        }
        pairs.sort { $0.iou > $1.iou }

        for pair in pairs {
            guard !detectionTaken.contains(pair.det), !trackTaken.contains(openTracks[pair.trackIdx].id)
            else { continue }
            let rivals = pairs.filter {
                $0.det == pair.det && $0.trackIdx != pair.trackIdx && !trackTaken.contains(openTracks[$0.trackIdx].id)
            }
            let ambiguous = rivals.contains { pair.iou - $0.iou <= Self.ambiguityMargin }
            let face = recognized[pair.det]
            openTracks[pair.trackIdx].observations.append(Self.observation(
                frameIndex: frameIndex, face: face, ambiguous: ambiguous))
            if face.isMatch {
                openTracks[pair.trackIdx].personID = face.personID
                openTracks[pair.trackIdx].personName = face.personName
                openTracks[pair.trackIdx].bestSimilarity = max(
                    openTracks[pair.trackIdx].bestSimilarity, face.similarity)
            }
            detectionTaken.insert(pair.det)
            trackTaken.insert(openTracks[pair.trackIdx].id)
        }

        for (di, face) in recognized.enumerated() where !detectionTaken.contains(di) {
            var track = MutableTrack(id: UUID())
            if face.isMatch {
                track.personID = face.personID
                track.personName = face.personName
                track.bestSimilarity = face.similarity
            }
            track.observations.append(Self.observation(
                frameIndex: frameIndex, face: face, ambiguous: false))
            openTracks.append(track)
        }
    }

    /// Close Pass 1: emit the final timeline with whole-clip verdicts and backtrack correction.
    ///
    /// Backtrack rule (PROTOCOL §8.15): once a track is confidently recognised, earlier frames that
    /// were provisionally obscured solely for association ambiguity are corrected to KEEP — the
    /// whole-clip verdict applies to every frame the track appears in. A never-resolved track stays
    /// obscure for its entire span.
    mutating func finalize(rosterVersionStamp: String? = nil) -> VideoTrackTimeline {
        let tracks: [VideoTrack] = openTracks.map { mutable in
            let keep = mutable.personID != nil
            var observations = mutable.observations
            if keep {
                observations = observations.map { obs in
                    guard obs.associationAmbiguous else { return obs }
                    return VideoTrackObservation(
                        frameIndex: obs.frameIndex,
                        rect: obs.rect,
                        isMatch: true,
                        similarity: max(obs.similarity, mutable.bestSimilarity),
                        personID: mutable.personID,
                        personName: mutable.personName,
                        associationAmbiguous: false)
                }
            }
            return VideoTrack(
                id: mutable.id,
                observations: observations,
                personID: keep ? mutable.personID : nil,
                personName: keep ? mutable.personName : nil,
                verdict: keep ? .keep : .obscure)
        }
        openTracks = []
        nextFrameIndex = 0
        return VideoTrackTimeline(tracks: tracks, rosterVersionStamp: rosterVersionStamp)
    }

    // MARK: - Internals

    private struct MutableTrack {
        let id: UUID
        var observations: [VideoTrackObservation] = []
        var personID: UUID?
        var personName: String?
        var bestSimilarity: Double = -1
    }

    private static func observation(frameIndex: Int, face: RecognizedFace, ambiguous: Bool)
        -> VideoTrackObservation {
        VideoTrackObservation(
            frameIndex: frameIndex,
            rect: face.rect,
            isMatch: face.isMatch,
            similarity: face.similarity,
            personID: face.personID,
            personName: face.personName,
            associationAmbiguous: ambiguous)
    }
}
