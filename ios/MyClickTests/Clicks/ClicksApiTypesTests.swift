import XCTest
@testable import MyClick

/// Codable round-trips for the Family-3 click-read row/param types (Plan 2, migration 0016).
/// The rows decode the BARE column names `list_my_clicks` / `peek_invite` emit (no `p_` prefix);
/// the params encode the `p_`-prefixed RPC argument names. These pin the wire contract without a
/// live backend — the verification bar this plan rests on, since `list_my_clicks` is not yet on
/// the production Supabase project.
final class ClicksApiTypesTests: XCTestCase {
    func test_myClickRow_decodesBareColumns() throws {
        let json = """
        {"click_id":"11111111-1111-1111-1111-111111111111","name":"Greenfield 3B",
         "category":"school","can_capture":false,"is_admin":true,"state":"active","member_count":12}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(MyClickRow.self, from: json)
        XCTAssertEqual(row.name, "Greenfield 3B")
        XCTAssertEqual(row.category, .school)
        XCTAssertEqual(row.isAdmin, true)
        XCTAssertEqual(row.state, .active)
        XCTAssertEqual(row.memberCount, 12)
        // `id` mirrors `clickID` so the row is directly `Identifiable` in a `ForEach`.
        XCTAssertEqual(row.id, row.clickID)
    }

    func test_peekInviteRow_decodesBareColumns() throws {
        let json = """
        {"click_id":"22222222-2222-2222-2222-222222222222","click_name":"Greenfield 3B",
         "click_category":"school","member_count":12}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(PeekInviteRow.self, from: json)
        XCTAssertEqual(row.clickName, "Greenfield 3B")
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

    func test_personClickExposureRow_decodesBareColumns() throws {
        let json = """
        {"person_id":"33333333-3333-3333-3333-333333333333","person_name":"Mia",
         "click_id":"44444444-4444-4444-4444-444444444444","click_name":"Greenfield 3B",
         "click_category":"school","optin_state":"pending","i_admin":true}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(PersonClickExposureRow.self, from: json)
        XCTAssertEqual(row.personName, "Mia")
        XCTAssertEqual(row.clickName, "Greenfield 3B")
        XCTAssertEqual(row.clickCategory, .school)
        XCTAssertEqual(row.optinState, .pending)
        XCTAssertTrue(row.iAdmin)
        // The composite id is stable per (person, Click) so the row is `Identifiable` in a `ForEach`.
        XCTAssertEqual(row.id, "33333333-3333-3333-3333-333333333333:44444444-4444-4444-4444-444444444444")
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
