import CoreGraphics

/// The enrolment looks, in canonical slot order. The angular cells form a diagonal-inclusive 3x3 grid
/// (straight at the centre, the four cardinals, and the four diagonals), plus the frontal `smile`. The
/// harvester fills whichever are still empty as the subject moves naturally; it does NOT march through
/// them one at a time. The diagonals were added because the bench showed turned-and-down "diagonal" poses
/// fall in the gap between a level left-profile and a straight-down look (coverage-grid design §4/§9).
///
/// Raw-value order is load-bearing for canonical capture order (`currentPerson()` reads `allPoses` in this
/// order), so new diagonal cells are appended after the original cardinals and `smile` stays last — the
/// pre-existing five-angle-plus-smile order is preserved as a prefix.
enum EnrolmentPose: Int, CaseIterable, Identifiable {
    case straight, left, right, up, down
    case upLeft, upRight, downLeft, downRight
    case smile
    var id: Int { rawValue }

    /// The pose label stored on a `QualityCapture` (e.g. "straight", "left", "upLeft"). Derived from the
    /// case name so it stays in lockstep with the enum.
    var name: String { String(describing: self) }

    /// Whether this cell is one of the four combined yaw+pitch diagonals. Diagonal pose matching tests BOTH
    /// axes (a level profile or a pure nod must not satisfy a diagonal).
    var isDiagonal: Bool {
        switch self {
        case .upLeft, .upRight, .downLeft, .downRight: return true
        default: return false
        }
    }

    /// Short label shown inside a slot / on a review thumbnail (what look that cell is waiting for).
    var label: String {
        switch self {
        case .straight:  return "Front"
        case .left:      return "Left"
        case .right:     return "Right"
        case .up:        return "Up"
        case .down:      return "Down"
        case .upLeft:    return "Up-left"
        case .upRight:   return "Up-right"
        case .downLeft:  return "Down-left"
        case .downRight: return "Down-right"
        case .smile:     return "Smile"
        }
    }

    /// A single, calm directional nudge used when the harvester wants this look and is not getting it. The eight
    /// head-movement nudges lead with "Slowly" (AF26): people snap their head to the pose and lose eye-tracking, so
    /// framing it as a slow, controlled motion keeps the subject trackable. Founder voice — plain and warm.
    ///
    /// NOTE: these exact strings are the KEYS of `EnrolmentSpeech.poseSpeechMap`; the two must stay in lockstep or
    /// the spoken-prompt lookup falls through to the raw on-screen text. `EnrolmentSpeechTests` round-trips them.
    var nudge: String {
        switch self {
        case .straight:  return "Look straight at me"
        case .left:      return "Slowly turn your head to the left"
        case .right:     return "Slowly turn your head to the right"
        case .up:        return "Slowly tip your head up"
        case .down:      return "Slowly tip your head down"
        case .upLeft:    return "Slowly turn left and tip your chin up"
        case .upRight:   return "Slowly turn right and tip your chin up"
        case .downLeft:  return "Slowly turn left and tip your chin down"
        case .downRight: return "Slowly turn right and tip your chin down"
        case .smile:     return "Look straight and smile"
        }
    }

    var iconName: String {
        switch self {
        case .straight:  return "face.smiling"
        case .left:      return "arrow.left"
        case .right:     return "arrow.right"
        case .up:        return "arrow.up"
        case .down:      return "arrow.down"
        case .upLeft:    return "arrow.up.left"
        case .upRight:   return "arrow.up.right"
        case .downLeft:  return "arrow.down.left"
        case .downRight: return "arrow.down.right"
        case .smile:     return "face.smiling.inverse"
        }
    }

    /// The cell's geometric position on the unit lattice, with the live face at the origin: x grows RIGHT, y
    /// grows DOWN (SwiftUI screen convention). The nine angular cells sit on a 3x3 lattice around the centre;
    /// `CompassGrid.slot(for:)` derives each angular cell's grid slot from this. `straight` and `smile` are
    /// both frontal (the smile keeps its small below-centre nudge here for completeness), but the grids place
    /// the smile via its DEDICATED row-4-centre tile (`CompassGrid.smileSlot`), not this offset. Geometry
    /// only; it does not feed any capture decision.
    var unitOffset: CGPoint {
        switch self {
        case .straight:  return CGPoint(x: 0,  y: 0)
        case .left:      return CGPoint(x: -1, y: 0)
        case .right:     return CGPoint(x: 1,  y: 0)
        case .up:        return CGPoint(x: 0,  y: -1)
        case .down:      return CGPoint(x: 0,  y: 1)
        case .upLeft:    return CGPoint(x: -1, y: -1)
        case .upRight:   return CGPoint(x: 1,  y: -1)
        case .downLeft:  return CGPoint(x: -1, y: 1)
        case .downRight: return CGPoint(x: 1,  y: 1)
        case .smile:     return CGPoint(x: 0,  y: 0.42)
        }
    }
}
