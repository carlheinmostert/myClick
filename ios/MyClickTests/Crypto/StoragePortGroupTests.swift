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

        _ = try await port.rotateGroupKey(
            clickID: clickID, expectedVersion: 3, newVersion: 4,
            memberWraps: [member], rewrappedContentKeys: [rewrap])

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
}
