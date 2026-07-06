import Foundation
import SwiftUI

/// Last NSE cache-warm outcome for dev banner + Settings readout (fail loud on device).
@MainActor
final class NotifCacheWarmDiagnostics: ObservableObject {
    static let shared = NotifCacheWarmDiagnostics()

    @Published private(set) var lastMessage: String?
    @Published private(set) var lastSuccessAt: Date?
    @Published private(set) var probeWritable: Bool = false
    /// Exact failure from the most recent warm attempt — drives the Stream red banner.
    @Published private(set) var nseCacheWarmFailed: String?

    private init() {
        nseCacheWarmFailed = UserDefaults.standard.string(forKey: "nseCacheWarmFailed")
        if let persisted = nseCacheWarmFailed {
            lastMessage = persisted
        }
    }

    func recordSuccess(clickCount: Int, pathFP: String, probeOK: Bool) {
        probeWritable = probeOK
        lastSuccessAt = Date()
        nseCacheWarmFailed = nil
        lastMessage = "NSE cache ok · \(clickCount) click(s) · path=\(pathFP)\(probeOK ? " · warm.ok" : "")"
    }

    func recordFailure(_ message: String) {
        nseCacheWarmFailed = message
        lastMessage = message
    }

    func clear() {
        lastMessage = nil
        lastSuccessAt = nil
        probeWritable = false
        nseCacheWarmFailed = nil
    }
}

#if MYCLICK_DEVELOPER || DEBUG
/// Dev banner overlay when the NSE cache warm failed or App Group is misconfigured.
struct NotifCacheWarmBanner: View {
    @ObservedObject private var diag = NotifCacheWarmDiagnostics.shared

    var body: some View {
        Group {
            if let msg = diag.nseCacheWarmFailed ?? failureBannerMessage {
                Text(msg)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.92))
            }
        }
    }

    private var failureBannerMessage: String? {
        guard let msg = diag.lastMessage, diag.lastSuccessAt == nil ||
                msg.contains("FAILED") || msg.contains("unavailable") || msg.contains("failed") else {
            return nil
        }
        return msg
    }
}
#endif
