import Foundation
#if canImport(UIKit)
import UIKit

/// Pre-rendered myClick app icon in the App Group for Live Activity lock-screen tiles (ADR-0029).
///
/// The widget extension draws the entire tile in SwiftUI — iOS does not inject the app icon the way
/// it does for notification banners. The main app copies a 120px PNG into the App Group on launch;
/// the extension reads it when bundle resources are missing or fail to decode on device.
public enum LiveActivityBrandIconCache {
    private static let writeProtection: Data.WritingOptions = [
        .atomic,
        .completeFileProtectionUntilFirstUserAuthentication,
    ]

    public static func fileURL() -> URL? {
        NotifCache.appGroupContainerURL()?
            .appendingPathComponent(NotifIdentifiers.liveActivityBrandIconFileName)
    }

    public static func loadImage() -> UIImage? {
        guard let url = fileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return UIImage(data: data, scale: 3.0)
    }

    /// Copy the bundled 120px brand icon into the App Group. Safe to call on every launch.
    @discardableResult
    public static func syncFromMainAppBundle() -> Bool {
        guard let sourceURL = bundledBrandIconURL(),
              let data = try? Data(contentsOf: sourceURL),
              let dest = fileURL() else {
            return false
        }
        do {
            let directory = dest.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: dest, options: writeProtection)
            return true
        } catch {
            return false
        }
    }

    private static func bundledBrandIconURL() -> URL? {
        #if MYCLICK_DEVELOPER
        let names = ["BrandIcon-Dev-120", "BrandIcon-120"]
        #else
        let names = ["BrandIcon-120", "BrandIcon-Dev-120"]
        #endif
        for name in names {
            if let url = Bundle.main.url(forResource: name, withExtension: "png") {
                return url
            }
        }
        return nil
    }
}
#endif
