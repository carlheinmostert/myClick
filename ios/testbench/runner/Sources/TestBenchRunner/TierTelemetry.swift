import CoreGraphics
import Foundation
import RecognitionKit

// MARK: - Tier telemetry (the sweep's sufficient statistics)
//
// The shipped Matcher is TIER-AWARE: an eyes-occluded or corrected capture must clear its OWN
// stricter bar (occluded 0.55 / corrected 0.50, composed by max), and a person is ranked by the best
// QUALIFYING cosine. A flat `bestScore >= t` sweep misdescribes that matcher as soon as the roster
// carries tier-flagged captures — so the sweep needs, per face, the matcher's SUFFICIENT STATISTICS:
// each roster person's best cosine per (occludesEyes, isCorrection) class (`Matcher.ClassBests`).
// Those four numbers per person replay the production decision EXACTLY at any base threshold via
// `Matcher.decide` — the same function `Matcher.match` runs, so there is no second rule to drift.
//
// This file records those statistics while the engine runs. `TierRecordingPipeline` wraps the
// production pipeline (every call delegates, so recognition behaviour is byte-identical) and, on each
// `match()` call, stores the per-person class bests for that probe.

/// One roster person's tier sufficient statistics for one probe face: the person's name (the sweep's
/// join key against ground truth) plus the per-class best cosines.
struct PersonTierScores: Codable {
    let name: String
    let bests: Matcher.ClassBests
}

/// Collects one entry per `match()` call. Both engine paths map faces to the crop->embed->match
/// kernel SEQUENTIALLY (`faces.map` / `merged.map`), and a face whose crop/embed fails never reaches
/// `match()` — so call order equals engine face order with embed-failed faces skipped, which is
/// exactly how `attachTierScores` (EngineDriver) re-joins them.
/// Everything recorded for one `match()` call: the tier sufficient statistics (decision replay) plus
/// the per-capture pose cosines (analysis only).
struct ProbeTelemetry {
    let tiers: [PersonTierScores]
    let poses: [PoseScore]
}

final class MatchTierRecorder {
    private(set) var calls: [ProbeTelemetry] = []
    func record(_ entry: ProbeTelemetry) { calls.append(entry) }
}

/// The production pipeline plus tier-telemetry recording. Detection, embedding, and matching all
/// delegate to the wrapped pipeline unchanged; the only addition is the per-probe `ClassBests`
/// snapshot, computed with RecognitionKit's own `Matcher.classBests` (no bench-side cosine math),
/// plus a per-capture cosine list for pose-level diagnostics (also RecognitionKit's own cosine).
struct TierRecordingPipeline: RecognitionPipeline {
    let inner: RecognitionPipeline
    let recorder: MatchTierRecorder

    func detectFaces(in image: CGImage) throws -> [FaceBox] { try inner.detectFaces(in: image) }
    func embed(face: CGImage) throws -> Embedding { try inner.embed(face: face) }
    func match(_ embedding: Embedding, against roster: [EnrolledPerson]) -> MatchResult {
        let tiers = roster.map {
            PersonTierScores(name: $0.name, bests: Matcher.classBests(of: embedding, for: $0))
        }
        var poses: [PoseScore] = []
        for person in roster {
            for capture in person.captures {
                poses.append(PoseScore(
                    person: person.name,
                    pose: capture.pose,
                    variant: capture.variant,
                    occludesEyes: capture.occludesEyes,
                    isCorrection: capture.isCorrection,
                    yaw: capture.yaw,
                    pitch: capture.pitch,
                    enrolQuality: capture.score,
                    cosine: embedding.cosineSimilarity(to: capture.embedding)))
            }
        }
        recorder.record(ProbeTelemetry(tiers: tiers, poses: poses))
        return inner.match(embedding, against: roster)
    }
}
