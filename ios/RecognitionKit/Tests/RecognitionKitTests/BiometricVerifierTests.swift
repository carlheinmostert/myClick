import XCTest
@testable import RecognitionKit

/// Decision-logic coverage for human-in-the-loop biometric identity verification (ADR-0045,
/// issue #814, design spec `docs/design/biometric-identity-validation-spec.md`).
///
/// The contract under test is the one a school leans on when it vouches for a child:
///   * a fresh sample of the enrolled person VERIFIES;
///   * a sample of someone else is NOT CONFIRMED;
///   * the bar is INCLUSIVE and everything under it fails closed — never a false green;
///   * the verification bar is STRICTER than the recognition bar, so a score recognition would
///     happily accept is still not good enough to vouch with.
///
/// NOTE ON THE THRESHOLD. These tests pin their own `testThreshold` and never assert on
/// `BiometricVerifier.defaultVerificationThreshold`'s VALUE — that number is an explicitly
/// BENCH-GATED placeholder and retuning it on the bench must not break this suite. The only thing
/// asserted about the default is the INVARIANT that it is stricter than recognition, which is a
/// property of the design rather than of the calibration.
final class BiometricVerifierTests: XCTestCase {

    /// A clean, exactly-representable bar for the boundary cases. Independent of the shipped
    /// placeholder on purpose (see the note above).
    private static let testThreshold = 0.50

    // The probe is the first basis vector e0 = [1, 0, 0, ...]; a unit template
    // [c, sqrt(1-c^2), 0, ...] then has cosine == dot == c exactly, so a score can be pinned to a
    // hair above/below the bar independent of the normaliser. Same construction as `MatcherTests`.
    private func probeE0() -> Embedding {
        var v = [Float](repeating: 0, count: 512); v[0] = 1
        return try! Embedding(values: v)
    }

    /// A template whose cosine similarity to `probeE0()` is exactly `c` (for 0 <= c <= 1).
    private func templateWithCosine(_ c: Float) -> Embedding {
        var v = [Float](repeating: 0, count: 512)
        v[0] = c
        v[1] = (1 - c * c).squareRoot()
        return try! Embedding(values: v)
    }

    /// An enrolled person whose single enrolled capture sits at exactly cosine `c` from the probe.
    private func enrolled(_ name: String, cosine c: Float) -> EnrolledPerson {
        EnrolledPerson(name: name,
                       captures: [QualityCapture(pose: "straight", embedding: templateWithCosine(c),
                                                 score: -1, yaw: 0, pitch: 0)])
    }

    private func verifier() -> BiometricVerifier {
        BiometricVerifier(threshold: Self.testThreshold)
    }

    // MARK: - The two outcomes

    func test_freshSampleOfTheEnrolledPerson_verifies() {
        // A comfortable clear: the fresh sample is plainly the enrolled child.
        let d = verifier().verify(sample: probeE0(), against: enrolled("Sally", cosine: 0.80))
        XCTAssertEqual(d.outcome, .verified)
        XCTAssertTrue(d.isVerified)
        XCTAssertEqual(d.bucket, .high, "a comfortable clear is the 'matched to high confidence' case")
        XCTAssertEqual(d.confidence, 0.80, accuracy: 1e-5)
        XCTAssertEqual(d.threshold, Self.testThreshold, accuracy: 1e-9)
    }

    func test_sampleOfADifferentPerson_isNotConfirmed() {
        // A different child entirely: nowhere near the bar.
        let d = verifier().verify(sample: probeE0(), against: enrolled("Sally", cosine: 0.10))
        XCTAssertEqual(d.outcome, .notConfirmed)
        XCTAssertFalse(d.isVerified)
        XCTAssertEqual(d.bucket, .low)
    }

    // MARK: - The boundary (fail-closed)

    func test_exactlyAtThreshold_verifies_inclusiveBoundary() {
        // The verifier inherits `Matcher`'s inclusive `score >= threshold`; it must not silently
        // add a stricter `>` of its own. Locks the bar's meaning.
        let d = verifier().verify(sample: probeE0(), against: enrolled("Sally", cosine: 0.50))
        XCTAssertEqual(d.outcome, .verified, "the bar is inclusive: exactly at the bar verifies")
    }

    func test_justBelowThreshold_failsClosedToNotConfirmed() {
        // The spec's core promise: a borderline result fails closed, never a false green.
        let d = verifier().verify(sample: probeE0(), against: enrolled("Sally", cosine: 0.49))
        XCTAssertEqual(d.outcome, .notConfirmed, "a hair under the bar must fail closed")
        XCTAssertEqual(d.bucket, .medium, "a near-miss is borderline, not a clear no")
    }

    func test_borderlineAboveTheBar_verifiesButIsBucketedMedium() {
        // Cleared, but only just — recorded as marginal so the evidence view (#782) can tell a
        // comfortable vouch from a thin one.
        let d = verifier().verify(sample: probeE0(), against: enrolled("Sally", cosine: 0.52))
        XCTAssertEqual(d.outcome, .verified)
        XCTAssertEqual(d.bucket, .medium)
    }

    // MARK: - The architectural invariant: stricter than recognition

    func test_verificationBarIsStricterThanRecognition_defaultsInvariant() {
        // The design property, not the calibration: vouching must always cost more than recognising.
        // A bench retune may move the placeholder, but it may never drop it to or below the
        // recognition bar without this failing loudly.
        XCTAssertGreaterThan(BiometricVerifier.defaultVerificationThreshold,
                             Matcher.defaultThreshold,
                             "verification must be stricter than recognition: a false green vouches "
                             + "a wrong identity durably, a recognition miss only affects one photo")
    }

    func test_scoreRecognitionWouldAccept_isStillNotConfirmedForVerification() {
        // 0.48 clears the 0.47 recognition bar but not the 0.50 verification bar. The SAME sample
        // is "recognised" and yet "not confirmed" — which is the whole point of a separate bar.
        let sample = probeE0()
        let person = enrolled("Sally", cosine: 0.48)

        let recognised = Matcher(threshold: Matcher.defaultThreshold).match(sample, against: [person])
        XCTAssertTrue(recognised.isMatch, "precondition: 0.48 is a recognition match at the 0.47 bar")

        let d = verifier().verify(sample: sample, against: person)
        XCTAssertEqual(d.outcome, .notConfirmed,
                       "a score good enough to keep a face visible is not automatically good enough "
                       + "to vouch for an identity")
    }

    // MARK: - Degenerate input fails closed

    func test_personWithNoEnrolledCaptures_failsClosed() {
        // Nothing to compare against must never read as a pass. `Matcher` scores an empty capture
        // set with the -1 sentinel, which cannot clear any bar in [-1, 1].
        let empty = EnrolledPerson(name: "Sally", captures: [])
        let d = verifier().verify(sample: probeE0(), against: empty)
        XCTAssertEqual(d.outcome, .notConfirmed, "no enrolled fingerprint => nothing to vouch for")
        XCTAssertEqual(d.confidence, -1, accuracy: 1e-9)
        XCTAssertEqual(d.bucket, .low)
    }

    func test_bestEnrolledCaptureDecides_whenThePersonHasSeveral() {
        // The person's enrolled set is multi-angle; the sample only has to match ONE of them.
        let person = EnrolledPerson(name: "Sally", captures: [
            QualityCapture(pose: "left", embedding: templateWithCosine(0.10), score: -1, yaw: 0, pitch: 0),
            QualityCapture(pose: "straight", embedding: templateWithCosine(0.75), score: -1, yaw: 0, pitch: 0)
        ])
        let d = verifier().verify(sample: probeE0(), against: person)
        XCTAssertEqual(d.outcome, .verified)
        XCTAssertEqual(d.confidence, 0.75, accuracy: 1e-5, "the best enrolled capture carries the decision")
    }

    // MARK: - Confidence banding (what may be recorded)

    func test_confidenceBuckets_bandAroundTheBar() {
        let t = Self.testThreshold
        let m = BiometricVerifier.confidenceBandMargin
        XCTAssertEqual(BiometricVerifier.bucket(for: t + m, threshold: t), .high)
        XCTAssertEqual(BiometricVerifier.bucket(for: t + m + 0.2, threshold: t), .high)
        XCTAssertEqual(BiometricVerifier.bucket(for: t, threshold: t), .medium)
        XCTAssertEqual(BiometricVerifier.bucket(for: t - 0.01, threshold: t), .medium)
        XCTAssertEqual(BiometricVerifier.bucket(for: t - m - 0.01, threshold: t), .low)
        XCTAssertEqual(BiometricVerifier.bucket(for: -1, threshold: t), .low, "the empty sentinel bands low")
    }

    func test_outcomeAndBucket_wireVocabularyIsStable() {
        // These raw values are the wire contract with the metadata-only verification record
        // (migration 0080). A rename here silently breaks the RPC, so pin them.
        XCTAssertEqual(BiometricVerifier.Outcome.verified.rawValue, "verified")
        XCTAssertEqual(BiometricVerifier.Outcome.notConfirmed.rawValue, "not_confirmed")
        XCTAssertEqual(BiometricVerifier.ConfidenceBucket.high.rawValue, "high")
        XCTAssertEqual(BiometricVerifier.ConfidenceBucket.medium.rawValue, "medium")
        XCTAssertEqual(BiometricVerifier.ConfidenceBucket.low.rawValue, "low")
    }
}
