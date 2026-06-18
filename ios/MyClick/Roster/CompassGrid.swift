import Foundation
import RecognitionKit

/// The ONE shared compass-ordering law for the enrolment pose grid — a fixed 3x3 lattice with Front dead
/// centre and every other look in the geometric cell it represents (up-left top-left, down-right
/// bottom-right, and so on), PLUS a dedicated fourth-row-centre tile for the frontal `smile`. Three
/// surfaces consume it: the person card's pose-grid (`PersonDetailView`), the in-session post-recapture
/// review grid (`EnrolmentView.reviewPanel`), and — now — the LIVE capture overlay
/// (`EnrolmentView.captureGrid`). Extracted as pure math so the slot map can never drift between them —
/// the same reason the Light Table's geometry lives in `LightTableLayout`'s namespaces.
///
/// WHY A FIXED 3x3 (not the angular ring). The earlier ring placed each cell at its true `unitOffset`
/// angle and scaled the tiles small; Carl rejected the small geometrically-spaced icons. The compass
/// keeps the geometric MEANING (a left look sits left) but on a rigid 3x3 of well-sized cells that NEVER
/// re-flows: an uncaptured or irrelevant look renders greyed in its own slot, it does not collapse the
/// grid. So the slot of a look is a property of the look, never of which looks happen to be present.
///
/// THE SMILE — ITS OWN TILE, ROW 4 CENTRE. The sweep records ten looks: the nine angular cells (straight +
/// four cardinals + four diagonals) and a frontal `smile`. A 3x3 holds only the nine yaw/pitch angles, so
/// the smile — itself a frontal look, the same head angle as `straight` — cannot live inside the lattice.
/// It gets a DEDICATED tile in a FOURTH ROW, centre column, directly below the 3x3 (echoing where the old
/// constellation pinned it just below the straight look). Every grid surface draws this tenth tile so the
/// smile capture is never dropped. Because the smile tile is the centre column, it is FLIP-INVARIANT: the
/// L/R mirror the stored-crop grids apply (`mirroredSlot`, #287) never moves it (`2 - 1 == 1`), so the
/// nine-cell mirror behaviour is left exactly as it was and the smile tile sits centre on every surface.
///
/// Pure and view-free, so all surfaces' ordering is unit-testable without SwiftUI.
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

    /// The fixed centre slot of the 3x3 — where Front (`straight`) always sits.
    static let centre = Slot(row: 1, col: 1)

    /// The dedicated tile for the frontal `smile`: a FOURTH ROW, centre column, directly below the 3x3. The
    /// smile shares the SAME head angle as `straight`, so it cannot occupy a yaw/pitch cell; it gets its own
    /// tile here so the tenth look is always shown and never co-resident. Centre column (`col == 1`) makes it
    /// flip-invariant under the stored-crop L/R mirror (`mirroredSlot`).
    static let smileSlot = Slot(row: 3, col: 1)

    /// The frontal look that gets the dedicated fourth-row tile rather than a yaw/pitch cell. Today that is
    /// `smile` (the nine angular cells fill the 3x3; the smile is the tenth, frontal, look). Named once here
    /// so the cell-iteration filter and the smile-tile lookups stay in lockstep.
    static let smilePose: EnrolmentPose = .smile

    /// The compass slot for a pose. The eight angular looks land in their geometric `unitOffset` cells
    /// (`col = x + 1`, `row = y + 1`) and `straight` at the centre; the frontal `smile` is special-cased to
    /// its dedicated fourth-row tile (`smileSlot`) rather than rounding back onto the centre. So every one of
    /// the ten looks has a distinct slot — the nine of the 3x3 plus the smile's row-4-centre tile.
    static func slot(for pose: EnrolmentPose) -> Slot {
        if pose == smilePose { return smileSlot }
        let off = pose.unitOffset
        return Slot(row: Int(off.y.rounded()) + 1, col: Int(off.x.rounded()) + 1)
    }

    /// The nine looks that own a compass CELL of the 3x3, in row-major reading order: the eight angular looks
    /// plus `straight` at the centre. `smile` is deliberately ABSENT — it owns the dedicated fourth-row tile
    /// (`smilePose` / `smileSlot`), not a 3x3 cell. A surface iterates this to draw exactly nine tiles, each
    /// at its fixed slot, with no re-flow, then draws the smile tile beneath.
    static let orderedCellPoses: [EnrolmentPose] = EnrolmentPose.allCases
        .filter { $0 != smilePose }
        .sorted { slot(for: $0) < slot(for: $1) }

    // MARK: - True-orientation display flip (#287)

    /// The LEFT/RIGHT-mirrored slot for a pose, used ONLY by the grids that render STORED enrolment crops
    /// (the person card and the in-session review grid). WHY (#287): the stored crops are now persisted in
    /// TRUE (un-mirrored) orientation, but each capture's `pose` was classified from the MIRRORED front-camera
    /// preview, where the yaw sign is flipped. So the geometric `slot(for:)` — derived from that mirror-era
    /// pose label — places a crop in the column matching the MIRRORED gaze, putting an up-right crop top-right
    /// when its true gaze is up-left. Mirroring the column here (`col -> 2 - col`; rows/pitch untouched, a
    /// horizontal flip cannot move pitch) lands each true-orientation crop in the cell matching what the eye
    /// actually sees. The crop pixels, embeddings, and stored pose labels are all CORRECT and unchanged — this
    /// is pure on-screen placement. The LIVE capture overlay (`EnrolmentView.captureGrid`) must NOT use this:
    /// it lines up with the MIRRORED live preview, so it draws the un-flipped `orderedCellPoses` ordering.
    ///
    /// The smile tile is the centre column (`col == 1`), so `2 - col == 1`: the mirror is a no-op on it. The
    /// smile therefore sits row-4-centre on every surface, and the nine-cell L/R behaviour is untouched.
    static func mirroredSlot(for pose: EnrolmentPose) -> Slot {
        let s = slot(for: pose)
        return Slot(row: s.row, col: 2 - s.col)
    }

    /// The nine cell-owning looks in row-major reading order for the STORED-CROP grids — the same nine as
    /// `orderedCellPoses`, but sorted by `mirroredSlot` so a LazyVGrid of three columns paints each true-
    /// orientation crop in its L/R-flipped cell. Display ordering only (#287); identical contents to
    /// `orderedCellPoses` (the smile is excluded — it has its own row-4-centre tile), never used by the live
    /// capture overlay.
    static let orderedCellPosesMirrored: [EnrolmentPose] = EnrolmentPose.allCases
        .filter { $0 != smilePose }
        .sorted { mirroredSlot(for: $0) < mirroredSlot(for: $1) }
}
