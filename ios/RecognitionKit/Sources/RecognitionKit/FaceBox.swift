import CoreGraphics

/// One detected face, in the source image's pixel coordinates with a top-left origin.
/// Head pose is in radians when available (Vision provides it for detected faces);
/// nil when unavailable. The matcher/embedder ignore pose — it is used by enrolment.
///
/// `leftEye` / `rightEye` are the eye-centre landmark points, in the SAME pixel space as
/// `rect` (top-left origin). They are populated when Vision returns face landmarks
/// (`VNDetectFaceLandmarksRequest`) and are nil otherwise (e.g. the Simulator's
/// Revision2 fallback, or a detector that does not emit landmarks). `FaceAlignment` uses
/// them to rotate/scale the face to a canonical pose before embedding; when they are nil
/// it falls back to a standardised square-margin crop. "left"/"right" are the subject's
/// own left/right as Vision reports them — alignment only needs the two points and the
/// line between them, so a consistent convention is all that matters.
public struct FaceBox: Equatable, Sendable {
    public let rect: CGRect
    public let yaw: Double?    // left/right turn
    public let pitch: Double?  // up/down nod
    public let roll: Double?   // tilt
    public let leftEye: CGPoint?   // subject's left eye centre, pixel coords, top-left origin
    public let rightEye: CGPoint?  // subject's right eye centre, pixel coords, top-left origin
    /// A 0..1 smile signal derived from the mouth (`outerLips`) landmarks: corner-lift normalised by mouth
    /// width, clamped. nil when no mouth landmarks are available (e.g. the Simulator's Revision2 fallback).
    /// Enrolment folds it into the SMILE pose's quality only; the matcher/embedder ignore it.
    public let smile: Double?

    public init(rect: CGRect,
                yaw: Double? = nil,
                pitch: Double? = nil,
                roll: Double? = nil,
                leftEye: CGPoint? = nil,
                rightEye: CGPoint? = nil,
                smile: Double? = nil) {
        self.rect = rect
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.smile = smile
    }
}
