import ActivityKit
import SwiftUI
import UIKit
import WidgetKit
import NotificationCryptoKit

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

    /// Panel 2 — device unlocked: collage clipped inside the card + bottom overlay (Flavor C mockup).
    private var unlockedCollageLayout: some View {
        ZStack(alignment: .bottom) {
            StreamLiveActivityCollageGrid(blobIDs: visibleBlobIDs)
                .frame(height: StreamLiveActivityLayout.collageHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()

            VStack(spacing: 0) {
                LinearGradient(
                    colors: [.clear, Color.black.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: StreamLiveActivityLayout.overlayScrimHeight)

                unlockedOverlayBar
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.58))
            }
        }
        .frame(height: StreamLiveActivityLayout.lockScreenCardHeight)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var unlockedOverlayBar: some View {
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

private enum StreamLiveActivityLayout {
    /// Typical Lock Screen Live Activity content band (~90–110pt).
    static let lockScreenCardHeight: CGFloat = 100
    static let overlayBarHeight: CGFloat = 38
    static let overlayScrimHeight: CGFloat = 18
    static var collageHeight: CGFloat { lockScreenCardHeight - overlayBarHeight }
}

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
            if let uiImage = Self.loadBrandUIImage(displaySize: size) {
                Image(uiImage: uiImage)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
            } else {
                catalogIcon
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
            }
        }
        .scaledToFill()
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var catalogIcon: Image {
        #if MYCLICK_DEVELOPER
        Image("BrandIcon-Dev", bundle: .main)
        #else
        Image("BrandIcon", bundle: .main)
        #endif
    }

    /// ActivityKit runs in the extension bundle. Prefer pre-sized bundle PNGs (120px, build-stamped),
    /// then the App Group copy the main app writes on launch, then asset catalog with downscale —
    /// 1024px decode often fails on device in the LA extension process.
    private static func loadBrandUIImage(displaySize: CGFloat) -> UIImage? {
        let scale: CGFloat = 3.0
        let pixelSide = max(displaySize * scale, 36)
        let target = CGSize(width: pixelSide, height: pixelSide)
        #if MYCLICK_DEVELOPER
        let bundleNames = ["BrandIcon-Dev-120", "BrandIcon-120"]
        let catalogNames = ["BrandIcon-Dev", "BrandIcon"]
        #else
        let bundleNames = ["BrandIcon-120", "BrandIcon-Dev-120"]
        let catalogNames = ["BrandIcon", "BrandIcon-Dev"]
        #endif
        for name in bundleNames {
            if let image = loadBundledPNG(named: name) {
                return image
            }
        }
        if let cached = LiveActivityBrandIconCache.loadImage() {
            return cached
        }
        for name in catalogNames {
            guard let source = UIImage(named: name, in: .main, compatibleWith: nil) else { continue }
            if source.size.width > target.width * 1.25 {
                if let thumb = source.preparingThumbnail(of: target) {
                    return thumb
                }
            }
            return source
        }
        return nil
    }

    private static func loadBundledPNG(named name: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return UIImage(data: data, scale: 3.0)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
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
