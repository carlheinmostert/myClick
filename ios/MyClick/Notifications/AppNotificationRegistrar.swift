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
        // Which APNs environment issued this device token — it must match the endpoint the server
        // sends to (api.sandbox.push.apple.com vs api.push.apple.com) or Apple rejects with
        // 400 BadDeviceToken.
        //
        // DO NOT "fix" this to follow `APS_ENVIRONMENT` in project.yml. That trap was walked into
        // once (CFG8, reverted here): ReleaseDev sets `APS_ENVIRONMENT: development`, which LOOKS
        // like the .dev TestFlight build should report `.sandbox`. It must not. TestFlight builds
        // are signed with an APP STORE distribution profile, and that profile forces
        // `aps-environment: production` regardless of the project setting — so Apple issues a
        // PRODUCTION token for ReleaseDev. Reporting `.sandbox` there was verified wrong on device:
        // the sandbox endpoint answered 400 BadDeviceToken for a real TestFlight token.
        //
        // So the rule is simply "is this a locally-installed development build": Debug (direct
        // install, development profile) → sandbox token; everything archived for distribution
        // (ReleaseDev → dev TestFlight, Release → production) → production token.
        //
        // NOTE: a 403 BadEnvironmentKeyInToken is NOT this setting — that error is about the APNs
        // AUTH KEY (the .p8 provider token) being restricted to the wrong environment. A
        // Sandbox-only APNs key cannot talk to api.push.apple.com no matter what the app reports.
        #if DEBUG
        return .sandbox
        #else
        return .production
        #endif
    }
}
