import Foundation
import UIKit

/// Persists ActivityKit push tokens for server-driven Live Activity start/update (ADR-0029 §2.3).
@MainActor
final class LiveActivityTokenRegistrar {
    static let shared = LiveActivityTokenRegistrar()

    private let pushToStartKey = "liveactivity.token.push_to_start.hex"
    private let environmentKey = "notifications.apns.environment"
    private let bundleKey = "notifications.apns.bundleID"

    private init() {}

    func handlePushToStartToken(_ tokenHex: String) async {
        UserDefaults.standard.set(tokenHex, forKey: pushToStartKey)
        await persistPushToStartIfPossible(tokenHex: tokenHex)
    }

    func handleUpdateToken(_ tokenHex: String, clickID: UUID, activityID: String) async {
        await persistUpdateTokenIfPossible(tokenHex: tokenHex, clickID: clickID, activityID: activityID)
    }

    /// Re-upsert the last seen push-to-start token after auth, mirroring AppNotificationRegistrar.
    func ensureRegisteredIfPossible() async {
        guard await Backend.auth.currentAccountID() != nil,
              let tokenHex = UserDefaults.standard.string(forKey: pushToStartKey) else {
            return
        }
        await persistPushToStartIfPossible(tokenHex: tokenHex)
    }

    private func persistPushToStartIfPossible(tokenHex: String) async {
        guard await Backend.auth.currentAccountID() != nil else { return }
        do {
            _ = try await Backend.api.upsertLiveActivityPushToken(
                tokenHex: tokenHex,
                environment: storedEnvironment,
                bundleID: storedBundleID,
                tokenRole: .pushToStart,
                clickID: nil,
                activityID: nil)
        } catch {
            AuthDiagnostics.log.error("Live Activity push-to-start token persistence failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func persistUpdateTokenIfPossible(tokenHex: String, clickID: UUID, activityID: String) async {
        guard await Backend.auth.currentAccountID() != nil else { return }
        do {
            _ = try await Backend.api.upsertLiveActivityPushToken(
                tokenHex: tokenHex,
                environment: storedEnvironment,
                bundleID: storedBundleID,
                tokenRole: .update,
                clickID: clickID,
                activityID: activityID)
        } catch {
            AuthDiagnostics.log.error("Live Activity update token persistence failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    private var storedBundleID: String {
        UserDefaults.standard.string(forKey: bundleKey) ?? Bundle.main.bundleIdentifier ?? "camera.myclick.ios"
    }

    private var storedEnvironment: PushTokenEnvironment {
        if let raw = UserDefaults.standard.string(forKey: environmentKey),
           let env = PushTokenEnvironment(rawValue: raw) {
            return env
        }
        #if DEBUG
        return .sandbox
        #else
        return .production
        #endif
    }
}
