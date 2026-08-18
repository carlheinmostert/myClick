import AVFoundation
import XCTest
@testable import StreamVideoMeasurement

final class StreamVideoMeasurementTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("stream-video-measurement-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func test_protocolPlanDecodesAllBoundaryClassesWithoutClaimingProductionCaps() throws {
        let raw = try Data(contentsOf: sourcePlanURL("whole-mov-gate.json"))
        let plan = try WholeMOVPlan.decode(raw)

        XCTAssertTrue(plan.calibrationOnly)
        XCTAssertEqual(plan.minimumDevice.chip, "A14")
        XCTAssertTrue(plan.minimumDevice.productTypes.contains("iPhone13,2"))
        XCTAssertEqual(plan.minimumDevice.minimumOSVersion, "17.0")
        XCTAssertEqual(plan.cyclesPerBoundaryClass.cold, 100)
        XCTAssertEqual(plan.cyclesPerBoundaryClass.warm, 100)
        XCTAssertEqual(plan.boundaryDeltasBytes, [-1, 0, 1])
        XCTAssertEqual(plan.profiles.count, 3)
        XCTAssertEqual(plan.boundaryCases.count, 9)
        XCTAssertEqual(
            plan.boundaryCase(id: "h264-high-720p30-10s-16mib.boundary+1")?.encodedBytes,
            16_777_217
        )
    }

    func test_notificationExtensionPlanIsSeparateAndForbidsWholeMOVDecrypt() throws {
        let raw = try Data(contentsOf: sourcePlanURL("notification-extension-still-thumbnail.json"))
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: raw) as? [String: Any]
        )

        XCTAssertEqual(json["separateFromWholeMOVGate"] as? Bool, true)
        let rule = try XCTUnwrap(json["movingMediaRule"] as? String)
        XCTAssertTrue(rule.contains("never fetches or decrypts a MOV"))
        XCTAssertEqual(json["thumbnailMaxEdgePixels"] as? Int, 360)
    }

    func test_fixturePreparationProducesPlayableExactByteMOVAndProtectedWorkspace() throws {
        let plan = makeSmokePlan()
        let workspace = try CustodyWorkspace(baseURL: root.appendingPathComponent("custody"))

        let fixtures = try MOVFixtureGenerator.prepare(plan: plan, workspace: workspace)

        XCTAssertEqual(fixtures.count, 3)
        for fixture in fixtures {
            XCTAssertEqual(try MOVFixtureGenerator.fileSize(fixture.url), fixture.exactEncodedBytes)
            XCTAssertTrue(AVURLAsset(url: fixture.url).isPlayable)
            XCTAssertTrue(
                try fixture.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
                    ?? false
            )
        }
    }

    func test_wholeMOVRunRoundTripsFailsClosedAndLeavesNoTransientCleartext() throws {
        let plan = makeSmokePlan(boundaryDeltas: [0])
        let raw = try JSONEncoder().encode(plan)
        let workspace = try CustodyWorkspace(baseURL: root.appendingPathComponent("custody"))
        let store = try MeasurementStore(baseURL: root.appendingPathComponent("reports"))
        _ = try MOVFixtureGenerator.prepare(plan: plan, workspace: workspace)
        let benchmark = WholeMOVBenchmark(
            plan: plan,
            rawPlan: raw,
            workspace: workspace,
            store: store,
            harnessRevision: "unit-test",
            buildConfiguration: "Release"
        )

        let record = try benchmark.run(
            BenchmarkRunRequest(
                boundaryCaseID: plan.boundaryCases[0].id,
                mode: .smoke,
                iteration: 0,
                scenarioID: "unit",
                expectedThermalState: nil,
                pressureBytes: 1_048_576,
                lowStorageConfirmed: false,
                allowNonMinimumDeviceObservation: true
            )
        )

        XCTAssertEqual(record.outcome, .passed, record.failure ?? "")
        XCTAssertTrue(record.plaintextDigestMatched)
        XCTAssertTrue(record.malformedCiphertextRejected)
        XCTAssertEqual(record.memoryWarningCount, 0)
        XCTAssertGreaterThan(record.seal?.sampleCount ?? 0, 0)
        XCTAssertGreaterThan(record.open?.sampleCount ?? 0, 0)
        XCTAssertTrue(record.custody.ciphertextRemoved)
        XCTAssertFalse(record.custody.clearOutputMaterialized)
        XCTAssertEqual(record.custody.residualTransientItems, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.reportURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.journalURL.path))
    }

    func test_incompleteJournalIsRecoveredBeforeNextRun() throws {
        let store = try MeasurementStore(baseURL: root.appendingPathComponent("reports"))
        try store.writeJournal(runID: UUID(), caseID: "case", phase: "payload-open")

        XCTAssertEqual(try store.recoverIncompleteJournal(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.journalURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.incompleteURL.path))
        XCTAssertEqual(try store.recoverIncompleteJournal(), 0)
    }

    private func sourcePlanURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Plans")
            .appendingPathComponent(name)
    }

    private func makeSmokePlan(boundaryDeltas: [Int] = [-1, 0, 1]) -> WholeMOVPlan {
        let profile = WholeMOVPlan.Profile(
            id: "test-h264-160x90-1s-1mib",
            codec: "h264",
            profileLevel: "H264HighAutoLevel",
            width: 160,
            height: 90,
            frameRate: 15,
            durationTicks: 15,
            timescale: 15,
            presentedFrameCount: 15,
            averageBitRate: 350_000,
            targetBoundaryBytes: 1_048_576,
            sidecarCalibrationBytes: 32_768
        )
        return WholeMOVPlan(
            schemaVersion: 1,
            purpose: "Unit test",
            calibrationOnly: true,
            minimumDevice: .init(
                marketingName: "iPhone 12",
                chip: "A14",
                productTypes: ["iPhone13,1", "iPhone13,2", "iPhone13,3", "iPhone13,4"],
                minimumOSVersion: "17.0",
                osPolicy: "test"
            ),
            cyclesPerBoundaryClass: .init(cold: 1, warm: 1),
            boundaryDeltasBytes: boundaryDeltas,
            memorySampleIntervalMicroseconds: 500,
            harnessSafetyTimeoutSeconds: 30,
            allocationProbe: .init(runs: 1, chunkBytes: 1_048_576, heartbeatEveryChunks: 1),
            requiredThermalBands: ["nominal"],
            profiles: [profile],
            stressScenarios: [
                .init(
                    id: "unit",
                    pressureBytes: 0,
                    requiresLowStorage: false,
                    appliesToMaximumBoundaryOnly: false
                )
            ]
        )
    }
}
