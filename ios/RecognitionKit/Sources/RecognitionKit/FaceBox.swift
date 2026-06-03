import CoreGraphics

/// One detected face, in the source image's pixel coordinates with a top-left origin.
/// Head pose is in radians when available (Vision provides it for detected faces);
/// nil when unavailable. The matcher/embedder ignore pose — it is used by enrolment.
public struct FaceBox: Equatable, Sendable {
    public let rect: CGRect
    public let yaw: Double?    // left/right turn
    public let pitch: Double?  // up/down nod
    public let roll: Double?   // tilt

    public init(rect: CGRect, yaw: Double? = nil, pitch: Double? = nil, roll: Double? = nil) {
        self.rect = rect
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
    }
}
