// MyClickTests/BackendApiTypes2dTests.swift
//
// Slice 2d follow-up — guards the *remaining* Backend RPC params + DTOs against the
// Postgres surface (data-model.md §7; migrations 0006–0011). Companion to
// BackendApiTypesTests, same discipline: a CodingKeys typo (e.g. "p_premises_id" ->
// "p_premisesId") compiles fine and only fails at runtime when PostgREST rejects the
// unknown argument. These pin the JSON shape so such a drift fails in CI instead.
//
// Scope: pure Codable round-trips, param-name mapping, enum labels, nil omission, nested
// jsonb element keys, and row decoding. No network.

import XCTest
@testable import MyClick

final class BackendApiTypes2dTests: XCTestCase {

    // MARK: - Helpers

    private func jsonObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        let obj = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(obj as? [String: Any], "expected a JSON object")
    }

    // MARK: - Enums

    func test_subscriptionProvider_encodesPostgresLabels() throws {
        // The labels must match public.subscription_provider (0004): apple_iap / web / invoice.
        XCTAssertEqual(try jsonObject(SyncSubscriptionParams(provider: .appleIAP, externalRef: "r", seats: 1))["p_provider"] as? String, "apple_iap")
        XCTAssertEqual(try jsonObject(SyncSubscriptionParams(provider: .web, externalRef: "r", seats: 1))["p_provider"] as? String, "web")
        XCTAssertEqual(try jsonObject(SyncSubscriptionParams(provider: .invoice, externalRef: "r", seats: 1))["p_provider"] as? String, "invoice")
    }

    // MARK: - Family 2 remainder: person + guardianship

    func test_updatePersonParams_omitsNilFields() throws {
        let person = UUID()
        // The new name crosses as BASE64 CIPHERTEXT under p_display_name_ciphertext (migration 0020).
        let obj = try jsonObject(UpdatePersonParams(personID: person, displayNameCiphertextBase64: "U2Ft", ageBandCiphertextBase64: nil))
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
        XCTAssertEqual(obj["p_display_name_ciphertext"] as? String, "U2Ft")
        XCTAssertNil(obj["p_display_name"], "no plaintext name param — names are E2EE at rest")
        // A nil age-band ciphertext must be omitted so the RPC keeps the existing value (default null).
        XCTAssertNil(obj["p_age_band_ciphertext"], "nil age-band ciphertext must be omitted, not sent as null")
        XCTAssertNil(obj["p_age_band"], "no plaintext age-band enum param — age band is E2EE at rest")
    }

    func test_updatePersonParams_ageBandCiphertext() throws {
        // An age-band edit crosses as BASE64 CIPHERTEXT under p_age_band_ciphertext (migration 0025),
        // never a plaintext enum.
        let obj = try jsonObject(UpdatePersonParams(personID: UUID(), ageBandCiphertextBase64: "YWdlLWNpcGhlcg=="))
        XCTAssertEqual(obj["p_age_band_ciphertext"] as? String, "YWdlLWNpcGhlcg==")
        XCTAssertNil(obj["p_age_band"], "no plaintext age-band enum param — age band is E2EE at rest")
        XCTAssertNil(obj["p_display_name_ciphertext"])
    }

    func test_proposeGuardianParams_mapsKeys() throws {
        let person = UUID(), account = UUID()
        let obj = try jsonObject(ProposeGuardianParams(personID: person, proposedAccountID: account))
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
        // Renamed p_account_id -> p_proposed_account_id (migration 0030 — the named
        // key is the FUTURE co-guardian that accept_guardian gates on).
        XCTAssertEqual(obj["p_proposed_account_id"] as? String, account.uuidString)
        XCTAssertNil(obj["p_account_id"], "old key retired")
    }

    func test_revokeGuardianProposalParams_mapsKeys() throws {
        let person = UUID(), account = UUID()
        let obj = try jsonObject(RevokeGuardianProposalParams(personID: person, proposedAccountID: account))
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
        XCTAssertEqual(obj["p_proposed_account_id"] as? String, account.uuidString)
    }

    func test_acceptGuardianParams_mapsKey() throws {
        let person = UUID()
        let obj = try jsonObject(AcceptGuardianParams(personID: person))
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
    }

    func test_deletePersonParams_mapsKey() throws {
        // A CodingKeys typo here would silently break the server purge (delete_person, migration 0056),
        // re-opening the "delete must purge the server" bug, so pin the wire key exactly.
        let person = UUID()
        let obj = try jsonObject(DeletePersonParams(personID: person))
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
    }

    func test_handoverPersonParams_mapsKeys() throws {
        let person = UUID(), newAcct = UUID()
        let obj = try jsonObject(HandoverPersonParams(personID: person, newAccountID: newAcct))
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
        XCTAssertEqual(obj["p_new_account_id"] as? String, newAcct.uuidString)
    }

    func test_setBiometricPauseParams_omitsNilReason() throws {
        let person = UUID()
        let obj = try jsonObject(SetBiometricPauseParams(personID: person))
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
        XCTAssertNil(obj["p_reason"], "nil reason must be omitted")
        let withReason = try jsonObject(SetBiometricPauseParams(personID: person, reason: "court order"))
        XCTAssertEqual(withReason["p_reason"] as? String, "court order")
    }

    // MARK: - Family 3 remainder: click governance

    func test_updateClickParams_omitsNilCiphertextName_andMapsEnum() throws {
        let click = UUID()
        let obj = try jsonObject(UpdateClickParams(clickID: click, category: .peer))
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        // The Click name is E2EE at rest (migration 0023): a nil name omits `p_name_ciphertext` (the
        // partial-update convention), and the legacy `p_name` key is gone entirely.
        XCTAssertNil(obj["p_name_ciphertext"], "nil ciphertext name must be omitted (leave-unchanged)")
        XCTAssertNil(obj["p_name"], "the legacy plaintext-name key must be gone")
        XCTAssertEqual(obj["p_category"] as? String, "peer")
    }

    func test_updateClickParams_carriesCiphertextNameWhenSet() throws {
        let click = UUID()
        let obj = try jsonObject(UpdateClickParams(clickID: click, nameCiphertextBase64: "Y2lwaGVy"))
        XCTAssertEqual(obj["p_name_ciphertext"] as? String, "Y2lwaGVy")
        XCTAssertNil(obj["p_name"])
    }

    func test_setAdminParams_mapsKeysAndBool() throws {
        let click = UUID(), account = UUID()
        let obj = try jsonObject(SetAdminParams(clickID: click, accountID: account, isAdmin: true))
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj["p_account_id"] as? String, account.uuidString)
        XCTAssertEqual(obj["p_is_admin"] as? Bool, true)
    }

    func test_removeMemberParams_mapsKeys() throws {
        let click = UUID(), account = UUID()
        let obj = try jsonObject(RemoveMemberParams(clickID: click, accountID: account))
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj["p_account_id"] as? String, account.uuidString)
    }

    func test_clickIdOnlyRpcs_reuseFetchClickParams() throws {
        // leave_click / archive_click / delete_click all take just p_click_id.
        let click = UUID()
        let obj = try jsonObject(FetchClickParams(clickID: click))
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj.count, 1, "click-id-only RPCs send exactly one param")
    }

    // MARK: - Family 4 remainder: opt-in rejection / opt-out

    func test_rejectOptinParams_omitsNilReason() throws {
        let optin = UUID()
        let obj = try jsonObject(RejectOptinParams(optinID: optin))
        XCTAssertEqual(obj["p_optin_id"] as? String, optin.uuidString)
        XCTAssertNil(obj["p_reason"])
    }

    func test_optOutPersonParams_mapsKeys() throws {
        let click = UUID(), person = UUID()
        let obj = try jsonObject(OptOutPersonParams(clickID: click, personID: person))
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
    }

    func test_setDistributionParams_mapsKeysAndFlag() throws {
        let click = UUID(), person = UUID()
        let obj = try jsonObject(SetDistributionParams(personID: person, clickID: click, distribute: false))
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj["p_distribute"] as? Bool, false)
    }

    // MARK: - Family 5: premises + GeoJSON polygon

    func test_geoJSONPolygon_roundTripsTypeAndCoordinates() throws {
        let poly = GeoJSONPolygon(coordinates: [[[18.42, -33.92], [18.43, -33.92], [18.43, -33.93], [18.42, -33.92]]])
        let obj = try jsonObject(poly)
        XCTAssertEqual(obj["type"] as? String, "Polygon")
        let rings = try XCTUnwrap(obj["coordinates"] as? [[[Double]]])
        XCTAssertEqual(rings.count, 1)
        XCTAssertEqual(rings[0].first, [18.42, -33.92])
        // Decode back to confirm symmetry.
        let data = try JSONEncoder().encode(poly)
        let decoded = try JSONDecoder().decode(GeoJSONPolygon.self, from: data)
        XCTAssertEqual(decoded, poly)
    }

    func test_addPremisesParams_carriesPolygonAsNestedObject() throws {
        let click = UUID()
        let poly = GeoJSONPolygon(coordinates: [[[0, 0], [1, 0], [1, 1], [0, 0]]])
        let obj = try jsonObject(AddPremisesParams(clickID: click, label: "Field", polygon: poly))
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj["p_label"] as? String, "Field")
        let polygon = try XCTUnwrap(obj["p_polygon"] as? [String: Any])
        XCTAssertEqual(polygon["type"] as? String, "Polygon")
    }

    func test_addEventPremisesParams_mapsAllKeysAndOmitsNilNotify() throws {
        let click = UUID()
        let poly = GeoJSONPolygon(coordinates: [[[0, 0], [1, 0], [1, 1], [0, 0]]])
        let obj = try jsonObject(AddEventPremisesParams(
            clickID: click, label: "Sports Day", polygon: poly,
            startAt: Date(timeIntervalSince1970: 1_000_000), endAt: Date(timeIntervalSince1970: 1_100_000)))
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj["p_label"] as? String, "Sports Day")
        XCTAssertNotNil(obj["p_polygon"])
        XCTAssertNotNil(obj["p_start_at"])
        XCTAssertNotNil(obj["p_end_at"])
        XCTAssertNil(obj["p_notify_copy"], "nil notifyCopy must be omitted")
    }

    func test_extendEventParams_mapsKeys() throws {
        let prem = UUID()
        let obj = try jsonObject(ExtendEventParams(premisesID: prem, newEndAt: Date(timeIntervalSince1970: 2_000_000)))
        XCTAssertEqual(obj["p_premises_id"] as? String, prem.uuidString)
        XCTAssertNotNil(obj["p_new_end_at"])
    }

    func test_updatePremisesParams_omitsNilFields() throws {
        let prem = UUID()
        let obj = try jsonObject(UpdatePremisesParams(premisesID: prem, label: "Renamed"))
        XCTAssertEqual(obj["p_premises_id"] as? String, prem.uuidString)
        XCTAssertEqual(obj["p_label"] as? String, "Renamed")
        XCTAssertNil(obj["p_polygon"], "nil polygon must be omitted")
    }

    func test_deletePremisesParams_mapsKey() throws {
        let prem = UUID()
        let obj = try jsonObject(DeletePremisesParams(premisesID: prem))
        XCTAssertEqual(obj["p_premises_id"] as? String, prem.uuidString)
    }

    func test_eventExcludePersonParams_mapsKeys() throws {
        let prem = UUID(), person = UUID()
        let obj = try jsonObject(EventExcludePersonParams(premisesID: prem, personID: person))
        XCTAssertEqual(obj["p_premises_id"] as? String, prem.uuidString)
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
    }

    // MARK: - Family 6 remainder: content-key wraps + rotation + pubkey

    func test_contentKeyWrap_vault_omitsGroupKeyVersion() throws {
        let obj = try jsonObject(ContentKeyWrap.vault(wrappedContentKeyBase64: "dmF1bHQ="))
        XCTAssertEqual(obj["wrapped_under"] as? String, "vault_key")
        XCTAssertEqual(obj["wrapped_content_key"] as? String, "dmF1bHQ=")
        // A vault wrap must NOT carry a group_key_version_id — the RPC rejects a stray one.
        XCTAssertNil(obj["group_key_version_id"], "vault wrap must omit group_key_version_id")
    }

    func test_contentKeyWrap_group_carriesVersion() throws {
        let version = UUID()
        let obj = try jsonObject(ContentKeyWrap.group(versionID: version, wrappedContentKeyBase64: "Z3JvdXA="))
        XCTAssertEqual(obj["wrapped_under"] as? String, "group_key")
        XCTAssertEqual(obj["group_key_version_id"] as? String, version.uuidString)
        XCTAssertEqual(obj["wrapped_content_key"] as? String, "Z3JvdXA=")
    }

    func test_putContentKeyWrapsParams_nestsBareKeyedElements() throws {
        let person = UUID(), version = UUID()
        let params = PutContentKeyWrapsParams(personID: person, wraps: [
            .vault(wrappedContentKeyBase64: "dg=="),
            .group(versionID: version, wrappedContentKeyBase64: "Zw==")
        ])
        let obj = try jsonObject(params)
        XCTAssertEqual(obj["p_person_id"] as? String, person.uuidString)
        let wraps = try XCTUnwrap(obj["p_wraps"] as? [[String: Any]])
        XCTAssertEqual(wraps.count, 2)
        // Element fields use bare jsonb keys, NOT p_-prefixed names.
        XCTAssertEqual(wraps[0]["wrapped_under"] as? String, "vault_key")
        XCTAssertEqual(wraps[1]["group_key_version_id"] as? String, version.uuidString)
    }

    func test_rotateGroupKeyParams_mapsKeysAndNestsArrays() throws {
        let click = UUID(), acct = UUID(), person = UUID()
        let params = RotateGroupKeyParams(
            clickID: click, expectedVersion: 3, newVersion: 4,
            memberWraps: [MemberWrap(accountID: acct, wrappedGroupKeyBase64: "bWVtYg==")],
            rewrappedContentKeys: [RewrappedContentKey(personID: person, wrappedContentKeyBase64: "Y2s=")])
        let obj = try jsonObject(params)
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        XCTAssertEqual(obj["p_expected_version"] as? Int, 3)
        XCTAssertEqual(obj["p_new_version"] as? Int, 4)
        let members = try XCTUnwrap(obj["p_member_wraps"] as? [[String: Any]])
        XCTAssertEqual(members[0]["account_id"] as? String, acct.uuidString)
        XCTAssertEqual(members[0]["wrapped_group_key"] as? String, "bWVtYg==")
        let rewrapped = try XCTUnwrap(obj["p_rewrapped_content_keys"] as? [[String: Any]])
        XCTAssertEqual(rewrapped[0]["person_id"] as? String, person.uuidString)
        XCTAssertEqual(rewrapped[0]["wrapped_content_key"] as? String, "Y2s=")
    }

    func test_rotateGroupKeyParams_defaultsEmptyRewrapped() throws {
        let params = RotateGroupKeyParams(
            clickID: UUID(), expectedVersion: 1, newVersion: 2,
            memberWraps: [MemberWrap(accountID: UUID(), wrappedGroupKeyBase64: "eA==")])
        let obj = try jsonObject(params)
        let rewrapped = try XCTUnwrap(obj["p_rewrapped_content_keys"] as? [[String: Any]])
        XCTAssertTrue(rewrapped.isEmpty, "default rewrappedContentKeys must serialise as []")
    }

    func test_fetchAccountPubkeyParams_mapsKey() throws {
        let account = UUID()
        let obj = try jsonObject(FetchAccountPubkeyParams(accountID: account))
        XCTAssertEqual(obj["p_account_id"] as? String, account.uuidString)
    }

    // MARK: - Family 7: licences and billing

    func test_syncSubscriptionParams_mapsKeysAndOmitsNilOptionals() throws {
        let obj = try jsonObject(SyncSubscriptionParams(provider: .appleIAP, externalRef: "txn-1", seats: 5))
        XCTAssertEqual(obj["p_provider"] as? String, "apple_iap")
        XCTAssertEqual(obj["p_external_ref"] as? String, "txn-1")
        XCTAssertEqual(obj["p_seats"] as? Int, 5)
        XCTAssertNil(obj["p_tier"])
        XCTAssertNil(obj["p_renews_at"])
        XCTAssertNil(obj["p_trial_ends_at"])
    }

    func test_assignLicenceParams_mapsKeys() throws {
        let licence = UUID(), assignee = UUID()
        let obj = try jsonObject(AssignLicenceParams(licenceID: licence, assigneeAccountID: assignee))
        XCTAssertEqual(obj["p_licence_id"] as? String, licence.uuidString)
        XCTAssertEqual(obj["p_assignee_account_id"] as? String, assignee.uuidString)
    }

    func test_acceptRevokeLicenceParams_mapKey() throws {
        let licence = UUID()
        XCTAssertEqual(try jsonObject(AcceptLicenceParams(licenceID: licence))["p_licence_id"] as? String, licence.uuidString)
        XCTAssertEqual(try jsonObject(RevokeLicenceParams(licenceID: licence))["p_licence_id"] as? String, licence.uuidString)
    }

    func test_transferLicenceParams_mapsKeys() throws {
        let licence = UUID(), newAssignee = UUID()
        let obj = try jsonObject(TransferLicenceParams(licenceID: licence, newAssignee: newAssignee))
        XCTAssertEqual(obj["p_licence_id"] as? String, licence.uuidString)
        XCTAssertEqual(obj["p_new_assignee"] as? String, newAssignee.uuidString)
    }

    // MARK: - Family 8: approvals and audit

    func test_bulkApproveParams_carriesUuidArray() throws {
        let a = UUID(), b = UUID()
        let obj = try jsonObject(BulkApproveParams(optinIDs: [a, b]))
        let ids = try XCTUnwrap(obj["p_optin_ids"] as? [String])
        XCTAssertEqual(ids, [a.uuidString, b.uuidString])
    }

    func test_bulkRejectParams_omitsNilReason() throws {
        let obj = try jsonObject(BulkRejectParams(optinIDs: [UUID()]))
        XCTAssertNotNil(obj["p_optin_ids"])
        XCTAssertNil(obj["p_reason"])
        let withReason = try jsonObject(BulkRejectParams(optinIDs: [UUID()], reason: "duplicate"))
        XCTAssertEqual(withReason["p_reason"] as? String, "duplicate")
    }

    func test_fetchAuditLogParams_emptyFiltersSerialiseAsEmptyObject() throws {
        let click = UUID()
        let obj = try jsonObject(FetchAuditLogParams(clickID: click))
        XCTAssertEqual(obj["p_click_id"] as? String, click.uuidString)
        let filters = try XCTUnwrap(obj["p_filters"] as? [String: Any])
        XCTAssertTrue(filters.isEmpty, "default filters omit action/since/limit → empty {}")
    }

    func test_auditLogFilters_emitOnlySetFields() throws {
        let obj = try jsonObject(AuditLogFilters(action: "remove_member", limit: 50))
        XCTAssertEqual(obj["action"] as? String, "remove_member")
        XCTAssertEqual(obj["limit"] as? Int, 50)
        XCTAssertNil(obj["since"], "unset since must be omitted")
    }

    // MARK: - Family 8 row decoding

    func test_pendingApprovalRow_decodesFromRpcColumns() throws {
        // The child name is E2EE at rest (migration 0020/0022): the row carries the name as base64
        // CIPHERTEXT + the `.group` content-key wrap + its version (so the admin decrypts on-device),
        // never a plaintext `display_name`.
        let optin = UUID(), person = UUID(), version = UUID()
        let json = """
        {"optin_id":"\(optin.uuidString)","person_id":"\(person.uuidString)",
         "display_name_ciphertext":"Y2lwaGVy","name_needs_backfill":false,
         "group_key_version_id":"\(version.uuidString)","wrapped_content_key":"d3JhcA==",
         "opted_in_at":"2026-06-18T10:00:00Z","consent_ref":"form-9","outlier_flag":false}
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let row = try decoder.decode(PendingApprovalRow.self, from: json)
        XCTAssertEqual(row.optinID, optin)
        XCTAssertEqual(row.personID, person)
        XCTAssertEqual(row.displayNameCiphertextBase64, "Y2lwaGVy")
        XCTAssertFalse(row.nameNeedsBackfill)
        XCTAssertEqual(row.groupKeyVersionID, version)
        XCTAssertEqual(row.wrappedContentKeyBase64, "d3JhcA==")
        XCTAssertEqual(row.consentRef, "form-9")
        XCTAssertFalse(row.outlierFlag)
    }

    func test_pendingApprovalRow_tolerantOfNullConsentRef_andLegacyName() throws {
        // A legacy/partial row: null name ciphertext + needs backfill, and (defensive) a null wrap +
        // version — the admin then fails closed (no name) rather than blocking the queue.
        let json = """
        {"optin_id":"\(UUID().uuidString)","person_id":"\(UUID().uuidString)",
         "display_name_ciphertext":null,"name_needs_backfill":true,
         "group_key_version_id":null,"wrapped_content_key":null,
         "opted_in_at":"2026-06-18T10:00:00Z","consent_ref":null,"outlier_flag":true}
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let row = try decoder.decode(PendingApprovalRow.self, from: json)
        XCTAssertNil(row.displayNameCiphertextBase64)
        XCTAssertTrue(row.nameNeedsBackfill)
        XCTAssertNil(row.groupKeyVersionID)
        XCTAssertNil(row.wrappedContentKeyBase64)
        XCTAssertNil(row.consentRef)
        XCTAssertTrue(row.outlierFlag)
    }

    func test_auditLogRow_decodesColumnsAndOpaqueDetail() throws {
        let id = UUID(), actor = UUID(), target = UUID()
        let json = """
        {"id":"\(id.uuidString)","actor_id":"\(actor.uuidString)","action":"remove_member",
         "target_kind":"member","target_id":"\(target.uuidString)",
         "detail":{"reason":"left","count":2},"created_at":"2026-06-18T12:00:00Z"}
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let row = try decoder.decode(AuditLogRow.self, from: json)
        XCTAssertEqual(row.id, id)
        XCTAssertEqual(row.actorID, actor)
        XCTAssertEqual(row.action, "remove_member")
        XCTAssertEqual(row.targetKind, "member")
        XCTAssertEqual(row.targetID, target)
        // detail is opaque jsonb carried as JSONValue.
        guard case .object(let dict) = row.detail else {
            return XCTFail("expected detail to decode as a JSON object")
        }
        XCTAssertEqual(dict["reason"], .string("left"))
        XCTAssertEqual(dict["count"], .number(2))
    }

    func test_auditLogRow_tolerantOfNullTargets() throws {
        let json = """
        {"id":"\(UUID().uuidString)","actor_id":"\(UUID().uuidString)","action":"create_click",
         "target_kind":null,"target_id":null,"detail":{},"created_at":"2026-06-18T12:00:00Z"}
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let row = try decoder.decode(AuditLogRow.self, from: json)
        XCTAssertNil(row.targetKind)
        XCTAssertNil(row.targetID)
        XCTAssertEqual(row.detail, .object([:]))
    }

    // MARK: - JSONValue passthrough

    func test_jsonValue_roundTripsNestedShapes() throws {
        let json = """
        {"a":1,"b":"two","c":true,"d":null,"e":[1,2,3],"f":{"g":false}}
        """.data(using: .utf8)!
        let value = try JSONDecoder().decode(JSONValue.self, from: json)
        // Re-encode and re-decode; the value must be stable across a round-trip.
        let reencoded = try JSONEncoder().encode(value)
        let again = try JSONDecoder().decode(JSONValue.self, from: reencoded)
        XCTAssertEqual(value, again)
        guard case .object(let obj) = value else { return XCTFail("expected object") }
        XCTAssertEqual(obj["a"], .number(1))
        XCTAssertEqual(obj["b"], .string("two"))
        XCTAssertEqual(obj["c"], .bool(true))
        XCTAssertEqual(obj["d"], .null)
        XCTAssertEqual(obj["e"], .array([.number(1), .number(2), .number(3)]))
        XCTAssertEqual(obj["f"], .object(["g": .bool(false)]))
    }
}
