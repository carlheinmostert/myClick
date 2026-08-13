import XCTest
import CryptoKit
@testable import MyClick

/// Round-trip tests for `StreamCrypto` — the device-side seal/open of the Streaming byte plane
/// (PROTOCOL.md §11.3). These prove the crypto INDEPENDENT of the network: a JPEG sealed for a Click
/// opens byte-identically for a member holding that Click's group key, and a member who holds a DIFFERENT
/// (wrong) group key fails CLOSED (throws `authenticationFailed`, never junk pixels) — the privacy-critical
/// invariant.
///
/// The setup mirrors `GroupKeyServiceTests`: a real `CryptoCore` (software identity key on the simulator,
/// the SE path being device-only) is given a real held group key by distributing one through the same
/// `GroupKeyService` + `StatefulKeyDistributionApi` double the group-key tests use. So `StreamCrypto`'s
/// `heldGroupKeyVersion` / `heldGroupKey(versionID:)` lookups resolve a genuine key — the whole compose
/// runs end to end, only the upload/download is absent (StreamCrypto does no networking by design).
final class StreamCryptoTests: XCTestCase {

    /// Build a bootstrapped `CryptoCore` over the stateful family-6 double, plus the matching service so
    /// the test can distribute a group key to the core's own identity. Returns the core, its public key,
    /// the service, the api (to flip `currentAccountID`), and the keychain stores (to clean up).
    private func makeCore(accountID: UUID, api: StatefulKeyDistributionApi)
        throws -> (core: CryptoCore, pub: P256.KeyAgreement.PublicKey, service: GroupKeyService,
                   idStore: IdentityKeyStore, vaultStore: VaultKeyStore) {
        let suffix = UUID().uuidString
        let idStore = IdentityKeyStore(account: "sc.id.\(suffix)")
        let vaultStore = VaultKeyStore(account: "sc.vault.\(suffix)")
        let port = ApiClientStoragePort(api: api)
        let core = CryptoCore(identityKeyStore: idStore, vaultKeyStore: vaultStore, storagePort: port)
        let pubData = try core.bootstrap()
        let pub = try P256.KeyAgreement.PublicKey(x963Representation: pubData)
        return (core, pub, GroupKeyService(storagePort: port), idStore, vaultStore)
    }

    // MARK: - seal → open round-trips byte-identically under a freshly minted group key

    func test_sealThenOpen_roundTripsJPEG() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        let (core, pub, service, idStore, vaultStore) = try makeCore(accountID: accountID, api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }

        // Distribute group-key v1 to THIS account's identity, so the core genuinely holds it.
        let groupKey = GroupKey.generate()
        let v1 = try await service.createAndDistribute(
            clickID: clickID, groupKey: groupKey, members: [(accountID, pub)])

        // A stand-in "obscured JPEG" + a face-region sidecar.
        let jpeg = Data("an obscured shared-copy JPEG \(UUID())".utf8)
        let sidecar = FaceRegionSidecar(regions: [
            FaceRegionEntry(personID: UUID(), rect: .init(x: 10, y: 20, width: 30, height: 40), blurred: false)
        ])
        let faceRegions = try sidecar.encoded()

        let sc = StreamCrypto()
        let sealed = try await sc.seal(jpeg: jpeg, faceRegions: faceRegions, clickID: clickID, crypto: core)

        // The wraps are real and the version is the distributed one.
        XCTAssertEqual(sealed.groupKeyVersionID, v1.versionID)
        XCTAssertNotEqual(sealed.ciphertext, jpeg, "the JPEG is actually encrypted on the wire")

        // Open it back with the same account/version → byte-identical plaintext.
        let opened = try await sc.open(
            ciphertext: sealed.ciphertext,
            wrappedBlobKeyB64: sealed.wrappedBlobKeyB64,
            clickID: clickID,
            groupKeyVersionID: sealed.groupKeyVersionID,
            crypto: core)
        XCTAssertEqual(opened, jpeg)

        // The face-region sidecar (group-key-sealed) opens with the group key + decodes back to the same set.
        let sidecarCT = Data(base64Encoded: sealed.faceRegionsCiphertextB64, options: .ignoreUnknownCharacters)!
        let sidecarPT = try BlobCrypto.open(sidecarCT, with: groupKey.symmetricKey)
        XCTAssertEqual(try FaceRegionSidecar.decode(sidecarPT), sidecar)
    }

    // MARK: - a member holding a WRONG group key fails CLOSED (never junk pixels)

    func test_open_withWrongGroupKey_failsClosed() async throws {
        let clickID = UUID()

        // Account A seals under Click clickID's group key v1.
        let aID = UUID()
        let apiA = StatefulKeyDistributionApi(currentAccountID: aID)
        let (coreA, pubA, serviceA, idA, vaultA) = try makeCore(accountID: aID, api: apiA)
        defer { idA.deleteForTesting(); vaultA.deleteForTesting() }
        let groupKeyA = GroupKey.generate()
        let v1 = try await serviceA.createAndDistribute(
            clickID: clickID, groupKey: groupKeyA, members: [(aID, pubA)])

        let jpeg = Data("secret obscured frame".utf8)
        let sc = StreamCrypto()
        let sealed = try await sc.seal(jpeg: jpeg, faceRegions: Data("[]".utf8), clickID: clickID, crypto: coreA)

        // Account B is a member of the SAME click id but holds a DIFFERENT group key (a stand-in for a
        // removed/rotated-out member, or a wrong key domain). B DOES hold a key (its own newest), so the
        // fallback selects it and the wrap fails to open under it → `authenticationFailed` (#531), the
        // distinct "held a key but the bytes won't open" case (vs `keyUnavailable` for no key at all).
        let bID = UUID()
        let apiB = StatefulKeyDistributionApi(currentAccountID: bID)
        let (coreB, pubB, serviceB, idB, vaultB) = try makeCore(accountID: bID, api: apiB)
        defer { idB.deleteForTesting(); vaultB.deleteForTesting() }
        // Distribute a DIFFERENT group key for the same click id (B is in its own server-state double).
        let groupKeyB = GroupKey.generate()
        _ = try await serviceB.createAndDistribute(
            clickID: clickID, groupKey: groupKeyB, members: [(bID, pubB)])
        XCTAssertNotEqual(groupKeyA, groupKeyB)

        do {
            _ = try await sc.open(
                ciphertext: sealed.ciphertext,
                wrappedBlobKeyB64: sealed.wrappedBlobKeyB64,
                clickID: clickID,
                groupKeyVersionID: sealed.groupKeyVersionID,
                crypto: coreB)
            XCTFail("expected a fail-closed throw — a wrong group key must never decrypt")
        } catch let StreamCrypto.StreamCryptoError.authenticationFailed(c, _) {
            XCTAssertEqual(c, clickID)
        }
        _ = v1
    }

    // MARK: - seal fails LOUD when the account holds no group key for the Click (not a member)

    func test_seal_noHeldGroupKey_failsLoud() async throws {
        let accountID = UUID()
        let clickID = UUID()
        let api = StatefulKeyDistributionApi(currentAccountID: accountID)
        let (core, _, _, idStore, vaultStore) = try makeCore(accountID: accountID, api: api)
        defer { idStore.deleteForTesting(); vaultStore.deleteForTesting() }
        // No group key was ever distributed to this account → seal must throw notAMemberOrNoGroupKey.

        let sc = StreamCrypto()
        do {
            _ = try await sc.seal(jpeg: Data([1, 2, 3]), faceRegions: Data("[]".utf8),
                                  clickID: clickID, crypto: core)
            XCTFail("expected a fail-loud throw — a non-member cannot seal")
        } catch let StreamCrypto.StreamCryptoError.notAMemberOrNoGroupKey(c) {
            XCTAssertEqual(c, clickID)
        }
    }

    // MARK: - FaceRegionSidecar carries the COMPLETE subject set with correct blurred flags

    func test_faceRegionSidecar_carriesCompleteSetWithBlurredFlags() throws {
        let clearID = UUID(), sharingOffID = UUID(), hiddenID = UUID()
        // The sidecar keys on the REAL server person id (`personID`), NOT the per-face review `id` — so the
        // ids it carries align with the masker (`StreamSharedCopy`), which also keys on `personID`. The review
        // `id` is set to a fresh UUID (orthogonal identity) to prove it is NOT what the sidecar reads.
        let faces = [
            FaceRecord(id: UUID(), rect: .init(x: 0, y: 0, width: 1, height: 1),
                       isMatch: true, isHidden: false, source: "detected", shape: "rect", name: "Clear",
                       personID: clearID),
            FaceRecord(id: UUID(), rect: .init(x: 1, y: 1, width: 1, height: 1),
                       isMatch: true, isHidden: false, source: "detected", shape: "rect", name: "Off",
                       personID: sharingOffID),
            FaceRecord(id: UUID(), rect: .init(x: 2, y: 2, width: 1, height: 1),
                       isMatch: false, isHidden: true, source: "detected", shape: "rect", name: "",
                       personID: hiddenID),
        ]
        // sharingOffID is blurred by the shared-copy build; hiddenID is blurred because it's hidden.
        let sidecar = FaceRegionSidecar.from(faces: faces, blurredPersonIDs: [sharingOffID])
        XCTAssertEqual(sidecar.regions.count, 3, "the COMPLETE subject set, not just the clear ones")
        XCTAssertEqual(sidecar.regions.first { $0.personID == clearID }?.blurred, false)
        XCTAssertEqual(sidecar.regions.first { $0.personID == sharingOffID }?.blurred, true)
        XCTAssertEqual(sidecar.regions.first { $0.personID == hiddenID }?.blurred, true)
        // Round-trips through JSON.
        XCTAssertEqual(try FaceRegionSidecar.decode(try sidecar.encoded()), sidecar)
    }

    // MARK: - A71c: the sidecar's flags and the published PIXELS agree, face for face

    /// THE INVARIANT the `blurred` doc comment always asserted and the code did not hold: for every face,
    /// `blurred` matches `DestinationRender`'s verdict for that same face — the one decision function the
    /// published pixels come from. It failed for every face with no resolvable person id (a stranger already
    /// obscured at review, a manual blur, an editorial reveal, and the fail-closed `unresolvedPersonID`
    /// re-blur): `blurredPersonIDs` can only ever carry REAL ids, so those faces reported `blurred: false`
    /// while being blurred in the pixels. Safe in direction, dishonest in fact — and the two must agree.
    func test_faceRegionSidecar_blurredFlagsMatchTheRenderVerdicts() {
        let consented = UUID(), sharingOff = UUID(), nonMember = UUID(), hidden = UUID()
        func face(_ n: Int, isMatch: Bool, isHidden: Bool = false,
                  personID: UUID? = nil, editorialReveal: Bool? = nil) -> FaceRecord {
            FaceRecord(id: UUID(), rect: .init(x: CGFloat(n), y: 0, width: 1, height: 1),
                       isMatch: isMatch, isHidden: isHidden, source: "detected", shape: "rect",
                       name: "", personID: personID, editorialReveal: editorialReveal)
        }
        // Every route a face can take through the fail-closed rule, in one photo.
        let faces = [
            face(0, isMatch: true, personID: consented),          // .member             -> KEEP
            face(1, isMatch: true, personID: sharingOff),         // .sharingOff         -> obscure
            face(2, isMatch: true, personID: nonMember),          // .absentFromMap      -> obscure
            face(3, isMatch: true, personID: nil),                // .unresolvedPersonID -> obscure (no id)
            face(4, isMatch: false),                              // .strangerAtReview   -> obscure (no id)
            face(5, isMatch: true, isHidden: true, personID: hidden), // .hiddenAtReview  -> obscure
            face(6, isMatch: true, editorialReveal: true),        // .editorialReveal    -> obscure (no id)
        ]
        let distribute: [UUID: Bool] = [consented: true, sharingOff: false]

        // The pixels: exactly what the seal path hands the sidecar builder.
        let (_, blurredPersonIDs) = DestinationRender.reblurRects(faces: faces, distributeByPerson: distribute)
        let sidecar = FaceRegionSidecar.from(faces: faces, blurredPersonIDs: blurredPersonIDs)
        let verdicts = DestinationRender.verdicts(faces: faces, distributeByPerson: distribute)

        XCTAssertEqual(sidecar.regions.count, faces.count, "the COMPLETE set — one entry per face")
        XCTAssertEqual(verdicts.count, faces.count)
        // Guard against the vacuous pass: this photo must really contain both answers, and must really
        // contain the id-less faces that are the whole point of the fix.
        XCTAssertTrue(verdicts.contains { $0.decision == .keep }, "no KEEP face — the test would prove nothing")
        XCTAssertTrue(verdicts.contains { $0.decision == .obscure })
        XCTAssertEqual(faces.filter { $0.personID == nil }.count, 3,
                       "the three id-less routes — unresolved id, stranger, editorial reveal — are present")
        XCTAssertEqual(verdicts.filter { $0.personID == nil }.map(\.reason),
                       [.unresolvedPersonID, .strangerAtReview, .editorialReveal],
                       "and they really take the three different routes, not one route three times")

        for verdict in verdicts {
            let entry = sidecar.regions[verdict.faceIndex]
            XCTAssertEqual(entry.blurred, verdict.decision == .obscure,
                           "face \(verdict.faceIndex) (\(verdict.reason.rawValue)): sidecar says "
                           + "blurred=\(entry.blurred), the pixels say \(verdict.decision.rawValue)")
        }
        // And specifically: the only clear face is the positively-confirmed consented member.
        XCTAssertEqual(sidecar.regions.filter { !$0.blurred }.map(\.personID), [consented])
    }
}
