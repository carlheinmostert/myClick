import XCTest
@testable import MyClick

/// Regression test for the "No passkeys yet" bug (fix/passkey-not-working): the passkey-list
/// edge-function reply carries ISO-8601 timestamps, and the Functions client's DEFAULT decoder
/// (plain JSONDecoder, .deferredToDate) throws on them — silently emptying the management list.
/// `PasskeyService.functionsDecoder` is the date-aware decoder the fix wires in.
final class PasskeyListDecodingTests: XCTestCase {

    /// A real-shaped passkey-list reply: fractional-seconds + offset created_at, a plain
    /// (no-fraction) last_used_at, and a second row with a null last_used_at.
    private static let sampleJSON = """
    {
      "passkeys": [
        {
          "credential_id": "AAECAwQF",
          "label": "Carl's iPhone",
          "aaguid": "00000000-0000-0000-0000-000000000000",
          "transports": ["internal", "hybrid"],
          "created_at": "2026-07-14T10:30:00.123456+00:00",
          "last_used_at": "2026-07-15T08:00:00+00:00"
        },
        {
          "credential_id": "BgcICQoL",
          "label": null,
          "aaguid": null,
          "transports": null,
          "created_at": "2026-07-01T06:15:00+00:00",
          "last_used_at": null
        }
      ]
    }
    """.data(using: .utf8)!

    /// Mirror of the private PasskeyListResponse wrapper (that type is private to PasskeyService).
    private struct ListWrapper: Decodable {
        let passkeys: [PasskeyService.PasskeyInfo]
    }

    func testPasskeyListDecodesISODatesWithFixDecoder() throws {
        let wrapper = try PasskeyService.functionsDecoder.decode(ListWrapper.self, from: Self.sampleJSON)
        XCTAssertEqual(wrapper.passkeys.count, 2)

        let first = wrapper.passkeys[0]
        XCTAssertEqual(first.credentialID, "AAECAwQF")
        XCTAssertEqual(first.label, "Carl's iPhone")
        XCTAssertNotNil(first.createdAt, "created_at (fractional-seconds ISO) must decode to a Date")
        XCTAssertNotNil(first.lastUsedAt, "last_used_at (plain ISO) must decode to a Date")

        let second = wrapper.passkeys[1]
        XCTAssertNotNil(second.createdAt)
        XCTAssertNil(second.lastUsedAt, "null last_used_at must decode to nil, not throw")
    }

    /// Proves the test actually exercises the bug: the OLD plain decoder throws on the same payload.
    func testPlainDecoderFailsOnISODates_provesRegression() {
        let plain = JSONDecoder() // .deferredToDate — the pre-fix Functions default
        XCTAssertThrowsError(try plain.decode(ListWrapper.self, from: Self.sampleJSON)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("expected DecodingError.typeMismatch, got \(error)")
            }
        }
    }
}
