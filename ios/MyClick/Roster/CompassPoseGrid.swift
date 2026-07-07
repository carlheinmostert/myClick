import SwiftUI
import RecognitionKit

/// The fixed 3x3 compass pose-grid for the SELECTED set (Carl item 53; the `CompassGrid` law shared with
/// the in-session review grid): Front dead-centre, every other look in its geometric cell, well-sized
/// crops, NEVER re-flowing. An uncaptured or irrelevant look renders greyed in its own slot. Laid out
/// row-major over a three-column grid so the slots land exactly where the law places them. Below the 3x3
/// sits the frontal smile's dedicated row-4-centre tile (`CompassGrid.smilePose`).
///
/// Extracted from `PersonDetailView` (issue #344, phase 2) as a pure structural lift — the rendering and
/// tap routing are byte-identical to the inline `compassGrid` / `compassCell` / `seat` / `seatCard` it
/// replaces. State carried by shape/fill alone, never colour (house rule).
///
/// The grid REQUESTS actions through callbacks rather than mutating parent state directly:
///   - `onExpand(ExpandedCell)` — a tap on a CONTESTED cell (both §4.7 seats held); the parent stores it in
///     `expandedCell`, which drives the `ExpandedLookSheets` two-up.
///   - `onRecaptureTile(EnrolmentPose)` — a tap on a captured or greyed cell (per-tile recapture, item 53);
///     the parent pre-targets the pose and pushes the scoped recapture.
///
/// Decrypt-use note: the grid renders already-decrypted `SidecarImage`s from the `crops` the parent owns
/// (decrypted in `PersonDetailView.reloadCrops`, decrypt-use (a) of PROTOCOL §4.8) — nothing here reads,
/// decrypts, or persists anything.
struct CompassPoseGrid: View {
    /// The person's stored captures — read to seat each cell (the sweep + taught seat for its pose/variant).
    let captures: [QualityCapture]
    /// The decrypted sidecars by capture id, owned and lifecycle-managed by the parent (loaded on appear,
    /// released on disappear); read here only to render the cells.
    let crops: [UUID: SidecarImage]
    /// The set the constellation is showing — the chip-selected one, resolved by the parent.
    let selectedSet: EnrolledPerson.CaptureSet
    /// A tap on a CONTESTED cell: the parent stores the built `ExpandedCell` in `expandedCell`.
    let onExpand: (ExpandedCell) -> Void
    /// A tap on a captured / greyed cell (per-tile recapture, item 53): the parent pre-targets the pose and
    /// pushes the scoped recapture.
    let onRecaptureTile: (EnrolmentPose) -> Void

    var body: some View {
        // STORED-CROP placement (#287): iterate the L/R-mirrored ordering so each true-orientation crop lands
        // in the cell matching its real gaze (an up-right look sits top-LEFT). The crop, its embedding, and its
        // stored pose label are unchanged — only the on-screen cell position is flipped, and only here on the
        // stored-crop surfaces. Each cell still binds to the SAME pose whose crop it shows, so a tap to re-take
        // targets exactly the look displayed (the flip moves the crop and its retake-target together).
        VStack(spacing: Self.compassSpacing) {
            LazyVGrid(columns: Self.compassColumns, spacing: Self.compassSpacing) {
                ForEach(CompassGrid.orderedCellPosesMirrored) { pose in
                    compassCell(pose: pose, set: selectedSet)
                }
            }
            // The frontal smile's DEDICATED tile, row 4 centre — directly below the 3x3 (its own tile per
            // CompassGrid, never co-resident with the centre). Centre-column, so the #287 L/R mirror is a no-op
            // on it; it sits centre here exactly as it does on the live + review grids. Same per-tile recapture
            // tap as every other cell.
            HStack {
                Spacer()
                compassCell(pose: CompassGrid.smilePose, set: selectedSet)
                    .frame(width: Self.compassCellSide)
                Spacer()
            }
        }
    }

    /// One compass cell, well-sized, state carried by shape/fill alone — no colour (house rule):
    ///   - CONTESTED (both §4.7 seats held): the enrolled sweep crop in front, the taught crop peeking
    ///     behind it (the #219 stacked peek, kept INSIDE the grid). Tap -> the two-up.
    ///   - CAPTURED (one seat): the stored crop. The frontal `smile` is no longer peeked behind the centre —
    ///     it owns its own dedicated row-4-centre tile (`CompassGrid.smilePose`), drawn beneath the 3x3. Tap
    ///     -> per-tile recapture.
    ///   - GREYED (uncaptured / irrelevant): a dimmed dashed placeholder in its correct slot, so the grid
    ///     never re-flows. A tap re-records the set so the look can be filled.
    @ViewBuilder
    private func compassCell(pose: EnrolmentPose, set: EnrolledPerson.CaptureSet) -> some View {
        let sweep = PersonCardModel.seatCapture(in: captures, pose: pose.name,
                                                variant: set.variant, isCorrection: false)
        let taught = PersonCardModel.seatCapture(in: captures, pose: pose.name,
                                                 variant: set.variant, isCorrection: true)
        Group {
            if let sweep, let taught {
                // CONTESTED CELL: the sweep is the face of the cell, the taught look's card edge behind it
                // is the depth cue (#219 stacked peek, inside the grid). Tap -> the two-up.
                Button {
                    onExpand(ExpandedCell(id: sweep.id,
                                          pose: pose,
                                          poseLabel: pose.label,
                                          setName: set.isBase ? "bare" : set.variant!,
                                          sweep: seat(for: sweep),
                                          taught: seat(for: taught)))
                } label: {
                    ZStack {
                        seatCard(for: taught, pose: pose, side: Self.compassCellSide).offset(x: 5, y: 5)
                        seatCard(for: sweep, pose: pose, side: Self.compassCellSide)
                    }
                    // The collapsed contested tile shows the SEATED (front) sweep capture, so its badge is the
                    // sweep's score (item 2); the two-up shows BOTH seats' scores. Sized to the front card.
                    .overlay(alignment: .bottomTrailing) {
                        SidecarCropViews.scoreBadge(sweep.score).frame(width: Self.compassCellSide, alignment: .bottomTrailing)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(pose.label): enrolled look with a taught look behind it. Tap to see both.")
            } else if let solo = sweep ?? taught, let sidecar = crops[solo.id] {
                // CAPTURED CELL: one tap re-takes just this look (per-tile recapture, item 53). The frontal
                // smile has its own row-4-centre tile now, so the centre no longer peeks it behind Front.
                Button {
                    recaptureTile(pose)
                } label: {
                    ZStack {
                        SidecarCropViews.cropCard(sidecar, side: Self.compassCellSide)
                    }
                    // This look's stored quality score (item 2), the SAME neutral badge the in-session review's
                    // ReviewThumb shows — small black capsule, white monospaced 0-100, no colour scale.
                    .overlay(alignment: .bottomTrailing) {
                        SidecarCropViews.scoreBadge(solo.score).frame(width: Self.compassCellSide, alignment: .bottomTrailing)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(pose.label) look. Tap to re-record this look's set.")
            } else {
                // GREYED CELL: the look isn't on file for this set. A dimmed dashed placeholder in its own
                // slot (no re-flow); a tap re-records the set so the look can be captured.
                Button {
                    recaptureTile(pose)
                } label: {
                    SidecarCropViews.dashedCell(pose: pose, side: Self.compassCellSide)
                        .opacity(Self.greyedCellOpacity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(pose.label): not captured yet. Tap to re-record this look's set.")
            }
        }
        .accessibilityIdentifier(Self.tileIdentifier(pose: pose))
    }

    /// Per-tile recapture (item 53, the data-loss fix): target the tapped look and ask the parent to push
    /// the recapture for the selected set. The non-nil target routes the destination's `EnrolmentView` into
    /// `seedSingleLookRecapture`, which seeds the set complete and re-records ONLY this look — every other
    /// look in the set and every other set survive untouched (no whole-set overwrite, no data loss). DISTINCT
    /// from the whole-set "Recapture <set> looks" row, which clears the target to nil to redo them all.
    private func recaptureTile(_ pose: EnrolmentPose) {
        Haptics.tap()
        onRecaptureTile(pose)
    }

    /// The stable accessibility identifier for a compass tile, naming its pose and the slot it is ACTUALLY
    /// drawn in so a rig can frame-grab the compass and real-tap a specific cell (e.g. "compass-tile-left-r1c2").
    /// Uses the L/R-mirrored slot (#287) because this stored-crop grid places each true-orientation crop in its
    /// mirrored cell — the identifier names where the tile really sits, not the un-flipped geometric slot.
    private static func tileIdentifier(pose: EnrolmentPose) -> String {
        let slot = CompassGrid.mirroredSlot(for: pose)
        return "compass-tile-\(pose.name)-r\(slot.row)c\(slot.col)"
    }

    /// The compass layout knobs (named constants, no magic numbers): three flexible columns, a well-sized
    /// cell (the rejected ring used 52pt icons; the compass cells are larger and square), and the dim a
    /// greyed (uncaptured) slot reads at so it stays visible in place without colour.
    private static let compassColumns = Array(repeating: GridItem(.flexible(), spacing: compassSpacing),
                                              count: 3)
    private static let compassSpacing: CGFloat = 12
    private static let compassCellSide: CGFloat = 92
    private static let greyedCellOpacity: Double = 0.4

    /// The capture holding one SEAT of the cell, as the expanded sheet carries it: its id, its decrypted
    /// sidecar when one is stored, and its capture date (nil = the honest "date not recorded" sentinel).
    private func seat(for capture: QualityCapture?) -> ExpandedCell.Seat? {
        guard let capture else { return nil }
        return ExpandedCell.Seat(captureID: capture.id,
                                 sidecar: crops[capture.id],
                                 capturedAt: capture.hasKnownCaptureDate ? capture.capturedAt : nil,
                                 score: capture.score)
    }

    /// One card of a stacked (contested) cell: the seat's stored crop, or — when no crop is stored — an
    /// OPAQUE dashed card (opaque so the front card still occludes the one peeking behind it).
    @ViewBuilder
    private func seatCard(for capture: QualityCapture, pose: EnrolmentPose, side: CGFloat) -> some View {
        if let sidecar = crops[capture.id] {
            SidecarCropViews.cropCard(sidecar, side: side)
        } else {
            SidecarCropViews.dashedCell(pose: pose, side: side)
                .background(Color(.systemBackground),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}
