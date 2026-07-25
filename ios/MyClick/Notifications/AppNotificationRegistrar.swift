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
        // MUST match the aps-environment ENTITLEMENT baked into the build (project.yml), or APNs
        // rejects the token with 403 BadEnvironmentKeyInToken (CFG8). Debug AND ReleaseDev (the
        // .dev/staging TestFlight config) both ship `aps-environment=development` → Apple issues a
        // SANDBOX token; only prod Release is `aps-environment=production`. `#if DEBUG` alone missed
        // ReleaseDev (non-DEBUG but staging), so it mislabelled the sandbox token as "production" and
        // every TestFlight .dev push 403'd. Gate on the SAME `DEBUG || MYCLICK_STAGING` condition
        // SupabaseConfig uses to select the staging backend, so the reported environment tracks the
        // entitlement across all three configs (Debug→sandbox, ReleaseDev→sandbox, Release→production).
        #if DEBUG || MYCLICK_STAGING
        return .sandbox
        #else
        return .production
        #endif
    }
}
