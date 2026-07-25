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
        // X57 — the "Taken by <account email>" accountability headline first (when resolved), matching the
        // Stream 1-up pill's headline-first order. Absent when the summary carries no email (signed-out /
        // offline), and always absent on the stamp-based Stream summary, which renders its own headline.
        if let takenBy = summary.takenBy { built.append(takenBy) }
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
/// THE BUG THIS PINS (build 1602 still Fail). Two stacked coordinate lies on device:
/// 1. **Phantom width** — the LT body GeometryReader inflates (~583pt vs real ~402pt). A topLeading pill at
///    x=12 sits in the left overhang and clips ("akak…" cut off).
/// 2. **Island Y** — the surface top aligns with the glass top on device (see `beamYLocal` / host
///    `.ignoresSafeArea()`), while `geo.size.height` can still read shorter than `deviceScreenSize`. The 1602
///    "layout already below Island → topGap only" shortcut trusted that height gap and skipped `safeTop`,
///    parking the pill under the Dynamic Island / Live Activity (Carl screenshot: black strip through Island).
///    An earlier "true-glass centre" path also failed by centering a full-tall frame → negative Y.
///
/// Fix: pin topLeading inside the host layout (same discipline as the floating tool pill overlay) — shift X by
/// the phantom overhang so the pill rides the true-glass leading edge, never center a taller-than-parent frame
/// on Y, and **always** clear the Island with threaded `safeTop` (same chrome discipline as loupe exit/chip),
/// floored at 5.5% of glass like the laser beam so a zero/under-reported inset still clears.
enum ProvenanceLoupeChrome {
    static let topGap: CGFloat = 10
    static let leadingInset: CGFloat = 12
    static let trailingInset: CGFloat = 12
    /// Same floor as `LightTableView.beamYLocal` — clears Island when safeTop under-reports.
    static let islandHeightFloorFraction: CGFloat = 0.055

    struct Layout: Equatable {
        /// Pill content top-leading in HOST LAYOUT coordinates (not nested loupe / phantom-only space).
        let origin: CGPoint
        let maxWidth: CGFloat
        /// Convenience — same as `origin.y` / `origin.x` for call sites that pad instead of offset.
        var topInset: CGFloat { origin.y }
        var leadingInset: CGFloat { origin.x }
    }

    /// Horizontal overhang of phantom layout past true glass (0 when they agree or layout is narrower).
    static func glassMinX(screenWidth: CGFloat, layoutWidth: CGFloat) -> CGFloat {
        max(0, (layoutWidth - screenWidth) / 2)
    }

    /// Island clearance from glass top — always applied; never skipped because layout height is shorter.
    static func islandClearance(safeTop: CGFloat, screenHeight: CGFloat) -> CGFloat {
        max(safeTop, screenHeight * islandHeightFloorFraction)
    }

    /// Prior wrong heuristic (build 1602): treated shorter-than-screen layout as already below the Island.
    /// Kept so tests can prove we no longer trust it for Y.
    static func layoutAlreadyBelowIsland(screenHeight: CGFloat, layoutHeight: CGFloat) -> Bool {
        layoutHeight + 1 < screenHeight
    }

    /// Prior buggy Y from centering a full-screen-tall frame in a shorter layout — negative on device.
    static func buggyCenteredFrameMinY(screenHeight: CGFloat, layoutHeight: CGFloat) -> CGFloat {
        (layoutHeight - screenHeight) / 2
    }

    static func layout(screen: CGSize, layout layoutSize: CGSize,
                       safeTop: CGFloat,
                       safeLeading: CGFloat = 0,
                       safeTrailing: CGFloat = 0) -> Layout {
        let glassX = glassMinX(screenWidth: screen.width, layoutWidth: layoutSize.width)
        // Visible glass trailing edge in layout coords (clamped when layout is narrower than screen).
        let glassWidth = min(screen.width, layoutSize.width)
        let glassTrailing = glassX + glassWidth

        let x = glassX + safeLeading + leadingInset
        // ALWAYS clear Island with safeTop (floored). Do NOT skip when layout height < screen height —
        // on device the surface top is still glass-top while geo height can read short (build 1602 Fail).
        let y = islandClearance(safeTop: safeTop, screenHeight: screen.height) + topGap

        let trailingLimit = glassTrailing - safeTrailing - trailingInset
        let maxW = max(0, trailingLimit - x)
        return Layout(origin: CGPoint(x: x, y: y), maxWidth: maxW)
    }

    /// True when the pill's leading edge and max-width band sit inside the host layout (no left/top clip).
    static func isFullyVisible(_ layout: Layout, in layoutSize: CGSize) -> Bool {
        layout.origin.x >= 0
            && layout.origin.y >= 0
            && layout.origin.x + layout.maxWidth <= layoutSize.width + 0.5
            && layout.maxWidth > 0
    }

    // MARK: - Legacy helpers (kept for call-site / test migration; prefer `layout(screen:layout:)`)

    /// Top-leading of a device-true frame inside a (possibly phantom) layout — X only is load-bearing.
    /// Y is clamped to ≥ 0 so a taller screen never shifts chrome under the Island.
    static func trueGlassOrigin(screen: CGSize, layout: CGSize) -> CGPoint {
        CGPoint(x: glassMinX(screenWidth: screen.width, layoutWidth: layout.width),
                y: max(0, (layout.height - screen.height) / 2))
    }

    static func pillContentOrigin(screen: CGSize, layout: CGSize,
                                  safeTop: CGFloat,
                                  safeLeading: CGFloat = 0,
                                  safeTrailing: CGFloat = 0) -> CGPoint {
        Self.layout(screen: screen, layout: layout, safeTop: safeTop,
                    safeLeading: safeLeading, safeTrailing: safeTrailing).origin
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
