import SwiftUI

/// A small monochrome exposure pill — the shared chip both exposure surfaces render (Clicks UX pass
/// items 4/5). On a person card it names a real Click the person is opted into; on a Click row it names
/// one of the caller's people opted into that Click. Either way the chip carries the same two signals,
/// and carries them WITHOUT colour (house rule — state via shape, weight, opacity, never hue):
///
///   * opt-in status — `.in` (approved; in the recognition roster) reads as a SOLID-stroke pill at full
///     opacity; `.pending` (waiting on an admin) reads as a DASHED-stroke pill at reduced opacity with a
///     "· pending" suffix. Shape + weight + opacity, so it survives a monochrome scheme and a rig.
///   * admin marker — when set, a small "admin" tag follows the label, telling the caller they govern
///     this Click. A text tag, not a colour.
///
/// Upright in both orientations (a horizontal capsule has no orientation cue to counter-rotate).
struct ExposurePill: View {
    enum Status { case `in`, pending }

    /// The pill's main text — a Click name (person card) or a person name (Click row).
    let label: String
    let status: Status
    /// Whether to append the "admin" marker (only meaningful on the person-card pills).
    var showsAdmin: Bool = false

    private var isPending: Bool { status == .pending }

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
            if isPending {
                Text("· pending")
                    .font(.caption2)
            }
            if showsAdmin {
                Text("admin")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 4)
                    .overlay(Capsule().stroke(.secondary, lineWidth: 0.75))
            }
        }
        .foregroundStyle(isPending ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .overlay(
            Capsule()
                .stroke(style: StrokeStyle(lineWidth: 1, dash: isPending ? [3, 2] : []))
                .foregroundStyle(.secondary)
        )
        // The whole pill is one accessibility element with a spoken status (the dash/opacity is visual only).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showsAdmin
            ? "\(label), \(isPending ? "pending" : "in"), you're an admin"
            : "\(label), \(isPending ? "pending" : "in")")
    }
}

/// A calm, pill-shaped "nothing shared" state — the monochrome counterpart shown when a person is in no
/// real Click ("Only in My Family") or a Click holds none of the caller's people ("No one of yours here
/// yet"). Plain secondary text, no stroke, so it reads as an absence rather than a chip to tap.
struct ExposureEmptyNote: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}
