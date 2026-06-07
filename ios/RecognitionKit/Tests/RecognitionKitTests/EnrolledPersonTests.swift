import XCTest
@testable import RecognitionKit

/// Tests for `EnrolledPerson` aggregate accessors. `averageCaptureScore` is the People-list quality
/// readout: the mean of the person's *scored* captures, excluding the `-1` unknown/legacy sentinel.
final class EnrolledPersonTests: XCTestCase {

    /// A capture with a given score; embedding/pose/angles are irrelevant to the score aggregate.
    private func capture(score: Double) -> QualityCapture {
        QualityCapture(pose: "straight", embedding: Embedding(values: [Float](repeating: 0, count: 512)),
                       score: score, yaw: 0, pitch: 0)
    }

    private func person(scores: [Double]) -> EnrolledPerson {
        EnrolledPerson(name: "Test", captures: scores.map { capture(score: $0) })
    }

    func test_averageCaptureScore_meanOfScoredCaptures() {
        XCTAssertEqual(person(scores: [0.4, 0.6, 0.8]).averageCaptureScore ?? -1, 0.6, accuracy: 1e-9)
    }

    func test_averageCaptureScore_excludesNegativeOneSentinel() {
        // -1 means "no measurement", not zero: it must not drag the mean down. Mean here is of {0.6, 0.8}.
        let mean = person(scores: [0.6, -1, 0.8]).averageCaptureScore
        XCTAssertEqual(mean ?? -1, 0.7, accuracy: 1e-9)
    }

    func test_averageCaptureScore_nilWhenAllSentinel() {
        XCTAssertNil(person(scores: [-1, -1, -1]).averageCaptureScore,
                     "all-sentinel captures yield no aggregate (the UI renders this as --)")
    }

    func test_averageCaptureScore_nilWhenNoCaptures() {
        XCTAssertNil(person(scores: []).averageCaptureScore, "no captures yields no aggregate")
    }

    func test_averageCaptureScore_includesZeroScoredCapture() {
        // 0.0 is a real (very poor) measurement, not the -1 sentinel, so it IS folded into the mean.
        XCTAssertEqual(person(scores: [0.0, 0.8]).averageCaptureScore ?? -1, 0.4, accuracy: 1e-9)
    }
}
