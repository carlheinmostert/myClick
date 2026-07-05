import Foundation
import UIKit
import UserNotifications

@MainActor
final class AppNotificationRegistrar {
    static let shared = AppNotificationRegistrar()

    private let tokenKey = "notifications.apns.tokenHex"
    private let environmentKey = "notifications.apns.environment"
    private let bundleKey = "notifications.apns.bundleID"
    private var isRequesting = false

    private init() {}

    /// Ask iOS for APNs delivery and register the device once an authenticated account exists.
    /// Categories are not registered here: approval-required notifications intentionally have no
    /// Approve/Reject actions.
    func ensureRegisteredIfPossible() async {
        guard await Backend.auth.currentAccountID() != nil else { return }
        await persistStoredTokenIfPossible()

        guard !isRequesting else {
            // Another registration pass is in flight; still re-upsert the push-to-start
            // token in case it arrived after the in-flight pass started.
            await LiveActivityTokenRegistrar.shared.ensureRegisteredIfPossible()
            return
        }
        isRequesting = true
        defer { isRequesting = false }

        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
            guard granted else {
                AuthDiagnostics.log.error("APNs permission denied")
                return
            }
            UIApplication.shared.registerForRemoteNotifications()
            await LiveActivityTokenRegistrar.shared.ensureRegisteredIfPossible()
        } catch {
            AuthDiagnostics.log.error("APNs permission request failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    func handleDeviceToken(_ deviceToken: Data) async {
        let tokenHex = deviceToken.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(tokenHex, forKey: tokenKey)
        UserDefaults.standard.set(environment.rawValue, forKey: environmentKey)
        UserDefaults.standard.set(bundleID, forKey: bundleKey)
        await persistStoredTokenIfPossible()
    }

    func handleRegistrationFailure(_ error: Error) {
        AuthDiagnostics.log.error("APNs registration failed: \(error.localizedDescription, privacy: .private)")
    }

    private func persistStoredTokenIfPossible() async {
        guard await Backend.auth.currentAccountID() != nil,
              let tokenHex = UserDefaults.standard.string(forKey: tokenKey),
              let rawEnvironment = UserDefaults.standard.string(forKey: environmentKey),
              let storedEnvironment = PushTokenEnvironment(rawValue: rawEnvironment) else {
            return
        }

        do {
            _ = try await Backend.api.upsertPushToken(
                tokenHex: tokenHex,
                environment: storedEnvironment,
                bundleID: UserDefaults.standard.string(forKey: bundleKey) ?? bundleID)
            await LiveActivityTokenRegistrar.shared.ensureRegisteredIfPossible()
        } catch {
            AuthDiagnostics.log.error("APNs token persistence failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    private var bundleID: String {
        Bundle.main.bundleIdentifier ?? "camera.myclick.ios"
    }

    private var environment: PushTokenEnvironment {
        #if DEBUG
        return .sandbox
        #else
        return .production
        #endif
    }
}
