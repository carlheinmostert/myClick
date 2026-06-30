import UIKit
import os

/// The app delegate that receives the APNs device-token callbacks (Live Notifications Flavor A,
/// ADR-0030). Wired into the SwiftUI app via `@UIApplicationDelegateAdaptor` in `MyClickApp`.
///
/// On a successful registration we hex-encode the token and upload it through the `upsert_push_token`
/// RPC (platform `ios`, env `sandbox` for Debug / TestFlight against the APNs sandbox, `prod` for the
/// App Store build). The `stream-poke` edge function later reads these tokens to deliver content-free
/// pokes. A registration failure is logged and swallowed — push is a convenience layer; the app keeps
/// working without it (no crash, no exception-driven control flow).
final class PushRegistrationDelegate: NSObject, UIApplicationDelegate {

    private static let log = Logger(subsystem: "camera.myclick", category: "push-register")

    /// The APNs environment this build talks to. Debug (dev / simulator / dev-device / TestFlight
    /// against sandbox) uses the APNs SANDBOX; the Release App Store build uses PRODUCTION APNs. This
    /// mirrors the `aps-environment` entitlement value selected per configuration in `project.yml`.
    static var apnsEnv: String {
        #if DEBUG
        return "sandbox"
        #else
        return "prod"
        #endif
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hexToken = deviceToken.map { String(format: "%02x", $0) }.joined()
        Self.log.notice("didRegisterForRemoteNotifications: token len \(hexToken.count, privacy: .public)")
        Task {
            do {
                try await Backend.api.upsertPushToken(deviceToken: hexToken, platform: "ios", env: Self.apnsEnv)
            } catch {
                // Fail-soft: the token upload can fail (offline, not yet provisioned). It is re-attempted
                // on the next launch / registration. Never crash over a push-token write.
                Self.log.notice("upsert_push_token failed (will retry next launch): \(String(describing: error), privacy: .public)")
            }
        }
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Common + benign on the simulator (no APNs) and offline. Log, never crash.
        Self.log.notice("didFailToRegisterForRemoteNotifications: \(error.localizedDescription, privacy: .public)")
    }
}
