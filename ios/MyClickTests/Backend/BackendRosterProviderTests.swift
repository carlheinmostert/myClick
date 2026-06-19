import XCTest
import CryptoKit
import RecognitionKit
@testable import MyClick

// MARK: - Shared test doubles for the Slice-3 backend-roster path
//
// These are deliberately small and internal so BOTH `BackendRosterProviderTests` (the provider's own
// contract) and `ViewfinderModelTests` (the model filling its snapshot from the provider) drive the
// same deterministic seams instead of the live `CryptoCore` + Secure Enclave + auth session.

/// An in-memory `AccountIDProviding` — "am I signed in, and as whom?". `nil` models signed-out.
final class FakeAccountIDs: AccountIDProviding {
    let id: UUID?
    init(id: UUID?) { self.id = id }
    func currentAccountID() async -> UUID? { id }
}

/// An in-memory `ClickStampStore` — the per-account active-Click store stand-in.
final class FakeClickStamp: ClickStampStore, @unchecked Sendable {
    private var map: [UUID: UUID] = [:]
    func activeClickID(forAccount accountID: UUID) -> UUID? { map[accountID] }
    func setActiveClickID(_ clickID: UUID, forAccount accountID: UUID) { map[accountID] = clickID }
}

/// A `RosterDecrypting` double: returns a primed roster, or throws a primed error (the fail-closed path
/// — including the SIMULATOR's "software identity key can't unwrap a device-Enclave-wrapped group key",
/// which surfaces here as a thrown decrypt error).
struct FakeDecrypt: RosterDecrypting {
    struct DecryptFailed: Error, Equatable {}
    let result: Result<[UUID: [Data]], Error>
    func decryptRoster(clickID: UUID) async throws -> [UUID: [Data]] {
        switch result {
        case .success(let roster): return roster
        case .failure(let error): throw error
        }
    }
}

/// A `RosterNameSource` backed by a plain dictionary, so the provider's name bridge is exercised without
/// a real `RosterStore`.
struct FakeNames: RosterNameSource {
    let map: [UUID: String]
    func nameByID() -> [UUID: String] { map }
}

/// Tests for `BackendRosterProvider` — the Slice-3 source of the camera's recognition roster.
///
/// Two contracts, both load-bearing:
///   1. **Reconstruction** — a decrypted `personID -> [blob]` map becomes `[EnrolledPerson]` with names
///      from the local id->name cache (a neutral placeholder when unknown) and templates rebuilt from the
///      2048-byte blobs, in the neutral bare/legacy shape the `Matcher` scores on the base bar unchanged.
///   2. **Fail-closed** — EVERY failure path (decrypt throws, no active Click, signed out, empty roster)
///      yields an EMPTY recognition roster (everyone obscured), NEVER a fallback to the local plaintext
///      roster, with an outcome that drives the loud banner.
final class BackendRosterProviderTests: XCTestCase {

    private let accountID = UUID()
    private let clickID = UUID()

    /// A 2048-byte template blob whose Float32 reinterpretation L2-normalises to a known direction, so a
    /// reconstructed `Embedding` can be matched back exactly.
    private func blob(seed: Float) -> Data {
        let values = (0..<Embedding.dimension).map { Float($0 % 5) + seed }
        return Embedding(values: values).blob
    }

    private func provider(decrypt: Result<[UUID: [Data]], Error>,
                          names: [UUID: String] = [:],
                          accountID: UUID? = nil,
                          stampActiveClick: Bool = true) -> BackendRosterProvider {
        let account = accountID ?? self.accountID
        let stamp = FakeClickStamp()
        if stampActiveClick { stamp.setActiveClickID(clickID, forAccount: account) }
        return BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID == nil ? self.accountID : accountID),
            crypto: FakeDecrypt(result: decrypt),
            clickStamp: stamp,
            names: FakeNames(map: names))
    }

    // MARK: - (1) reconstruction

    /// A decrypted roster reconstructs to `[EnrolledPerson]`: names from the cache, templates from the
    /// blobs (one capture per blob, on the base bar), and the embeddings round-trip back to the blobs.
    func test_reconstructs_namesFromCache_templatesFromBlobs() async {
        let personA = UUID(), personB = UUID()
        let a0 = blob(seed: 1), a1 = blob(seed: 2), b0 = blob(seed: 3)
        let snapshot = await provider(
            decrypt: .success([personA: [a0, a1], personB: [b0]]),
            names: [personA: "Ada", personB: "Grace"]).currentRoster()

        XCTAssertEqual(snapshot.outcome, .ready)
        let byID = Dictionary(uniqueKeysWithValues: snapshot.roster.map { ($0.id, $0) })
        XCTAssertEqual(Set(byID.keys), [personA, personB])

        // Names come from the local cache, keyed by the SAME id (local id == server id).
        XCTAssertEqual(byID[personA]?.name, "Ada")
        XCTAssertEqual(byID[personB]?.name, "Grace")

        // One capture per blob, all on the BASE bar (bare, non-corrected, non-occluding) so the Matcher
        // treatment is unchanged from a legacy-migrated template.
        XCTAssertEqual(byID[personA]?.captures.count, 2)
        XCTAssertEqual(byID[personB]?.captures.count, 1)
        for capture in (byID[personA]?.captures ?? []) {
            XCTAssertFalse(capture.occludesEyes)
            XCTAssertFalse(capture.isCorrection)
            XCTAssertNil(capture.variant)
        }
        // The reconstructed embeddings ARE the decrypted templates (from the backend roster). Compared
        // by cosine ~1.0, not byte-exact blobs: Embedding(blob:) L2-normalises, so the recovered vector
        // points the SAME direction as its source blob (cosine 1.0) even if the bytes shift by a ULP —
        // and cosine direction is exactly what the Matcher consumes.
        func matchesSomeSource(_ recovered: Embedding, _ sources: [Data]) -> Bool {
            sources.contains { recovered.cosineSimilarity(to: Embedding(blob: $0)) > 0.9999 }
        }
        for e in (byID[personA]?.embeddings ?? []) {
            XCTAssertTrue(matchesSomeSource(e, [a0, a1]), "personA's recovered templates are their decrypted blobs")
        }
        XCTAssertTrue(matchesSomeSource(byID[personB]!.embeddings[0], [b0]),
                      "personB's recovered template is their decrypted blob")
    }

    /// A person the decrypt names by id but the local cache does NOT name gets a neutral, non-blank
    /// placeholder — never an empty string, and never a crash (the name bridge is a display lookup only).
    func test_reconstructs_unknownName_usesNeutralPlaceholder() async {
        let person = UUID()
        let snapshot = await provider(decrypt: .success([person: [blob(seed: 1)]]),
                                      names: [:]).currentRoster()
        XCTAssertEqual(snapshot.outcome, .ready)
        let name = snapshot.roster.first?.name
        XCTAssertEqual(name, BackendRosterProvider.unknownNamePlaceholder)
        XCTAssertFalse(name?.isEmpty ?? true)
    }

    /// The reconstructed roster is exactly what the UNCHANGED `Matcher` consumes: a probe equal to one of
    /// a person's decrypted templates matches THAT person at the default threshold. This pins that Slice 3
    /// only changed the SOURCE of the roster — the recognition engine consumes `[EnrolledPerson]` unchanged.
    func test_reconstructedRoster_isConsumedByTheMatcherUnchanged() async {
        let personA = UUID(), personB = UUID()
        let aBlob = blob(seed: 1.5), bBlob = blob(seed: 9.0)
        let snapshot = await provider(
            decrypt: .success([personA: [aBlob], personB: [bBlob]]),
            names: [personA: "Ada", personB: "Grace"]).currentRoster()

        // Probe with personA's own (decrypted) embedding — the Matcher must pick personA, a real match.
        let matcher = Matcher(threshold: Matcher.defaultThreshold)
        let result = matcher.match(Embedding(blob: aBlob), against: snapshot.roster)
        XCTAssertTrue(result.isMatch, "a probe equal to a decrypted template is a match (cosine 1.0)")
        XCTAssertEqual(result.person?.id, personA, "and it resolves to the right backend person id")
    }

    // MARK: - (2) fail-closed — EVERY failure yields an EMPTY roster, never the local roster

    /// decryptRoster THROWS (core not bootstrapped, Storage-Port error, or the simulator's software-key
    /// unwrap failure) -> EMPTY snapshot, `.decryptFailed`. The local roster is NEVER consulted: the
    /// provider has no path to it for templates, and the name cache being non-empty must NOT leak people.
    func test_failClosed_whenDecryptThrows_emptyRosterNeverLocal() async {
        let localPerson = UUID()
        let snapshot = await provider(
            decrypt: .failure(FakeDecrypt.DecryptFailed()),
            names: [localPerson: "A LOCAL NAME"]).currentRoster()   // a populated local name cache...
        XCTAssertEqual(snapshot.roster, [], "a decrypt failure obscures everyone — empty roster")
        XCTAssertEqual(snapshot.outcome, .decryptFailed)
        XCTAssertFalse(snapshot.roster.contains { $0.id == localPerson },
                       "the local roster is NEVER read for recognition on the fail-closed path")
    }

    /// No active Click stamped -> EMPTY snapshot, `.noActiveClick`. Even though the account is signed in and
    /// the (unused) decrypt would have returned people, with no Click there is nothing to recognise against.
    func test_failClosed_whenNoActiveClick_emptyRoster() async {
        let person = UUID()
        let snapshot = await provider(
            decrypt: .success([person: [blob(seed: 1)]]),
            names: [person: "Ada"],
            stampActiveClick: false).currentRoster()
        XCTAssertEqual(snapshot.roster, [], "no active Click obscures everyone")
        XCTAssertEqual(snapshot.outcome, .noActiveClick)
    }

    /// Signed out (no account id) -> EMPTY snapshot, `.signedOut`. The earliest fail-closed gate: with no
    /// session there is no account to resolve a Click for and nothing to decrypt.
    func test_failClosed_whenSignedOut_emptyRoster() async {
        let signedOut = BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: nil),
            crypto: FakeDecrypt(result: .success([UUID(): [blob(seed: 1)]])),
            clickStamp: FakeClickStamp(),
            names: FakeNames(map: [:]))
        let snapshot = await signedOut.currentRoster()
        XCTAssertEqual(snapshot.roster, [], "signed out obscures everyone")
        XCTAssertEqual(snapshot.outcome, .signedOut)
    }

    /// An EMPTY decrypt (signed in, active Click, decrypt succeeded but no one is opted in) -> EMPTY
    /// snapshot, `.emptyRoster`. The healthy-but-empty fail-closed state (its own banner copy).
    func test_failClosed_whenDecryptEmpty_emptyRoster() async {
        let snapshot = await provider(decrypt: .success([:])).currentRoster()
        XCTAssertEqual(snapshot.roster, [], "an empty Click roster obscures everyone")
        XCTAssertEqual(snapshot.outcome, .emptyRoster)
    }

    /// A wrong-length blob is skipped (defensive — `Embedding(blob:)` would trap on a bad length); if a
    /// person's ONLY blob is malformed they reconstruct to zero captures, and a whole-roster collapse to
    /// zero people is reported fail-closed rather than a lying `.ready`-with-empty-roster.
    func test_failClosed_whenEveryBlobMalformed_emptyRoster() async {
        let person = UUID()
        let badBlob = Data(repeating: 0, count: Embedding.byteLength - 1)   // one byte short
        let snapshot = await provider(decrypt: .success([person: [badBlob]]),
                                      names: [person: "Ada"]).currentRoster()
        XCTAssertEqual(snapshot.roster, [], "a roster that reconstructs to no usable people is fail-closed")
        XCTAssertEqual(snapshot.outcome, .decryptFailed)
    }

    // MARK: - the banner mapping (the loud, never-silent surface)

    /// `.ready` shows NO banner; every fail-closed outcome shows a non-empty, distinct, founder-voice line.
    func test_bannerMapping_readyIsSilent_everyFailureIsLoud() {
        XCTAssertNil(ViewfinderModel.banner(for: .ready))
        let failures: [BackendRosterProvider.RosterOutcome] = [.signedOut, .noActiveClick, .decryptFailed, .emptyRoster]
        let banners = failures.map { ViewfinderModel.banner(for: $0) }
        for banner in banners { XCTAssertFalse((banner ?? "").isEmpty, "a fail-closed state must say so loudly") }
        XCTAssertEqual(Set(banners.compactMap { $0 }).count, failures.count, "each failure has its own copy")
    }
}
