import XCTest
import CryptoKit
@testable import MyClick

/// Tests for the Slice-4 group-key operations on the Storage Port adapter
/// (PROTOCOL.md §6.2/§6.3/§6.4/§7.3; data-model.md §2).
///
/// Same discipline as `StoragePortTests`: the port is a pure opaque translation
/// (`Data` ⇄ base64 ⇄ RPC). These assert the four new operations hand the RPC layer the
/// right opaque bytes and ids — never plaintext, never an app-domain concept.
final class StoragePortGroupTests: XCTestCase {

    // MARK: - storeGroupContentKeyWrap → one `.group` wrap (§6.3)

    func test_storeGroupContentKeyWrap_sendsOneGroupWrap() async throws {
        let mock = MockKeyDistributionApi()
        let port = ApiClientStoragePort(api: mock)
        let personID = UUID()
        let versionID = UUID()
        let wrapped = Data((0..<48).map { _ in UInt8.random(in: 0...255) })

        try await port.storeGroupContentKeyWrap(
            personID: personID, groupKeyVersionID: versionID, wrappedContentKey: wrapped)

        XCTAssertEqual(mock.contentKeyWraps.count, 1)
        let put = try XCTUnwrap(mock.contentKeyWraps.first)
        XCTAssertEqual(put.personID, personID)
        XCTAssertEqual(put.wraps.count, 1)
        let w = try XCTUnwrap(put.wraps.first)
        XCTAssertEqual(w.wrappedUnder, .groupKey)               // a GROUP wrap, not vault
        XCTAssertEqual(w.groupKeyVersionID, versionID)          // carries the version
        XCTAssertEqual(Data(base64Encoded: w.wrappedContentKeyBase64), wrapped)  // byte-for-byte
    }

    // MARK: - distributeGroupKey → per-member wraps (§6.2)

    func test_distributeGroupKey_sendsPerMemberWraps() async throws {
        let mock = MockKeyDistributionApi()
        let port = ApiClientStoragePort(api: mock)
        let clickID = UUID()
        let a = GroupKeyMemberWrap(accountID: UUID(), wrappedGroupKey: Data([0x01, 0x02]))
        let b = GroupKeyMemberWrap(accountID: UUID(), wrappedGroupKey: Data([0x03, 0x04, 0x05]))

        _ = try await port.distributeGroupKey(clickID: clickID, version: 1, memberWraps: [a, b])

        XCTAssertEqual(mock.distributedGroupKeys.count, 1)
        let d = try XCTUnwrap(mock.distributedGroupKeys.first)
        XCTAssertEqual(d.clickID, clickID)
        XCTAssertEqual(d.version, 1)
        XCTAssertEqual(d.memberWraps.count, 2)
        XCTAssertEqual(d.memberWraps[0].accountID, a.accountID)
        XCTAssertEqual(Data(base64Encoded: d.memberWraps[0].wrappedGroupKeyBase64), a.wrappedGroupKey)
        XCTAssertEqual(Data(base64Encoded: d.memberWraps[1].wrappedGroupKeyBase64), b.wrappedGroupKey)
    }

    // MARK: - rotateGroupKey → version bump + member wraps + rewrapped content keys (§6.4/§6.5)

    func test_rotateGroupKey_sendsExpectedAndNewVersion_andPayloads() async throws {
        let mock = MockKeyDistributionApi()
        let port = ApiClientStoragePort(api: mock)
        let clickID = UUID()
        let member = GroupKeyMemberWrap(accountID: UUID(), wrappedGroupKey: Data([0xAA]))
        let rewrap = GroupRewrappedContentKey(personID: UUID(), wrappedContentKey: Data([0xBB, 0xCC]))
        let memberNameAccount = UUID()
        let removed = UUID()
        let reseals = GroupNameReSeals(
            clickNameCiphertext: Data([0xDD, 0xEE]),
            members: [MemberNameReSealEntry(accountID: memberNameAccount,
                                            nameCiphertext: Data([0xF0, 0xF1]), nameVersion: 5)])

        _ = try await port.rotateGroupKey(
            clickID: clickID, expectedVersion: 3, newVersion: 4,
            memberWraps: [member], rewrappedContentKeys: [rewrap],
            nameReseals: reseals, removedAccountID: removed)

        let call = try XCTUnwrap(mock.rotationCalls.first)
        XCTAssertEqual(call.clickID, clickID)
        XCTAssertEqual(call.expected, 3)                       // optimistic-concurrency guard
        XCTAssertEqual(call.new, 4)
        XCTAssertEqual(call.memberWraps.count, 1)
        XCTAssertEqual(call.memberWraps[0].accountID, member.accountID)
        XCTAssertEqual(Data(base64Encoded: call.memberWraps[0].wrappedGroupKeyBase64), member.wrappedGroupKey)
        XCTAssertEqual(call.rewrappedContentKeys.count, 1)
        XCTAssertEqual(call.rewrappedContentKeys[0].personID, rewrap.personID)
        XCTAssertEqual(Data(base64Encoded: call.rewrappedContentKeys[0].wrappedContentKeyBase64), rewrap.wrappedContentKey)
        // The re-seal payload + removed account translate through the port byte-for-byte (§9.6).
        XCTAssertEqual(call.removedAccountID, removed, "the removed account is carried for the wrap-delete")
        XCTAssertEqual(Data(base64Encoded: call.nameReseals.clickNameCiphertextBase64 ?? ""), Data([0xDD, 0xEE]))
        XCTAssertEqual(call.nameReseals.members.count, 1)
        XCTAssertEqual(call.nameReseals.members[0].accountID, memberNameAccount)
        XCTAssertEqual(call.nameReseals.members[0].nameVersion, 5)
        XCTAssertEqual(Data(base64Encoded: call.nameReseals.members[0].nameCiphertextBase64), Data([0xF0, 0xF1]))
    }

    // MARK: - fetch round-trips: opaque rows decode to Data byte-for-byte (§7.3)

    func test_fetchMyGroupKeyWraps_decodesOpaqueRows() async throws {
        let mock = MockKeyDistributionApi()
        let versionID = UUID()
        let wrapped = Data((0..<40).map { _ in UInt8.random(in: 0...255) })
        mock.groupKeyRows = [GroupKeyWrapRow(
            groupKeyVersionID: versionID, version: 2,
            wrappedGroupKeyBase64: wrapped.base64EncodedString())]
        let port = ApiClientStoragePort(api: mock)

        let got = try await port.fetchMyGroupKeyWraps(clickID: UUID())
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got[0].groupKeyVersionID, versionID)
        XCTAssertEqual(got[0].version, 2)
        XCTAssertEqual(got[0].wrappedGroupKey, wrapped)        // byte-for-byte
    }

    // MARK: - Regression: PostgreSQL `encode(bytea,'base64')` wraps lines at 64 chars (#bug)
    //
    // The live RPCs return base64 produced by Postgres `encode(bytea,'base64')`, which inserts
    // a `\n` every 64 output characters (MIME/PEM convention, RFC 2045). The Swift encoder
    // (`base64EncodedString()`) emits NO newlines, so the byte-for-byte tests above — which feed
    // the mock a Swift-encoded string — never reproduced the real wire shape and silently masked
    // the bug: `Data(base64Encoded:)` with default options rejects ANY whitespace and returns
    // `nil`, so on a real device every multi-line wrap decoded to empty, the held-group-key fetch
    // came back empty, and enrolment failed at opt-in. These tests feed the adapter the SAME
    // newline-wrapped base64 Postgres returns and assert the decode survives it.
    //
    // NOTE: these run on the iOS Simulator, which uses a SOFTWARE P-256 identity key (no Secure
    // Enclave). They prove the base64-decode boundary and the software wrap/unwrap round-trip;
    // they cannot prove the Secure-Enclave ECDH path, which is device-only (mirrors the
    // `RosterCryptoKey` / `IdentityKeyTests` SE caveat). The bug fixed here, however, is in the
    // base64 boundary — not in the Enclave — so the Simulator is a faithful reproduction.

    /// Re-encode bytes the way PostgreSQL `encode(bytea,'base64')` does: standard base64 with a
    /// `\n` inserted every 64 characters. This is the exact wire shape the live fetch RPCs return.
    private func pgBase64(_ data: Data) -> String {
        let flat = data.base64EncodedString()   // Swift: no line breaks
        var out = ""
        var count = 0
        for ch in flat {
            out.append(ch)
            count += 1
            if count == 64 { out.append("\n"); count = 0 }
        }
        return out
    }

    func test_fetchMyGroupKeyWraps_decodesPostgresLineWrappedBase64() async throws {
        // A 126-byte payload (the real group-key wrap size: 1 len + 65 x963 ephemeral pub + 60
        // GCM box) → 170 base64 chars → TWO embedded newlines from Postgres.
        let mock = MockKeyDistributionApi()
        let versionID = UUID()
        let wrapped = Data((0..<126).map { _ in UInt8.random(in: 0...255) })
        let wire = pgBase64(wrapped)
        XCTAssertTrue(wire.contains("\n"), "precondition: the wire base64 must contain newlines")

        mock.groupKeyRows = [GroupKeyWrapRow(
            groupKeyVersionID: versionID, version: 2, wrappedGroupKeyBase64: wire)]
        let port = ApiClientStoragePort(api: mock)

        let got = try await port.fetchMyGroupKeyWraps(clickID: UUID())
        XCTAssertEqual(got.count, 1)
        // The decisive assertion: the newline-wrapped base64 decodes to the FULL 126 bytes, not
        // empty. With the default `Data(base64Encoded:)` options this was `Data()` (0 bytes).
        XCTAssertEqual(got[0].wrappedGroupKey, wrapped, "Postgres line-wrapped base64 must decode byte-for-byte")
    }

    func test_fetchRosterCiphertext_decodesPostgresLineWrappedBase64() async throws {
        let mock = MockKeyDistributionApi()
        // A 2048-byte embedding ciphertext is ~2731 base64 chars → dozens of newlines.
        let ct = Data((0..<2048).map { _ in UInt8.random(in: 0...255) })
        let ck = Data((0..<126).map { _ in UInt8.random(in: 0...255) })
        mock.rosterRows = [RosterCiphertextRow(
            personID: UUID(), templateIndex: 0,
            embeddingCiphertextBase64: pgBase64(ct),
            modelVersion: "mfn-v1",
            groupKeyVersionID: UUID(),
            wrappedContentKeyBase64: pgBase64(ck))]
        let port = ApiClientStoragePort(api: mock)

        let got = try await port.fetchRosterCiphertext(clickID: UUID())
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got[0].embeddingCiphertext, ct)   // not truncated/empty
        XCTAssertEqual(got[0].wrappedContentKey, ck)
    }

    /// End-to-end through the EXACT app path: a group key is wrapped under an identity public key
    /// with `KeyWrap.wrap` (as `createAndDistribute` does), serialised the way Postgres returns it
    /// (line-wrapped base64), fetched through the real adapter, and recovered with `KeyWrap.unwrap`
    /// (as `fetchHeldGroupKeys` does). This is the round-trip that silently broke on device: it
    /// proves the decode-then-unwrap chain survives the Postgres wire shape AND that the
    /// HKDF/x963 framing on each side agrees (any salt/info/length or representation asymmetry in
    /// the software path would fail the final key-equality check here).
    ///
    /// The Simulator uses a SOFTWARE identity key, so this cannot exercise the Secure-Enclave
    /// ECDH; the device path is verified on hardware (see the note above).
    func test_groupKeyWrap_survivesPostgresWireShape_endToEnd() async throws {
        // Software identity key (the Simulator/no-SE path; same one the app's fallback uses).
        let identity = IdentityKey(backing: .software(P256.KeyAgreement.PrivateKey()))
        let groupKey = SymmetricKey(size: .bits256)

        // Wrap exactly as the admin's createAndDistribute does (ECIES under the identity pubkey).
        let wrap = try KeyWrap.wrap(groupKey, under: identity.publicKey)
        XCTAssertEqual(wrap.count, 126, "sanity: the group-key wrap is the 126-byte shape this bug hinges on")

        // Serialise it the way the server stores+returns it, then fetch through the real adapter.
        let mock = MockKeyDistributionApi()
        let versionID = UUID()
        mock.groupKeyRows = [GroupKeyWrapRow(
            groupKeyVersionID: versionID, version: 1, wrappedGroupKeyBase64: pgBase64(wrap))]
        let port = ApiClientStoragePort(api: mock)

        let rows = try await port.fetchMyGroupKeyWraps(clickID: UUID())
        let entry = try XCTUnwrap(rows.first)

        // Recover the group key with the identity key, as fetchHeldGroupKeys does.
        let recovered = try KeyWrap.unwrap(entry.wrappedGroupKey, with: identity)
        XCTAssertEqual(recovered.rawBytes, groupKey.rawBytes, "the recovered group key must equal the original")
    }

    func test_fetchRosterCiphertext_decodesOpaqueRows() async throws {
        let mock = MockKeyDistributionApi()
        let personID = UUID()
        let versionID = UUID()
        let ct = Data((0..<64).map { _ in UInt8.random(in: 0...255) })
        let ck = Data((0..<48).map { _ in UInt8.random(in: 0...255) })
        mock.rosterRows = [RosterCiphertextRow(
            personID: personID, templateIndex: 3,
            embeddingCiphertextBase64: ct.base64EncodedString(),
            modelVersion: "mfn-v1",
            groupKeyVersionID: versionID,
            wrappedContentKeyBase64: ck.base64EncodedString())]
        let port = ApiClientStoragePort(api: mock)

        let got = try await port.fetchRosterCiphertext(clickID: UUID())
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got[0].personID, personID)
        XCTAssertEqual(got[0].templateIndex, 3)
        XCTAssertEqual(got[0].embeddingCiphertext, ct)         // byte-for-byte
        XCTAssertEqual(got[0].modelVersion, "mfn-v1")
        XCTAssertEqual(got[0].groupKeyVersionID, versionID)
        XCTAssertEqual(got[0].wrappedContentKey, ck)
    }

    // MARK: - Malformed base64: fail loud, never substitute empty Data (regression)
    //
    // Prior to the fix, a row whose base64 field was truly malformed (not just Postgres
    // newline-wrapped) would silently produce `Data()` for the affected field. The downstream
    // crypto would then fail with a cryptic AES-GCM tag-mismatch error rather than an
    // actionable "server returned malformed data" error. The fix throws `MalformedServerBase64Error`.

    func test_fetchMyGroupKeyWraps_malformedBase64_throws() async {
        let mock = MockKeyDistributionApi()
        mock.groupKeyRows = [GroupKeyWrapRow(
            groupKeyVersionID: UUID(), version: 1,
            wrappedGroupKeyBase64: "!!!not-valid-base64!!!")]
        let port = ApiClientStoragePort(api: mock)

        do {
            _ = try await port.fetchMyGroupKeyWraps(clickID: UUID())
            XCTFail("Expected MalformedServerBase64Error — not silently returning Data()")
        } catch is MalformedServerBase64Error {
            // Pass: fail loud, not silent empty-data substitution.
        } catch {
            XCTFail("Expected MalformedServerBase64Error but got \(error)")
        }
    }

    func test_fetchRosterCiphertext_malformedEmbeddingBase64_throws() async {
        let mock = MockKeyDistributionApi()
        let validCK = Data((0..<48).map { _ in UInt8.random(in: 0...255) })
        mock.rosterRows = [RosterCiphertextRow(
            personID: UUID(), templateIndex: 0,
            embeddingCiphertextBase64: "!!!not-valid-base64!!!",
            modelVersion: "mfn-v1",
            groupKeyVersionID: UUID(),
            wrappedContentKeyBase64: validCK.base64EncodedString())]
        let port = ApiClientStoragePort(api: mock)

        do {
            _ = try await port.fetchRosterCiphertext(clickID: UUID())
            XCTFail("Expected MalformedServerBase64Error — not silently returning Data()")
        } catch is MalformedServerBase64Error {
            // Pass.
        } catch {
            XCTFail("Expected MalformedServerBase64Error but got \(error)")
        }
    }

    func test_fetchRosterCiphertext_malformedContentKeyBase64_throws() async {
        let mock = MockKeyDistributionApi()
        let validCT = Data((0..<64).map { _ in UInt8.random(in: 0...255) })
        mock.rosterRows = [RosterCiphertextRow(
            personID: UUID(), templateIndex: 0,
            embeddingCiphertextBase64: validCT.base64EncodedString(),
            modelVersion: "mfn-v1",
            groupKeyVersionID: UUID(),
            wrappedContentKeyBase64: "!!!not-valid-base64!!!")]
        let port = ApiClientStoragePort(api: mock)

        do {
            _ = try await port.fetchRosterCiphertext(clickID: UUID())
            XCTFail("Expected MalformedServerBase64Error — not silently returning Data()")
        } catch is MalformedServerBase64Error {
            // Pass.
        } catch {
            XCTFail("Expected MalformedServerBase64Error but got \(error)")
        }
    }
}
