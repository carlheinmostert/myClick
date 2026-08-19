import XCTest
@testable import MyClick

/// Codable round-trips for the Family-3 click-read row/param types (Plan 2, migration 0016).
/// The rows decode the BARE column names `list_my_clicks` / `peek_invite` emit (no `p_` prefix);
/// the params encode the `p_`-prefixed RPC argument names. These pin the wire contract without a
/// live backend — the verification bar this plan rests on, since `list_my_clicks` is not yet on
/// the production Supabase project.
final class ClicksApiTypesTests: XCTestCase {
    func test_myClickRow_decodesCiphertextNameColumns() throws {
        // The Click name is now BASE64 CIPHERTEXT (E2EE at rest, migration 0023) + a backfill flag —
        // no plaintext `name` column on the wire.
        let json = """
        {"click_id":"11111111-1111-1111-1111-111111111111","name_ciphertext":"Y2lwaGVy","name_needs_backfill":false,
         "category":"school","can_capture":false,"is_admin":true,"state":"active","member_count":12}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(MyClickRow.self, from: json)
        XCTAssertEqual(row.nameCiphertextBase64, "Y2lwaGVy")
        XCTAssertFalse(row.nameNeedsBackfill)
        XCTAssertEqual(row.category, .school)
        XCTAssertEqual(row.isAdmin, true)
        XCTAssertEqual(row.state, .active)
        XCTAssertEqual(row.memberCount, 12)
        // `id` mirrors `clickID` so the row is directly `Identifiable` in a `ForEach`.
        XCTAssertEqual(row.id, row.clickID)
    }

    func test_myClickRow_decodesStreamingColumnsWithDefaultsWhenAbsent() throws {
        // Migration 0052: streaming columns decode-optional — absent pre-migration, populated after.
        let without = """
        {"click_id":"11111111-1111-1111-1111-111111111111","name_ciphertext":"Y2lwaGVy","name_needs_backfill":false,
         "category":"school","can_capture":false,"is_admin":true,"state":"active","member_count":12}
        """.data(using: .utf8)!
        let rowWithout = try JSONDecoder().decode(MyClickRow.self, from: without)
        XCTAssertFalse(rowWithout.streamingEnabled)
        XCTAssertEqual(rowWithout.streamTtlDays, 30)

        let withStreaming = """
        {"click_id":"11111111-1111-1111-1111-111111111111","name_ciphertext":"Y2lwaGVy","name_needs_backfill":false,
         "category":"school","can_capture":false,"is_admin":true,"state":"active","member_count":12,
         "streaming_enabled":true,"stream_ttl_days":14}
        """.data(using: .utf8)!
        let rowWith = try JSONDecoder().decode(MyClickRow.self, from: withStreaming)
        XCTAssertTrue(rowWith.streamingEnabled)
        XCTAssertEqual(rowWith.streamTtlDays, 14)
    }

    /// Migration 0134 / ADR-0063 Decision 1 — a Click may carry a SERVER-VISIBLE name. This pins the
    /// wire contract's sharpest edge: "this Click has no server-visible name" (absent, or SQL NULL)
    /// and "this Click's server-visible name is the empty string" must stay DISTINGUISHABLE after
    /// decoding. The server read is careful never to coalesce them; a client that normalised `""` to
    /// nil would undo that in the last ten feet.
    func test_myClickRow_serverVisibleName_nilAndEmptyStayDistinguishable() throws {
        let head = """
        {"click_id":"11111111-1111-1111-1111-111111111111","name_ciphertext":"Y2lwaGVy","name_needs_backfill":false,
         "category":"school","can_capture":false,"is_admin":true,"state":"active","member_count":12
        """

        // 1. ABSENT — the pre-0134 response shape, which the currently-deployed app must keep
        //    decoding. Reads as "no server-visible name", the right answer for every Click that
        //    predates the migration.
        let absent = try JSONDecoder().decode(MyClickRow.self, from: (head + "}").data(using: .utf8)!)
        XCTAssertNil(absent.nameServerVisible)
        XCTAssertFalse(absent.nameServerVisibleIsSet)

        // 2. SQL NULL — post-0134, a Click whose admin has not published a name. Same meaning.
        let null = try JSONDecoder().decode(MyClickRow.self, from: (
            head + ",\"name_server_visible\":null,\"name_server_visible_is_set\":false}"
        ).data(using: .utf8)!)
        XCTAssertNil(null.nameServerVisible)
        XCTAssertFalse(null.nameServerVisibleIsSet)

        // 3. THE EMPTY STRING — a Click whose server-visible name IS "". Different fact, and it must
        //    survive as one: the string stays `""` (not nil) and the flag stays TRUE.
        let empty = try JSONDecoder().decode(MyClickRow.self, from: (
            head + ",\"name_server_visible\":\"\",\"name_server_visible_is_set\":true}"
        ).data(using: .utf8)!)
        XCTAssertEqual(empty.nameServerVisible, "")
        XCTAssertNotNil(empty.nameServerVisible,
                        "the empty string was collapsed into nil — nil and \"\" are different facts about a Click")
        XCTAssertTrue(empty.nameServerVisibleIsSet)

        // 4. A published name reads back verbatim.
        let named = try JSONDecoder().decode(MyClickRow.self, from: (
            head + ",\"name_server_visible\":\"Grade 3 Photos\",\"name_server_visible_is_set\":true}"
        ).data(using: .utf8)!)
        XCTAssertEqual(named.nameServerVisible, "Grade 3 Photos")
        XCTAssertTrue(named.nameServerVisibleIsSet)
    }

    /// The write side of the same distinction. `nil` must be OMITTED from the RPC body (so the SQL
    /// default applies and the field is left alone), never sent as an explicit null or an empty
    /// string — both of which mean something else to `update_click`, which refuses a blank name and
    /// takes a separate explicit flag to clear one.
    func test_updateClickParams_omitsServerVisibleNameWhenNil() throws {
        let bare = UpdateClickParams(clickID: UUID(), nameCiphertextBase64: "Y2lwaGVy")
        let bareJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(bare)) as? [String: Any])
        XCTAssertNil(bareJSON["p_name_server_visible"],
                     "a rename that says nothing about the readable name must not send the key at all")
        XCTAssertNil(bareJSON["p_clear_name_server_visible"])

        let publishing = UpdateClickParams(clickID: UUID(), nameServerVisible: "Grade 3 Photos")
        let publishJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(publishing)) as? [String: Any])
        XCTAssertEqual(publishJSON["p_name_server_visible"] as? String, "Grade 3 Photos")
        XCTAssertNil(publishJSON["p_name_ciphertext"])

        let clearing = UpdateClickParams(clickID: UUID(), clearNameServerVisible: true)
        let clearJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(clearing)) as? [String: Any])
        XCTAssertEqual(clearJSON["p_clear_name_server_visible"] as? Bool, true)
        XCTAssertNil(clearJSON["p_name_server_visible"],
                     "clearing is its own argument — it must not also send a name")
    }

    /// `create_click` still REQUIRES the sealed name (ADR-0063 §3.6 — the guard "should keep
    /// refusing"), so the params type always carries the ciphertext, and the readable name is an
    /// addition that is omitted unless somebody publishes one. The family auto-create passes nil,
    /// which is why every family Click stays sealed-only.
    func test_createClickParams_omitsServerVisibleNameWhenNil() throws {
        let bare = CreateClickParams(nameCiphertextBase64: "Y2lwaGVy", category: .family)
        let bareJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(bare)) as? [String: Any])
        XCTAssertEqual(bareJSON["p_name_ciphertext"] as? String, "Y2lwaGVy")
        XCTAssertNil(bareJSON["p_name_server_visible"])

        let published = CreateClickParams(nameCiphertextBase64: "Y2lwaGVy", category: .school,
                                          nameServerVisible: "Gala Evening")
        let publishedJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(published)) as? [String: Any])
        XCTAssertEqual(publishedJSON["p_name_ciphertext"] as? String, "Y2lwaGVy",
                       "the sealed name is still required — the readable one is an addition, not a replacement")
        XCTAssertEqual(publishedJSON["p_name_server_visible"] as? String, "Gala Evening")
    }

    func test_myClickRow_legacyNilCiphertextNeedsBackfill() throws {
        let json = """
        {"click_id":"11111111-1111-1111-1111-111111111111","name_ciphertext":null,"name_needs_backfill":true,
         "category":"peer","can_capture":true,"is_admin":false,"state":"active","member_count":3}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(MyClickRow.self, from: json)
        XCTAssertNil(row.nameCiphertextBase64)
        XCTAssertTrue(row.nameNeedsBackfill)
    }

    func test_peekInviteRow_decodesDerivedPlaceholderOnly_noCiphertext() throws {
        // Migration 0024: the previewer is not a member and not entitled to the name, so the read
        // returns ONLY the DERIVED non-PII id-stub placeholder — never the plaintext name and never the
        // ciphertext (the column is gone). The wire carries no Click name material at all here.
        let json = """
        {"click_id":"22222222-2222-2222-2222-222222222222","click_name_placeholder":"Click 2222",
         "click_category":"school","member_count":12}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(PeekInviteRow.self, from: json)
        XCTAssertEqual(row.clickNamePlaceholder, "Click 2222")
        XCTAssertEqual(row.clickCategory, .school)
        XCTAssertEqual(row.memberCount, 12)
    }

    func test_membershipState_roundTrips() throws {
        for s in [MembershipState.pending, .active, .left, .removed] {
            let data = try JSONEncoder().encode(s)
            XCTAssertEqual(try JSONDecoder().decode(MembershipState.self, from: data), s)
        }
    }

    func test_optinState_roundTripsIncludingSnakeCase() throws {
        // The wire labels are the Postgres enum labels; opted_out maps to the camelCase case.
        XCTAssertEqual(try JSONDecoder().decode(OptInState.self, from: "\"opted_out\"".data(using: .utf8)!), .optedOut)
        for s in [OptInState.pending, .approved, .rejected, .optedOut] {
            let data = try JSONEncoder().encode(s)
            XCTAssertEqual(try JSONDecoder().decode(OptInState.self, from: data), s)
        }
    }

    func test_personClickExposureRow_decodesPersonAndClickCiphertextColumns() throws {
        // Both the person name (0020) and the Click name (0023) are BASE64 CIPHERTEXT; the Click name
        // also carries a non-PII placeholder + its own backfill flag (the caller may not be a member).
        let json = """
        {"person_id":"33333333-3333-3333-3333-333333333333","person_name_ciphertext":"Y2lwaGVy","name_needs_backfill":false,
         "click_id":"44444444-4444-4444-4444-444444444444","click_name_placeholder":"Click 4444",
         "click_name_ciphertext":"Y2xpY2s=","click_name_needs_backfill":false,
         "click_category":"school","optin_state":"pending","i_admin":true}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(PersonClickExposureRow.self, from: json)
        XCTAssertEqual(row.personNameCiphertextBase64, "Y2lwaGVy")
        XCTAssertFalse(row.nameNeedsBackfill)
        XCTAssertEqual(row.clickNamePlaceholder, "Click 4444")
        XCTAssertEqual(row.clickNameCiphertextBase64, "Y2xpY2s=")
        XCTAssertFalse(row.clickNameNeedsBackfill)
        XCTAssertEqual(row.clickCategory, .school)
        XCTAssertEqual(row.optinState, .pending)
        XCTAssertTrue(row.iAdmin)
        // The composite id is stable per (person, Click) so the row is `Identifiable` in a `ForEach`.
        XCTAssertEqual(row.id, "33333333-3333-3333-3333-333333333333:44444444-4444-4444-4444-444444444444")
    }

    func test_personClickExposureRow_legacyRowNilCiphertextNeedsBackfill() throws {
        // An unconverted legacy row: NULL person ciphertext + name_needs_backfill true; the Click name
        // may also be legacy (NULL ciphertext, placeholder fallback). No server plaintext is returned.
        let json = """
        {"person_id":"33333333-3333-3333-3333-333333333333","person_name_ciphertext":null,"name_needs_backfill":true,
         "click_id":"44444444-4444-4444-4444-444444444444","click_name_placeholder":"Click 4444",
         "click_name_ciphertext":null,"click_name_needs_backfill":true,
         "click_category":"school","optin_state":"approved","i_admin":false}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(PersonClickExposureRow.self, from: json)
        XCTAssertNil(row.personNameCiphertextBase64)
        XCTAssertTrue(row.nameNeedsBackfill)
        XCTAssertNil(row.clickNameCiphertextBase64)
        XCTAssertTrue(row.clickNameNeedsBackfill)
        XCTAssertEqual(row.clickNamePlaceholder, "Click 4444")
    }

    func test_pendingApprovalRow_decodesNameCiphertextAndWrap() throws {
        // get_pending_approvals (migration 0022): the pending child's name as base64 ciphertext + the
        // `.group` content-key wrap + its version, so the admin recovers the content key and decrypts.
        let json = """
        {"optin_id":"66666666-6666-6666-6666-666666666666","person_id":"77777777-7777-7777-7777-777777777777",
         "display_name_ciphertext":"Y2lwaGVy","name_needs_backfill":false,
         "group_key_version_id":"88888888-8888-8888-8888-888888888888","wrapped_content_key":"d3JhcA==",
         "opted_in_at":"2024-06-10T00:00:00Z","consent_ref":null,"outlier_flag":false}
        """.data(using: .utf8)!
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let row = try dec.decode(PendingApprovalRow.self, from: json)
        XCTAssertEqual(row.displayNameCiphertextBase64, "Y2lwaGVy")
        XCTAssertFalse(row.nameNeedsBackfill)
        XCTAssertEqual(row.groupKeyVersionID?.uuidString, "88888888-8888-8888-8888-888888888888")
        XCTAssertEqual(row.wrappedContentKeyBase64, "d3JhcA==")
        XCTAssertFalse(row.outlierFlag)
    }

    func test_myPersonRow_decodesNameAndAgeBandCiphertextAndBackfillFlags() throws {
        // fetch_my_persons (migrations 0020 + 0025): the owner's people list, BOTH the name AND the age
        // band as base64 ciphertext, with per-field backfill flags. A converted row carries ciphertext
        // for both, a nil age_band_legacy, and both backfill flags false.
        let json = """
        {"person_id":"55555555-5555-5555-5555-555555555555","display_name_ciphertext":"Y2lwaGVy",
         "is_self":false,"age_band_ciphertext":"YWdlLWNpcGhlcg==","age_band_legacy":null,
         "name_needs_backfill":false,"age_band_needs_backfill":false}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(MyPersonRow.self, from: json)
        XCTAssertEqual(row.displayNameCiphertextBase64, "Y2lwaGVy")
        XCTAssertEqual(row.ageBandCiphertextBase64, "YWdlLWNpcGhlcg==")
        XCTAssertNil(row.ageBandLegacy, "a converted row returns no legacy enum")
        XCTAssertFalse(row.nameNeedsBackfill)
        XCTAssertFalse(row.ageBandNeedsBackfill)
    }

    func test_myPersonRow_legacyRow_carriesLegacyAgeBandAndBackfillFlag() throws {
        // An unconverted legacy row (migration 0025): no age_band_ciphertext, the OWNER-ONLY legacy
        // enum present, age_band_needs_backfill true (the client re-seals the legacy enum + backfills).
        let json = """
        {"person_id":"55555555-5555-5555-5555-555555555555","display_name_ciphertext":null,
         "is_self":false,"age_band_ciphertext":null,"age_band_legacy":"child",
         "name_needs_backfill":true,"age_band_needs_backfill":true}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(MyPersonRow.self, from: json)
        XCTAssertNil(row.ageBandCiphertextBase64)
        XCTAssertEqual(row.ageBandLegacy, .child, "the legacy plaintext enum is returned for backfill (owner-gated)")
        XCTAssertTrue(row.ageBandNeedsBackfill)
        XCTAssertTrue(row.nameNeedsBackfill)
    }

    func test_peekInviteParams_encodesPrefixedToken() throws {
        let data = try JSONEncoder().encode(PeekInviteParams(token: "abc123"))
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["p_invite_token"] as? String, "abc123")
    }

    func test_revokeInviteParams_encodesPrefixedToken() throws {
        let data = try JSONEncoder().encode(RevokeInviteParams(token: "tok"))
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["p_invite_token"] as? String, "tok")
    }
}
