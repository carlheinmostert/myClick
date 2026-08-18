import CryptoKit
import Darwin
import Foundation
import os
import UIKit

enum MeasurementClock {
    static func nowNanoseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    static func elapsedNanoseconds(since start: UInt64) -> UInt64 {
        DispatchTime.now().uptimeNanoseconds &- start
    }
}

enum MeasurementHash {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum MeasurementDate {
    static func nowString() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }
}

enum ProcessProbe {
    static func physicalFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }

    static func availableMemoryBytes() -> UInt64? {
        let bytes = os_proc_available_memory()
        return bytes > 0 ? UInt64(bytes) : nil
    }

    static func thermalStateName() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func snapshot(phase: String) -> MemorySnapshot {
        MemorySnapshot(
            phase: phase,
            monotonicNanoseconds: MeasurementClock.nowNanoseconds(),
            physicalFootprintBytes: physicalFootprintBytes(),
            availableMemoryBytes: availableMemoryBytes(),
            thermalState: thermalStateName()
        )
    }
}

final class FootprintSampler {
    private let intervalMicroseconds: useconds_t
    private let queue = DispatchQueue(label: "camera.myclick.stream-measurement.footprint", qos: .userInitiated)
    private let lock = NSLock()
    private let stopped = DispatchSemaphore(value: 0)
    private var running = false
    private var peak: UInt64?
    private var samples = 0

    init(intervalMicroseconds: Int) {
        self.intervalMicroseconds = useconds_t(max(intervalMicroseconds, 250))
    }

    func start() {
        lock.lock()
        guard !running else {
            lock.unlock()
            return
        }
        running = true
        peak = ProcessProbe.physicalFootprintBytes()
        samples = peak == nil ? 0 : 1
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            while self.isRunning {
                if let value = ProcessProbe.physicalFootprintBytes() {
                    self.lock.lock()
                    self.samples += 1
                    if self.peak == nil || value > self.peak! {
                        self.peak = value
                    }
                    self.lock.unlock()
                }
                usleep(self.intervalMicroseconds)
            }
            self.stopped.signal()
        }
    }

    func stop() -> (peak: UInt64?, samples: Int) {
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        if wasRunning {
            _ = stopped.wait(timeout: .now() + 5)
        }
        lock.lock()
        defer { lock.unlock() }
        return (peak, samples)
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }
}

final class MemoryWarningMonitor {
    private let lock = NSLock()
    private var countStorage = 0
    private var token: NSObjectProtocol?

    init(center: NotificationCenter = .default) {
        token = center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.countStorage += 1
            self.lock.unlock()
        }
    }

    deinit {
        if let token {
            NotificationCenter.default.removeObserver(token)
        }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return countStorage
    }
}

enum DeviceMetadata {
    static func capture(
        minimumProductTypes: [String],
        minimumOSVersion: String
    ) -> DeviceSnapshot {
        let productType = machineIdentifier()
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        )
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        return DeviceSnapshot(
            marketingModel: UIDevice.current.model,
            productType: productType,
            operatingSystemVersion: osVersion,
            operatingSystemBuild: sysctlString("kern.osversion") ?? "unknown",
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            availableStorageBytes: values?.volumeAvailableCapacityForImportantUsage,
            isSimulator: ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] != nil,
            isMinimumDeviceClass: minimumProductTypes.contains(productType),
            isMinimumOSVersion: matchesMinimumOS(
                actual: osVersion,
                required: minimumOSVersion
            )
        )
    }

    private static func matchesMinimumOS(actual: String, required: String) -> Bool {
        let actualParts = actual.split(separator: ".").prefix(2).compactMap { Int($0) }
        let requiredParts = required.split(separator: ".").prefix(2).compactMap { Int($0) }
        return actualParts == requiredParts
    }

    private static func machineIdentifier() -> String {
        if let simulator = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulator
        }
        return sysctlString("hw.machine") ?? "unknown"
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return String(cString: value)
    }
}

struct PressureAllocation {
    private var bytes: Data

    init(byteCount: Int) {
        guard byteCount > 0 else {
            bytes = Data()
            return
        }
        bytes = Data(count: byteCount)
        bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            let page = 4096
            for offset in stride(from: 0, to: raw.count, by: page) {
                base.storeBytes(of: UInt8(truncatingIfNeeded: offset / page), toByteOffset: offset, as: UInt8.self)
            }
            if raw.count > 0 {
                base.storeBytes(of: UInt8(0xA5), toByteOffset: raw.count - 1, as: UInt8.self)
            }
        }
    }

    var count: Int { bytes.count }
}

struct CustodyWorkspace {
    let root: URL
    let fixtures: URL
    let transient: URL

    init(baseURL: URL? = nil) throws {
        let base: URL
        if let baseURL {
            base = baseURL
        } else {
            guard let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first else {
                throw MeasurementError.custody("Application Support is unavailable")
            }
            base = appSupport.appendingPathComponent("StreamVideoMeasurement", isDirectory: true)
        }
        root = base
        fixtures = base.appendingPathComponent("fixtures", isDirectory: true)
        transient = base.appendingPathComponent("transient", isDirectory: true)
        try Self.prepareDirectory(root)
        try Self.prepareDirectory(fixtures)
        try Self.prepareDirectory(transient)
    }

    func reconcileTransientItems() throws -> Int {
        let items = try FileManager.default.contentsOfDirectory(
            at: transient,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        for item in items {
            try FileManager.default.removeItem(at: item)
        }
        return items.count
    }

    func beginRun(_ runID: UUID) throws -> URL {
        let url = transient.appendingPathComponent(runID.uuidString.lowercased(), isDirectory: true)
        try Self.prepareDirectory(url)
        return url
    }

    func fixtureURL(caseID: String) -> URL {
        fixtures.appendingPathComponent(caseID).appendingPathExtension("mov")
    }

    func writeProtected(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        try Self.harden(url)
    }

    func hardenFixture(_ url: URL) throws {
        try Self.harden(url)
    }

    func removeRun(_ runURL: URL) throws {
        if FileManager.default.fileExists(atPath: runURL.path) {
            try FileManager.default.removeItem(at: runURL)
        }
    }

    func removeFixtures() throws {
        if FileManager.default.fileExists(atPath: fixtures.path) {
            try FileManager.default.removeItem(at: fixtures)
        }
        try Self.prepareDirectory(fixtures)
    }

    func evidence(
        fixtureURL: URL,
        ciphertextURL: URL,
        runURL: URL,
        staleItems: Int,
        clearOutputMaterialized: Bool
    ) -> CustodyEvidence {
        let residual = (try? FileManager.default.contentsOfDirectory(
            at: runURL,
            includingPropertiesForKeys: nil
        ).count) ?? 0
        return CustodyEvidence(
            workspaceProtection: Self.protection(root),
            fixtureProtection: Self.protection(fixtureURL),
            ciphertextProtection: Self.protection(ciphertextURL),
            workspaceExcludedFromBackup: Self.excludedFromBackup(root),
            fixtureExcludedFromBackup: Self.excludedFromBackup(fixtureURL),
            ciphertextExcludedFromBackup: Self.excludedFromBackup(ciphertextURL),
            ciphertextRemoved: !FileManager.default.fileExists(atPath: ciphertextURL.path),
            clearOutputMaterialized: clearOutputMaterialized,
            residualTransientItems: residual,
            reconciledStaleItemsAtLaunch: staleItems
        )
    }

    private static func prepareDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try harden(url)
    }

    private static func harden(_ url: URL) throws {
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
    }

    private static func protection(_ url: URL) -> String? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.protectionKey] as? FileProtectionType)?.rawValue
    }

    private static func excludedFromBackup(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? false
    }
}

final class MeasurementStore {
    struct RunJournal: Codable {
        let schemaVersion: Int
        let runID: UUID
        let boundaryCaseID: String
        let phase: String
        let updatedAt: String
        let footprintBytes: UInt64?
        let availableMemoryBytes: UInt64?
    }

    let reportDirectory: URL
    let reportURL: URL
    let incompleteURL: URL
    let journalURL: URL
    let allocationHeartbeatURL: URL
    let allocationHistoryURL: URL

    init(baseURL: URL? = nil) throws {
        let base: URL
        if let baseURL {
            base = baseURL
        } else {
            guard let documents = FileManager.default.urls(
                for: .documentDirectory,
                in: .userDomainMask
            ).first else {
                throw MeasurementError.custody("Documents is unavailable")
            }
            base = documents.appendingPathComponent("stream-video-measurement", isDirectory: true)
        }
        reportDirectory = base
        reportURL = base.appendingPathComponent("whole-mov-records.jsonl")
        incompleteURL = base.appendingPathComponent("incomplete-runs.jsonl")
        journalURL = base.appendingPathComponent("active-run.json")
        allocationHeartbeatURL = base.appendingPathComponent("allocation-probe-heartbeat.json")
        allocationHistoryURL = base.appendingPathComponent("allocation-probe-history.jsonl")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableBase = base
        try mutableBase.setResourceValues(values)
    }

    func append(_ record: WholeMOVMeasurementRecord) throws {
        let data = try JSONEncoder.sorted.encode(record)
        try appendLine(data, to: reportURL)
    }

    func writeJournal(runID: UUID, caseID: String, phase: String) throws {
        let journal = RunJournal(
            schemaVersion: 1,
            runID: runID,
            boundaryCaseID: caseID,
            phase: phase,
            updatedAt: MeasurementDate.nowString(),
            footprintBytes: ProcessProbe.physicalFootprintBytes(),
            availableMemoryBytes: ProcessProbe.availableMemoryBytes()
        )
        try JSONEncoder.sorted.encode(journal).write(
            to: journalURL,
            options: [.atomic, .completeFileProtection]
        )
    }

    func completeJournal() throws {
        if FileManager.default.fileExists(atPath: journalURL.path) {
            try FileManager.default.removeItem(at: journalURL)
        }
    }

    func recoverIncompleteJournal() throws -> Int {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return 0 }
        let data = try Data(contentsOf: journalURL)
        try appendLine(data, to: incompleteURL)
        try FileManager.default.removeItem(at: journalURL)
        return 1
    }

    func writeAllocationHeartbeat(_ heartbeat: AllocationProbeHeartbeat) throws {
        try JSONEncoder.sorted.encode(heartbeat).write(
            to: allocationHeartbeatURL,
            options: [.atomic, .completeFileProtection]
        )
    }

    func recoverAllocationHeartbeat() throws -> Int {
        guard FileManager.default.fileExists(atPath: allocationHeartbeatURL.path) else { return 0 }
        let data = try Data(contentsOf: allocationHeartbeatURL)
        try appendLine(data, to: allocationHistoryURL)
        try FileManager.default.removeItem(at: allocationHeartbeatURL)
        return 1
    }

    private func appendLine(_ data: Data, to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.write(contentsOf: Data([0x0A]))
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path
        )
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
