// MyClickTests/BackendApiTypesTests.swift
//
// Slice 2 (2d) — guards the Backend layer's wire contract against the Postgres RPC
// surface (data-model.md §7; migrations 0006/0007/0009).
//
// The Backend layer's whole job is to speak the RPCs' exact parameter and column
// names. A Swift CodingKeys typo (e.g. "p_display_name" -> "p_displayName") would not
// fail to compile — it would fail silently at runtime when PostgREST rejects the
// unknown argument. These tests pin the JSON shape so such a drift fails in CI instead.
//
// Scope: pure Codable round-trips + the config pointer. No network. Integration tests
// against the staging branch are a separate, optional concern (they need a live session).

import XCTest
@testable import MyClick

final class BackendApiTypesTests: XCTestCase {

    // MARK: - Helpers

    /// Encode `value` to JSON and return it as a `[String: Any]` for key-level assertions.
    private func jsonObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        let obj = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(obj as? [String: Any], "expected a JSON object")
    }

    // MARK: - Config pointer

    func test_supabaseConfig_selectsEnvironmentByBuildConfiguration() {
        // The backend pointer is environment-aware (see SupabaseConfig): DEBUG builds talk
        // to the STAGING branch (gjwsgizrruxhviuffhqj), which carries the in-progress Clicks
        // migrations ahead of the staging->main gate; Release builds talk to PRODUCTION
        // (wmfunnzchykqkkeuqmev). The test suite runs under the Debug configuration, so under
        // #if DEBUG it must see staging, and the #else arm pins the Release contract so a
        // bad flip fails loudly either way.
        #if DEBUG
        XCTAssertEqual(SupabaseConfig.url.host, "gjwsgizrruxhviuffhqj.supabase.co")
        XCTAssertTrue(SupabaseConfig.isStagingBranch,
                      "DEBUG builds point at the staging branch; isStagingBranch must be true")
        XCTAssertEqual(SupabaseConfig.environmentName, "staging")
        #else
        XCTAssertEqual(SupabaseConfig.url.host, "wmfunnzchykqkkeuqmev.supabase.co")
        XCTAssertFalse(SupabaseConfig.isStagingBranch,
                       "Release builds point at production; isStagingBranch must be false")
        XCTAssertEqual(SupabaseConfig.environmentName, "production")
        #endif
        // The publishable key is the modern public key form, never a service-role key —
        // true in both environments.
        XCTAssertTrue(SupabaseConfig.publishableKey.hasPrefix("sb_publishable_"))
    }

    // MARK: - Family 1: account

    func test_createAccountParams_encodesSnakeCaseAndOmitsNilPubkey() throws {
        let obj = try jsonObject(CreateAccountParams(authRef: "a@b.com", identityPubkeyBase64: nil))
        XCTAssertEqual(obj["p_auth_ref"] as? String, "a@b.com")
        XCTAssertNil(obj["p_identity_pubkey"], "nil pubkey must be omitted, not sent as null")
    }

    func test_createAccountParams_encodesPubkeyWhenPresent() throws {
        let obj = try jsonObject(CreateAccountParams(authRef: "a@b.com", identityPubkeyBase64: "AAEC"))
        XCTAssertEqual(obj["p_identity_pubkey"] as? String, "AAEC")
    }

    // MARK: - Family 2: person

    func test_createPersonParams_mapsKeysAndCiphertext() throws {
        let id = UUID()
        // BOTH the display name AND the age band now cross as BASE64 CIPHERTEXT (E2EE at rest,
        // migrations 0020 + 0025) — never a plaintext p_display_name or a plaintext p_age_band enum.
        let obj = try jsonObject(CreatePersonParams(
            id: id, displayNameCiphertextBase64: "Y2lwaGVydGV4dA==", isSelf: true, ageBandCiphertextBase64: "YWdlLWNpcGhlcg=="))
        // The phone owns the person id (migration 0013): it maps to p_id, the RPC's first param.
        XCTAssertEqual(obj["p_id"] as? String, id.uuidString)
        XCTAssertEqual(obj["p_display_name_ciphertext"] as? String, "Y2lwaGVydGV4dA==")
        // The age band crosses as base64 ciphertext under p_age_band_ciphertext (migration 0025).
        XCTAssertEqual(obj["p_age_band_ciphertext"] as? String, "YWdlLWNpcGhlcg==")
        // The plaintext-name key AND the plaintext-enum key must be GONE — neither crosses the wire.
        XCTAssertNil(obj["p_display_name"], "no plaintext name param — names are E2EE at rest")
        XCTAssertNil(obj["p_age_band"], "no plaintext age-band enum param — age band is E2EE at rest")
        XCTAssertEqual(obj["p_is_self"] as? Bool, true)
    }

    func test_createPersonParams_defaultsMatchRpcDefaults() throws {
        // create_person defaults: is_self=false, age_band_ciphertext nil (omitted) (0025).
        let obj = try jsonObject(CreatePersonParams(id: UUID(), displayNameCiphertextBase64: "Y2lwaGVy"))
        XCTAssertEqual(obj["p_is_self"] as? Bool, false)
        // A nil age-band ciphertext must be omitted so the RPC defaults it to null (age band unset).
        XCTAssertNil(obj["p_age_band_ciphertext"], "nil age-band ciphertext must be omitted, not sent as null")
    }

    // MARK: - Family 3: click

    func test_createClickParams_mapsCiphertextNameKey_andCategoryEnum() throws {
        // The Click name is E2EE at rest (migration 0023): the param carries base64 CIPHERTEXT under
        // `p_name_ciphertext` — never a plaintext name, and never the old `p_name` key.
        let obj = try jsonObject(CreateClickParams(nameCiphertextBase64: "Y2lwaGVy", category: .school))
        XCTAssertEqual(obj["p_name_ciphertext"] as? String, "Y2lwaGVy")
        XCTAssertNil(obj["p_name"], "the legacy plaintext-name key must be gone")
        XCTAssertEqual(obj["p_category"] as? String, "school")
    }

    func test_proposeCaptureParams_omitsNilLicenceOffer() throws {
        let click = UUID(), account = UUID()
        let obj = try jsonObject(ProposeCaptureParams(clickID: click, accountID: account, licenceOffer: nil))
        // Codable encodes UUID via uuidString (uppercase); Postgres accepts it
        // case-insensitively. Assert the exact emitted form.
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj["p_account_id"] as? String, account.uuidString)
        XCTAssertNil(obj["p_licence_offer"])
    }

    // MARK: - Family 4: opt-in

    func test_optInPersonParams_mapsKeys() throws {
        let click = UUID(), person = UUID()
        let obj = try jsonObject(OptInPersonParams(clickID: click, personID: person, consentRef: "form-7"))
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
        XCTAssertEqual(obj["p_consent_ref"] as? String, "form-7")
    }

    // MARK: - Family 6: key distribution (the Storage Port)

    func test_storeEmbeddingParams_carriesBase64Ciphertext() throws {
        let person = UUID()
        let obj = try jsonObject(StoreEmbeddingParams(
            personID: person, templateIndex: 3, ciphertextBase64: "Y2lwaGVy", modelVersion: "mfn-v1"))
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
        XCTAssertEqual(obj["p_template_index"] as? Int, 3)
        XCTAssertEqual(obj["p_ciphertext"] as? String, "Y2lwaGVy")
        XCTAssertEqual(obj["p_model_version"] as? String, "mfn-v1")
    }

    func test_distributeGroupKeyParams_nestsMemberWraps() throws {
        let click = UUID(), acct = UUID()
        let params = DistributeGroupKeyParams(
            clickID: click, version: 2,
            memberWraps: [MemberWrap(accountID: acct, wrappedGroupKeyBase64: "d3JhcA==")])
        let obj = try jsonObject(params)
        XCTAssertEqual(obj["p_version"] as? Int, 2)
        let wraps = try XCTUnwrap(obj["p_member_wraps"] as? [[String: Any]])
        XCTAssertEqual(wraps.count, 1)
        // The array elements use the bare jsonb keys (account_id / wrapped_group_key),
        // NOT p_-prefixed names — they are object fields, not RPC parameters (0009).
        XCTAssertEqual(wraps[0]["account_id"] as? String, acct.uuidString)
        XCTAssertEqual(wraps[0]["wrapped_group_key"] as? String, "d3JhcA==")
    }

    // MARK: - Family 6 row decoding (table-returning RPCs)

    func test_groupKeyWrapRow_decodesFromRpcColumns() throws {
        let versionID = UUID()
        let json = """
        {"group_key_version_id":"\(versionID.uuidString)","version":4,"wrapped_group_key":"d3JhcA=="}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(GroupKeyWrapRow.self, from: json)
        XCTAssertEqual(row.groupKeyVersionID, versionID)
        XCTAssertEqual(row.version, 4)
        XCTAssertEqual(row.wrappedGroupKeyBase64, "d3JhcA==")
    }

    func test_rosterCiphertextRow_decodesFromRpcColumns() throws {
        let person = UUID(), versionID = UUID()
        let json = """
        {"person_id":"\(person.uuidString)","template_index":0,
         "embedding_ciphertext":"ZW1i","model_version":"mfn-v1",
         "group_key_version_id":"\(versionID.uuidString)","wrapped_content_key":"d2Nr"}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(RosterCiphertextRow.self, from: json)
        XCTAssertEqual(row.personID, person)
        XCTAssertEqual(row.templateIndex, 0)
        XCTAssertEqual(row.embeddingCiphertextBase64, "ZW1i")
        XCTAssertEqual(row.modelVersion, "mfn-v1")
        XCTAssertEqual(row.groupKeyVersionID, versionID)
        XCTAssertEqual(row.wrappedContentKeyBase64, "d2Nr")
    }

    func test_rosterCiphertextRow_tolerantOfNullModelVersion() throws {
        // model_version is nullable text in the schema; the row type models it optional.
        let person = UUID(), versionID = UUID()
        let json = """
        {"person_id":"\(person.uuidString)","template_index":1,
         "embedding_ciphertext":"ZW1i","model_version":null,
         "group_key_version_id":"\(versionID.uuidString)","wrapped_content_key":"d2Nr"}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(RosterCiphertextRow.self, from: json)
        XCTAssertNil(row.modelVersion)
    }

    // MARK: - Construction smoke test (the layer links)

    func test_backendApiClient_isConstructible() {
        // Exercises the shared Backend wiring: a non-nil client/auth/api means the
        // SupabaseClient init + AuthService/ApiClient init all link against supabase-swift.
        XCTAssertNotNil(Backend.client)
        XCTAssertNotNil(Backend.auth)
        XCTAssertNotNil(Backend.api)
    }
}
