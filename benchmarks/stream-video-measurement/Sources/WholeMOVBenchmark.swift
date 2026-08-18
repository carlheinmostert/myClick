import CryptoKit
import Foundation

struct BenchmarkRunRequest {
    let boundaryCaseID: String
    let mode: MeasurementRunMode
    let iteration: Int
    let scenarioID: String
    let expectedThermalState: String?
    let pressureBytes: Int
    let lowStorageConfirmed: Bool
    let allowNonMinimumDeviceObservation: Bool
}

final class WholeMOVBenchmark {
    private struct SealResult {
        let key: SymmetricKey
        let ciphertextURL: URL
        let ciphertext: Data
        let plaintextDigest: String
        let measurement: OperationMeasurement
    }

    private struct OpenResult {
        var plaintext: Data
        let digestMatched: Bool
        let measurement: OperationMeasurement
    }

    private let plan: WholeMOVPlan
    private let planSHA256: String
    private let workspace: CustodyWorkspace
    private let store: MeasurementStore
    private let device: DeviceSnapshot
    private let harnessRevision: String
    private let buildConfiguration: String

    init(
        plan: WholeMOVPlan,
        rawPlan: Data,
        workspace: CustodyWorkspace,
        store: MeasurementStore,
        harnessRevision: String,
        buildConfiguration: String
    ) {
        self.plan = plan
        planSHA256 = MeasurementHash.sha256Hex(rawPlan)
        self.workspace = workspace
        self.store = store
        device = DeviceMetadata.capture(
            minimumProductTypes: plan.minimumDevice.productTypes,
            minimumOSVersion: plan.minimumDevice.minimumOSVersion
        )
        self.harnessRevision = harnessRevision
        self.buildConfiguration = buildConfiguration
    }

    func run(_ request: BenchmarkRunRequest) throws -> WholeMOVMeasurementRecord {
        guard let boundary = plan.boundaryCase(id: request.boundaryCaseID) else {
            throw MeasurementError.invalidArguments("unknown boundary case \(request.boundaryCaseID)")
        }
        if !device.isSimulator,
           (!device.isMinimumDeviceClass || !device.isMinimumOSVersion),
           !request.allowNonMinimumDeviceObservation {
            throw MeasurementError.minimumDeviceRequired(
                "\(device.productType) on iOS \(device.operatingSystemVersion) is observational only; "
                    + "use an iPhone 12/A14 on iOS \(plan.minimumDevice.minimumOSVersion).x"
            )
        }

        let runID = UUID()
        let warningMonitor = MemoryWarningMonitor()
        let staleItems = try workspace.reconcileTransientItems()
        let recoveredJournals = try store.recoverIncompleteJournal()
        let runURL = try workspace.beginRun(runID)
        let payloadCiphertextURL = runURL.appendingPathComponent("payload.bin")
        let sidecarCiphertextURL = runURL.appendingPathComponent("sidecar.bin")
        let fixtureURL = workspace.fixtureURL(caseID: boundary.id)
        let capturedAt = MeasurementDate.nowString()
        var sealMeasurement: OperationMeasurement?
        var openMeasurement: OperationMeasurement?
        var sidecarSealMeasurement: OperationMeasurement?
        var sidecarOpenMeasurement: OperationMeasurement?
        var malformedRejected = false
        var digestMatched = false
        var failure: String?
        var outcome: MeasurementOutcome = .incomplete
        var protectionBeforeCleanup: String?
        var ciphertextExcludedBeforeCleanup = false
        let clearOutputMaterialized = false
        var pressure: PressureAllocation?
        var openedPayload = Data()
        var payloadCiphertext = Data()

        do {
            guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
                throw MeasurementError.fixtureGeneration(
                    "\(boundary.id) is missing; run --prepare-fixtures first"
                )
            }
            guard try MOVFixtureGenerator.fileSize(fixtureURL) == boundary.encodedBytes else {
                throw MeasurementError.fixtureGeneration(
                    "\(boundary.id) does not have exact boundary size \(boundary.encodedBytes)"
                )
            }
            if ProcessProbe.thermalStateName() == "critical" {
                throw MeasurementError.crypto("critical thermal state: run refused before plaintext read")
            }

            try store.writeJournal(runID: runID, caseID: boundary.id, phase: "pressure-allocation")
            pressure = PressureAllocation(byteCount: request.pressureBytes)
            guard pressure?.count == request.pressureBytes else {
                throw MeasurementError.crypto("pressure allocation did not materialise requested bytes")
            }

            try store.writeJournal(runID: runID, caseID: boundary.id, phase: "payload-seal")
            let payloadSeal = try measureSealFromFile(
                label: "payload-seal",
                inputURL: fixtureURL,
                outputURL: payloadCiphertextURL,
                retained: [],
                aad: Data("myclick.stream.measurement.payload.v1".utf8)
            )
            sealMeasurement = payloadSeal.measurement
            payloadCiphertext = payloadSeal.ciphertext
            protectionBeforeCleanup = Self.protection(payloadCiphertextURL)
            ciphertextExcludedBeforeCleanup = Self.excludedFromBackup(payloadCiphertextURL)

            try store.writeJournal(runID: runID, caseID: boundary.id, phase: "payload-open")
            var payloadOpen = try measureOpenFromFile(
                label: "payload-open",
                inputURL: payloadCiphertextURL,
                key: payloadSeal.key,
                expectedDigest: payloadSeal.plaintextDigest,
                retained: [],
                aad: Data("myclick.stream.measurement.payload.v1".utf8)
            )
            openMeasurement = payloadOpen.measurement
            digestMatched = payloadOpen.digestMatched
            openedPayload = payloadOpen.plaintext
            payloadOpen.plaintext.removeAll(keepingCapacity: false)

            try store.writeJournal(runID: runID, caseID: boundary.id, phase: "malformed-open")
            malformedRejected = malformedCiphertextFailsClosed(
                ciphertext: payloadCiphertext,
                key: payloadSeal.key,
                aad: Data("myclick.stream.measurement.payload.v1".utf8)
            )

            try store.writeJournal(runID: runID, caseID: boundary.id, phase: "sidecar-seal")
            var sidecar = deterministicBytes(
                count: boundary.profile.sidecarCalibrationBytes,
                seed: UInt64(boundary.profile.presentedFrameCount)
            )
            let sidecarSeal = try measureSealFromBuffer(
                label: "sidecar-seal",
                plaintext: sidecar,
                outputURL: sidecarCiphertextURL,
                retained: [payloadCiphertext],
                aad: Data("myclick.stream.measurement.sidecar.v1".utf8)
            )
            sidecarSealMeasurement = sidecarSeal.measurement

            try store.writeJournal(runID: runID, caseID: boundary.id, phase: "sidecar-open")
            var sidecarOpen = try measureOpenFromFile(
                label: "sidecar-open",
                inputURL: sidecarCiphertextURL,
                key: sidecarSeal.key,
                expectedDigest: sidecarSeal.plaintextDigest,
                retained: [openedPayload],
                aad: Data("myclick.stream.measurement.sidecar.v1".utf8)
            )
            sidecarOpenMeasurement = sidecarOpen.measurement
            digestMatched = digestMatched && sidecarOpen.digestMatched

            zero(&sidecar)
            zero(&sidecarOpen.plaintext)
            zero(&openedPayload)
            zero(&payloadCiphertext)
            try FileManager.default.removeItem(at: payloadCiphertextURL)
            try FileManager.default.removeItem(at: sidecarCiphertextURL)
            outcome = digestMatched && malformedRejected && warningMonitor.count == 0 ? .passed : .rejected
            try store.completeJournal()
        } catch {
            failure = String(describing: error)
            outcome = .rejected
            zero(&openedPayload)
            zero(&payloadCiphertext)
            try? FileManager.default.removeItem(at: payloadCiphertextURL)
            try? FileManager.default.removeItem(at: sidecarCiphertextURL)
            try? store.completeJournal()
        }

        pressure = nil
        let evidenceBeforeRunRemoval = workspace.evidence(
            fixtureURL: fixtureURL,
            ciphertextURL: payloadCiphertextURL,
            runURL: runURL,
            staleItems: staleItems,
            clearOutputMaterialized: clearOutputMaterialized
        )
        try? workspace.removeRun(runURL)
        let custody = CustodyEvidence(
            workspaceProtection: evidenceBeforeRunRemoval.workspaceProtection,
            fixtureProtection: evidenceBeforeRunRemoval.fixtureProtection,
            ciphertextProtection: protectionBeforeCleanup,
            workspaceExcludedFromBackup: evidenceBeforeRunRemoval.workspaceExcludedFromBackup,
            fixtureExcludedFromBackup: evidenceBeforeRunRemoval.fixtureExcludedFromBackup,
            ciphertextExcludedFromBackup: ciphertextExcludedBeforeCleanup,
            ciphertextRemoved: !FileManager.default.fileExists(atPath: payloadCiphertextURL.path)
                && !FileManager.default.fileExists(atPath: sidecarCiphertextURL.path),
            clearOutputMaterialized: clearOutputMaterialized,
            residualTransientItems: (try? FileManager.default.contentsOfDirectory(
                at: workspace.transient,
                includingPropertiesForKeys: nil
            ).count) ?? 0,
            reconciledStaleItemsAtLaunch: staleItems + recoveredJournals
        )

        let thermalMatched = request.expectedThermalState.map { expected in
            let seen = ([sealMeasurement, openMeasurement, sidecarSealMeasurement, sidecarOpenMeasurement]
                .compactMap { $0 }
                .flatMap(\.snapshots)
                .map(\.thermalState))
            return !seen.isEmpty && seen.allSatisfy { $0 == expected }
        } ?? true
        if !thermalMatched, outcome == .passed {
            outcome = .rejected
            failure = "expected thermal state was not observed for the complete operation"
        }
        if !custody.ciphertextRemoved || custody.clearOutputMaterialized || custody.residualTransientItems != 0 {
            outcome = .rejected
            failure = failure ?? "temp-custody cleanup did not reconcile to empty"
        }

        let lowStorageObserved: Bool? = request.scenarioID == "low-storage"
            ? request.lowStorageConfirmed
            : nil
        if request.scenarioID == "low-storage", request.lowStorageConfirmed == false {
            outcome = .rejected
            failure = failure ?? "low-storage scenario was not explicitly confirmed"
        }

        let record = WholeMOVMeasurementRecord(
            schemaVersion: 1,
            runID: runID,
            capturedAt: capturedAt,
            harnessRevision: harnessRevision,
            buildConfiguration: buildConfiguration,
            planSHA256: planSHA256,
            boundaryCaseID: boundary.id,
            runMode: request.mode,
            iteration: request.iteration,
            scenarioID: request.scenarioID,
            expectedThermalState: request.expectedThermalState,
            pressureBytes: request.pressureBytes,
            device: device,
            codec: boundary.profile.codec,
            profileLevel: boundary.profile.profileLevel,
            width: boundary.profile.width,
            height: boundary.profile.height,
            durationTicks: boundary.profile.durationTicks,
            timescale: boundary.profile.timescale,
            presentedFrameCount: boundary.profile.presentedFrameCount,
            encodedBytes: boundary.encodedBytes,
            sidecarBytes: boundary.profile.sidecarCalibrationBytes,
            seal: sealMeasurement,
            open: openMeasurement,
            sidecarSeal: sidecarSealMeasurement,
            sidecarOpen: sidecarOpenMeasurement,
            memoryWarningCount: warningMonitor.count,
            malformedCiphertextRejected: malformedRejected,
            plaintextDigestMatched: digestMatched,
            thermalStateMatched: thermalMatched,
            lowStorageConditionObserved: lowStorageObserved,
            custody: custody,
            outcome: outcome,
            failure: failure
        )
        try store.append(record)
        return record
    }

    private func measureSealFromFile(
        label: String,
        inputURL: URL,
        outputURL: URL,
        retained: [Data],
        aad: Data
    ) throws -> SealResult {
        let baseline = ProcessProbe.physicalFootprintBytes()
        var snapshots = [ProcessProbe.snapshot(phase: "\(label).before-read")]
        let sampler = FootprintSampler(intervalMicroseconds: plan.memorySampleIntervalMicroseconds)
        sampler.start()
        let totalStart = MeasurementClock.nowNanoseconds()

        let readStart = MeasurementClock.nowNanoseconds()
        var plaintext = try Data(contentsOf: inputURL, options: [.uncached])
        let readTime = MeasurementClock.elapsedNanoseconds(since: readStart)
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).after-read"))

        let digest = MeasurementHash.sha256Hex(plaintext)
        let key = SymmetricKey(size: .bits256)
        let cryptoStart = MeasurementClock.nowNanoseconds()
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = box.combined else {
            throw MeasurementError.crypto("AES.GCM returned no combined payload")
        }
        let cryptoTime = MeasurementClock.elapsedNanoseconds(since: cryptoStart)
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).after-crypto"))

        let writeStart = MeasurementClock.nowNanoseconds()
        try workspace.writeProtected(combined, to: outputURL)
        let writeTime = MeasurementClock.elapsedNanoseconds(since: writeStart)
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).after-write"))
        withExtendedLifetime(retained) {}
        withExtendedLifetime(plaintext) {}
        withExtendedLifetime(combined) {}
        let totalTime = MeasurementClock.elapsedNanoseconds(since: totalStart)
        let sampled = sampler.stop()
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).released"))
        zero(&plaintext)
        return SealResult(
            key: key,
            ciphertextURL: outputURL,
            ciphertext: combined,
            plaintextDigest: digest,
            measurement: operation(
                total: totalTime,
                read: readTime,
                crypto: cryptoTime,
                write: writeTime,
                baseline: baseline,
                sampled: sampled,
                snapshots: snapshots
            )
        )
    }

    private func measureSealFromBuffer(
        label: String,
        plaintext: Data,
        outputURL: URL,
        retained: [Data],
        aad: Data
    ) throws -> SealResult {
        let baseline = ProcessProbe.physicalFootprintBytes()
        var snapshots = [ProcessProbe.snapshot(phase: "\(label).before-crypto")]
        let sampler = FootprintSampler(intervalMicroseconds: plan.memorySampleIntervalMicroseconds)
        sampler.start()
        let totalStart = MeasurementClock.nowNanoseconds()
        let digest = MeasurementHash.sha256Hex(plaintext)
        let key = SymmetricKey(size: .bits256)
        let cryptoStart = MeasurementClock.nowNanoseconds()
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = box.combined else {
            throw MeasurementError.crypto("AES.GCM returned no combined sidecar")
        }
        let cryptoTime = MeasurementClock.elapsedNanoseconds(since: cryptoStart)
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).after-crypto"))
        let writeStart = MeasurementClock.nowNanoseconds()
        try workspace.writeProtected(combined, to: outputURL)
        let writeTime = MeasurementClock.elapsedNanoseconds(since: writeStart)
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).after-write"))
        withExtendedLifetime(retained) {}
        withExtendedLifetime(plaintext) {}
        withExtendedLifetime(combined) {}
        let totalTime = MeasurementClock.elapsedNanoseconds(since: totalStart)
        let sampled = sampler.stop()
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).released"))
        return SealResult(
            key: key,
            ciphertextURL: outputURL,
            ciphertext: combined,
            plaintextDigest: digest,
            measurement: operation(
                total: totalTime,
                read: 0,
                crypto: cryptoTime,
                write: writeTime,
                baseline: baseline,
                sampled: sampled,
                snapshots: snapshots
            )
        )
    }

    private func measureOpenFromFile(
        label: String,
        inputURL: URL,
        key: SymmetricKey,
        expectedDigest: String,
        retained: [Data],
        aad: Data
    ) throws -> OpenResult {
        let baseline = ProcessProbe.physicalFootprintBytes()
        var snapshots = [ProcessProbe.snapshot(phase: "\(label).before-read")]
        let sampler = FootprintSampler(intervalMicroseconds: plan.memorySampleIntervalMicroseconds)
        sampler.start()
        let totalStart = MeasurementClock.nowNanoseconds()

        let readStart = MeasurementClock.nowNanoseconds()
        var ciphertext = try Data(contentsOf: inputURL, options: [.uncached])
        let readTime = MeasurementClock.elapsedNanoseconds(since: readStart)
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).after-read"))

        let cryptoStart = MeasurementClock.nowNanoseconds()
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        let plaintext = try AES.GCM.open(box, using: key, authenticating: aad)
        let cryptoTime = MeasurementClock.elapsedNanoseconds(since: cryptoStart)
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).after-crypto"))
        let matched = MeasurementHash.sha256Hex(plaintext) == expectedDigest
        withExtendedLifetime(retained) {}
        withExtendedLifetime(ciphertext) {}
        withExtendedLifetime(plaintext) {}
        let totalTime = MeasurementClock.elapsedNanoseconds(since: totalStart)
        let sampled = sampler.stop()
        snapshots.append(ProcessProbe.snapshot(phase: "\(label).released"))
        zero(&ciphertext)
        return OpenResult(
            plaintext: plaintext,
            digestMatched: matched,
            measurement: operation(
                total: totalTime,
                read: readTime,
                crypto: cryptoTime,
                write: 0,
                baseline: baseline,
                sampled: sampled,
                snapshots: snapshots
            )
        )
    }

    private func malformedCiphertextFailsClosed(
        ciphertext: Data,
        key: SymmetricKey,
        aad: Data
    ) -> Bool {
        guard !ciphertext.isEmpty else { return false }
        var malformed = ciphertext
        malformed[malformed.index(before: malformed.endIndex)] ^= 0x01
        do {
            let box = try AES.GCM.SealedBox(combined: malformed)
            _ = try AES.GCM.open(box, using: key, authenticating: aad)
            zero(&malformed)
            return false
        } catch {
            zero(&malformed)
            return true
        }
    }

    private func operation(
        total: UInt64,
        read: UInt64,
        crypto: UInt64,
        write: UInt64,
        baseline: UInt64?,
        sampled: (peak: UInt64?, samples: Int),
        snapshots: [MemorySnapshot]
    ) -> OperationMeasurement {
        let delta: Int64?
        if let baseline, let peak = sampled.peak {
            delta = Int64(peak) - Int64(baseline)
        } else {
            delta = nil
        }
        return OperationMeasurement(
            wallNanoseconds: total,
            readWallNanoseconds: read,
            cryptoWallNanoseconds: crypto,
            writeWallNanoseconds: write,
            baselineFootprintBytes: baseline,
            sampledPeakFootprintBytes: sampled.peak,
            residentDeltaBytes: delta,
            sampleCount: sampled.samples,
            snapshots: snapshots
        )
    }

    private func deterministicBytes(count: Int, seed: UInt64) -> Data {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var state = seed ^ 0x9E37_79B9_7F4A_7C15
            for index in stride(from: 0, to: count, by: 4096) {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                base[index] = UInt8(truncatingIfNeeded: state)
            }
            base[count - 1] = UInt8(truncatingIfNeeded: state >> 8)
        }
        return data
    }

    private func zero(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.resetBytes(in: 0..<data.count)
        data.removeAll(keepingCapacity: false)
    }

    private static func protection(_ url: URL) -> String? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.protectionKey] as? FileProtectionType)?.rawValue
    }

    private static func excludedFromBackup(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? false
    }
}
