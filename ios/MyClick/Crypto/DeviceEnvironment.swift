import Foundation

/// Runtime detection of the iOS Simulator, used to gate the Secure-Enclave software
/// fallback (PROTOCOL.md §3.1; CLAUDE.md "no silent fallbacks").
///
/// This is deliberately a **runtime** check (`ProcessInfo`), NOT a compile-time
/// `#if targetEnvironment(simulator)`. A compile-time flag is invisible to the device
/// build and untestable — the device binary would simply not contain the guard, so a
/// defect that selected the software path on real hardware could never be caught. By
/// reading the simulator marker from the environment at runtime, the SAME binary carries
/// the guard everywhere and a unit test can assert both branches.
///
/// The simulator sets `SIMULATOR_DEVICE_NAME` (and `SIMULATOR_UDID`) in the process
/// environment; a real device never does. That is the single source of truth here.
enum DeviceEnvironment {
    /// True when running inside the iOS Simulator (no Secure Enclave hardware exists).
    static var isSimulator: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["SIMULATOR_DEVICE_NAME"] != nil || env["SIMULATOR_UDID"] != nil
    }
}
