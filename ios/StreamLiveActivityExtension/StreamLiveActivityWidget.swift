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
                    Text(displayName(context))
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(countLabel(context.state.photoCount))
                        .font(.headline.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    thumbnailView(context)
                }
            } compactLeading: {
                Image(systemName: "photo.on.rectangle.angled")
            } compactTrailing: {
                Text("\(context.state.photoCount)")
                    .font(.caption.monospacedDigit())
            } minimal: {
                Image(systemName: "photo.on.rectangle.angled")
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
        return "Photos arriving"
    }

    private func countLabel(_ count: Int) -> String {
        count == 1 ? "1 photo" : "\(count) photos"
    }

    @ViewBuilder
    private func thumbnailView(_ context: ActivityViewContext<StreamLiveActivityAttributes>) -> some View {
        if context.state.showThumbnail,
           let blobID = context.state.latestBlobID,
           let image = StreamLiveActivityThumbnailStore.load(blobID: blobID) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: 88)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            Text(countLabel(context.state.photoCount))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}

private struct StreamLiveActivityLockScreenView: View {
    let context: ActivityViewContext<StreamLiveActivityAttributes>

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(displayName)
                    .font(.headline)
                    .lineLimit(1)
                Text(countLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if context.state.showThumbnail,
               let blobID = context.state.latestBlobID,
               let image = StreamLiveActivityThumbnailStore.load(blobID: blobID) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }

    private var displayName: String {
        let fromState = context.state.clickName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fromState.isEmpty { return fromState }
        if let clickID = UUID(uuidString: context.attributes.clickID),
           let resolved = StreamLiveActivityNameResolver.resolve(clickID: clickID) {
            return resolved
        }
        return "Photos arriving"
    }

    private var countLabel: String {
        context.state.photoCount == 1 ? "1 new photo" : "\(context.state.photoCount) new photos"
    }
}
