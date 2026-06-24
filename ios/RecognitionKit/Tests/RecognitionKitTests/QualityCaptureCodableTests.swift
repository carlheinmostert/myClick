import XCTest
@testable import RecognitionKit

/// Decode-compat for the 2026-06-11 sidecar wave's `id` + `capturedAt` fields (ADR-0007 / PROTOCOL
/// §4.8). The load-bearing invariant: every roster shape that decoded before this wave KEEPS decoding —
/// a missing `id` mints a fresh one on decode, a missing `capturedAt` lands on the documented
/// `unknownCapturedAt` sentinel (never a fabricated "now"), and a modern roster round-trips both fields
/// byte-stably so the sidecar's 1:1 capture-id key survives re-saves.
final class QualityCaptureCodableTests: XCTestCase {

    /// A pre-sidecar-wave capture JSON: the post-#92/#164 shape (pose/embedding/score/yaw/pitch and the
    /// optional flags) with NO `id` and NO `capturedAt` keys — exactly what every persisted roster looked
    /// like before this wave.
    private func preWaveJSON(pose: String = "straight") -> Data {
        let values = (0..<Embedding.dimension).map { _ in Float(0.25) }
        let json: [String: Any] = [
            "pose": pose,
            "embedding": ["values": values],
            "score": 0.8,
            "yaw": 0.1,
            "pitch": -0.05
        ]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    func test_preWaveCapture_decodes_mintsIdAndSentinelDate() throws {
        let decoded = try JSONDecoder().decode(QualityCapture.self, from: preWaveJSON())
        XCTAssertEqual(decoded.pose, "straight", "the pre-wave fields decode unchanged")
        XCTAssertEqual(decoded.score, 0.8, accuracy: 1e-9)
        XCTAssertEqual(decoded.capturedAt, QualityCapture.unknownCapturedAt,
                       "a missing capturedAt lands on the documented sentinel, never a fabricated now")
        XCTAssertFalse(decoded.hasKnownCaptureDate, "the sentinel reads as 'date not recorded'")
    }

    func test_preWaveCapture_decodeMintsUniqueIds() throws {
        // Two decodes of the same pre-wave bytes mint DISTINCT ids: uniqueness is the requirement
        // (stability arrives with the first re-save, which persists the minted id).
        let a = try JSONDecoder().decode(QualityCapture.self, from: preWaveJSON())
        let b = try JSONDecoder().decode(QualityCapture.self, from: preWaveJSON())
        XCTAssertNotEqual(a.id, b.id, "decode-minted ids are unique per decode")
    }

    func test_modernCapture_roundTripsIdAndCapturedAt() throws {
        var v = [Float](repeating: 0, count: Embedding.dimension); v[0] = 1
        let when = Date(timeIntervalSince1970: 1_780_000_000)
        let original = QualityCapture(pose: "left", embedding: try Embedding(values: v), score: 0.9,
                                      yaw: -0.4, pitch: 0, variant: "sunglasses", occludesEyes: true,
                                      isCorrection: true, capturedAt: when)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(QualityCapture.self, from: data)
        XCTAssertEqual(decoded.id, original.id, "the capture id is stable across a save/load cycle")
        XCTAssertEqual(decoded.capturedAt.timeIntervalSince1970,
                       when.timeIntervalSince1970, accuracy: 0.001,
                       "capturedAt round-trips")
        XCTAssertEqual(decoded, original, "the full capture round-trips, id and date included")
        XCTAssertTrue(decoded.hasKnownCaptureDate)
    }

    func test_preWaveRoster_wholePersonDecodes() throws {
        // A whole pre-wave person (the [EnrolledPerson] roster shape) decodes — the array path the
        // RosterStore actually exercises.
        let values = (0..<Embedding.dimension).map { _ in Float(0.5) }
        let json: [[String: Any]] = [[
            "id": UUID().uuidString,
            "name": "Annie",
            "captures": [
                ["pose": "straight", "embedding": ["values": values], "score": 0.7, "yaw": 0, "pitch": 0],
                ["pose": "left", "embedding": ["values": values], "score": 0.6, "yaw": -0.4, "pitch": 0,
                 "variant": "reading glasses", "occludesEyes": false]
            ]
        ]]
        let data = try JSONSerialization.data(withJSONObject: json)
        let people = try JSONDecoder().decode([EnrolledPerson].self, from: data)
        XCTAssertEqual(people.first?.captures.count, 2, "pre-wave persisted rosters keep decoding")
        XCTAssertEqual(Set(people.first!.captures.map(\.id)).count, 2,
                       "every decoded capture carries a unique minted id")
        XCTAssertTrue(people.first!.captures.allSatisfy { !$0.hasKnownCaptureDate },
                      "pre-wave captures all carry the unknown-date sentinel")
    }

    func test_preWaveCapture_eyesAligned_decodesNil() throws {
        // A pre-#282 capture has no `eyesAligned` key -> decodes to nil (the honest "not recorded"), no migration.
        let decoded = try JSONDecoder().decode(QualityCapture.self, from: preWaveJSON())
        XCTAssertNil(decoded.eyesAligned, "absent eyesAligned decodes to nil")
    }

    func test_eyesAligned_roundTripsBothValues() throws {
        var v = [Float](repeating: 0, count: Embedding.dimension); v[0] = 1
        for value in [true, false] {
            let original = QualityCapture(pose: "straight", embedding: try Embedding(values: v), score: 0.8,
                                          yaw: 0, pitch: 0, eyesAligned: value)
            let decoded = try JSONDecoder().decode(QualityCapture.self,
                                                   from: try JSONEncoder().encode(original))
            XCTAssertEqual(decoded.eyesAligned, value, "eyesAligned round-trips \(value)")
        }
    }

    func test_eyesAligned_nil_omittedFromEncodedBytes() throws {
        // An unrecorded eyesAligned must NOT write the key, so a capture that never measured it stays
        // byte-identical to the pre-#282 shape (existing rosters unchanged).
        var v = [Float](repeating: 0, count: Embedding.dimension); v[0] = 1
        let capture = QualityCapture(pose: "straight", embedding: try Embedding(values: v), score: 0.8,
                                     yaw: 0, pitch: 0, eyesAligned: nil)
        let json = String(data: try JSONEncoder().encode(capture), encoding: .utf8)!
        XCTAssertFalse(json.contains("eyesAligned"), "nil eyesAligned writes no key")
    }

    func test_legacySentinelDate_isStableUnderReEncode() throws {
        // A sentinel-dated capture re-encodes and re-decodes to the SAME sentinel (no drift), so
        // "date not recorded" stays true across arbitrarily many save/load cycles.
        let decoded = try JSONDecoder().decode(QualityCapture.self, from: preWaveJSON())
        let again = try JSONDecoder().decode(QualityCapture.self,
                                             from: try JSONEncoder().encode(decoded))
        XCTAssertEqual(again.capturedAt, QualityCapture.unknownCapturedAt)
        XCTAssertEqual(again.id, decoded.id, "the minted id persists once encoded")
    }
}
