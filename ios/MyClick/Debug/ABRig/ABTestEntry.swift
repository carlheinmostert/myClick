import Foundation
import os

/// The A-B rig's launch entry. DEBUG + simulator only, and deliberately NOT a `rootView` rig branch:
/// it signs in FOR REAL (token hash), lets `refreshAndProvision` dismiss the sign-in gate the honest
/// way, and falls through to the real camera scene (`mainScene`). None of the flags end in
/// Rig/Repro/Probe, so `MyClickApp.debugRigActive` stays false and the gate is NOT suppressed.
enum ABTestEntry {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABTestEntry")

    /// Establish the SDK session from the minted token hash, BEFORE `beginLaunchGate` reads it — so the
    /// launch gate opens as `.restoring` over a real session and `refreshAndProvision` dismisses it.
    /// Fail-loud-logged; a failure leaves no session and the gate falls to its normal signed-out state.
    static func signInIfPresent(_ config: ABTestConfig, session: AuthSessionModel) async {
        do {
            _ = try await Backend.auth.signInWithTokenHash(config.tokenHash)
        } catch {
            log.fault("ABTestEntry sign-in failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// After the launch provision has run (account provisioned, crypto bootstrapped, roster refreshed,
    /// pocket open), do the role's world build and/or fixture import. Runs on the main actor.
    @MainActor
    static func runPostProvision(_ config: ABTestConfig, viewfinder: ViewfinderModel, session: AuthSessionModel) async {
        guard let accountID = session.accountID else {
            log.fault("ABTestEntry post-provision: no accountID after provision — cannot build world")
            return
        }
        // `run()` is the sole entry point for both the world build AND the `-ABRekey` admin action (it
        // branches on `config.rekey` internally) — so a rekey-only launch (no `-ABBuildWorld`) must also
        // reach it, or `-ABRekey` is a dead flag.
        if config.buildWorld || config.rekey {
            await ABWorldBuilder().run(config, accountID: accountID)
        }
        if config.importFixture != nil {
            await ABFixtureImporter.run(config, viewfinder: viewfinder)
        }
    }
}
