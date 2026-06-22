// MyClickTests/Backend/MemberNameApiTypesTests.swift
//
// Server-blind account display names (migration 0027) — guards the Backend wire contract for the
// name RPCs: the params encode the exact `p_`-prefixed snake_case the Postgres functions declare and
// carry ciphertext as base64 TEXT (never a raw bytea param — the double-encode trap), and the row
// types decode the base64 the RPCs `encode(...)` out, surviving the Postgres 64-char newline wrap
// that the default `Data(base64Encoded:)` rejects (gotcha_postgres_base64_newlines_swift_decode).
//
// Pure Codable round-trips. No network.

import XCTest
@testable import MyClick

final class MemberNameApiTypesTests: XCTestCase {

    // MARK: - Helpers

    private func jsonObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        let obj = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(obj as? [String: Any], "expected a JSON object")
    }

    /// Re-encode bytes the way PostgreSQL `encode(bytea,'base64')` does: standard base64 with a `\n`
    /// every 64 characters. This is the exact wire shape the live RPCs return; the row types must
    /// decode it with `.ignoreUnknownCharacters`, which a downstream consumer relies on.
    private func pgBase64(_ data: Data) -> String {
        let flat = data.base64EncodedString()
        var out = ""
        var count = 0
        for ch in flat { out.append(ch); count += 1; if count == 64 { out.append("\n"); count = 0 } }
        return out
    }

    /// Decode a row from a `[String: Any]` JSON object (the shape PostgREST returns). Uses the
    /// ISO8601 date strategy so timestamptz columns (e.g. `joined_at`) decode from their string form,
    /// matching how the live Supabase decoder handles them.
    private func decodeRow<T: Decodable>(_ type: T.Type, _ object: [String: Any]) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: data)
    }

    // MARK: - Params encode snake_case + base64 TEXT

    func test_setMyDisplayNameParams_encodesBase64TextParam() throws {
        let obj = try jsonObject(SetMyDisplayNameParams(nameCiphertextBase64: "QUJD"))
        XCTAssertEqual(obj["p_name_ciphertext_b64"] as? String, "QUJD",
                       "the name crosses as base64 TEXT (never a raw bytea param)")
    }

    func test_setMemberNameParams_encodesClickIdAndBase64Text() throws {
        let clickID = UUID()
        let obj = try jsonObject(SetMemberNameParams(clickID: clickID, nameCiphertextBase64: "REVG"))
        XCTAssertEqual(obj["p_click_id"] as? String, clickID.uuidString)   // Swift encodes UUIDs uppercase; PostgREST normalises
        XCTAssertEqual(obj["p_name_ciphertext_b64"] as? String, "REVG")
    }

    func test_setPendingNameParams_encodesTokenAndBase64Text() throws {
        let obj = try jsonObject(SetPendingNameParams(inviteToken: "tok-123", nameCiphertextBase64: "R0hJ"))
        XCTAssertEqual(obj["p_invite_token"] as? String, "tok-123")
        XCTAssertEqual(obj["p_name_ciphertext_b64"] as? String, "R0hJ")
    }

    func test_createInviteParams_encodesInviterNameWhenPresent_omitsWhenNil() throws {
        let clickID = UUID()
        // With a name: the inviter-name base64 is sent under the RPC's defaulted param name.
        let withName = try jsonObject(CreateInviteParams(
            clickID: clickID, inviterNameCiphertextBase64: "SktM"))
        XCTAssertEqual(withName["p_click_id"] as? String, clickID.uuidString)
        XCTAssertEqual(withName["p_inviter_name_ciphertext"] as? String, "SktM")

        // Without a name: the param is OMITTED (so the RPC defaults it to null) — and the existing
        // 2-arg call site (clickID only) still encodes cleanly.
        let withoutName = try jsonObject(CreateInviteParams(clickID: clickID))
        XCTAssertNil(withoutName["p_inviter_name_ciphertext"],
                     "a nil inviter name must be omitted, not sent as null")
        XCTAssertNil(withoutName["p_expiry"], "a nil expiry must be omitted (RPC defaults to 7 days)")
    }

    // MARK: - Rows decode base64, surviving the Postgres newline wrap

    func test_clickMemberRow_decodesNewlineWrappedNameCiphertext() throws {
        // A long name ciphertext → many base64 chars → embedded newlines from Postgres.
        let ct = Data((0..<140).map { _ in UInt8.random(in: 0...255) })
        let wire = pgBase64(ct)
        XCTAssertTrue(wire.contains("\n"), "precondition: the wire base64 must contain newlines")

        let accountID = UUID()
        let row = try decodeRow(ClickMemberRow.self, [
            "account_id": accountID.uuidString,
            "is_admin": true,
            "can_capture": false,
            "member_name_ciphertext": wire,
            "member_name_version": 3,
        ])
        XCTAssertEqual(row.accountID, accountID)
        XCTAssertTrue(row.isAdmin)
        XCTAssertFalse(row.canCapture)
        XCTAssertEqual(row.memberNameVersion, 3)
        // The decisive assertion: the newline-wrapped base64 round-trips to the FULL bytes downstream.
        let decoded = Data(base64Encoded: try XCTUnwrap(row.memberNameCiphertextBase64),
                           options: .ignoreUnknownCharacters)
        XCTAssertEqual(decoded, ct, "Postgres line-wrapped base64 must decode byte-for-byte")
    }

    func test_clickMemberRow_nilName_decodesToNil() throws {
        let row = try decodeRow(ClickMemberRow.self, [
            "account_id": UUID().uuidString,
            "is_admin": false,
            "can_capture": true,
            "member_name_ciphertext": NSNull(),
            "member_name_version": NSNull(),
        ])
        XCTAssertNil(row.memberNameCiphertextBase64, "an unset member name decodes to nil (placeholder path)")
        XCTAssertNil(row.memberNameVersion)
    }

    func test_pendingMemberRow_decodesPendingNameCiphertext() throws {
        let ct = Data((0..<100).map { _ in UInt8.random(in: 0...255) })
        let wire = pgBase64(ct)
        let accountID = UUID()
        let row = try decodeRow(PendingMemberRow.self, [
            "account_id": accountID.uuidString,
            "joined_at": "2026-06-21T10:00:00Z",
            "pending_name_ciphertext": wire,
        ])
        XCTAssertEqual(row.accountID, accountID)
        let decoded = Data(base64Encoded: try XCTUnwrap(row.pendingNameCiphertextBase64),
                           options: .ignoreUnknownCharacters)
        XCTAssertEqual(decoded, ct)
    }

    func test_peekInviteRow_decodesInviterNameAndPubkey() throws {
        let nameCT = Data((0..<90).map { _ in UInt8.random(in: 0...255) })
        let pubkey = Data((0..<65).map { _ in UInt8.random(in: 0...255) })   // a P-256 x963 pubkey size
        let clickID = UUID()
        let row = try decodeRow(PeekInviteRow.self, [
            "click_id": clickID.uuidString,
            "click_name_placeholder": "Click 0001",
            "click_name_ciphertext": NSNull(),
            "click_category": "school",
            "member_count": 7,
            "inviter_name_ciphertext": pgBase64(nameCT),
            "inviter_identity_pubkey": pgBase64(pubkey),
        ])
        XCTAssertEqual(row.clickID, clickID)
        XCTAssertEqual(row.clickNamePlaceholder, "Click 0001")
        XCTAssertEqual(row.memberCount, 7)
        let decodedName = Data(base64Encoded: try XCTUnwrap(row.inviterNameCiphertextBase64),
                               options: .ignoreUnknownCharacters)
        XCTAssertEqual(decodedName, nameCT)
        let decodedPubkey = Data(base64Encoded: try XCTUnwrap(row.inviterIdentityPubkeyBase64),
                                 options: .ignoreUnknownCharacters)
        XCTAssertEqual(decodedPubkey, pubkey)
    }

    /// The pre-0027 PeekInviteRow shape (no inviter fields on the wire) still decodes — the new fields
    /// are optional, so a wire row that omits them lands as nil rather than failing the decode. (Guards
    /// the additive-migration window where an old server hasn't shipped the new columns yet.)
    func test_peekInviteRow_legacyShape_withoutInviterFields_decodes() throws {
        let row = try decodeRow(PeekInviteRow.self, [
            "click_id": UUID().uuidString,
            "click_name_placeholder": "Click 0002",
            "click_name_ciphertext": NSNull(),
            "click_category": "peer",
            "member_count": 3,
        ])
        XCTAssertNil(row.inviterNameCiphertextBase64)
        XCTAssertNil(row.inviterIdentityPubkeyBase64)
    }
}
