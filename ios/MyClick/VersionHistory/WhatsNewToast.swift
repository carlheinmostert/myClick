// MyClick/VersionHistory/WhatsNewToast.swift
import SwiftUI

/// The minor-release toast — a tappable banner that drops from the top on the first launch after a minor
/// update, auto-dismisses after ~4s, and deep-links into the timeline when tapped. Blue only on the "See
/// what's new" affordance (this whole banner is a single action). Tapping or auto-dismiss both acknowledge.
struct WhatsNewToast: View {
    let entry: ReleaseEntry
    let onTap: () -> Void
    let onDismiss: () -> Void

    /// Auto-dismiss window (seconds), matching the mockup's ~4.2s.
    private let dwell: Duration = .seconds(4)

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Text("m")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(
                        LinearGradient(colors: [Color(white: 0.22), Color(white: 0.05)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text("myClick \(entry.version) is here")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("See what's new")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.22), radius: 14, y: 8)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .task {
            // Auto-dismiss after the dwell window unless the user already acted (the task is cancelled when
            // the toast leaves the tree). A cancelled sleep throws, so a tap that removes the toast simply
            // skips the dismiss.
            try? await Task.sleep(for: dwell)
            if !Task.isCancelled { onDismiss() }
        }
    }
}
