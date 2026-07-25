import SwiftUI

// MARK: - Provenance info pill — the collapsed "ⓘ" affordance on the 1-up / focus media viewer
//
// A small info chip mounted as CHROME over the full-screen single-photo/video viewer (never baked into the
// image). Collapsed it is just the "ⓘ" glyph; tapping it expands in place to the full provenance, read off
// the media's OWN in-file stamp (`ProvenanceReader`) and resolved locally. Especially meaningful for RECEIVED
// media — a parent watching a video of their child can see who took it (the accountable-photographer line).
//
// REUSE: the detail lines are built by the SAME `ProvenanceOverlaySummary` -> `ProvenancePillContent`
// line-builder the Light Table control band's Provenance popup uses, so the two surfaces can never drift.
// Only the "Taken by" headline (the stamp's photographer account email, ADR-0040) and the app-version caption
// are added here — both straight off the stamp — plus the collapsed/expanded affordance itself.

extension ProvenanceOverlaySummary {
    /// Bridge an in-file provenance stamp (as read back by `ProvenanceReader`) into the SAME overlay-summary
    /// shape the Light Table builds from a live `LightTableFrame`, so `ProvenancePillContent` renders
    /// byte-identical detail lines for the 1-up info pill and the band popup. Counts come straight off the
    /// stamp (already recomputed at develop); Click ids resolve to names LOCALLY via `clickName` (dedup,
    /// order-preserving) so the file stamp itself stays name-free. Identity-free — no subject name, no
    /// biometric; the stamp carries none to leak.
    init(stamp: ProvenanceStamp, clickName: (UUID) -> String?) {
        switch stamp.mode {
        case .capture: mode = "Capture"
        case .import: mode = "Import"
        }
        style = ObscureStyle.displayName(forToken: stamp.style)
        kept = stamp.kept
        obscured = stamp.obscured
        removed = stamp.removed
        var seen = Set<UUID>()
        clickNames = stamp.clickIDs.compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            return clickName(id)
        }
        timestamp = stamp.timestamp
        // X57 — the stamp-based summary (Stream 1-up pill) carries NO "Taken by" line here: `ProvenanceInfoContent`
        // renders its own verbatim-email headline off `stamp.photographerEmail`, so folding it in via
        // `ProvenancePillContent` too would double it. The LIVE Light Table summary sets this instead.
        takenBy = nil
    }
}

/// Pure, testable content for the 1-up provenance info affordance — the exact strings the pill renders, with
/// no SwiftUI dependency. Built from the media's own stamp; the detail lines are the reused
/// `ProvenancePillContent` verbatim.
struct ProvenanceInfoContent: Equatable {
    /// The accountability HEADLINE — "Taken by <account email>" — or nil when the stamp carries no
    /// photographer (a signed-out / offline develop, or a pre-email stamp). This is the stamp's ONE
    /// deliberately-identifying field (ADR-0040): it names WHO is answerable for the developed copy, never a
    /// subject in the frame. `nil` is honest absence, never a placeholder name.
    let takenBy: String?

    /// The reused identity-free detail lines (mode · style; kept / obscured / removed; contributing Click
    /// names; develop time) — from `ProvenancePillContent`, so the band popup and this pill never diverge.
    let detailLines: [String]

    /// The build + environment that developed this copy (e.g. "myClick 734 · staging") — the fuller readout
    /// the dev provenance report also surfaces. Always present on a real stamp.
    let appVersionLine: String

    /// The visible prefix of the headline (kept as a constant so tests + accessibility read the same token).
    static let takenByPrefix = "Taken by"
    static let accessibilityPrefix = "Photo provenance"

    /// - Parameters:
    ///   - stamp: the media's own provenance stamp, as read back from its bytes by `ProvenanceReader`.
    ///   - clickName: opaque Click id -> local display name (a missing id falls back to its short uuid upstream).
    ///   - photographerName: account email -> a display name when the caller can resolve one; the default
    ///     shows the email verbatim (the honest accountability identifier — there is no name map for an
    ///     arbitrary sender, so we surface the email rather than invent a name).
    init(stamp: ProvenanceStamp,
         clickName: (UUID) -> String?,
         photographerName: (String) -> String = { $0 }) {
        if let email = stamp.photographerEmail {
            takenBy = "\(Self.takenByPrefix) \(photographerName(email))"
        } else {
            takenBy = nil
        }
        let summary = ProvenanceOverlaySummary(stamp: stamp, clickName: clickName)
        detailLines = ProvenancePillContent(summary: summary).lines
        appVersionLine = "myClick \(stamp.appVersion)"
    }

    /// The full ordered line set for the EXPANDED card: headline first (when present), then the reused detail
    /// lines, then the app-version caption.
    var allLines: [String] {
        ([takenBy].compactMap { $0 }) + detailLines + [appVersionLine]
    }

    /// What the pill shows in each state — collapsed shows NOTHING but the glyph; expanded shows every line.
    /// The view renders exactly this, so the collapsed/expanded behaviour is unit-testable without SwiftUI.
    func visibleLines(expanded: Bool) -> [String] {
        expanded ? allLines : []
    }

    var accessibilityLabel: String {
        "\(Self.accessibilityPrefix): \(allLines.joined(separator: ", "))"
    }
}

/// The 1-up provenance affordance: a collapsed "ⓘ" chip that expands IN PLACE to the full provenance card,
/// mounted as chrome over the focus / 1-up media viewer. Reuses the As-Taken pill visual language (white ink
/// on a subtle scrim, continuous rounded rect + hairline). Collapsed / expanded is local presentation state —
/// no model mutation, no server flow, nothing baked into the image.
struct ProvenanceInfoPill: View {
    let content: ProvenanceInfoContent
    /// When set (Island-cleared 1-up chrome), long Click-name / email lines wrap or truncate inside this band
    /// rather than overflowing the safe area.
    var maxWidth: CGFloat? = nil

    @State private var expanded = false

    var body: some View {
        Group {
            if expanded {
                expandedCard
            } else {
                collapsedChip
            }
        }
        .animation(.easeInOut(duration: 0.18), value: expanded)
    }

    /// The resting state — just the "ⓘ". Tapping opens the full card.
    private var collapsedChip: some View {
        Button {
            expanded = true
        } label: {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color.black.opacity(0.55), in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("provenance.info.pill.collapsed")
        .accessibilityLabel("Photo provenance — who took this")
        .accessibilityHint("Shows who took this photo and how it was developed")
    }

    /// The opened card — the headline first (heavier weight when a photographer resolved), then the reused
    /// identity-free lines. Tapping anywhere on the card closes it back to the chip.
    private var expandedCard: some View {
        let lines = content.visibleLines(expanded: true)
        return Button {
            expanded = false
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    Text(line)
                        .font(.system(size: isHeadline(index) ? 12.5 : 11.5,
                                      weight: isHeadline(index) ? .semibold : .medium))
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                }
            }
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                Color.black.opacity(0.55),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
            .frame(maxWidth: maxWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("provenance.info.pill.expanded")
        .accessibilityLabel(content.accessibilityLabel)
    }

    /// The first line is the headline only when it is the "Taken by" line (present); otherwise every line is a
    /// plain detail line at the same weight.
    private func isHeadline(_ index: Int) -> Bool {
        index == 0 && content.takenBy != nil
    }
}
