// MyClickTests/Backend/ApiClientTests.swift
//
// RPC-gateway wire-contract coverage for `ApiClient` (Backend/ApiClient.swift) — issue #314.
//
// SCOPE & LIMIT (read first):
//   `ApiClient` is `init(client: SupabaseClient)` — it holds a CONCRETE `SupabaseClient` (a `final
//   class` from the supabase-swift package), and every method funnels through the private
//   `callReturning` / `callVoid` / `callTable` helpers, which call `client.rpc(name, params:).execute()`.
//   There is NO protocol seam over the Supabase client and `rpc(...)` builds a real PostgREST request,
//   so the runtime "right RPC name reaches the wire" path is NOT unit-testable without standing up a
//   live backend — and we deliberately do not stand up a network client here (CLAUDE.md: no live
//   backend in unit tests; the existing seam tests, e.g. EnrolmentBackendWriterTests, fake the narrow
//   feature protocols, not the SupabaseClient).
//
//   What IS genuinely unit-testable is the OTHER half of the gateway contract — the half that decides
//   what crosses the wire and how the response is read back: the `Params` ENCODERS (do they emit the
//   exact `p_`-prefixed snake_case the Postgres RPCs declare? do they carry ciphertext as base64 TEXT
//   rather than a raw bytea param — the double-encode trap? do they OMIT nil optionals rather than send
//   `null`?) and the return-ROW DECODERS (do they read the PostgREST/`encode(bytea,'base64')` shape,
//   including the 64-char newline wrap and ISO8601 timestamps?). A drift in either silently breaks every
//   method that wraps that RPC, with no compile-time signal — exactly what a contract test pins.
//
//   This file extends MemberNameApiTypesTests' approach to the RPC families that had NO direct
//   round-trip coverage: account/identity (F1), person + guardianship + co-guardianship (F2), click
//   membership join/admit (F3), opt-in (F4), and the key-distribution storage port (F6), including its
//   nested jsonb-array params (`member_wraps[]`) and rows.
//
// Pure Codable round-trips. No network. No production code change.

import XCTest
@testable import MyClick

final class ApiClientTests: XCTestCase {

    // MARK: - Helpers (mirrors MemberNameApiTypesTests so the conventions stay consistent)

    /// Encode a value and re-read it as a JSON object — the shape the Supabase encoder hands to PostgREST.
    private func jsonObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        let obj = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(obj as? [String: Any], "expected a JSON object")
    }

    /// Re-encode bytes the way PostgreSQL `encode(bytea,'base64')` does: standard base64 with a `\n`
    /// every 64 characters. This is the exact wire shape the live RPCs return; the row types must decode
    /// it with `.ignoreUnknownCharacters` (gotcha_postgres_base64_newlines_swift_decode).
    private func pgBase64(_ data: Data) -> String {
        let flat = data.base64EncodedString()
        var out = ""
        var count = 0
        for ch in flat { out.append(ch); count += 1; if count == 64 { out.append("\n"); count = 0 } }
        return out
    }

    /// Decode a row from a `[String: Any]` JSON object (the shape PostgREST returns), with the ISO8601
    /// date strategy so `timestamptz` columns decode from their string form — matching the live decoder.
    private func decodeRow<T: Decodable>(_ type: T.Type, _ object: [String: Any]) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: data)
    }

    private func randomBytes(_ n: Int) -> Data { Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }

    // =====================================================================================
    // MARK: - Family 1: account + identity params
    // =====================================================================================

    func test_createAccountParams_encodesSnakeCase_andOmitsNilPubkey() throws {
        // With a pubkey present.
        let withKey = try jsonObject(CreateAccountParams(authRef: "a@b.com", identityPubkeyBase64: "UFVC"))
        XCTAssertEqual(withKey["p_auth_ref"] as? String, "a@b.com")
        XCTAssertEqual(withKey["p_identity_pubkey"] as? String, "UFVC",
                       "the SE pubkey crosses as base64 TEXT under the RPC's declared param name")

        // Nil pubkey: OMITTED (so the RPC defaults it), never sent as an explicit null.
        let withoutKey = try jsonObject(CreateAccountParams(authRef: "a@b.com", identityPubkeyBase64: nil))
        XCTAssertEqual(withoutKey["p_auth_ref"] as? String, "a@b.com")
        XCTAssertNil(withoutKey["p_identity_pubkey"], "a nil pubkey must be omitted, not encoded as null")
        XCTAssertEqual(withoutKey.count, 1, "only the non-nil param crosses the wire")
    }

    func test_publishIdentityKeyParams_encodesPubkeyAsBase64Text() throws {
        let obj = try jsonObject(PublishIdentityKeyParams(pubkeyBase64: "QkFTRTY0"))
        XCTAssertEqual(obj["p_pubkey"] as? String, "QkFTRTY0",
                       "the device SE pubkey crosses as base64 TEXT (not a raw bytea param)")
        XCTAssertEqual(obj.count, 1)
    }

    // =====================================================================================
    // MARK: - Family 2: person + guardianship params
    // =====================================================================================

    func test_createPersonParams_carriesCiphertextAsBase64Text_neverPlaintext() throws {
        let id = UUID()
        let nameCT = "bmFtZQ=="          // base64 ciphertext placeholder; a plaintext name is NEVER sent
        let ageCT = "YWdl"
        let obj = try jsonObject(CreatePersonParams(
            id: id, displayNameCiphertextBase64: nameCT, isSelf: true, ageBandCiphertextBase64: ageCT))
        XCTAssertEqual(obj["p_id"] as? String, id.uuidString)
        XCTAssertEqual(obj["p_display_name_ciphertext"] as? String, nameCT,
                       "the name crosses as base64 ciphertext TEXT — the server never sees a readable name")
        XCTAssertEqual(obj["p_is_self"] as? Bool, true)
        XCTAssertEqual(obj["p_age_band_ciphertext"] as? String, ageCT)
    }

    func test_createPersonParams_defaultsIsSelfFalse_andOmitsNilAgeBand() throws {
        // The 2-arg call site (id + name only) must encode cleanly: isSelf defaults false, age band omitted.
        let id = UUID()
        let obj = try jsonObject(CreatePersonParams(id: id, displayNameCiphertextBase64: "Y3Q="))
        XCTAssertEqual(obj["p_is_self"] as? Bool, false, "isSelf defaults to false (a dependent, not the holder)")
        XCTAssertNil(obj["p_age_band_ciphertext"], "a nil age band must be omitted, not sent as null")
    }

    func test_reenrollPersonParams_encodesPersonId() throws {
        let personID = UUID()
        let obj = try jsonObject(ReenrollPersonParams(personID: personID))
        XCTAssertEqual(obj["p_person_id"] as? String, personID.uuidString)
        XCTAssertEqual(obj.count, 1)
    }

    func test_acceptGuardianParams_encodesPersonId() throws {
        let personID = UUID()
        let obj = try jsonObject(AcceptGuardianParams(personID: personID))
        XCTAssertEqual(obj["p_person_id"] as? String, personID.uuidString)
    }

    func test_handoverPersonParams_encodesBothAccountTargets() throws {
        let personID = UUID(); let newAccount = UUID()
        let obj = try jsonObject(HandoverPersonParams(personID: personID, newAccountID: newAccount))
        XCTAssertEqual(obj["p_person_id"] as? String, personID.uuidString)
        XCTAssertEqual(obj["p_new_account_id"] as? String, newAccount.uuidString)
    }

    func test_setBiometricPauseParams_omitsNilReason_keepsPresentReason() throws {
        let personID = UUID()
        // Default init: reason nil -> omitted.
        let noReason = try jsonObject(SetBiometricPauseParams(personID: personID))
        XCTAssertEqual(noReason["p_person_id"] as? String, personID.uuidString)
        XCTAssertNil(noReason["p_reason"], "a nil pause reason must be omitted, not sent as null")
        XCTAssertEqual(noReason.count, 1)
        // With a reason.
        let withReason = try jsonObject(SetBiometricPauseParams(personID: personID, reason: "lost device"))
        XCTAssertEqual(withReason["p_reason"] as? String, "lost device")
    }

    // Co-guardianship request family (#339) — the second-guardian path for the duplicate-child case.

    func test_requestGuardianshipParams_encodesPersonAndClickScope() throws {
        let personID = UUID(); let clickID = UUID()
        let obj = try jsonObject(RequestGuardianshipParams(personID: personID, clickID: clickID))
        XCTAssertEqual(obj["p_person_id"] as? String, personID.uuidString,
                       "the EXISTING (other guardian's) person record to co-guardian")
        XCTAssertEqual(obj["p_click_id"] as? String, clickID.uuidString,
                       "the request is Click-scoped server-side — the duplicate knowledge never leaks the Click")
    }

    func test_acceptAndDeclineGuardianshipRequestParams_encodeRequestId() throws {
        let requestID = UUID()
        let accept = try jsonObject(AcceptGuardianshipRequestParams(requestID: requestID))
        XCTAssertEqual(accept["p_request_id"] as? String, requestID.uuidString)
        let decline = try jsonObject(DeclineGuardianshipRequestParams(requestID: requestID))
        XCTAssertEqual(decline["p_request_id"] as? String, requestID.uuidString)
    }

    // =====================================================================================
    // MARK: - Family 3: click membership join/admit params
    // =====================================================================================

    func test_joinClickParams_encodesInviteToken() throws {
        let obj = try jsonObject(JoinClickParams(inviteToken: "tok-abc-123"))
        XCTAssertEqual(obj["p_invite_token"] as? String, "tok-abc-123")
        XCTAssertEqual(obj.count, 1)
    }

    func test_admitMemberParams_encodesClickAndAccount() throws {
        let clickID = UUID(); let accountID = UUID()
        let obj = try jsonObject(AdmitMemberParams(clickID: clickID, accountID: accountID))
        XCTAssertEqual(obj["p_click_id"] as? String, clickID.uuidString)
        XCTAssertEqual(obj["p_account_id"] as? String, accountID.uuidString)
    }

    func test_acceptCaptureParams_encodesClickId() throws {
        let clickID = UUID()
        let obj = try jsonObject(AcceptCaptureParams(clickID: clickID))
        XCTAssertEqual(obj["p_click_id"] as? String, clickID.uuidString)
        XCTAssertEqual(obj.count, 1)
    }

    func test_proposeCaptureParams_omitsNilLicenceOffer() throws {
        let clickID = UUID(); let accountID = UUID()
        let withoutOffer = try jsonObject(ProposeCaptureParams(clickID: clickID, accountID: accountID, licenceOffer: nil))
        XCTAssertEqual(withoutOffer["p_click_id"] as? String, clickID.uuidString)
        XCTAssertEqual(withoutOffer["p_account_id"] as? String, accountID.uuidString)
        XCTAssertNil(withoutOffer["p_licence_offer"], "a nil licence offer must be omitted, not sent as null")
        let offer = UUID()
        let withOffer = try jsonObject(ProposeCaptureParams(clickID: clickID, accountID: accountID, licenceOffer: offer))
        XCTAssertEqual(withOffer["p_licence_offer"] as? String, offer.uuidString)
    }

    // =====================================================================================
    // MARK: - Family 4: opt-in params
    // =====================================================================================

    func test_optInPersonParams_omitsNilConsentRef() throws {
        let clickID = UUID(); let personID = UUID()
        let noRef = try jsonObject(OptInPersonParams(clickID: clickID, personID: personID, consentRef: nil))
        XCTAssertEqual(noRef["p_click_id"] as? String, clickID.uuidString)
        XCTAssertEqual(noRef["p_person_id"] as? String, personID.uuidString)
        XCTAssertNil(noRef["p_consent_ref"], "a nil consent ref must be omitted, not sent as null")
        let withRef = try jsonObject(OptInPersonParams(clickID: clickID, personID: personID, consentRef: "form-7"))
        XCTAssertEqual(withRef["p_consent_ref"] as? String, "form-7")
    }

    func test_approveOptinParams_encodesOptinId() throws {
        let optinID = UUID()
        let obj = try jsonObject(ApproveOptinParams(optinID: optinID))
        XCTAssertEqual(obj["p_optin_id"] as? String, optinID.uuidString)
    }

    // =====================================================================================
    // MARK: - Family 6: key-distribution storage port — params (incl. nested jsonb arrays)
    // =====================================================================================

    func test_storeEmbeddingParams_carriesEncryptedTemplateAsBase64Text() throws {
        let personID = UUID()
        let obj = try jsonObject(StoreEmbeddingParams(
            personID: personID, templateIndex: 3, ciphertextBase64: "ZW5j", modelVersion: "mfn-v2"))
        XCTAssertEqual(obj["p_person_id"] as? String, personID.uuidString)
        XCTAssertEqual(obj["p_template_index"] as? Int, 3, "0..5 — which of the six template slots")
        XCTAssertEqual(obj["p_ciphertext"] as? String, "ZW5j",
                       "the encrypted template crosses as base64 TEXT (raw frames never persist server-side)")
        XCTAssertEqual(obj["p_model_version"] as? String, "mfn-v2")
    }

    /// `member_wraps[]` is a jsonb array of objects with BARE (un-prefixed) field names — they are object
    /// fields, not RPC parameters. This is the subtle distinction the layer's CodingKeys encode, and it's
    /// exactly the kind of nested-shape drift that's invisible at compile time.
    func test_distributeGroupKeyParams_encodesNestedMemberWrapsWithBareFieldNames() throws {
        let clickID = UUID()
        let a1 = UUID(); let a2 = UUID()
        let params = DistributeGroupKeyParams(clickID: clickID, version: 5, memberWraps: [
            MemberWrap(accountID: a1, wrappedGroupKeyBase64: "d3JhcDE="),
            MemberWrap(accountID: a2, wrappedGroupKeyBase64: "d3JhcDI="),
        ])
        let obj = try jsonObject(params)
        XCTAssertEqual(obj["p_click_id"] as? String, clickID.uuidString)
        XCTAssertEqual(obj["p_version"] as? Int, 5)
        let wraps = try XCTUnwrap(obj["p_member_wraps"] as? [[String: Any]], "member_wraps is a jsonb array")
        XCTAssertEqual(wraps.count, 2)
        // The decisive assertion: nested elements use bare field names (account_id / wrapped_group_key),
        // NOT the p_-prefixed RPC-param convention — they are jsonb object fields.
        XCTAssertEqual(wraps[0]["account_id"] as? String, a1.uuidString)
        XCTAssertEqual(wraps[0]["wrapped_group_key"] as? String, "d3JhcDE=")
        XCTAssertNil(wraps[0]["p_account_id"], "nested element fields are NOT p_-prefixed (jsonb, not RPC params)")
        XCTAssertEqual(wraps[1]["account_id"] as? String, a2.uuidString)
        XCTAssertEqual(wraps[1]["wrapped_group_key"] as? String, "d3JhcDI=")
    }

    // =====================================================================================
    // MARK: - Return-row decoders (the read-back half of the gateway)
    // =====================================================================================

    /// The caller's wrapped group key arrives newline-wrapped from Postgres `encode(bytea,'base64')`;
    /// it must round-trip to the FULL bytes (the SE then unwraps it).
    func test_groupKeyWrapRow_decodesNewlineWrappedWrappedKey() throws {
        let versionID = UUID()
        let wrapped = randomBytes(120)            // long enough to force a base64 newline
        let wire = pgBase64(wrapped)
        XCTAssertTrue(wire.contains("\n"), "precondition: the wire base64 must contain newlines")

        let row = try decodeRow(GroupKeyWrapRow.self, [
            "group_key_version_id": versionID.uuidString,
            "version": 4,
            "wrapped_group_key": wire,
        ])
        XCTAssertEqual(row.groupKeyVersionID, versionID)
        XCTAssertEqual(row.version, 4)
        let decoded = Data(base64Encoded: row.wrappedGroupKeyBase64, options: .ignoreUnknownCharacters)
        XCTAssertEqual(decoded, wrapped, "Postgres line-wrapped base64 must decode byte-for-byte")
    }

    /// A roster row carries two opaque ciphertext fields (the embedding template + the wrapped content
    /// key). Both must survive the newline wrap; `model_version` is optional and decodes nil when absent.
    func test_rosterCiphertextRow_decodesOpaqueCiphertexts_andOptionalModelVersion() throws {
        let personID = UUID(); let versionID = UUID()
        let embedding = randomBytes(110); let wrappedKey = randomBytes(96)
        let row = try decodeRow(RosterCiphertextRow.self, [
            "person_id": personID.uuidString,
            "template_index": 2,
            "embedding_ciphertext": pgBase64(embedding),
            "model_version": NSNull(),               // unset on a legacy row
            "group_key_version_id": versionID.uuidString,
            "wrapped_content_key": pgBase64(wrappedKey),
        ])
        XCTAssertEqual(row.personID, personID)
        XCTAssertEqual(row.templateIndex, 2)
        XCTAssertNil(row.modelVersion, "an unset model_version decodes to nil")
        XCTAssertEqual(row.groupKeyVersionID, versionID)
        XCTAssertEqual(Data(base64Encoded: row.embeddingCiphertextBase64, options: .ignoreUnknownCharacters), embedding)
        XCTAssertEqual(Data(base64Encoded: row.wrappedContentKeyBase64, options: .ignoreUnknownCharacters), wrappedKey)
    }

    /// A recognised-person row in the happy path: name ciphertext present, group-key wrap present, an
    /// ISO8601 `opted_in_at` timestamp decoding to a Date.
    func test_recognisedPersonRow_decodesHappyPath_withCiphertextAndDate() throws {
        let personID = UUID(); let versionID = UUID()
        let nameCT = randomBytes(80); let wrappedKey = randomBytes(96)
        let row = try decodeRow(RecognisedPersonRow.self, [
            "person_id": personID.uuidString,
            "display_name_ciphertext": pgBase64(nameCT),
            "name_needs_backfill": false,
            "group_key_version_id": versionID.uuidString,
            "wrapped_content_key": pgBase64(wrappedKey),
            "opted_in_at": "2026-06-21T10:00:00Z",
        ])
        XCTAssertEqual(row.personID, personID)
        XCTAssertFalse(row.nameNeedsBackfill)
        XCTAssertEqual(row.groupKeyVersionID, versionID)
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(row.displayNameCiphertextBase64),
                            options: .ignoreUnknownCharacters), nameCT)
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(row.wrappedContentKeyBase64),
                            options: .ignoreUnknownCharacters), wrappedKey)
        XCTAssertEqual(row.optedInAt, ISO8601DateFormatter().date(from: "2026-06-21T10:00:00Z"))
    }

    /// The fail-closed shape: a legacy/partial row with no name ciphertext and no `.group` wrap. The
    /// optionals must decode to nil (the member then falls back to a neutral placeholder, never a leak) —
    /// not throw and lose the whole roster.
    func test_recognisedPersonRow_failClosed_nilCiphertextAndWrap_decodeToNil() throws {
        let personID = UUID()
        let row = try decodeRow(RecognisedPersonRow.self, [
            "person_id": personID.uuidString,
            "display_name_ciphertext": NSNull(),
            "name_needs_backfill": true,
            "group_key_version_id": NSNull(),
            "wrapped_content_key": NSNull(),
            "opted_in_at": "2026-06-21T10:00:00Z",
        ])
        XCTAssertEqual(row.personID, personID)
        XCTAssertTrue(row.nameNeedsBackfill, "a legacy plaintext row flags it needs backfill")
        XCTAssertNil(row.displayNameCiphertextBase64)
        XCTAssertNil(row.groupKeyVersionID, "a malformed partial opt-in (no .group wrap) decodes to nil, fail-closed")
        XCTAssertNil(row.wrappedContentKeyBase64)
    }

    // =====================================================================================
    // MARK: - Family 6 remainder: fetch_my_person_vault_wrap params
    // =====================================================================================

    /// `fetch_my_person_vault_wrap` returns an optional `String?` and was previously the only
    /// optional-returning RPC that bypassed `wrappingRpcErrors`. Verify its params encode correctly
    /// so a fix regression is caught (it must reach the wire with the `p_person_id` key the RPC
    /// declares, not a default camelCase key that PostgREST would silently reject).
    func test_fetchMyPersonVaultWrapParams_encodesPersonId() throws {
        let personID = UUID()
        let obj = try jsonObject(FetchMyPersonVaultWrapParams(personID: personID))
        XCTAssertEqual(obj["p_person_id"] as? String, personID.uuidString,
                       "the person id must be sent under the p_person_id RPC param — camelCase would silently 404")
        XCTAssertEqual(obj.count, 1, "no extra keys cross the wire")
    }
}
