import Foundation

/// A single labelled enrolment capture: the pose it was taken for, the embedding we keep,
/// and the quality signals measured at capture time. Carries NO pixels — the frame that
/// produced these numbers is held in memory only during enrolment and zeroed on confirm
/// (see the capture-quality instrumentation design, Refs #42).
///
/// `score` is Apple's `faceCaptureQuality` (`VNDetectFaceCaptureQualityRequest`), a `0...1`
/// "is this face crop usable" value. It is `-1` when the score is unknown — a legacy
/// capture migrated from the old unlabelled `templates` bag, or a frame Vision could not
/// score. `yaw`/`pitch` are the Vision head-pose estimate (radians) at capture time.
public struct QualityCapture: Codable, Equatable, Sendable {
    public let pose: String          // EnrolmentPose name, e.g. "straight"
    public let embedding: Embedding
    public let score: Double         // faceCaptureQuality 0...1; -1 when unknown/legacy
    public let yaw: Double
    public let pitch: Double

    public init(pose: String, embedding: Embedding, score: Double, yaw: Double, pitch: Double) {
        self.pose = pose
        self.embedding = embedding
        self.score = score
        self.yaw = yaw
        self.pitch = pitch
    }
}
