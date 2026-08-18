import Foundation

struct WholeMOVPlan: Codable, Equatable {
    struct MinimumDevice: Codable, Equatable {
        let marketingName: String
        let chip: String
        let productTypes: [String]
        let minimumOSVersion: String
        let osPolicy: String
    }

    struct Cycles: Codable, Equatable {
        let cold: Int
        let warm: Int
    }

    struct AllocationProbePlan: Codable, Equatable {
        let runs: Int
        let chunkBytes: Int
        let heartbeatEveryChunks: Int
    }

    struct Profile: Codable, Equatable {
        let id: String
        let codec: String
        let profileLevel: String
        let width: Int
        let height: Int
        let frameRate: Int
        let durationTicks: Int64
        let timescale: Int32
        let presentedFrameCount: Int
        let averageBitRate: Int
        let targetBoundaryBytes: Int
        let sidecarCalibrationBytes: Int

        var durationSeconds: Double {
            Double(durationTicks) / Double(timescale)
        }
    }

    struct StressScenario: Codable, Equatable {
        let id: String
        let pressureBytes: Int
        let requiresLowStorage: Bool
        let appliesToMaximumBoundaryOnly: Bool
    }

    let schemaVersion: Int
    let purpose: String
    let calibrationOnly: Bool
    let minimumDevice: MinimumDevice
    let cyclesPerBoundaryClass: Cycles
    let boundaryDeltasBytes: [Int]
    let memorySampleIntervalMicroseconds: Int
    let harnessSafetyTimeoutSeconds: Int
    let allocationProbe: AllocationProbePlan
    let requiredThermalBands: [String]
    let profiles: [Profile]
    let stressScenarios: [StressScenario]

    struct BoundaryCase: Equatable {
        let profile: Profile
        let deltaBytes: Int

        var id: String {
            "\(profile.id).boundary\(deltaBytes >= 0 ? "+" : "")\(deltaBytes)"
        }

        var encodedBytes: Int {
            profile.targetBoundaryBytes + deltaBytes
        }
    }

    var boundaryCases: [BoundaryCase] {
        profiles.flatMap { profile in
            boundaryDeltasBytes.map { BoundaryCase(profile: profile, deltaBytes: $0) }
        }
    }

    func boundaryCase(id: String) -> BoundaryCase? {
        boundaryCases.first { $0.id == id }
    }

    static func decode(_ data: Data) throws -> WholeMOVPlan {
        try JSONDecoder().decode(WholeMOVPlan.self, from: data)
    }

    static func bundled(in bundle: Bundle = .main) throws -> (plan: WholeMOVPlan, raw: Data) {
        guard let url = bundle.url(forResource: "whole-mov-gate", withExtension: "json") else {
            throw MeasurementError.missingPlan
        }
        let raw = try Data(contentsOf: url)
        return (try decode(raw), raw)
    }
}

enum MeasurementRunMode: String, Codable {
    case smoke
    case cold
    case warm
}

enum MeasurementOutcome: String, Codable {
    case passed
    case rejected
    case incomplete
}

struct MemorySnapshot: Codable, Equatable {
    let phase: String
    let monotonicNanoseconds: UInt64
    let physicalFootprintBytes: UInt64?
    let availableMemoryBytes: UInt64?
    let thermalState: String
}

struct OperationMeasurement: Codable, Equatable {
    let wallNanoseconds: UInt64
    let readWallNanoseconds: UInt64
    let cryptoWallNanoseconds: UInt64
    let writeWallNanoseconds: UInt64
    let baselineFootprintBytes: UInt64?
    let sampledPeakFootprintBytes: UInt64?
    let residentDeltaBytes: Int64?
    let sampleCount: Int
    let snapshots: [MemorySnapshot]
}

struct CustodyEvidence: Codable, Equatable {
    let workspaceProtection: String?
    let fixtureProtection: String?
    let ciphertextProtection: String?
    let workspaceExcludedFromBackup: Bool
    let fixtureExcludedFromBackup: Bool
    let ciphertextExcludedFromBackup: Bool
    let ciphertextRemoved: Bool
    let clearOutputMaterialized: Bool
    let residualTransientItems: Int
    let reconciledStaleItemsAtLaunch: Int
}

struct DeviceSnapshot: Codable, Equatable {
    let marketingModel: String
    let productType: String
    let operatingSystemVersion: String
    let operatingSystemBuild: String
    let physicalMemoryBytes: UInt64
    let availableStorageBytes: Int64?
    let isSimulator: Bool
    let isMinimumDeviceClass: Bool
    let isMinimumOSVersion: Bool
}

struct WholeMOVMeasurementRecord: Codable, Equatable {
    let schemaVersion: Int
    let runID: UUID
    let capturedAt: String
    let harnessRevision: String
    let buildConfiguration: String
    let planSHA256: String
    let boundaryCaseID: String
    let runMode: MeasurementRunMode
    let iteration: Int
    let scenarioID: String
    let expectedThermalState: String?
    let pressureBytes: Int
    let device: DeviceSnapshot
    let codec: String
    let profileLevel: String
    let width: Int
    let height: Int
    let durationTicks: Int64
    let timescale: Int32
    let presentedFrameCount: Int
    let encodedBytes: Int
    let sidecarBytes: Int
    let seal: OperationMeasurement?
    let open: OperationMeasurement?
    let sidecarSeal: OperationMeasurement?
    let sidecarOpen: OperationMeasurement?
    let memoryWarningCount: Int
    let malformedCiphertextRejected: Bool
    let plaintextDigestMatched: Bool
    let thermalStateMatched: Bool
    let lowStorageConditionObserved: Bool?
    let custody: CustodyEvidence
    let outcome: MeasurementOutcome
    let failure: String?
}

struct AllocationProbeHeartbeat: Codable, Equatable {
    let schemaVersion: Int
    let runID: UUID
    let capturedAt: String
    let chunkBytes: Int
    let chunksTouched: Int
    let requestedBytes: UInt64
    let physicalFootprintBytes: UInt64?
    let availableMemoryBytes: UInt64?
    let memoryWarningCount: Int
    let complete: Bool
}

enum MeasurementError: Error, CustomStringConvertible {
    case missingPlan
    case invalidArguments(String)
    case unsupportedCodec(String)
    case fixtureGeneration(String)
    case fixtureTooLarge(natural: Int, target: Int)
    case invalidMOVPadding(Int)
    case crypto(String)
    case custody(String)
    case minimumDeviceRequired(String)
    case unsafeProbeNotArmed

    var description: String {
        switch self {
        case .missingPlan:
            return "whole-mov-gate.json is missing from the benchmark bundle"
        case .invalidArguments(let detail):
            return "invalid arguments: \(detail)"
        case .unsupportedCodec(let codec):
            return "unsupported fixture codec: \(codec)"
        case .fixtureGeneration(let detail):
            return "fixture generation failed: \(detail)"
        case .fixtureTooLarge(let natural, let target):
            return "natural MOV is \(natural) bytes, larger than target \(target)"
        case .invalidMOVPadding(let count):
            return "MOV free-atom padding requires at least 8 bytes, got \(count)"
        case .crypto(let detail):
            return "CryptoKit measurement failed: \(detail)"
        case .custody(let detail):
            return "custody check failed: \(detail)"
        case .minimumDeviceRequired(let detail):
            return "minimum-device gate not met: \(detail)"
        case .unsafeProbeNotArmed:
            return "allocation probe requires the explicit destructive-probe arming token"
        }
    }
}
