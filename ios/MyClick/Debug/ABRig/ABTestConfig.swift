#if DEBUG
import Foundation

/// The parsed A-B rig launch configuration (DEBUG builds only — simulator AND device; see
/// `ABTestEntry` and the call sites in `MyClickApp`). PURE over its `[String]` input so it is fully
/// unit-testable — it reads NO process state itself except in `fromLaunchArguments()`.
///
/// None of the flags end in `Rig` / `Repro` / `Probe`, on purpose: `MyClickApp.debugRigActive` must
/// stay `false` for the A-B path so the real sign-in GATE is NOT suppressed. The rig signs in for
/// real (token-hash) and lets the gate dismiss the honest way, then falls through to the real camera
/// scene — it never mounts a self-contained rig view (contrast every `-…Rig` branch in `rootView`).
struct ABTestConfig: Equatable {
    enum Account: String, Equatable { case a = "A", b = "B" }
    enum Role: String, Equatable { case admin, member }

    let account: Account
    /// The magic-link HASHED token from `scripts/ab-rig/mint-session.mjs`, exchanged by
    /// `AuthService.signInWithTokenHash`.
    let tokenHash: String
    /// `-ABBuildWorld` present → run the on-device world build after sign-in.
    let buildWorld: Bool
    let role: Role
    /// `-ABClickName <name>`. WARNING: the VALUE must not end in `Rig` / `Repro` / `Probe` — see the
    /// type doc comment above: `MyClickApp.debugRigActive` suffix-scans every launch-argument VALUE
    /// (not just flag names) and would silently suppress the sign-in gate this rig depends on being
    /// live. The current value ("AB Rig Click") is safe — it ends in "Click".
    let clickName: String?
    let personName: String?
    let peerEmail: String?
    /// `-ABImportFixture <name>` → import that bundled/staged fixture through the REAL ModeBImporter.
    let importFixture: String?
    /// `-ABRekey` present → the admin (A) sim removes the peer member and rotates+reseals the group key
    /// after sign-in (see `ABWorldBuilder.runRekey`). A-only; the OUTCOME is asserted by B's marker flip.
    let rekey: Bool

    /// Parse from the live process arguments. Returns nil (no rig) when the load-bearing pair
    /// (`-ABTestAccount` + `-ABTestTokenHash`) is absent.
    static func fromLaunchArguments() -> ABTestConfig? {
        parse(ProcessInfo.processInfo.arguments)
    }

    static func parse(_ args: [String]) -> ABTestConfig? {
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let accountRaw = value("-ABTestAccount"),
              let account = Account(rawValue: accountRaw),
              let tokenHash = value("-ABTestTokenHash") else { return nil }
        let role = value("-ABRole").flatMap(Role.init(rawValue:)) ?? .member
        return ABTestConfig(
            account: account,
            tokenHash: tokenHash,
            buildWorld: args.contains("-ABBuildWorld"),
            role: role,
            clickName: value("-ABClickName"),
            personName: value("-ABPersonName"),
            peerEmail: value("-ABPeerEmail"),
            importFixture: value("-ABImportFixture"),
            rekey: args.contains("-ABRekey"))
    }
}
#endif
