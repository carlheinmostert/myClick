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
        // Static marker; the app resolves the exact arrival blob ids from the
        // App Group cache (LiveActivityRecentBlobCache). The widget never reads it.
        URL(string: "myclick://stream?click_id=\(clickID)&arrivals=1")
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
}

// MARK: - Lock Screen

private struct StreamLiveActivityLockScreenView: View {
    let context: ActivityViewContext<StreamLiveActivityAttributes>

    // Always the clean card. Never render photos — image loading in the
    // Live Activity hits iOS's render budget and causes a spinner/freeze.
    var body: some View {
        lockedTextLayout
    }

    /// The clean card: brand icon + Click name + count + "Tap to view".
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
            Spacer(minLength: 8)
            Text("Tap to view")
                .font(.caption2)
                .foregroundStyle(.tertiary)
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
        if let clickID = UUID(uuidString: context.attributes.clickID) {
            return StreamLiveActivityNameResolver.idStub(for: clickID)
        }
        return "Click"
    }

    private var newPhotosLabel: String {
        context.state.photoCount == 1 ? "1 new photo" : "\(context.state.photoCount) new photos"
    }
}

// MARK: - Shared components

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
