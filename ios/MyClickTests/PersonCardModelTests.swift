import XCTest
import RecognitionKit
@testable import MyClick

/// Tests for the person card's pure display logic (device-feedback item 8): the per-seat cell lookups
/// behind the stacked-peek contested cells, and the taught-aware capture-breakdown copy.
final class PersonCardModelTests: XCTestCase {

    private func embedding(_ seed: Float) -> Embedding {
        try! Embedding(values: [seed] + [Float](repeating: 0, count: 511))
    }

    private func sweep(pose: String, variant: String? = nil, score: Double = 0.7,
                       seed: Float = 0) -> QualityCapture {
        QualityCapture(pose: pose, embedding: embedding(seed), score: score, yaw: 0, pitch: 0,
                       variant: variant)
    }

    private func taught(pose: String, score: Double = 0.6, seed: Float = 1) -> QualityCapture {
        QualityCapture(pose: pose, embedding: embedding(seed), score: score, yaw: 0, pitch: 0,
                       isCorrection: true)
    }

    // MARK: - Seat lookups (the stacked-peek's data)

    func test_seatCapture_findsEachSeatIndependently() {
        let s = sweep(pose: "left", score: 0.9, seed: 1)
        let t = taught(pose: "left", score: 0.6, seed: 2)
        let captures = [s, t]
        XCTAssertEqual(PersonCardModel.seatCapture(in: captures, pose: "left", variant: nil,
                                                   isCorrection: false)?.id, s.id,
                       "the sweep seat is the sweep capture")
        XCTAssertEqual(PersonCardModel.seatCapture(in: captures, pose: "left", variant: nil,
                                                   isCorrection: true)?.id, t.id,
                       "the taught seat is the correction — even though it scores lower than the sweep")
    }

    func test_seatCapture_respectsVariantBoundaries() {
        // A taught capture (always variant nil) must never show up in an eyewear set's cells.
        let captures = [sweep(pose: "left", variant: "sunglasses", seed: 1),
                        taught(pose: "left", seed: 2)]
        XCTAssertNil(PersonCardModel.seatCapture(in: captures, pose: "left", variant: "sunglasses",
                                                 isCorrection: true),
                     "the sunglasses cell has no taught seat — corrections live on the bare set")
        XCTAssertNotNil(PersonCardModel.seatCapture(in: captures, pose: "left", variant: nil,
                                                    isCorrection: true))
    }

    func test_seatCapture_bestScoreWinsWithinASeat() {
        let worse = taught(pose: "down", score: 0.55, seed: 1)
        let better = taught(pose: "down", score: 0.8, seed: 2)
        let found = PersonCardModel.seatCapture(in: [worse, better], pose: "down", variant: nil,
                                                isCorrection: true)
        XCTAssertEqual(found?.id, better.id, "within a seat the best composite score is shown")
    }

    func test_isContested_onlyWhenBothSeatsHeld() {
        let s = sweep(pose: "left", seed: 1)
        let t = taught(pose: "left", seed: 2)
        XCTAssertTrue(PersonCardModel.isContested(in: [s, t], pose: "left", variant: nil))
        XCTAssertFalse(PersonCardModel.isContested(in: [s], pose: "left", variant: nil),
                       "a solo sweep cell is not contested")
        XCTAssertFalse(PersonCardModel.isContested(in: [t], pose: "left", variant: nil),
                       "a solo taught (empty-cell correction) is not contested — it looks like any cell")
    }

    // MARK: - Breakdown copy (taught count; item 8d)

    func test_captureBreakdown_appendsTaughtCountWhenNonzero() {
        let person = EnrolledPerson(name: "Test", captures: [
            sweep(pose: "straight"), sweep(pose: "left"),
            sweep(pose: "straight", variant: "reading glasses"),
            taught(pose: "down", seed: 1), taught(pose: "downLeft", seed: 2),
        ])
        XCTAssertEqual(PersonCardModel.captureBreakdown(person),
                       "bare 2 · reading glasses 1 · taught 2",
                       "set counts are sweep-only; corrections are counted once, under taught")
    }

    func test_captureBreakdown_noTaughtTailWhenZero() {
        let person = EnrolledPerson(name: "Test", captures: [
            sweep(pose: "straight"), sweep(pose: "straight", variant: "sunglasses"),
        ])
        XCTAssertEqual(PersonCardModel.captureBreakdown(person), "bare 1 · sunglasses 1",
                       "no taught tail when there are no corrections")
    }

    func test_showsBreakdown_forVariantsOrTaught_notForPlainBase() {
        let plain = EnrolledPerson(name: "P", captures: [sweep(pose: "straight")])
        XCTAssertFalse(PersonCardModel.showsBreakdown(plain),
                       "a base-only sweep-only person is fully described by the flat total")

        let withVariant = EnrolledPerson(name: "V", captures: [
            sweep(pose: "straight"), sweep(pose: "straight", variant: "sunglasses"),
        ])
        XCTAssertTrue(PersonCardModel.showsBreakdown(withVariant))

        let withTaught = EnrolledPerson(name: "T", captures: [
            sweep(pose: "straight"), taught(pose: "left"),
        ])
        XCTAssertTrue(PersonCardModel.showsBreakdown(withTaught),
                      "taught looks alone justify the breakdown — bare N · taught M")
    }
}
