import Darwin
import Foundation
import SwiftUI

@main
struct StreamVideoMeasurementApp: App {
    @StateObject private var coordinator = MeasurementCoordinator()

    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 16) {
                Text("Stream Crypto Gate")
                    .font(.title2.bold())
                Text(coordinator.status)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                if !coordinator.reportPath.isEmpty {
                    Text("Report: \(coordinator.reportPath)")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Spacer()
                Text("Synthetic media only. No camera, Photos, network, Stream row, or production enablement.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .onAppear { coordinator.startIfRequested() }
        }
    }
}

@MainActor
final class MeasurementCoordinator: ObservableObject {
    @Published var status = "Idle. Launch with --smoke, --prepare-fixtures, --run-one, --run-warm, or --cleanup."
    @Published var reportPath = ""
    private var started = false

    func startIfRequested() {
        guard !started else { return }
        started = true
        guard NSClassFromString("XCTestCase") == nil else {
            status = "Unit-test host active."
            return
        }
        let arguments = Array(ProcessInfo.processInfo.arguments.dropFirst())
        guard !arguments.isEmpty else { return }
        status = "Running \(arguments.joined(separator: " "))"

        Task.detached(priority: .userInitiated) {
            do {
                let result = try Self.execute(arguments)
                await MainActor.run {
                    self.status = result.message
                    self.reportPath = result.reportPath
                    if result.shouldExit {
                        print("STREAM_MEASUREMENT_COMPLETE \(result.message)")
                        fflush(stdout)
                        exit(EXIT_SUCCESS)
                    }
                }
            } catch {
                await MainActor.run {
                    self.status = "FAILED: \(error)"
                    print("STREAM_MEASUREMENT_FAILED \(error)")
                    fflush(stderr)
                    exit(EXIT_FAILURE)
                }
            }
        }
    }

    private struct ExecutionResult {
        let message: String
        let reportPath: String
        let shouldExit: Bool
    }

    nonisolated private static func execute(_ arguments: [String]) throws -> ExecutionResult {
        let parser = ArgumentParser(arguments)
        let action = arguments[0]
        let workspace = try CustodyWorkspace()
        let store = try MeasurementStore()
        let revision = Bundle.main.object(
            forInfoDictionaryKey: "HarnessGitRevision"
        ) as? String ?? "working-tree"
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif

        switch action {
        case "--smoke":
            let plan = smokePlan()
            let raw = try JSONEncoder().encode(plan)
            _ = try MOVFixtureGenerator.prepare(plan: plan, workspace: workspace)
            let benchmark = WholeMOVBenchmark(
                plan: plan,
                rawPlan: raw,
                workspace: workspace,
                store: store,
                harnessRevision: revision,
                buildConfiguration: configuration
            )
            let record = try benchmark.run(
                BenchmarkRunRequest(
                    boundaryCaseID: plan.boundaryCases[0].id,
                    mode: .smoke,
                    iteration: 0,
                    scenarioID: "simulator-smoke",
                    expectedThermalState: nil,
                    pressureBytes: 0,
                    lowStorageConfirmed: false,
                    allowNonMinimumDeviceObservation: true
                )
            )
            try workspace.removeFixtures()
            return ExecutionResult(
                message: "Smoke \(record.outcome.rawValue); \(record.encodedBytes) bytes; "
                    + "seal \(milliseconds(record.seal?.cryptoWallNanoseconds)) ms; "
                    + "open \(milliseconds(record.open?.cryptoWallNanoseconds)) ms",
                reportPath: store.reportURL.path,
                shouldExit: true
            )

        case "--prepare-fixtures":
            let loaded = try WholeMOVPlan.bundled()
            let fixtures = try MOVFixtureGenerator.prepare(plan: loaded.plan, workspace: workspace)
            let total = fixtures.reduce(0) { $0 + $1.exactEncodedBytes }
            return ExecutionResult(
                message: "Prepared \(fixtures.count) exact-size synthetic MOV fixtures (\(total) bytes). "
                    + "Let the device return to the required thermal band before measurement.",
                reportPath: store.reportURL.path,
                shouldExit: true
            )

        case "--run-one":
            let loaded = try WholeMOVPlan.bundled()
            let request = try parser.runRequest(defaultMode: .cold, defaultIteration: 0)
            let benchmark = WholeMOVBenchmark(
                plan: loaded.plan,
                rawPlan: loaded.raw,
                workspace: workspace,
                store: store,
                harnessRevision: revision,
                buildConfiguration: configuration
            )
            let record = try benchmark.run(request)
            return ExecutionResult(
                message: "\(record.boundaryCaseID) iteration \(record.iteration) \(record.outcome.rawValue)",
                reportPath: store.reportURL.path,
                shouldExit: true
            )

        case "--run-warm":
            let loaded = try WholeMOVPlan.bundled()
            var request = try parser.runRequest(defaultMode: .warm, defaultIteration: 0)
            let iterations = try parser.integer("--iterations")
                ?? loaded.plan.cyclesPerBoundaryClass.warm
            guard iterations > 0 else {
                throw MeasurementError.invalidArguments("--iterations must be positive")
            }
            let benchmark = WholeMOVBenchmark(
                plan: loaded.plan,
                rawPlan: loaded.raw,
                workspace: workspace,
                store: store,
                harnessRevision: revision,
                buildConfiguration: configuration
            )
            var failures = 0
            for iteration in 0..<iterations {
                request = BenchmarkRunRequest(
                    boundaryCaseID: request.boundaryCaseID,
                    mode: .warm,
                    iteration: iteration,
                    scenarioID: request.scenarioID,
                    expectedThermalState: request.expectedThermalState,
                    pressureBytes: request.pressureBytes,
                    lowStorageConfirmed: request.lowStorageConfirmed,
                    allowNonMinimumDeviceObservation: request.allowNonMinimumDeviceObservation
                )
                if try benchmark.run(request).outcome != .passed {
                    failures += 1
                }
            }
            return ExecutionResult(
                message: "Warm class complete: \(iterations) cycles, \(failures) rejected.",
                reportPath: store.reportURL.path,
                shouldExit: true
            )

        case "--recover-allocation-probe":
            let recovered = try store.recoverAllocationHeartbeat()
            return ExecutionResult(
                message: "Recovered \(recovered) allocation-probe heartbeat.",
                reportPath: store.allocationHistoryURL.path,
                shouldExit: true
            )

        case "--allocation-probe":
            let loaded = try WholeMOVPlan.bundled()
            guard arguments.contains("--i-understand-jetsam-will-terminate") else {
                throw MeasurementError.unsafeProbeNotArmed
            }
            let device = DeviceMetadata.capture(
                minimumProductTypes: loaded.plan.minimumDevice.productTypes,
                minimumOSVersion: loaded.plan.minimumDevice.minimumOSVersion
            )
            guard !device.isSimulator,
                  device.isMinimumDeviceClass,
                  device.isMinimumOSVersion else {
                throw MeasurementError.minimumDeviceRequired(
                    "the destructive allocation probe runs only on an iPhone 12/A14 "
                        + "at iOS \(loaded.plan.minimumDevice.minimumOSVersion).x"
                )
            }
            try AllocationThresholdProbe.run(
                plan: loaded.plan.allocationProbe,
                store: store
            )
            return ExecutionResult(
                message: "Allocation probe unexpectedly returned without process termination.",
                reportPath: store.allocationHeartbeatURL.path,
                shouldExit: true
            )

        case "--cleanup":
            let stale = try workspace.reconcileTransientItems()
            try workspace.removeFixtures()
            return ExecutionResult(
                message: "Removed fixtures and \(stale) stale transient item(s). Reports were retained.",
                reportPath: store.reportURL.path,
                shouldExit: true
            )

        case "--print-cases":
            let loaded = try WholeMOVPlan.bundled()
            let cases = loaded.plan.boundaryCases.map(\.id).joined(separator: "\n")
            return ExecutionResult(
                message: cases,
                reportPath: store.reportURL.path,
                shouldExit: true
            )

        default:
            throw MeasurementError.invalidArguments("unknown action \(action)")
        }
    }

    nonisolated private static func smokePlan() -> WholeMOVPlan {
        let profile = WholeMOVPlan.Profile(
            id: "smoke-h264-320x180-1s-1mib",
            codec: "h264",
            profileLevel: "H264HighAutoLevel",
            width: 320,
            height: 180,
            frameRate: 15,
            durationTicks: 15,
            timescale: 15,
            presentedFrameCount: 15,
            averageBitRate: 500_000,
            targetBoundaryBytes: 1_048_576,
            sidecarCalibrationBytes: 65_536
        )
        return WholeMOVPlan(
            schemaVersion: 1,
            purpose: "Simulator smoke only",
            calibrationOnly: true,
            minimumDevice: .init(
                marketingName: "iPhone 12",
                chip: "A14",
                productTypes: ["iPhone13,1", "iPhone13,2", "iPhone13,3", "iPhone13,4"],
                minimumOSVersion: "17.0",
                osPolicy: "smoke"
            ),
            cyclesPerBoundaryClass: .init(cold: 1, warm: 1),
            boundaryDeltasBytes: [0],
            memorySampleIntervalMicroseconds: 1_000,
            harnessSafetyTimeoutSeconds: 30,
            allocationProbe: .init(runs: 1, chunkBytes: 1_048_576, heartbeatEveryChunks: 1),
            requiredThermalBands: ["nominal"],
            profiles: [profile],
            stressScenarios: [
                .init(
                    id: "simulator-smoke",
                    pressureBytes: 0,
                    requiresLowStorage: false,
                    appliesToMaximumBoundaryOnly: false
                )
            ]
        )
    }

    nonisolated private static func milliseconds(_ nanoseconds: UInt64?) -> String {
        guard let nanoseconds else { return "--" }
        return String(format: "%.2f", Double(nanoseconds) / 1_000_000)
    }
}

private struct ArgumentParser {
    let arguments: [String]

    init(_ arguments: [String]) {
        self.arguments = arguments
    }

    func value(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }

    func integer(_ flag: String) throws -> Int? {
        guard let raw = value(flag) else { return nil }
        guard let value = Int(raw) else {
            throw MeasurementError.invalidArguments("\(flag) requires an integer")
        }
        return value
    }

    func runRequest(
        defaultMode: MeasurementRunMode,
        defaultIteration: Int
    ) throws -> BenchmarkRunRequest {
        guard let caseID = value("--case") else {
            throw MeasurementError.invalidArguments("--case is required")
        }
        let mode: MeasurementRunMode
        if let rawMode = value("--mode") {
            guard let parsed = MeasurementRunMode(rawValue: rawMode) else {
                throw MeasurementError.invalidArguments("--mode must be cold, warm, or smoke")
            }
            mode = parsed
        } else {
            mode = defaultMode
        }
        return BenchmarkRunRequest(
            boundaryCaseID: caseID,
            mode: mode,
            iteration: try integer("--iteration") ?? defaultIteration,
            scenarioID: value("--scenario") ?? "baseline",
            expectedThermalState: value("--expected-thermal"),
            pressureBytes: try integer("--pressure-bytes") ?? 0,
            lowStorageConfirmed: arguments.contains("--low-storage-confirmed"),
            allowNonMinimumDeviceObservation: arguments.contains("--allow-nonminimum-observation")
        )
    }
}

enum AllocationThresholdProbe {
    static func run(
        plan: WholeMOVPlan.AllocationProbePlan,
        store: MeasurementStore
    ) throws -> Never {
        let runID = UUID()
        let warningMonitor = MemoryWarningMonitor()
        var allocations: [Data] = []
        var chunks = 0
        while true {
            var chunk = Data(count: plan.chunkBytes)
            chunk.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                for offset in stride(from: 0, to: raw.count, by: 4096) {
                    base.storeBytes(
                        of: UInt8(truncatingIfNeeded: chunks + offset / 4096),
                        toByteOffset: offset,
                        as: UInt8.self
                    )
                }
                if raw.count > 0 {
                    base.storeBytes(of: UInt8(0x5A), toByteOffset: raw.count - 1, as: UInt8.self)
                }
            }
            allocations.append(chunk)
            chunks += 1
            if chunks % max(plan.heartbeatEveryChunks, 1) == 0 {
                let heartbeat = AllocationProbeHeartbeat(
                    schemaVersion: 1,
                    runID: runID,
                    capturedAt: MeasurementDate.nowString(),
                    chunkBytes: plan.chunkBytes,
                    chunksTouched: chunks,
                    requestedBytes: UInt64(chunks) * UInt64(plan.chunkBytes),
                    physicalFootprintBytes: ProcessProbe.physicalFootprintBytes(),
                    availableMemoryBytes: ProcessProbe.availableMemoryBytes(),
                    memoryWarningCount: warningMonitor.count,
                    complete: false
                )
                try store.writeAllocationHeartbeat(heartbeat)
            }
            withExtendedLifetime(allocations) {}
        }
    }
}
