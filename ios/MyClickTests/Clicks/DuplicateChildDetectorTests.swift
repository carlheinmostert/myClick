import XCTest
import RecognitionKit
@testable import MyClick

/// Tests for `DuplicateChildDetector` — the CLICK-SCOPED duplicate-child gate at opt-in (#339).
///
/// The load-bearing contract is the **>= 0.55 threshold**: a roster person whose face matches the child
/// being opted in at or above 0.55 surfaces as a likely duplicate (the co-guardian nudge fires); below
/// it, no match is returned and the normal opt-in proceeds. Plus the two structural rules: the check is
/// Click-scoped (it decrypts only the one Click handed in), and the child's OWN record is excluded (a
/// guardian re-opening their own opted-in child must never self-match).
///
/// Embeddings are built so their cosine similarity is exact and controllable: a unit-ish vector pinned
/// to two leading components, the rest zero, so `cosineSimilarity` is the planar dot product of two
/// known directions. That lets a test place a roster face just ABOVE or just BELOW the 0.55 bar.
final class DuplicateChildDetectorTests: XCTestCase {

    /// A `RosterDecrypting` double: one Click id → a primed `personID -> [template blob]` roster.
    /// Unlisted Click ids throw (fail-closed), so a test can also exercise the "couldn't check" path.
    private struct FakeDecrypt: RosterDecrypting {
        struct DecryptFailed: Error {}
        let perClick: [UUID: [UUID: [Data]]]
        let throwsForAll: Bool

        init(_ perClick: [UUID: [UUID: [Data]]], throwsForAll: Bool = false) {
            self.perClick = perClick
            self.throwsForAll = throwsForAll
        }

        func decryptRoster(clickID: UUID) async throws -> DecryptedRoster {
            if throwsForAll { throw DecryptFailed() }
            guard let roster = perClick[clickID] else { throw DecryptFailed() }
            return DecryptedRoster(roster: roster)
        }
    }

    /// A 512-d embedding pinned to the first two components `(x, y)` (rest zero). `Embedding` L2-
    /// normalises on init, so the stored direction is `(x, y)/|.|` and the cosine between two such
    /// embeddings is the dot product of their unit planar directions — exactly `cos(Δθ)`.
    private func planar(_ x: Float, _ y: Float) -> Embedding {
        var values = [Float](repeating: 0, count: Embedding.dimension)
        values[0] = x
        values[1] = y
        return try! Embedding(values: values)
    }

    /// A unit direction at `angle` radians in the leading 2-plane — so two angles `θ1`, `θ2` give a
    /// cosine of exactly `cos(θ1 - θ2)`, the clean knob for placing a face above/below the bar.
    private func direction(angleRadians angle: Double) -> Embedding {
        planar(Float(cos(angle)), Float(sin(angle)))
    }

    private func child(_ embedding: Embedding) -> EnrolledPerson {
        EnrolledPerson(id: UUID(), name: "Mila", captures: [
            QualityCapture(pose: EnrolledPerson.legacyPoseSentinel, embedding: embedding,
                           score: -1, yaw: 0, pitch: 0, capturedAt: QualityCapture.unknownCapturedAt)
        ])
    }

    // MARK: - The >= 0.55 gate

    func test_identicalFace_aboveThreshold_returnsMatch() async throws {
        let clickID = UUID()
        let face = direction(angleRadians: 0)            // child's face
        let rosterPerson = UUID()
        let decrypt = FakeDecrypt([clickID: [rosterPerson: [face.blob]]])  // same direction ⇒ cosine 1.0
        let detector = DuplicateChildDetector(crypto: decrypt)

        let match = try await detector.findDuplicate(of: child(face), inClick: clickID, knownNames: [:])

        XCTAssertNotNil(match, "an identical face (cosine 1.0) must clear the 0.55 bar and surface a duplicate")
        XCTAssertEqual(match?.personID, rosterPerson, "the match names the EXISTING roster record, not the child")
        XCTAssertEqual(match?.similarity ?? 0, 1.0, accuracy: 1e-4)
    }

    func test_faceJustAboveThreshold_returnsMatch() async throws {
        let clickID = UUID()
        let childFace = direction(angleRadians: 0)
        // Δθ chosen so cos(Δθ) ≈ 0.60 — comfortably ABOVE 0.55.
        let rosterFace = direction(angleRadians: acos(0.60))
        let rosterPerson = UUID()
        let detector = DuplicateChildDetector(
            crypto: FakeDecrypt([clickID: [rosterPerson: [rosterFace.blob]]]))

        let match = try await detector.findDuplicate(of: child(childFace), inClick: clickID, knownNames: [:])

        XCTAssertNotNil(match, "a face at ~0.60 cosine clears the 0.55 bar")
        XCTAssertEqual(match?.similarity ?? 0, 0.60, accuracy: 1e-3)
    }

    func test_faceJustBelowThreshold_returnsNil_proceeds() async throws {
        let clickID = UUID()
        let childFace = direction(angleRadians: 0)
        // cos(Δθ) ≈ 0.50 — just BELOW 0.55: a different-enough face, the normal opt-in proceeds.
        let rosterFace = direction(angleRadians: acos(0.50))
        let detector = DuplicateChildDetector(
            crypto: FakeDecrypt([clickID: [UUID(): [rosterFace.blob]]]))

        let match = try await detector.findDuplicate(of: child(childFace), inClick: clickID, knownNames: [:])

        XCTAssertNil(match, "a face below the 0.55 bar is NOT a duplicate — opt-in proceeds normally")
    }

    func test_strangerFace_returnsNil() async throws {
        let clickID = UUID()
        let childFace = direction(angleRadians: 0)              // (1, 0)
        let strangerFace = direction(angleRadians: .pi / 2)     // (0, 1) ⇒ cosine 0
        let detector = DuplicateChildDetector(
            crypto: FakeDecrypt([clickID: [UUID(): [strangerFace.blob]]]))

        let match = try await detector.findDuplicate(of: child(childFace), inClick: clickID, knownNames: [:])
        XCTAssertNil(match, "an orthogonal (stranger) face scores ~0 and never nudges")
    }

    func test_exactlyAtThreshold_returnsMatch() async throws {
        // The bar is inclusive (>= 0.55): a face landing exactly on it is a duplicate.
        let clickID = UUID()
        let childFace = direction(angleRadians: 0)
        let rosterFace = direction(angleRadians: acos(0.55))
        let detector = DuplicateChildDetector(
            crypto: FakeDecrypt([clickID: [UUID(): [rosterFace.blob]]]))

        let match = try await detector.findDuplicate(of: child(childFace), inClick: clickID, knownNames: [:])
        XCTAssertNotNil(match, "0.55 is inclusive — a face exactly on the bar is a duplicate")
    }

    // MARK: - Structural rules

    func test_excludesChildsOwnRecord() async throws {
        // The child is ALREADY in this Click under its own id (re-opening it): the identical face under
        // the SAME person id must NOT self-match into a spurious nudge.
        let clickID = UUID()
        let face = direction(angleRadians: 0)
        let theChild = child(face)
        let detector = DuplicateChildDetector(
            crypto: FakeDecrypt([clickID: [theChild.id: [face.blob]]]))  // same id as the child

        let match = try await detector.findDuplicate(of: theChild, inClick: clickID, knownNames: [:])
        XCTAssertNil(match, "the child's OWN record is excluded — re-opening yourself is not a duplicate")
    }

    func test_picksStrongestMatchAcrossRoster() async throws {
        let clickID = UUID()
        let childFace = direction(angleRadians: 0)
        let weaker = UUID(); let stronger = UUID()
        let detector = DuplicateChildDetector(crypto: FakeDecrypt([clickID: [
            weaker: [direction(angleRadians: acos(0.70)).blob],
            stronger: [direction(angleRadians: acos(0.95)).blob],
        ]]))

        let match = try await detector.findDuplicate(of: child(childFace), inClick: clickID, knownNames: [:])
        XCTAssertEqual(match?.personID, stronger, "the strongest match above the bar wins")
        XCTAssertEqual(match?.similarity ?? 0, 0.95, accuracy: 1e-3)
    }

    func test_childWithNoEmbeddings_returnsNil() async throws {
        let clickID = UUID()
        let detector = DuplicateChildDetector(
            crypto: FakeDecrypt([clickID: [UUID(): [direction(angleRadians: 0).blob]]]))
        let bare = EnrolledPerson(id: UUID(), name: "Mila", captures: [])

        let match = try await detector.findDuplicate(of: bare, inClick: clickID, knownNames: [:])
        XCTAssertNil(match, "no biometric on the child ⇒ nothing to compare ⇒ no duplicate")
    }

    func test_decryptThrows_propagates() async {
        let clickID = UUID()
        let detector = DuplicateChildDetector(crypto: FakeDecrypt([:], throwsForAll: true))
        do {
            _ = try await detector.findDuplicate(of: child(direction(angleRadians: 0)), inClick: clickID, knownNames: [:])
            XCTFail("a decrypt failure must propagate — the caller treats it as 'couldn't check', not 'proceed'")
        } catch {
            // expected — fail-closed: a check we couldn't run must not silently pass.
        }
    }

    func test_knownName_carriedOntoMatch() async throws {
        let clickID = UUID()
        let face = direction(angleRadians: 0)
        let rosterPerson = UUID()
        let detector = DuplicateChildDetector(
            crypto: FakeDecrypt([clickID: [rosterPerson: [face.blob]]]))

        let match = try await detector.findDuplicate(
            of: child(face), inClick: clickID, knownNames: [rosterPerson: "Mila"])
        XCTAssertEqual(match?.name, "Mila", "a locally-known name is carried onto the match for honest copy")
    }
}
