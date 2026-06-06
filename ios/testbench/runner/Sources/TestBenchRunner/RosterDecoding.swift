import Foundation
import RecognitionKit

// MARK: - Tolerant roster decoding
//
// The app's on-device roster format has migrated. The OLD schema stored a
// person's enrolment as `templates: [Embedding]`; the NEW pose-aware schema
// stores it as `captures: [{ embedding, pose, score, yaw, pitch }]`. The bench
// must read BOTH so an older fixtures/roster.json keeps working while we also
// accept the current device export.
//
// We decode into a bench-local DTO with BOTH fields optional, then collapse to
// the engine's `EnrolledPerson` (whose matcher reads `templates`). The vectors
// are identical regardless of which schema they came from — only the wrapping
// metadata (pose/quality) differs, and that metadata is only used here to print
// an enrolment-quality summary before it is discarded.

/// One enrolment capture in the NEW pose-aware schema. `embedding` is the exact
/// `{ "values": [512 floats] }` shape RecognitionKit's `Embedding` decodes, so
/// we reuse that type directly (it re-normalises on decode, which is harmless).
struct CaptureDTO: Decodable {
    let embedding: Embedding
    /// Pose label, e.g. "legacy", "straight", "left", "right", "up", "down".
    let pose: String?
    /// Apple faceCaptureQuality in 0...1, or -1 when unknown/legacy.
    let score: Double?
    /// Head yaw in radians; may be 0 for legacy captures.
    let yaw: Double?
    /// Head pitch in radians; may be 0 for legacy captures.
    let pitch: Double?
}

/// A person as read from roster.json, tolerant of BOTH schemas. Exactly one of
/// `templates` (old) or `captures` (new) is expected to be present per person.
struct PersonDTO: Decodable {
    let id: UUID
    let name: String
    /// OLD schema: a flat list of embeddings, no pose/quality metadata.
    let templates: [Embedding]?
    /// NEW schema: pose-aware captures, each carrying an embedding + metadata.
    let captures: [CaptureDTO]?

    /// The embeddings to enrol, regardless of source schema. New-schema captures
    /// win when present; otherwise the old-schema templates are used.
    var embeddings: [Embedding] {
        if let captures, !captures.isEmpty {
            return captures.map(\.embedding)
        }
        return templates ?? []
    }

    /// True when this person carried no usable embedding in either schema. A
    /// roster that decodes but yields a zero-embedding person is treated as a
    /// broken sync (fail-loud), not a silent degrade.
    var hasNoEmbeddings: Bool { embeddings.isEmpty }
}

/// Builds the one-line, plain-text enrolment-quality summary for a person, using
/// the DTO metadata (pose + faceCaptureQuality) that is lost once the DTO is
/// mapped to `EnrolledPerson`. Format is intentionally human-readable, not
/// machine-parsed, so a reader can eyeball enrolment quality at a glance.
func rosterSummaryLine(for dto: PersonDTO) -> String {
    if let captures = dto.captures, !captures.isEmpty {
        // NEW schema: report poses present + a quality breakdown.
        let count = captures.count

        // Distinct poses, in first-seen order so the line is deterministic and
        // mirrors the capture order rather than re-sorting it.
        var seenPoses = Set<String>()
        var poseOrder: [String] = []
        for c in captures {
            let pose = c.pose ?? "?"
            if seenPoses.insert(pose).inserted { poseOrder.append(pose) }
        }
        // Count repeats per distinct pose so "legacy×6" reads clearly.
        var poseCounts: [String: Int] = [:]
        for c in captures { poseCounts[c.pose ?? "?", default: 0] += 1 }
        let posesDesc = poseOrder
            .map { pose -> String in
                let n = poseCounts[pose] ?? 0
                return n > 1 ? "\(pose)×\(n)" : pose
            }
            .joined(separator: ",")

        // Quality: a score < 0 means legacy/unknown; >= 0 is a real Apple
        // faceCaptureQuality. Summarise the real ones as a min–max range.
        let scores = captures.map { $0.score ?? -1 }
        let legacyCount = scores.filter { $0 < 0 }.count
        let realScores = scores.filter { $0 >= 0 }
        let qualityDesc: String
        if realScores.isEmpty {
            qualityDesc = "all legacy/unknown"
        } else if legacyCount == 0 {
            qualityDesc = String(format: "quality %.2f–%.2f", realScores.min()!, realScores.max()!)
        } else {
            qualityDesc = String(
                format: "quality %.2f–%.2f (%d legacy)",
                realScores.min()!, realScores.max()!, legacyCount
            )
        }

        return "[TestBench] Roster: \(dto.name) — \(count) captures (new schema); poses: \(posesDesc); \(qualityDesc)"
    }

    // OLD schema: flat templates, no pose/quality metadata to report.
    let count = dto.templates?.count ?? 0
    return "[TestBench] Roster: \(dto.name) — \(count) templates (legacy schema, no pose/quality)"
}
