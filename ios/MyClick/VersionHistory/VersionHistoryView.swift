// MyClick/VersionHistory/VersionHistoryView.swift
import SwiftUI

/// Drives the timeline: which version cards are expanded, and whether there is anything to show at all.
/// View-model level (unit-tested); the SwiftUI body is eyeballed on the sim against the approved mockup.
final class VersionHistoryViewModel: ObservableObject {
    let entries: [ReleaseEntry]
    /// The dev-only "Coming next" section — already gated by the service (nil on a public build).
    let pending: PendingSection?

    /// The id used for the pending card's expand state (it has no version of its own).
    static let pendingID = "__pending__"

    @Published private(set) var expandedIDs: Set<String>

    init(history: VersionHistory) {
        self.entries = history.entries
        self.pending = history.pending
        // Open the pending card and the latest shipped release by default; older ones collapse.
        var initial = Set<String>()
        if history.pending != nil { initial.insert(Self.pendingID) }
        if let latest = history.entries.first { initial.insert(latest.id) }
        self.expandedIDs = initial
    }

    /// The graceful empty state: nothing shipped and nothing pending to show.
    var isEmpty: Bool { entries.isEmpty && pending == nil }

    func isExpanded(_ id: String) -> Bool { expandedIDs.contains(id) }

    func toggle(_ id: String) {
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }
}

/// The in-app "What's New" screen — a newest-first timeline of shipped releases, each a collapsible card
/// grouped into New / Fixed, with a dev-only "Coming in the next version" card pinned on top. Monochrome;
/// the only accent is the system nav tint. Matches docs/mockups/version-history-mockup.html.
struct VersionHistoryView: View {
    @StateObject private var model: VersionHistoryViewModel

    init(history: VersionHistory) {
        _model = StateObject(wrappedValue: VersionHistoryViewModel(history: history))
    }

    /// Convenience for the app: builds the service from the bundle.
    init() {
        self.init(history: VersionHistory())
    }

    var body: some View {
        Group {
            if model.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let pending = model.pending {
                            PendingTimelineRow(pending: pending,
                                               isExpanded: model.isExpanded(VersionHistoryViewModel.pendingID),
                                               isFirst: true,
                                               isLast: model.entries.isEmpty) {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    model.toggle(VersionHistoryViewModel.pendingID)
                                }
                            }
                        }
                        ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                            ReleaseTimelineRow(entry: entry,
                                               isExpanded: model.isExpanded(entry.id),
                                               isFirst: index == 0 && model.pending == nil,
                                               isLast: index == model.entries.count - 1) {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    model.toggle(entry.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                }
            }
        }
        .navigationTitle("What's New")
        .navigationBarTitleDisplayMode(.large)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text("No release notes yet")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("Once myClick ships an update, what's new will show up here.")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

// MARK: - Timeline node + spine

/// The left-edge spine column: a continuous vertical hairline with a node dot for this row. Per-row segments
/// join into one spine. `filled` draws a solid shipped node; otherwise a hollow (pending) node.
private struct TimelineNode: View {
    let filled: Bool
    let dashed: Bool
    let isFirst: Bool
    let isLast: Bool

    private let columnWidth: CGFloat = 34
    private let nodeSize: CGFloat = 13
    private let nodeTopInset: CGFloat = 16

    var body: some View {
        ZStack(alignment: .top) {
            // The spine line: from top (unless first) to bottom (unless last).
            GeometryReader { geo in
                Rectangle()
                    .fill(Color(.separator))
                    .frame(width: 1.5)
                    .frame(height: spineHeight(total: geo.size.height))
                    .offset(x: (columnWidth - 1.5) / 2, y: isFirst ? nodeTopInset : 0)
            }
            Circle()
                .strokeBorder(style: StrokeStyle(lineWidth: 2.5, dash: dashed ? [3, 2.5] : []))
                .foregroundStyle(Color(.tertiaryLabel))
                .background(Circle().fill(filled ? Color(.tertiaryLabel) : Color(.systemGroupedBackground)))
                .frame(width: nodeSize, height: nodeSize)
                .offset(x: (columnWidth - nodeSize) / 2, y: nodeTopInset)
        }
        .frame(width: columnWidth)
    }

    private func spineHeight(total: CGFloat) -> CGFloat {
        var h = total
        if isFirst { h -= nodeTopInset }
        if isLast { h = nodeTopInset + nodeSize }
        return max(0, h)
    }
}

// MARK: - Shipped release row

private struct ReleaseTimelineRow: View {
    let entry: ReleaseEntry
    let isExpanded: Bool
    let isFirst: Bool
    let isLast: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            TimelineNode(filled: true, dashed: false, isFirst: isFirst, isLast: isLast)
            card
                .padding(.bottom, 14)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(alignment: .center, spacing: 10) {
                    Text(entry.version)
                        .font(.system(size: 26, weight: .bold, design: .default))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.channel.label)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(subtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    if !entry.new.isEmpty {
                        NoteGroup(label: "New", notes: entry.new)
                    }
                    if !entry.fixed.isEmpty {
                        NoteGroup(label: "Fixed", notes: entry.fixed)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .padding(.top, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.6), lineWidth: 0.5)
        )
    }

    private var subtitle: String {
        "Build \(entry.build) · \(VersionHistoryDate.display(entry.date))"
    }
}

// MARK: - Pending (dev-only) row

private struct PendingTimelineRow: View {
    let pending: PendingSection
    let isExpanded: Bool
    let isFirst: Bool
    let isLast: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            TimelineNode(filled: false, dashed: true, isFirst: isFirst, isLast: isLast)
            card
                .padding(.bottom, 14)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Coming in the next version")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                        HStack(spacing: 5) {
                            Circle().fill(Color(.tertiaryLabel)).frame(width: 5, height: 5)
                            Text("PENDING · NOT YET RELEASED")
                                .font(.system(size: 10.5, weight: .bold))
                                .kerning(0.6)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .overlay(Capsule().strokeBorder(Color(.separator), lineWidth: 1))
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Summarised from unreleased changes on this build. Internal preview — plain wording, not yet reviewed or sent to the App Store.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    if !pending.new.isEmpty { NoteGroup(label: "New", notes: pending.new) }
                    if !pending.fixed.isEmpty { NoteGroup(label: "Fixed", notes: pending.fixed) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .padding(.top, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(Color(.separator))
        )
    }
}

// MARK: - New / Fixed group

private struct NoteGroup: View {
    let label: String
    let notes: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label.uppercased())
                .font(.system(size: 11, weight: .bold))
                .kerning(0.6)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                    HStack(alignment: .top, spacing: 9) {
                        Circle()
                            .fill(Color(.tertiaryLabel))
                            .frame(width: 5, height: 5)
                            .padding(.top, 7)
                        Text(note)
                            .font(.system(size: 15))
                            .foregroundStyle(.primary.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

// MARK: - Date display

/// Formats the ledger's `yyyy-MM-dd` string as "d MMM yyyy". Fail-soft: an unparseable string is shown as-is.
enum VersionHistoryDate {
    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "d MMM yyyy"
        return f
    }()

    static func display(_ isoDate: String) -> String {
        guard let date = parser.date(from: isoDate) else { return isoDate }
        return displayFormatter.string(from: date)
    }
}
