import Foundation
import RecognitionKit

/// The ONE shared compass-ordering law for the enrolment pose grid — a fixed 3x3 lattice with Front dead
/// centre and every other look in the geometric cell it represents (up-left top-left, down-right
/// bottom-right, and so on). Two surfaces consume it (the `PoseConstellationLayout` discipline, one law
/// two surfaces): the person card's pose-grid (`PersonDetailView`) and the in-session post-recapture
/// review grid (`EnrolmentView.reviewPanel`). Extracted as pure math so the slot map can never drift
/// between them — the same reason the Light Table's geometry lives in `LightTableLayout`'s namespaces.
///
/// WHY A FIXED 3x3 (not the angular ring). The earlier ring placed each cell at its true `unitOffset`
/// angle and scaled the tiles small; Carl rejected the small geometrically-spaced icons. The compass
/// keeps the geometric MEANING (a left look sits left) but on a rigid 3x3 of well-sized cells that NEVER
/// re-flows: an uncaptured or irrelevant look renders greyed in its own slot, it does not collapse the
/// grid. So the slot of a look is a property of the look, never of which looks happen to be present.
///
/// THE SMILE. The sweep records ten looks: the nine angular cells (straight + four cardinals + four
/// diagonals) and a frontal `smile`. A 3x3 holds nine cells, so `smile` — itself a frontal look, like
/// `straight` — is CO-RESIDENT in the centre slot with `straight` rather than claiming a tenth cell.
/// `centreCompanion` names it so the centre cell can show the frontal pair (the smile peeking with the
/// straight look) exactly as a contested cell shows its two seats, and the grid stays a clean 3x3.
///
/// Pure and view-free, so both surfaces' ordering is unit-testable without SwiftUI.
enum CompassGrid {

    /// One cell of the fixed 3x3 compass: `row` and `col` are each 0...2, top-left origin (row 0 is the
    /// top band, col 0 the left column). Hashable + Comparable so a surface can lay the nine cells out in
    /// reading order (row-major) without re-deriving the order, and so two surfaces compare slots directly.
    struct Slot: Hashable, Comparable {
        let row: Int
        let col: Int

        /// Reading order (row-major): top row left-to-right, then the middle row, then the bottom row.
        /// A LazyVGrid of three flexible columns laid out in this order paints the compass correctly.
        static func < (lhs: Slot, rhs: Slot) -> Bool {
            lhs.row != rhs.row ? lhs.row < rhs.row : lhs.col < rhs.col
        }
    }

    /// The fixed centre slot — where Front always sits, and where the frontal `smile` is co-resident.
    static let centre = Slot(row: 1, col: 1)

    /// The compass slot for a pose, derived from its geometric `unitOffset` (x grows RIGHT, y grows DOWN):
    /// `col = x + 1`, `row = y + 1`, which lands the eight angular looks in their geometric cells and both
    /// frontal looks (`straight`, `smile`) at the centre. The `smile`'s small below-centre nudge
    /// (`unitOffset.y == 0.42`) rounds back to the centre row, so it maps to the centre slot too — it is
    /// the centre's co-resident, surfaced via `centreCompanion`, never its own cell.
    static func slot(for pose: EnrolmentPose) -> Slot {
        let off = pose.unitOffset
        return Slot(row: Int(off.y.rounded()) + 1, col: Int(off.x.rounded()) + 1)
    }

    /// The nine looks that own a compass CELL, in row-major reading order: the eight angular looks plus
    /// `straight` at the centre. `smile` is deliberately ABSENT — it has no cell of its own; it rides the
    /// centre with `straight` (see `centreCompanion`). A surface iterates this to draw exactly nine tiles,
    /// each at its fixed slot, with no re-flow.
    static let orderedCellPoses: [EnrolmentPose] = EnrolmentPose.allCases
        .filter { $0 != centreCompanionPose }
        .sorted { slot(for: $0) < slot(for: $1) }

    /// The frontal look that shares the centre cell rather than claiming one of its own. Today that is
    /// `smile` (the nine angular cells fill the 3x3; the smile is the tenth, frontal, look). Named once
    /// here so both the cell-iteration and the centre-companion lookup stay in lockstep.
    static let centreCompanionPose: EnrolmentPose = .smile

    /// The look co-resident in `slot`, or nil when that slot has none. Only the centre carries a companion
    /// (the frontal `smile` riding with `straight`); every other slot returns nil. A surface reads this to
    /// render the frontal pair in the centre cell the same way a contested cell renders its two seats.
    static func companion(in slot: Slot) -> EnrolmentPose? {
        slot == centre ? centreCompanionPose : nil
    }
}
