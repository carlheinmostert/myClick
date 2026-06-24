import CoreGraphics
import RecognitionKit

/// Subject isolation (PROTOCOL.md §4.1): the pure, geometry-only decisions that pick the single dominant
/// face to enrol from a frame and that drive the subject-track continuity test. These read bounding
/// boxes/positions ONLY and NEVER trigger an embedding or identity lookup on any face — §4.1's
/// "never detected-for-identity" guarantee for the non-subjects. They are `static` because they hold no
/// instance state; the harvest loop and the tests call them directly.
extension EnrolmentModel {

    /// The single DOMINANT face to enrol from a frame, or nil to skip the frame (fail-closed). This is the
    /// subject-isolation gate from PROTOCOL.md §4.1: enrolment may accept a frame with more than one face only
    /// when one face is clearly larger and more central than every other by a required margin; the chosen
    /// subject is the ONLY face ever scored or embedded downstream, so a bystander's biometric is never
    /// computed.
    ///
    /// - 0 faces -> nil.
    /// - 1 face -> that face (trivially the subject; unchanged behaviour for the common solo case).
    /// - 2+ faces -> the top-`prominence` face, returned ONLY if it leads the runner-up by `dominanceMargin`
    ///   (`top.prominence >= dominanceMargin * secondBest.prominence`). Otherwise nil — two faces of similar
    ///   size/position are ambiguous, so we skip rather than guess (fail-closed).
    ///
    /// Pure geometry: the decision reads bounding boxes/positions only and NEVER triggers an embedding or
    /// identity lookup on any face — §4.1's "never detected-for-identity" guarantee for the non-subjects.
    ///
    /// - Parameters:
    ///   - faces: the detected face boxes for this frame.
    ///   - frameSize: the frame's pixel size, used to normalise size and centrality (`FaceBox.rect` is in
    ///     source-image pixel coordinates, top-left origin). A non-positive size yields nil for the 2+ case.
    ///   - dominanceMargin: the strict-by-default multiplicative lead the subject must hold over the runner-up.
    static func subjectFace(among faces: [FaceBox],
                            frameSize: CGSize,
                            dominanceMargin: CGFloat = EnrolmentModel.defaultDominanceMargin) -> FaceBox? {
        switch faces.count {
        case 0:
            return nil
        case 1:
            return faces[0]
        default:
            // Geometry only — score each box's prominence, never embed. A degenerate frame size can't be
            // normalised against, so we can't establish dominance; fail-closed.
            guard frameSize.width > 0, frameSize.height > 0 else { return nil }
            let scored = faces.map { (face: $0, prominence: prominence(of: $0, in: frameSize)) }
                              .sorted { $0.prominence > $1.prominence }
            guard let top = scored.first else { return nil }
            let runnerUp = scored[1]
            // Strict lead required, else ambiguous -> skip. The margin test alone does NOT fail closed on
            // degenerate geometry (review finding 19): `0 >= margin * 0` is TRUE, so a frame of zero-area
            // boxes would elect a "subject". Require a real, positive top prominence before any margin test.
            guard top.prominence > 0,
                  top.prominence >= dominanceMargin * runnerUp.prominence else { return nil }
            return top.face
        }
    }

    /// A size-led prominence score for one face box, GEOMETRY ONLY: `size * (1 + centralityWeight *
    /// centrality)`. `size` is the box's area as a fraction of the frame area (the DOMINANT term). `centrality`
    /// is `1 - d`, where `d` is the box-centre's distance from the frame centre as a fraction of the
    /// half-diagonal (a perfectly centred box scores 1, a corner box scores ~0). Centrality enters as a small
    /// multiplier on size so it only nudges the ranking between similar-sized faces and can never let a much
    /// smaller face out-prominence a much larger one. Comparable across faces in the same frame. Used only to
    /// rank faces for subject isolation; never persisted, never embedded.
    static func prominence(of face: FaceBox, in frameSize: CGSize) -> CGFloat {
        guard frameSize.width > 0, frameSize.height > 0 else { return 0 }
        let frameArea = frameSize.width * frameSize.height
        let size = max(0, (face.rect.width * face.rect.height) / frameArea)

        let frameCentre = CGPoint(x: frameSize.width / 2, y: frameSize.height / 2)
        let boxCentre = CGPoint(x: face.rect.midX, y: face.rect.midY)
        let dx = boxCentre.x - frameCentre.x
        let dy = boxCentre.y - frameCentre.y
        let halfDiagonal = hypot(frameSize.width, frameSize.height) / 2
        let centrality = halfDiagonal > 0
            ? max(0, 1 - hypot(dx, dy) / halfDiagonal)
            : 0

        return size * (1 + prominenceCentralityWeight * centrality)
    }

    /// Whether a face clears the DOMINANCE FLOOR (spec §10 rule 3): face-box height as a fraction of the
    /// frame height must stand at least `floor`. A sub-floor face is not a subject candidate at all — no
    /// window, no streak, no lock. Fails closed on a degenerate frame height. Pure geometry.
    static func clearsDominanceFloor(_ face: FaceBox, frameSize: CGSize,
                                     floor: CGFloat = dominanceFloor) -> Bool {
        guard frameSize.height > 0 else { return false }
        return face.rect.height / frameSize.height >= floor
    }

    /// Intersection-over-union of two boxes, for the subject track's geometric-continuity test. 0 when the
    /// boxes don't overlap or either is degenerate. Pure geometry — never reads pixels or embeddings.
    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = a.width * a.height + b.width * b.height - interArea
        guard unionArea > 0 else { return 0 }
        return interArea / unionArea
    }
}
