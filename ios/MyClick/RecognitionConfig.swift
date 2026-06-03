import Foundation

/// Spike-wide recognition tuning. The match threshold was calibrated on real faces:
/// same-person cosine ~0.38 (one template), stranger ~0.10. 0.30 sits comfortably between,
/// above strangers and below same-person (multi-template enrolment lifts same-person further).
/// Tune on device.
enum RecognitionConfig {
    static let matchThreshold: Double = 0.30
}
