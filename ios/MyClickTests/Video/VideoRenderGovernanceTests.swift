import XCTest
import UIKit
@testable import MyClick

/// D13 / PROTOCOL §8.14 — pure governance gate. No camera, no AVFoundation: pins the fail-loud defer
/// contract (thermal / LPM-on-battery / memory / capture-live) so a blocked gate never silently runs.
final class VideoRenderGovernanceTests: XCTestCase {

    private func clear(captureLive: Bool = false,
                       thermal: ProcessInfo.ThermalState = .nominal,
                       battery: UIDevice.BatteryState = .unplugged,
                       lpm: Bool = false,
                       memory: Bool = false) -> VideoRenderGovernance.Snapshot {
        VideoRenderGovernance.Snapshot(
            captureLive: captureLive,
            thermalState: thermal,
            batteryState: battery,
            isLowPowerMode: lpm,
            memoryPressure: memory
        )
    }

    func test_allClear_mayRun() {
        XCTAssertNil(VideoRenderGovernance.blockReason(clear()))
        XCTAssertTrue(VideoRenderGovernance.mayRun(clear()))
        XCTAssertNil(VideoRenderGovernance.blockReason(clear(thermal: .fair)))
        XCTAssertNil(VideoRenderGovernance.blockReason(clear(battery: .charging, lpm: true)),
                     "LPM is fine while charging")
        XCTAssertNil(VideoRenderGovernance.blockReason(clear(battery: .full, lpm: true)),
                     "LPM is fine while full")
    }

    func test_captureLive_blocksFirst() {
        let snap = clear(captureLive: true, thermal: .critical, memory: true)
        XCTAssertEqual(VideoRenderGovernance.blockReason(snap), .captureLive)
    }

    func test_thermalCritical_blocks_seriousMayRun() {
        // `.serious` is allowed — it sticks after short camera use and must not strand clips.
        XCTAssertNil(VideoRenderGovernance.blockReason(clear(thermal: .serious)),
                     "serious must not hard-defer (PROTOCOL §8.14 — critical only)")
        XCTAssertTrue(VideoRenderGovernance.mayRun(clear(thermal: .serious)))
        XCTAssertEqual(VideoRenderGovernance.blockReason(clear(thermal: .critical)), .thermalCritical)
    }

    func test_lowPowerOnBattery_blocks_chargingClears() {
        XCTAssertEqual(
            VideoRenderGovernance.blockReason(clear(battery: .unplugged, lpm: true)),
            .lowPowerOnBattery)
        XCTAssertEqual(
            VideoRenderGovernance.blockReason(clear(battery: .unknown, lpm: true)),
            .lowPowerOnBattery,
            "unknown battery while LPM must not silently run — treat as on-battery")
        XCTAssertNil(VideoRenderGovernance.blockReason(clear(battery: .charging, lpm: true)))
    }

    func test_memoryPressure_blocks() {
        XCTAssertEqual(VideoRenderGovernance.blockReason(clear(memory: true)), .memoryPressure)
    }

    func test_availableMemoryFloor() {
        XCTAssertFalse(VideoRenderGovernance.isAvailableMemoryTooLow(nil))
        XCTAssertFalse(VideoRenderGovernance.isAvailableMemoryTooLow(
            VideoRenderGovernance.minimumAvailableMemoryBytes))
        XCTAssertTrue(VideoRenderGovernance.isAvailableMemoryTooLow(
            VideoRenderGovernance.minimumAvailableMemoryBytes - 1))
    }

    func test_gatePriority_thermalCriticalBeatsMemory() {
        let snap = clear(thermal: .critical, memory: true)
        XCTAssertEqual(VideoRenderGovernance.blockReason(snap), .thermalCritical)
    }

    func test_gatePriority_memoryBeatsSerious() {
        // Serious no longer hard-defers, so memory pressure is the active block.
        let snap = clear(thermal: .serious, memory: true)
        XCTAssertEqual(VideoRenderGovernance.blockReason(snap), .memoryPressure)
    }

    func test_waitingLabels_nameThermalStateAndThreshold_notFakeCelsius() {
        XCTAssertEqual(VideoRenderGovernance.BlockReason.thermalSerious.userFacingLabel,
                       "thermal: serious · defer at critical")
        XCTAssertEqual(VideoRenderGovernance.BlockReason.thermalCritical.userFacingLabel,
                       "thermal: critical · defer at critical")
        XCTAssertFalse(VideoRenderGovernance.BlockReason.thermalCritical.userFacingLabel.contains("°"))
    }
}
