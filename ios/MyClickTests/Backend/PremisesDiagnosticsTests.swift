#if MYCLICK_DEVELOPER
import XCTest
import CoreLocation
import RecognitionKit
@testable import MyClick

/// Tests for the DEV-ONLY premises/geofence diagnostic's new per-Click decrypt probe (the line that
/// isolates why an in-premises Click doesn't recognise: did its roster decrypt THROW under the
/// fail-closed per-Click contract, or was it simply not marked applicable here?).
///
/// Two contracts:
///   1. `BackendRosterProvider.runDecryptProbe` — reuses the REAL `resolveScope` for `applicable`, and
///      classifies an actual `decryptRoster` into `ok Np` / `empty` / `FAIL: <reason>`.
///   2. `PremisesDiagnosticsModel.render` — emits one `· <cid> applic=Y/N decrypt=...` line per entitled
///      Click (the line the on-device overlay shows).
///
/// Privacy: the probe and the line carry counts + a short error label + a 4-char Click id ONLY — never
/// key or template bytes. These tests assert exactly that shape.
final class PremisesDiagnosticsTests: XCTestCase {

    private let fixedNow = Date(timeIntervalSince1970: 1_000_000)

    /// A 2048-byte template blob (any valid embedding), so a decrypted person counts as "has a template".
    private func blob(seed: Float) -> Data {
        let values = (0..<Embedding.dimension).map { Float($0 % 5) + seed }
        return try! Embedding(values: values).blob
    }

    /// A neutral diagnostics snapshot carrying the given fix (the render's per-premises lines read it;
    /// the probe reads the coordinate it is passed directly, so this is just for the rendered output).
    private func snapshot(coordinate: GeoCoordinate?) -> CoreLocationProvider.DiagnosticsSnapshot {
        CoreLocationProvider.DiagnosticsSnapshot(
            authorizationStatus: .authorizedWhenInUse,
            accuracyAuthorization: .fullAccuracy,
            isUpdating: true,
            wantsUpdates: true,
            coordinate: coordinate,
            horizontalAccuracy: coordinate == nil ? nil : 10,
            fixAge: coordinate == nil ? nil : 1)
    }

    // MARK: - (1) runDecryptProbe — applicability + result classification

    func test_probe_ok_empty_and_fail_perClick() async {
        let okID = UUID()      // decrypts to two people, both with a template -> "ok 2p"
        let emptyID = UUID()   // decrypts to a person with NO template blobs -> "empty"
        let failID = UUID()    // throws -> "FAIL: <reason>"
        let entitled = [clickRow(okID), clickRow(emptyID), clickRow(failID)]

        let crypto = FakeDecrypt(perClick: [
            okID: .success([UUID(): [blob(seed: 1)], UUID(): [blob(seed: 2)]]),
            emptyID: .success([UUID(): []]),
            failID: .failure(FakeDecrypt.DecryptFailed()),
        ])

        // No premises for any Click ⇒ all unrestricted ⇒ all applicable, regardless of fix.
        let rows = await BackendRosterProvider.runDecryptProbe(
            entitled: entitled,
            premisesByClick: [:],
            premisesReadFailed: false,
            coordinate: nil,
            crypto: crypto,
            now: fixedNow)

        let byID = Dictionary(rows.map { ($0.clickID, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byID[okID]?.applicable, true)
        XCTAssertEqual(byID[okID]?.result, "ok 2p")
        XCTAssertEqual(byID[emptyID]?.result, "empty")
        XCTAssertEqual(byID[failID]?.applicable, true)
        XCTAssertEqual(byID[failID]?.result.hasPrefix("FAIL: "), true)
        // Privacy: the FAIL reason is a short label, never key/template bytes.
        XCTAssertLessThanOrEqual(byID[failID]!.result.count, 40)
    }

    func test_probe_applicability_matches_premisesGate() async {
        // An in-premises Click (fix inside its square) is applicable; an out-of-premises Click is not —
        // the SAME answer the production `resolveScope`/`currentRoster` path computes.
        let insideID = UUID()
        let outsideID = UUID()
        let entitled = [clickRow(insideID), clickRow(outsideID)]
        let premisesByClick: [UUID: [PremisesRow]] = [
            insideID: [permanentPremises(insideID)],   // square (0,0)-(10,10)
            outsideID: [permanentPremises(outsideID)],
        ]
        let crypto = FakeDecrypt(perClick: [
            insideID: .success([UUID(): [blob(seed: 1)]]),
            outsideID: .success([UUID(): [blob(seed: 1)]]),
        ])

        // A fix at (5,5) is inside BOTH squares — so both are applicable; flip one square away to assert
        // the negative. Use distinct polygons: keep `insideID` at (0,0)-(10,10), move `outsideID` far off.
        let farPremises: [UUID: [PremisesRow]] = [
            insideID: [permanentPremises(insideID, polygon: GeoJSONPolygon(
                coordinates: [[[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]]]))],
            outsideID: [permanentPremises(outsideID, polygon: GeoJSONPolygon(
                coordinates: [[[100, 100], [110, 100], [110, 110], [100, 110], [100, 100]]]))],
        ]
        _ = premisesByClick

        let rows = await BackendRosterProvider.runDecryptProbe(
            entitled: entitled,
            premisesByClick: farPremises,
            premisesReadFailed: false,
            coordinate: GeoCoordinate(longitude: 5, latitude: 5),
            crypto: crypto,
            now: fixedNow)

        let byID = Dictionary(rows.map { ($0.clickID, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byID[insideID]?.applicable, true, "fix is inside this Click's polygon")
        XCTAssertEqual(byID[outsideID]?.applicable, false, "fix is outside this Click's polygon")
    }

    func test_probe_premisesReadFailed_marks_none_applicable() async {
        // Fail-closed: a premises read failure marks NO Click applicable (matches `resolveScope`).
        let id = UUID()
        let rows = await BackendRosterProvider.runDecryptProbe(
            entitled: [clickRow(id)],
            premisesByClick: [:],
            premisesReadFailed: true,
            coordinate: GeoCoordinate(longitude: 5, latitude: 5),
            crypto: FakeDecrypt(perClick: [id: .success([UUID(): [blob(seed: 1)]])]),
            now: fixedNow)
        XCTAssertEqual(rows.first?.applicable, false)
        XCTAssertEqual(rows.first?.result, "ok 1p")  // the decrypt still runs; only applicability is closed
    }

    // MARK: - (2) render — the on-screen decrypt line per entitled Click

    @MainActor
    func test_render_emits_decrypt_line_per_entitled_click() {
        let okID = UUID()
        let failID = UUID()
        let clicks = [clickRow(okID), clickRow(failID)]
        let probe = [
            BackendRosterProvider.DecryptProbeRow(clickID: okID, applicable: true, result: "ok 1p"),
            BackendRosterProvider.DecryptProbeRow(clickID: failID, applicable: true, result: "FAIL: GroupKeyUnwrap"),
        ]

        let lines = PremisesDiagnosticsModel.render(
            snapshot: snapshot(coordinate: GeoCoordinate(longitude: 5, latitude: 5)),
            clicks: clicks,
            premises: nil,
            premisesFailed: false,
            probe: probe,
            outcome: .ready(contributing: []),
            contributing: [],
            now: fixedNow)

        let okShort = String(okID.uuidString.prefix(4))
        let failShort = String(failID.uuidString.prefix(4))
        XCTAssertTrue(lines.contains("· \(okShort) applic=Y decrypt=ok 1p"),
                      "expected the ok decrypt line; got:\n\(lines.joined(separator: "\n"))")
        XCTAssertTrue(lines.contains("· \(failShort) applic=Y decrypt=FAIL: GroupKeyUnwrap"),
                      "expected the FAIL decrypt line; got:\n\(lines.joined(separator: "\n"))")
    }

    @MainActor
    func test_render_pending_probe_shows_placeholder_line() {
        // Before the first (throttled) probe lands, the line shows a placeholder, never a crash.
        let id = UUID()
        let lines = PremisesDiagnosticsModel.render(
            snapshot: snapshot(coordinate: nil),
            clicks: [clickRow(id)],
            premises: nil,
            premisesFailed: false,
            probe: [],                       // probe not yet run
            outcome: .signedOut,
            contributing: [],
            now: fixedNow)
        let short = String(id.uuidString.prefix(4))
        XCTAssertTrue(lines.contains("· \(short) applic=? decrypt=…"),
                      "expected the pending placeholder; got:\n\(lines.joined(separator: "\n"))")
    }
}
#endif
