// MyClick/Store/SimulatorDevStoreKeys.swift
#if targetEnvironment(simulator)
import Foundation
import CryptoKit

/// SIMULATOR-ONLY development store keys (issue #272).
///
/// On a real device the store keys live in the Keychain and the stores fail LOUD if that key
/// cannot be established — a roster/sidecar we cannot decrypt means the §4.8 shred/reconcile
/// contract is dead, and limping along would strand encrypted face crops. That posture is
/// exactly right on hardware and is preserved untouched there.
///
/// On the iOS Simulator a plain `simctl install` launch has no Keychain entitlement, so
/// `SecItemAdd` returns `errSecMissingEntitlement` (-34018) and the eager `ViewfinderModel`
/// init (built before the launch-arg branch even runs) `fatalError`s on launch — bricking the
/// app AND every DEBUG visual rig (`-LightTableRepro`, the loupe rigs, etc.) for development.
///
/// This file gives the simulator a deterministic, in-process key so the stores open without
/// touching the Keychain. Two guards keep it from ever weakening the real product:
///   1. The WHOLE file is `#if targetEnvironment(simulator)` — it does not exist in a device or
///      App Store build, so the device fail-loud path is byte-for-byte unchanged.
///   2. `isActive` is false under XCTest, so the CI test suite (which runs on the simulator WITH
///      Keychain entitlements) keeps exercising the real Keychain crypto — the store/key tests
///      stay honest and nothing about CI behaviour changes.
///
/// The keys are deterministic (derived from fixed strings), so encrypted sidecar blobs and the
/// roster file written in one simulator launch still decrypt on the next — relaunch-persistence
/// and undo rigs work as on device. They are NOT secrets: they only ever protect throwaway
/// simulator data and can never reach a shipping build.
enum SimulatorDevStoreKeys {
    /// True only when running on the simulator OUTSIDE XCTest — i.e. the real app or a DEBUG rig,
    /// the launches that have no Keychain entitlement. XCTest runs return false and take the real
    /// Keychain path.
    static var isActive: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    }

    /// Deterministic key sealing the encrypted face-crop sidecar blobs on the simulator.
    static let sidecar = derive("camera.myclick.sim-dev.sidecar-store-key")

    /// Deterministic key sealing the on-disk roster on the simulator.
    static let roster = derive("camera.myclick.sim-dev.roster-key")

    /// Deterministic key sealing the encrypted pocket (Light Table) blobs on the simulator.
    static let pocket = derive("camera.myclick.sim-dev.pocket-store-key")

    /// Deterministic key sealing the encrypted on-disk Stream DISPLAY cache on the simulator (Part a,
    /// PROTOCOL.md §8.x). DISTINCT from `pocket` so the cache drops independently of the pocket — mirrors
    /// the distinct `com.myclick.displaycache` Keychain service the device path uses.
    static let displayCache = derive("camera.myclick.sim-dev.display-cache-store-key")

    /// Deterministic key sealing the on-device Stream USER-STATE store on the simulator (PROTOCOL.md §8.22 —
    /// love, hide, and dwell). DISTINCT from `displayCache` and `pocket`: dropping the display cache (a wipe,
    /// a sweep, a re-warm) MUST NOT take the viewer's marks with it. Mirrors the distinct
    /// `com.myclick.streamuserstate` Keychain service the device path uses.
    static let streamUserState = derive("camera.myclick.sim-dev.stream-user-state-store-key")

    private static func derive(_ label: String) -> SymmetricKey {
        SymmetricKey(data: Data(SHA256.hash(data: Data(label.utf8))))
    }
}
#endif
