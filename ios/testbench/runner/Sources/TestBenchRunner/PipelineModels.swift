import Foundation

// MARK: - Pipeline output models

struct FaceResult: Codable {
    /// Normalised bounding box [x, y, width, height] in Vision coordinate space
    /// (origin at bottom-left, values 0–1).
    let box: [Double]
    let decision: String  // "recognised" | "stranger"
    let score: Double
    /// Name of the matched person for a recognised face; nil for a stranger.
    let name: String?
    /// The best-matching roster person REGARDLESS of threshold — populated even for a stranger
    /// (sub-threshold). This is the telemetry the threshold sweep needs: re-classifying a face at an
    /// arbitrary threshold requires the best candidate's identity + score, which `decision`/`name`
    /// discard once a sub-threshold match collapses to "stranger". Mirrors RecognitionKit's
    /// `RecognizedFace.bestPersonName` / `.bestScore`. Optional with safe defaults so old sidecars
    /// (written before this field existed) still decode.
    let bestPerson: String?
    /// Best cosine similarity over the whole roster, regardless of threshold (`-1` when none).
    let bestScore: Double
    /// TIER sufficient statistics: each roster person's best cosine per capture flag-class
    /// (`Matcher.ClassBests`), in roster order. The threshold sweep re-DECIDES this face at every
    /// candidate base threshold with the production tier bars via `Matcher.decide` — the flat
    /// `bestScore` above ignores the per-capture occluded/corrected bars and stays telemetry-only.
    /// `nil` for an embed-failed face (no probe to score) and for sidecars written before this
    /// field existed.
    let tierScores: [PersonTierScores]?
    /// PER-CAPTURE diagnostic: this probe face's cosine against EVERY enrolled capture in the roster,
    /// each tagged with the capture's pose label / head angle / enrolment quality. Pure analysis
    /// telemetry — it never feeds a decision (the matcher reads only `tierScores`/`bestScore`). Lets
    /// the bench enumerate "the top-N enrolled poses this face matched, and by how much" for tuning
    /// enrolment coverage. `nil` for an embed-failed face and for older sidecars.
    let poseScores: [PoseScore]?

    init(box: [Double], decision: String, score: Double, name: String?,
         bestPerson: String? = nil, bestScore: Double = -1,
         tierScores: [PersonTierScores]? = nil,
         poseScores: [PoseScore]? = nil) {
        self.box = box
        self.decision = decision
        self.score = score
        self.name = name
        self.bestPerson = bestPerson
        self.bestScore = bestScore
        self.tierScores = tierScores
        self.poseScores = poseScores
    }

    // Custom decoding so sidecars written before bestPerson/bestScore/tierScores existed still parse
    // (the VerdictServer re-reads old run sidecars to rebuild its hash index).
    enum CodingKeys: String, CodingKey {
        case box, decision, score, name, bestPerson, bestScore, tierScores, poseScores
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        box = try c.decode([Double].self, forKey: .box)
        decision = try c.decode(String.self, forKey: .decision)
        score = try c.decode(Double.self, forKey: .score)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        bestPerson = try c.decodeIfPresent(String.self, forKey: .bestPerson)
        bestScore = try c.decodeIfPresent(Double.self, forKey: .bestScore) ?? -1
        tierScores = try c.decodeIfPresent([PersonTierScores].self, forKey: .tierScores)
        poseScores = try c.decodeIfPresent([PoseScore].self, forKey: .poseScores)
    }
}

/// One probe face's cosine against ONE enrolled capture, with that capture's pose metadata so the
/// bench can name the pose ("lauren / right, yaw +0.40"). Diagnostic only — see `FaceResult.poseScores`.
struct PoseScore: Codable {
    let person: String
    let pose: String          // EnrolmentPose name, e.g. "straight" / "left" / "right"
    let variant: String?      // eyewear pass (nil = bare base set)
    let occludesEyes: Bool
    let isCorrection: Bool
    let yaw: Double           // Vision head-pose at capture (radians)
    let pitch: Double
    let enrolQuality: Double  // the capture's faceCaptureQuality (-1 when unknown/legacy)
    let cosine: Double        // this probe's cosine similarity to the capture
}

struct PhotoSidecar: Codable {
    let photo: String
    let hash: String
    let viewfinder: [FaceResult]
    let postshutter: [FaceResult]
}

struct ManifestEntry: Codable {
    let testCase: Int?
    let photo: String
    let sidecarPath: String
    let viewfinderImagePath: String
    let postshutterImagePath: String
}

struct Manifest: Codable {
    let timestamp: String
    let rosterNames: [String]?
    let entries: [ManifestEntry]
}
