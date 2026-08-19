#if DEBUG
import Foundation
import os

/// The A-B rig's launch entry. DEBUG-only, and deliberately NOT a `rootView` rig branch:
/// it signs in FOR REAL (token hash), lets `refreshAndProvision` dismiss the sign-in gate the honest
/// way, and falls through to the real camera scene (`mainScene`). None of the flags end in
/// Rig/Repro/Probe, so `MyClickApp.debugRigActive` stays false and the gate is NOT suppressed.
///
/// WHAT ACTUALLY CONTAINS THIS, since it is an authentication bypass in a product whose premise is
/// passkey-backed identity. Two independent structural facts, neither depending on anyone remembering
/// a rule (ADR-0053 §4):
///
///  1. `DEBUG` is defined in no shipping configuration. `ios/project.yml` sets
///     `SWIFT_ACTIVE_COMPILATION_CONDITIONS` explicitly per configuration: only `Debug` defines
///     `DEBUG`. `ReleaseDev` (the beta_dev dev-TestFlight lane) and `Release` do not, so both
///     TestFlight lanes and the App Store build omit every rig source, this entry, and both call
///     sites in `MyClickApp`.
///  2. A Debug build cannot reach production data at all. `SupabaseConfig.swift:33` selects the
///     deployment on `#if DEBUG || MYCLICK_STAGING`, so every Debug build points at the STAGING
///     Supabase project. Even a Debug build on a real phone with a minted token hash signs into a
///     staging account; production is not the deployment this code talks to.
///
/// THERE IS NO SIMULATOR GATE. As originally accepted, the two call sites in `MyClickApp` also
/// carried a runtime `DeviceEnvironment.isSimulator` condition, and comments across the rig said
/// "DEBUG + simulator only". That condition was REMOVED on 2026-07-27 (`9184de82`, implementing the
/// 2026-07-26 amendment to ADR-0053) precisely so the rig could run on device, where recognition
/// scores need a Neural Engine and Secure-Enclave keys need real hardware. It never made a
/// difference to what ships, because the whole thing sits inside `#if DEBUG` either way. Do not
/// reintroduce that claim: an auditor reading it would believe a runtime gate protects this
/// boundary, and none does.
enum ABTestEntry {
    private static let log = Logger(subsystem: "camera.myclick", category: "ABTestEntry")

    /// Establish the SDK session from the minted token hash, BEFORE `beginLaunchGate` reads it — so the
    /// launch gate opens as `.restoring` over a real session and `refreshAndProvision` dismisses it.
    /// Fail-loud-logged; a failure leaves no session and the gate falls to its normal signed-out state.
    static func signInIfPresent(_ config: ABTestConfig) async {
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
#endif
