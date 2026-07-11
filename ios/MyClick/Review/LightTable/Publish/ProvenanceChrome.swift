import SwiftUI

// MARK: - ProvenanceChrome — As Taken–style popup pill for Light Table provenance (X2 redesign)
//
// Mirrors `LensCornerLabelView` chrome (white text on a subtle scrim, continuous rounded rect + hairline
// stroke). The floating-toolbar Provenance toggle show/hides this pill; it is presentation-only chrome
// over the current photo (strip centre + loupe), never baked into develop / Photos.

/// Pure presentation of the provenance pill's lines — testable without standing up SwiftUI.
struct ProvenancePillContent: Equatable {
    let lines: [String]

    static let accessibilityPrefix = "Photo provenance"

    init(summary: ProvenanceOverlaySummary) {
        var built: [String] = []
        let primary = [summary.mode, summary.style].compactMap { $0 }.joined(separator: " · ")
        if !primary.isEmpty { built.append(primary) }
        built.append("Kept \(summary.kept)  Obscured \(summary.obscured)  Removed \(summary.removed)")
        if !summary.clickNames.isEmpty {
            built.append(summary.clickNames.joined(separator: " · "))
        }
        built.append(summary.timestamp.formatted(date: .abbreviated, time: .shortened))
        lines = built
    }

    var accessibilityLabel: String {
        "\(Self.accessibilityPrefix): \(lines.joined(separator: ", "))"
    }
}

/// Pure gate for centre-plate provenance mounting — keeps strip brush vs browse paths testable (X2 build 1594).
enum StripCentrePlateProvenance {
    /// Provenance chrome wraps the centre plate whenever the toolbar toggle produced a summary for this frame.
    /// Independent of edit-tool state: browse, DoF brush, and removal brush all use the same `pictured` path.
    static func mountsOverlay(isCentre: Bool, hasSummary: Bool) -> Bool {
        isCentre && hasSummary
    }
}

/// Compact popup pill — same visual language as `LensCornerLabelView` (As Taken).
struct ProvenancePillView: View {
    let summary: ProvenanceOverlaySummary

    private var content: ProvenancePillContent { ProvenancePillContent(summary: summary) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(content.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Color.black.opacity(0.55),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.accessibilityLabel)
        .accessibilityIdentifier("lighttable.provenance.pill")
    }
}
