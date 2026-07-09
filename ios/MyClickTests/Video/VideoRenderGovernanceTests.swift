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

    func test_thermalSeriousAndCritical_block() {
        XCTAssertEqual(VideoRenderGovernance.blockReason(clear(thermal: .serious)), .thermalSerious)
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

    func test_gatePriority_thermalBeatsMemory() {
        let snap = clear(thermal: .serious, memory: true)
        XCTAssertEqual(VideoRenderGovernance.blockReason(snap), .thermalSerious)
    }
}
