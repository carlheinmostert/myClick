import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

/// Lock Screen + Dynamic Island UI for Stream live events (ADR-0029 Flavor C).
struct StreamLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StreamLiveActivityAttributes.self) { context in
            StreamLiveActivityLockScreenView(context: context)
                .activityBackgroundTint(Color.black.opacity(0.65))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(streamDeepLink(clickID: context.attributes.clickID))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StreamLiveActivityBrandIcon(size: 32, cornerRadius: 8)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName(context))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(newPhotosLabel(context.state.photoCount))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    StreamLiveActivityThumbStrip(blobIDs: visibleBlobIDs(context))
                }
            } compactLeading: {
                StreamLiveActivityBrandIcon(size: 18, cornerRadius: 4)
            } compactTrailing: {
                Text("\(context.state.photoCount)")
                    .font(.caption.weight(.semibold).monospacedDigit())
            } minimal: {
                StreamLiveActivityBrandIcon(size: 18, cornerRadius: 4)
            }
            .widgetURL(streamDeepLink(clickID: context.attributes.clickID))
        }
    }

    private func streamDeepLink(clickID: String) -> URL? {
        URL(string: "myclick://stream?click_id=\(clickID)")
    }

    private func displayName(_ context: ActivityViewContext<StreamLiveActivityAttributes>) -> String {
        let fromState = context.state.clickName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fromState.isEmpty { return fromState }
        if let clickID = UUID(uuidString: context.attributes.clickID),
           let resolved = StreamLiveActivityNameResolver.resolve(clickID: clickID) {
            return resolved
        }
        if let clickID = UUID(uuidString: context.attributes.clickID) {
            return StreamLiveActivityNameResolver.idStub(for: clickID)
        }
        return "Click"
    }

    private func newPhotosLabel(_ count: Int) -> String {
        count == 1 ? "1 new photo" : "\(count) new photos"
    }

    private func visibleBlobIDs(_ context: ActivityViewContext<StreamLiveActivityAttributes>) -> [String] {
        guard context.state.showThumbnail else { return [] }
        return Array(context.state.recentBlobIDs.prefix(StreamLiveActivityConstants.maxRecentThumbnails))
    }
}

// MARK: - Lock Screen

private struct StreamLiveActivityLockScreenView: View {
    let context: ActivityViewContext<StreamLiveActivityAttributes>

    var body: some View {
        Group {
            if context.state.showThumbnail, !context.state.recentBlobIDs.isEmpty {
                unlockedCollageLayout
            } else {
                lockedTextLayout
            }
        }
    }

    /// Panel 1 — device locked: Click name + count + bundled app icon only.
    private var lockedTextLayout: some View {
        HStack(spacing: 12) {
            StreamLiveActivityBrandIcon(size: 40, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(newPhotosLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    /// Panel 2 — device unlocked: 2×2 collage + name/count overlay.
    private var unlockedCollageLayout: some View {
        VStack(spacing: 0) {
            StreamLiveActivityCollageGrid(blobIDs: visibleBlobIDs)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(newPhotosLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text("Live")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(StreamLiveActivityStyle.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(StreamLiveActivityStyle.accentMuted)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var displayName: String {
        let fromState = context.state.clickName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fromState.isEmpty { return fromState }
        if let clickID = UUID(uuidString: context.attributes.clickID),
           let resolved = StreamLiveActivityNameResolver.resolve(clickID: clickID) {
            return resolved
        }
        if let clickID = UUID(uuidString: context.attributes.clickID) {
            return StreamLiveActivityNameResolver.idStub(for: clickID)
        }
        return "Click"
    }

    private var newPhotosLabel: String {
        context.state.photoCount == 1 ? "1 new photo" : "\(context.state.photoCount) new photos"
    }

    private var visibleBlobIDs: [String] {
        Array(context.state.recentBlobIDs.prefix(StreamLiveActivityConstants.maxRecentThumbnails))
    }
}

// MARK: - Shared components

private enum StreamLiveActivityStyle {
    /// Placeholder accent pending brand sprint (#64d2ff).
    static let accent = Color(red: 0.39, green: 0.82, blue: 1.0)
    static let accentMuted = Color(red: 0.39, green: 0.82, blue: 1.0, opacity: 0.25)
}

private struct StreamLiveActivityBrandIcon: View {
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        Group {
            if let uiImage = Self.loadBrandUIImage() {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(white: 0.35))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// ActivityKit runs in the extension bundle — load explicitly from `Bundle.main` (the appex), not SwiftUI's
    /// default asset lookup (which can miss @3x slots and show the system gray placeholder on device).
    private static func loadBrandUIImage() -> UIImage? {
        #if MYCLICK_DEVELOPER
        let candidates = ["BrandIcon-Dev", "BrandIcon"]
        #else
        let candidates = ["BrandIcon", "BrandIcon-Dev"]
        #endif
        for name in candidates {
            if let image = UIImage(named: name, in: .main, compatibleWith: nil) {
                return image
            }
        }
        return nil
    }
}

/// 2×2 grid for Lock Screen unlocked collage.
private struct StreamLiveActivityCollageGrid: View {
    let blobIDs: [String]
    private let slotCount = StreamLiveActivityConstants.maxRecentThumbnails

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 2),
            spacing: 2)
        {
            ForEach(0..<slotCount, id: \.self) { index in
                StreamLiveActivityThumbCell(blobID: index < blobIDs.count ? blobIDs[index] : nil)
            }
        }
        .aspectRatio(2, contentMode: .fit)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Horizontal 4-thumb strip for Dynamic Island expanded.
private struct StreamLiveActivityThumbStrip: View {
    let blobIDs: [String]
    private let slotCount = StreamLiveActivityConstants.maxRecentThumbnails

    var body: some View {
        if blobIDs.isEmpty {
            EmptyView()
        } else {
            HStack(spacing: 3) {
                ForEach(0..<slotCount, id: \.self) { index in
                    StreamLiveActivityThumbCell(blobID: index < blobIDs.count ? blobIDs[index] : nil)
                        .aspectRatio(1, contentMode: .fit)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

private struct StreamLiveActivityThumbCell: View {
    let blobID: String?

    var body: some View {
        Group {
            if let blobID,
               let image = StreamLiveActivityThumbnailStore.load(blobID: blobID) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                StreamLiveActivityThumbPlaceholder()
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
    }
}

private struct StreamLiveActivityThumbPlaceholder: View {
    var body: some View {
        LinearGradient(
            colors: [
                Color(red: 0.29, green: 0.33, blue: 0.41),
                Color(red: 0.44, green: 0.50, blue: 0.59),
                Color(red: 0.18, green: 0.22, blue: 0.28),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing)
    }
}
