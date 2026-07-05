import Foundation
import SwiftUI

/// Last NSE cache-warm outcome for DEBUG dev banner + Settings readout (fail loud on device).
@MainActor
final class NotifCacheWarmDiagnostics: ObservableObject {
    static let shared = NotifCacheWarmDiagnostics()

    @Published private(set) var lastMessage: String?
    @Published private(set) var lastSuccessAt: Date?
    @Published private(set) var probeWritable: Bool = false

    private init() {}

    func recordSuccess(clickCount: Int, pathFP: String, probeOK: Bool) {
        probeWritable = probeOK
        lastSuccessAt = Date()
        lastMessage = "NSE cache ok · \(clickCount) click(s) · path=\(pathFP)\(probeOK ? " · warm.ok" : "")"
    }

    func recordFailure(_ message: String) {
        lastMessage = message
    }

    func clear() {
        lastMessage = nil
        lastSuccessAt = nil
        probeWritable = false
    }
}

#if DEBUG
/// Dev banner overlay when the NSE cache warm failed or App Group is misconfigured.
struct NotifCacheWarmBanner: View {
    @ObservedObject private var diag = NotifCacheWarmDiagnostics.shared

    var body: some View {
        Group {
            if let msg = diag.lastMessage, diag.lastSuccessAt == nil || msg.contains("FAILED") || msg.contains("unavailable") {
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
}
#endif
