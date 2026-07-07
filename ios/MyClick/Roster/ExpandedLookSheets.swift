import SwiftUI
import RecognitionKit

/// Everything the expanded-look sheet shows for one tapped constellation cell: the look's label, the
/// set it belongs to, and up to two SEATS (PROTOCOL §4.7) — the enrolled sweep capture and the taught
/// correction — each with its decrypted crop (nil when no sidecar is stored) and its capture date
/// (nil = the pre-feature "date not recorded" sentinel, told honestly).
///
/// Extracted from `PersonDetailView` (issue #344, phase 2) as a top-level value type: `CompassPoseGrid`
/// constructs it on a cell tap and hands it to the parent's `expandedCell` state, which drives the
/// sheet that `ExpandedLookSheets` renders. Both the grid and the sheet reference this shared shape, so
/// it lives here alongside the sheet rather than nested privately in the parent.
struct ExpandedCell: Identifiable {
    struct Seat {
        let captureID: UUID
        let sidecar: SidecarImage?
        let capturedAt: Date?
        /// The stored composite capture score (0...1; -1 = unknown), shown as the per-seat quality badge
        /// in the two-up so a contested cell surfaces BOTH scores (item 2).
        let score: Double
    }
    let id: UUID            // the front capture's id
    let pose: EnrolmentPose // the cell's look, so the two-up's "Re-take" can redo JUST this one (item 3)
    let poseLabel: String
    let setName: String
    let sweep: Seat?        // the enrolled sweep seat (nil for a taught-only cell)
    let taught: Seat?       // the taught correction seat (nil for a sweep-only cell)
}

/// The modal expanded-look UI for a tapped constellation cell: the two-up when the cell is contested
/// (both seats), the single large crop otherwise. Extracted from `PersonDetailView` (issue #344,
/// phase 2) as a pure structural lift — the rendering is byte-identical to the inline
/// `expandedCellSheet` / `soloLookSheet` / `contestedTwoUpSheet` / `seatColumn` it replaces.
///
/// The view REQUESTS actions through callbacks rather than mutating parent state directly: `onRetake`
/// (re-take just this cell's look), `onRemoveTaught` (crypto-shred a taught correction), and `onClose`.
/// The parent owns the recapture routing (`recaptureTargetPose` / `pendingRecapture` / `expandedCell`)
/// and the store calls behind those callbacks. A FAILED taught-look removal is surfaced through the
/// `removeFailure` binding the parent writes, so the loud, honest error copy is byte-identical to before.
///
/// Decrypt-use note: the seats carry already-decrypted `SidecarImage`s (decrypted in the parent's
/// `reloadCrops`, decrypt-use (a) of PROTOCOL §4.8) — nothing here reads, decrypts, or persists anything.
struct ExpandedLookSheets: View {
    let cell: ExpandedCell
    /// The person's display name, the only non-value input the inline sheet reached for (`person.name`),
    /// used in the honest stored-picture copy.
    let personName: String
    /// A FAILED taught-look removal, surfaced loudly (never silently). The parent writes this when its
    /// store call throws; the view reflects it in the loud alert. nil = no failure pending.
    @Binding var removeFailure: String?
    /// Re-take JUST this cell's look (item 3): the parent pre-targets the pose and defers the scoped
    /// recapture until the sheet dismisses (the `pendingRecapture` handoff).
    let onRetake: (EnrolmentPose) -> Void
    /// Remove a taught (correction) seat — the parent's store call crypto-shreds the crop with its capture.
    let onRemoveTaught: (ExpandedCell.Seat) -> Void
    /// Dismiss the sheet (the parent clears `expandedCell`).
    let onClose: () -> Void

    /// The remove-taught confirmation (destructive, honest wording) on the expanded two-up. Local to the
    /// sheet: it gates the `onRemoveTaught` callback, so it is pure presentation and never leaves the view.
    @State private var confirmRemoveTaught = false

    var body: some View {
        if let sweep = cell.sweep, let taught = cell.taught {
            contestedTwoUpSheet(cell, sweep: sweep, taught: taught)
        } else if let solo = cell.sweep ?? cell.taught {
            soloLookSheet(cell, seat: solo, isTaught: cell.sweep == nil)
        }
    }

    /// A date stated plainly in the established style ("11 June 2026"), or honestly absent.
    private static func plainDate(_ date: Date?) -> String? {
        date?.formatted(.dateTime.day().month(.wide).year())
    }

    /// The expanded SOLO look: the stored crop large, the look + set named, and the provenance stated
    /// plainly — "Captured 11 June 2026" for an enrolled sweep capture, "Taught from a photo · 11 June
    /// 2026" for a correction that filled an empty cell (its taught provenance shows here, on expand) —
    /// or honestly "date not recorded" for a pre-feature capture. The set's recapture affordance lives
    /// directly under the constellation on the list.
    private func soloLookSheet(_ cell: ExpandedCell, seat: ExpandedCell.Seat, isTaught: Bool) -> some View {
        VStack(spacing: 16) {
            Text("\(cell.setName.capitalized) — \(cell.poseLabel.lowercased())")
                .font(.headline)
                .padding(.top, 20)

            if let sidecar = seat.sidecar {
                SidecarCropViews.sidecarPicture(sidecar, maxSide: 280, cornerRadius: 16)
                    // The expanded look's stored quality score (item 2), same neutral badge as the tile.
                    .overlay(alignment: .bottomTrailing) { SidecarCropViews.scoreBadge(seat.score) }
            }

            Text(provenanceLine(isTaught: isTaught, capturedAt: seat.capturedAt))
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text(SidecarCropViews.storedPictureCopy(for: seat.sidecar, personName: personName))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button("Close") { onClose() }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .presentationDetents([.medium])
    }

    /// The solo look's provenance line: enrolled sweep captures keep the established "Captured ..." copy;
    /// a taught capture names its provenance ("Taught from a photo · ..."), the unknown date told honestly.
    private func provenanceLine(isTaught: Bool, capturedAt: Date?) -> String {
        if isTaught {
            return "Taught from a photo · \(Self.plainDate(capturedAt) ?? "date not recorded")"
        }
        return Self.plainDate(capturedAt).map { "Captured \($0)" } ?? "Capture date not recorded"
    }

    /// The expanded CONTESTED cell (item 8): both seats side by side — the enrolled sweep capture and the
    /// taught correction, each with its provenance and date — with per-picture actions: Re-take under the
    /// sweep (re-records that pose via the selected set's scoped recapture) and Remove under the taught
    /// picture (destructive, confirmed, crypto-shreds the crop with the capture). Honest copy throughout;
    /// a failed removal is surfaced loudly, never swallowed.
    private func contestedTwoUpSheet(_ cell: ExpandedCell,
                                     sweep: ExpandedCell.Seat,
                                     taught: ExpandedCell.Seat) -> some View {
        VStack(spacing: 16) {
            Text("\(cell.setName.capitalized) — \(cell.poseLabel.lowercased())")
                .font(.headline)
                .padding(.top, 20)

            Text("This look has two pictures on file: the one recorded at enrolment and the one you taught from a photo. Recognition uses both.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            HStack(alignment: .top, spacing: 20) {
                seatColumn(seat: sweep,
                           caption: "Enrolled · \(Self.plainDate(sweep.capturedAt) ?? "date not recorded")") {
                    // Re-take redoes JUST this one look (item 3): the parent pre-targets this cell's pose so
                    // the deferred recapture seeds the set complete and hunts only it — every other look and
                    // set survive.
                    Button {
                        onRetake(cell.pose)
                    } label: {
                        Label("Re-take", systemImage: "arrow.triangle.2.circlepath.camera")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }
                seatColumn(seat: taught,
                           caption: "Taught · \(Self.plainDate(taught.capturedAt) ?? "date not recorded")") {
                    Button(role: .destructive) {
                        confirmRemoveTaught = true
                    } label: {
                        Label("Remove", systemImage: "trash")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 24)

            Button("Close") { onClose() }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .presentationDetents([.medium])
        .confirmationDialog("Remove this taught look? Its picture is deleted.",
                            isPresented: $confirmRemoveTaught, titleVisibility: .visible) {
            Button("Remove taught look", role: .destructive) {
                onRemoveTaught(taught)
            }
            Button("Cancel", role: .cancel) {}
        }
        // A FAILED removal fails loud (no silent fallback): the look is still on file and we say so.
        .alert("Couldn't remove this look",
               isPresented: Binding(get: { removeFailure != nil },
                                    set: { if !$0 { removeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(removeFailure ?? "")
        }
    }

    /// One column of the two-up: the seat's picture (or an honest "no stored picture" placeholder), its
    /// provenance caption, and its per-picture action beneath.
    private func seatColumn(seat: ExpandedCell.Seat, caption: String,
                            @ViewBuilder action: () -> some View) -> some View {
        VStack(spacing: 8) {
            Group {
                if let sidecar = seat.sidecar {
                    SidecarCropViews.sidecarPicture(sidecar, maxSide: 130, cornerRadius: 12)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                        .frame(width: 130, height: 130)
                        .overlay(
                            Text("No stored picture")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        )
                }
            }
            // Both seats' scores show here (item 2): the contested two-up surfaces the sweep's AND the taught
            // capture's quality, each on the same neutral badge the collapsed tile and the review grid use.
            .overlay(alignment: .bottomTrailing) { SidecarCropViews.scoreBadge(seat.score) }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
            action()
        }
        .frame(maxWidth: .infinity)
    }
}
