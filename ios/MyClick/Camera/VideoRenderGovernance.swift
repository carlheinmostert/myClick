import Foundation
import UIKit
import Darwin
import os

/// D13 / PROTOCOL §8.14 — thermal / charging / memory governance for the video render worker.
///
/// Pure decision + a small ProcessInfo/UIDevice sensor. The worker asks `mayRun` before starting a clip
/// and again at frame boundaries; a blocked gate **defers** (item stays `.rendering`) — it never skips
/// obscuring or develops a partial movie. Fail loud: every block reason is an explicit enum case.
enum VideoRenderGovernance {

    /// Why the worker must not run right now. Order matches PROTOCOL §8.14 gate priority.
    enum BlockReason: Equatable, CustomStringConvertible, Sendable {
        case captureLive
        case thermalSerious
        case thermalCritical
        case lowPowerOnBattery
        case memoryPressure

        var description: String {
            switch self {
            case .captureLive:        return "capture session / recording is live — camera always wins"
            case .thermalSerious:     return "ProcessInfo thermalState is .serious — soft band (may run; not a hard defer)"
            case .thermalCritical:    return "ProcessInfo thermalState is .critical — defer render"
            case .lowPowerOnBattery:  return "Low Power Mode on battery — defer render until charging or LPM off"
            case .memoryPressure:     return "memory pressure / low available memory — defer render"
            }
        }
    }

    /// Snapshot of every input the gate reads. Value type so unit tests pin the contract with no device.
    struct Snapshot: Equatable, Sendable {
        var captureLive: Bool
        var thermalState: ProcessInfo.ThermalState
        var batteryState: UIDevice.BatteryState
        var isLowPowerMode: Bool
        /// Sticky memory-pressure flag and/or available-memory below the PROTOCOL floor.
        var memoryPressure: Bool
    }

    /// Minimum `os_proc_available_memory()` headroom (bytes) before starting / continuing a clip.
    /// PROTOCOL §8.14: 80 MiB.
    static let minimumAvailableMemoryBytes: UInt64 = 80 * 1024 * 1024

    /// Pure total decision. Returns the highest-priority block reason, or `nil` when every gate is clear.
    static func blockReason(_ snapshot: Snapshot) -> BlockReason? {
        if snapshot.captureLive { return .captureLive }
        // Hard-defer only at `.critical`. `.serious` commonly sticks after a short camera
        // session on modern iPhones even when the device is not meaningfully hot — blocking
        // there stranded brand-new clips behind "Waiting… phone is warm" (PROTOCOL §8.14).
        switch snapshot.thermalState {
        case .critical: return .thermalCritical
        case .nominal, .fair, .serious: break
        @unknown default: break
        }
        if snapshot.isLowPowerMode
            && snapshot.batteryState != .charging
            && snapshot.batteryState != .full {
            return .lowPowerOnBattery
        }
        if snapshot.memoryPressure { return .memoryPressure }
        return nil
    }

    static func mayRun(_ snapshot: Snapshot) -> Bool { blockReason(snapshot) == nil }

    /// True when available-byte headroom is below the PROTOCOL floor. `nil` available (API unavailable)
    /// does **not** invent pressure — only an explicit low reading or a sticky warning does.
    static func isAvailableMemoryTooLow(_ availableBytes: UInt64?) -> Bool {
        guard let availableBytes else { return false }
        return availableBytes < minimumAvailableMemoryBytes
    }
}

// MARK: - Live sensor (ProcessInfo / UIDevice / memory warnings)

/// Observes the device signals PROTOCOL §8.14 names and exposes a `Snapshot` the worker can poll.
/// `@unchecked Sendable`: mutable fields are guarded by `lock`; NotificationCenter callbacks hop onto
/// the process's cooperative pool and take the same lock.
final class VideoRenderGovernanceSensor: @unchecked Sendable {
    private let lock = NSLock()
    private var captureLive = false
    private var memoryWarningSticky = false
    private var observers: [NSObjectProtocol] = []
    private var onChange: (@Sendable () -> Void)?

    private static let log = Logger(subsystem: "camera.myclick", category: "video-render-governance")

    init() {
        // Battery state is `.unknown` until monitoring is on — without this the charging gate is blind.
        DispatchQueue.main.async {
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        startObserving()
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// Fired whenever a watched signal changes so the worker can re-`kick()` when a defer clears.
    func setOnChange(_ handler: @escaping @Sendable () -> Void) {
        lock.lock(); onChange = handler; lock.unlock()
    }

    func setCaptureLive(_ live: Bool) {
        lock.lock()
        let changed = captureLive != live
        captureLive = live
        let handler = onChange
        lock.unlock()
        if changed { handler?() }
    }

    /// Current snapshot. Safe to call from the utility render queue.
    func snapshot() -> VideoRenderGovernance.Snapshot {
        let available = os_proc_available_memory()
        let availableOpt: UInt64? = available > 0 ? UInt64(available) : nil
        let memoryLow = VideoRenderGovernance.isAvailableMemoryTooLow(availableOpt)

        lock.lock()
        let live = captureLive
        // Sticky warning clears only when we can prove headroom is back above the floor.
        if memoryWarningSticky, let bytes = availableOpt,
           bytes >= VideoRenderGovernance.minimumAvailableMemoryBytes {
            memoryWarningSticky = false
        }
        let warning = memoryWarningSticky
        lock.unlock()

        // Either an active sticky warning or a live low-headroom reading blocks. Fail loud.
        let pressure = warning || memoryLow

        return VideoRenderGovernance.Snapshot(
            captureLive: live,
            thermalState: ProcessInfo.processInfo.thermalState,
            batteryState: UIDevice.current.batteryState,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            memoryPressure: pressure
        )
    }

    private func startObserving() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            ProcessInfo.thermalStateDidChangeNotification,
            .NSProcessInfoPowerStateDidChange,
            UIDevice.batteryStateDidChangeNotification,
            UIApplication.didReceiveMemoryWarningNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                self?.handle(note)
            }
            observers.append(token)
        }
    }

    private func handle(_ note: Notification) {
        if note.name == UIApplication.didReceiveMemoryWarningNotification {
            lock.lock(); memoryWarningSticky = true; lock.unlock()
            Self.log.warning("memory warning — video render will defer until headroom recovers")
        }
        lock.lock(); let handler = onChange; lock.unlock()
        handler?()
    }
}
