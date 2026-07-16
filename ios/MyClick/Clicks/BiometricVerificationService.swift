import CoreGraphics
import Foundation
import RecognitionKit
import os

/// The seam that yields the locally-held enrolled person to compare a fresh sample against.
///
/// Narrow on purpose: the verification flow needs exactly "give me the enrolled fingerprint for
/// this person id" and nothing else, so it is unit-testable with a fake instead of a real
/// `RosterStore` (mirrors `ClicksReadApi` / `InvitesApi`). Deliberately NOT `Sendable`:
/// `RosterStore` is a queue-synchronised class, and the verification flow touches it from one
/// place only.
protocol EnrolledPersonLookup {
    /// The enrolled person held on THIS device for `id`, or `nil` if this device does not hold
    /// their fingerprint. `nil` must always fail closed — never treat it as "verified".
    func enrolledPerson(id: UUID) -> EnrolledPerson?
}

extension RosterStore: EnrolledPersonLookup {
    /// The roster is already decrypted in memory (the store owns the at-rest crypto), so this is
    /// the plain lookup. Verification adds NO new decryption capability — an admin who can run
    /// recognition can already open these embeddings; that is precisely why verification grants no
    /// power they did not already have (ADR-0045).
    func enrolledPerson(id: UUID) -> EnrolledPerson? { all().first { $0.id == id } }
}

/// Human-in-the-loop biometric identity verification — the device-side orchestration (ADR-0045,
/// issue #814, design spec `docs/design/biometric-identity-validation-spec.md`, slice 797-1).
///
/// An admin confirms that the enrolled fingerprint labelled "Sally" really is Sally by supplying a
/// FRESH sample — the school's file photo of the child, or the live child. This type runs the
/// comparison **on this device**, hands back verified / not-confirmed, and files a metadata-only
/// receipt. The enrolled face is never shown to anyone; the sample never leaves the device.
///
/// **Why this is safe to offer at all.** It reuses the recognition capability an admin already
/// has. A Click member's device already decrypts roster embeddings to run recognition — that is
/// how a photographer who is not the guardian still recognises the kids. So verification grants an
/// admin **no power they did not already hold**; it points the existing capability at a new
/// question. And it structurally cannot leak the enrolled face, because it never renders one:
/// fingerprints go in, a yes/no comes out.
///
/// **The order of operations is the privacy design.** Compare first, record second, and record
/// only the verdict. The server is a receipt desk — it holds no key, so it could not re-run this
/// comparison even if asked.
struct BiometricVerificationService {

    private static let log = Logger(subsystem: "backend.myclick", category: "BiometricVerification")

    /// What one verification attempt concluded.
    ///
    /// Note the split: only `verified` / `notConfirmed` are real DECISIONS about the child, and
    /// only those are ever recorded. The rest are "we could not run the check" states — a missing
    /// face or an ambiguous frame is a fact about the PHOTO, not about Sally, and filing it as a
    /// `not_confirmed` would smear a child with a receipt that says something we never actually
    /// determined. So they return without writing anything.
    enum Outcome: Equatable {
        /// The sample cleared the strict verification bar. Copy: "matched to high confidence".
        case verified(confidence: Double, bucket: BiometricVerifier.ConfidenceBucket)
        /// The fail-closed verdict. Copy: "not confirmed" — never "failed", never "not Sally".
        case notConfirmed(confidence: Double, bucket: BiometricVerifier.ConfidenceBucket)
        /// No face found in the sample. Nothing recorded.
        case noFaceInSample
        /// More than one face in the sample, so we cannot tell WHICH one we would be vouching for.
        /// Fail closed rather than guess (picking the biggest face is exactly how you vouch for the
        /// wrong child). Nothing recorded.
        case ambiguousSample(faceCount: Int)
        /// A face was found but could not be aligned/embedded — too small, too blurred, too turned.
        /// Nothing recorded.
        case sampleTooPoor
        /// This device does not hold that person's enrolled fingerprint, so there is nothing to
        /// compare against. Fail closed. Nothing recorded.
        case personNotEnrolledLocally
    }

    // MARK: - Dependencies

    private let detector: any FaceDetecting
    private let embedder: any FaceEmbedding
    private let verifier: BiometricVerifier
    private let roster: any EnrolledPersonLookup
    private let api: any BiometricVerificationApi

    /// TEST-ONLY hook, invoked with the working buffer after it has been scrubbed, so a test can
    /// assert the zeroing actually ran (mirrors `EnrolmentBackendWriter.onTemplatesZeroed`).
    /// `nil` in production.
    private let onSampleZeroed: (([Float]) -> Void)?

    init(detector: any FaceDetecting = FaceDetector(),
         embedder: any FaceEmbedding = FaceEmbedder(),
         verifier: BiometricVerifier = BiometricVerifier(),
         roster: any EnrolledPersonLookup,
         api: any BiometricVerificationApi,
         onSampleZeroed: (([Float]) -> Void)? = nil) {
        self.detector = detector
        self.embedder = embedder
        self.verifier = verifier
        self.roster = roster
        self.api = api
        self.onSampleZeroed = onSampleZeroed
    }

    // MARK: - The flow

    /// Compare a fresh `sample` against `personID`'s enrolled fingerprint on THIS device, then file
    /// the metadata-only receipt under `clickID`.
    ///
    /// **The sample is ephemeral.** Its embedding is a function-local: never stored, never cached,
    /// never logged, never uploaded — it dies with this call. The working vector is explicitly
    /// zeroed on EVERY exit path, and `MobileFaceNetEmbedder` separately zeroes its own internal
    /// float buffer the moment it packs the vector. No new persistent biometric is created — the
    /// same discipline already applied to unconsented faces on the recognition path.
    ///
    /// **Throws only on the record write.** Every pre-flight problem is a returned `Outcome`
    /// (a user-actionable state, not an error). A failed receipt write, by contrast, is a
    /// load-bearing failure and fails loud rather than silently pretending the vouch was filed.
    /// Retry with the SAME `verificationID` — the RPC is idempotent on it, so a retry can never
    /// double-vouch.
    ///
    /// - Parameter verificationID: the client-owned receipt id. Hold it across retries.
    func verifyAndRecord(sample: CGImage,
                         personID: UUID,
                         clickID: UUID,
                         verificationID: UUID = UUID()) async throws -> Outcome {
        // The one mutable copy of the sample's biometric we hold. Zeroed on EVERY exit path,
        // including the throwing one — for a face we are only borrowing, this buffer is the only
        // place it materialises under our control.
        var sampleVector: [Float] = []
        defer {
            for i in sampleVector.indices { sampleVector[i] = 0 }
            onSampleZeroed?(sampleVector)
            sampleVector.removeAll(keepingCapacity: false)
        }

        // 1. The enrolled side must exist locally BEFORE we embed anything. If this device does
        //    not hold the fingerprint there is nothing to compare against, and we should not
        //    compute a stranger's embedding for no reason.
        guard let person = roster.enrolledPerson(id: personID) else {
            Self.log.error("verify: person \(personID, privacy: .public) is not enrolled on this device")
            return .personNotEnrolledLocally
        }

        // 2. Locate the face in the fresh sample. A detector failure fails closed (never a green).
        let faces: [FaceBox]
        do {
            faces = try detector.detectFaces(in: sample)
        } catch {
            Self.log.error("verify: detector failed: \(String(describing: error), privacy: .public)")
            return .sampleTooPoor
        }
        guard !faces.isEmpty else { return .noFaceInSample }
        guard faces.count == 1 else {
            // Ambiguity is a refusal, not a heuristic. With two faces in frame we cannot say which
            // one we would be vouching for, and guessing is precisely how a wrong child gets a
            // green tick. Ask for a cleaner sample instead.
            return .ambiguousSample(faceCount: faces.count)
        }

        // 3. Align + embed in the SAME canonical space enrolment and recognition use — one space,
        //    or the cosine means nothing.
        guard let aligned = FaceAlignment.alignedCrop(sample, faces[0]),
              let sampleEmbedding = try? embedder.embed(face: aligned) else {
            return .sampleTooPoor
        }
        // Our scrubbable working copy of the borrowed biometric (the `defer` above owns its death).
        sampleVector = sampleEmbedding.values

        // 4. Decide — on THIS device, against the strict verification bar. The server is never
        //    involved and could not be: it holds no key.
        let decision = verifier.verify(sample: sampleEmbedding, against: person)

        // 5. File the receipt: the verdict and a COARSE band, and nothing else. No image, no
        //    sample, no embedding, no raw score.
        try await api.recordBiometricVerification(
            verificationID: verificationID,
            personID: personID,
            clickID: clickID,
            decision: decision.outcome == .verified ? .verified : .notConfirmed,
            confidenceBucket: Self.wireBucket(decision.bucket))

        Self.log.info("verify: person \(personID, privacy: .public) -> \(decision.outcome.rawValue, privacy: .public)")

        return decision.outcome == .verified
            ? .verified(confidence: decision.confidence, bucket: decision.bucket)
            : .notConfirmed(confidence: decision.confidence, bucket: decision.bucket)
    }

    /// Map the device-side band onto the wire vocabulary. Two enums rather than one shared type
    /// because RecognitionKit must not depend on the backend layer; the raw values are pinned
    /// equal on both sides and a test locks them (`BiometricVerifierTests`).
    static func wireBucket(_ bucket: BiometricVerifier.ConfidenceBucket) -> BiometricConfidenceBucket {
        switch bucket {
        case .high:   return .high
        case .medium: return .medium
        case .low:    return .low
        }
    }
}
