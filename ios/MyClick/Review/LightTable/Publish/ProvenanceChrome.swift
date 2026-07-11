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

/// Loupe provenance chrome layout — device-true safe-area clamping (X30).
///
/// THE BUG THIS PINS. The loupe provenance pill was mounted as a `topLeading` sibling inside
/// `inspectOverlay`'s ZStack, which inherits the nested GeometryReader's phantom-inflated width on device
/// (~583pt vs real ~402pt — the same lie the floating tool pill and loupe chrome already correct via
/// `pillLayoutSize` / `LoupeFrame.loupeScreenSize`). Top-leading at x=12 in phantom space lands ~90pt left of
/// the real glass edge, clipping the pill when zoomed. This pure helper sizes the pill against the HOST's
/// true screen width + threaded safe insets, then centres that true-glass frame inside the phantom layout
/// (same `.position` discipline as loupe `trueGlass` / video overlay) so it stays fully readable at every
/// loupe zoom level.
enum ProvenanceLoupeChrome {
    static let topGap: CGFloat = 10
    static let leadingInset: CGFloat = 12
    static let trailingInset: CGFloat = 12

    struct Layout: Equatable {
        let topInset: CGFloat
        let leadingInset: CGFloat
        let maxWidth: CGFloat
    }

    static func layout(screenWidth: CGFloat, safeTop: CGFloat,
                       safeLeading: CGFloat = 0, safeTrailing: CGFloat = 0) -> Layout {
        let top = safeTop + topGap
        let leading = safeLeading + leadingInset
        let maxW = max(0, screenWidth - leading - safeTrailing - trailingInset)
        return Layout(topInset: top, leadingInset: leading, maxWidth: maxW)
    }

    /// Top-leading of the device-true chrome frame inside a (possibly phantom-inflated) layout size.
    /// Centres true glass in phantom geo — mirrors loupe `trueGlass` / EmbeddedVideo overlay.
    static func trueGlassOrigin(screen: CGSize, layout: CGSize) -> CGPoint {
        CGPoint(x: (layout.width - screen.width) / 2,
                y: (layout.height - screen.height) / 2)
    }

    /// Pill content top-leading in layout coordinates after true-glass centring + safe-area insets.
    static func pillContentOrigin(screen: CGSize, layout: CGSize,
                                  safeTop: CGFloat,
                                  safeLeading: CGFloat = 0,
                                  safeTrailing: CGFloat = 0) -> CGPoint {
        let origin = trueGlassOrigin(screen: screen, layout: layout)
        let chrome = Self.layout(screenWidth: screen.width, safeTop: safeTop,
                                 safeLeading: safeLeading, safeTrailing: safeTrailing)
        return CGPoint(x: origin.x + chrome.leadingInset,
                       y: origin.y + chrome.topInset)
    }
}

/// Compact popup pill — same visual language as `LensCornerLabelView` (As Taken).
struct ProvenancePillView: View {
    let summary: ProvenanceOverlaySummary
    /// When set (loupe chrome), long Click-name lines wrap/truncate inside the safe band instead of overflowing.
    var maxWidth: CGFloat? = nil

    private var content: ProvenancePillContent { ProvenancePillContent(summary: summary) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(content.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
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
        .frame(maxWidth: maxWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.accessibilityLabel)
        .accessibilityIdentifier("lighttable.provenance.pill")
    }
}
