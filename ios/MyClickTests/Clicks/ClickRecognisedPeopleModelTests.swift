import XCTest
@testable import MyClick

/// A fake `RecognisedPeopleApi` returning a seeded approved-roster read so the tests can assert the
/// list → decrypt → fail-closed behaviour.
private final class FakeRecognisedPeopleApi: RecognisedPeopleApi, @unchecked Sendable {
    var people: Result<[RecognisedPersonRow], Error> = .success([])
    func listClickRecognisedPeople(clickID: UUID) async throws -> [RecognisedPersonRow] { try people.get() }
}

@MainActor
final class ClickRecognisedPeopleModelTests: XCTestCase {

    /// A recognised-person row whose name is E2EE at rest (migration 0020/0028): the read carries the
    /// name as ciphertext + the `.group` wrap + a version, never plaintext. The test base64-encodes the
    /// name into the ciphertext field and injects a `decryptName` closure that decodes it back.
    private func row(_ name: String, id: UUID = UUID()) -> RecognisedPersonRow {
        RecognisedPersonRow(personID: id,
                            displayNameCiphertextBase64: Data(name.utf8).base64EncodedString(),
                            nameNeedsBackfill: false,
                            groupKeyVersionID: UUID(), wrappedContentKeyBase64: "d3JhcA==",
                            optedInAt: Date(timeIntervalSince1970: 1_718_000_000))
    }

    /// The model under test with a decrypt closure that decodes the base64 the `row` helper encoded.
    private func model(api: RecognisedPeopleApi) -> ClickRecognisedPeopleModel {
        ClickRecognisedPeopleModel(clickID: UUID(), api: api, decryptName: { r in
            r.displayNameCiphertextBase64.flatMap { Data(base64Encoded: $0).flatMap { String(data: $0, encoding: .utf8) } }
        })
    }

    func test_load_success_decryptsPersonNames() async {
        let api = FakeRecognisedPeopleApi()
        let r = row("Mila")
        api.people = .success([r])
        let m = model(api: api)

        await m.load()

        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertEqual(rows.count, 1)
        // The name is decrypted on-device — the ciphertext column is NOT the readable name.
        XCTAssertEqual(m.displayName(forPerson: r.personID), "Mila", "a recognised person's name decrypts on-device")
    }

    /// FAIL-CLOSED: a person's name that can't be decrypted (the viewer holds no key / a partial opt-in
    /// with no wrap) shows NO name — the row falls back to a neutral placeholder, never a leaked stub or
    /// another person's name.
    func test_load_undecryptableName_failsClosed_noName() async {
        let api = FakeRecognisedPeopleApi()
        let r = row("Secret")
        api.people = .success([r])
        let m = ClickRecognisedPeopleModel(clickID: UUID(), api: api, decryptName: { _ in nil })

        await m.load()

        XCTAssertNil(m.displayName(forPerson: r.personID), "no name shown when the person's name can't be decrypted")
    }

    func test_load_failure_failsLoud() async {
        let api = FakeRecognisedPeopleApi()
        api.people = .failure(URLError(.notConnectedToInternet))
        let m = model(api: api)

        await m.load()
        guard case .failed = m.state else { return XCTFail("expected failed") }
    }

    func test_load_empty_showsLoadedEmpty() async {
        let api = FakeRecognisedPeopleApi()
        api.people = .success([])
        let m = model(api: api)

        await m.load()
        guard case .loaded(let rows) = m.state else { return XCTFail("expected loaded") }
        XCTAssertTrue(rows.isEmpty)
    }

    /// Each person resolves independently: one undecryptable row doesn't blank the others.
    func test_load_mixedDecryptability_isPerRow() async {
        let api = FakeRecognisedPeopleApi()
        let good = row("Mila")
        // A row whose ciphertext is non-decodable base64 → its decrypt yields nil (fail-closed).
        let bad = RecognisedPersonRow(personID: UUID(),
                                      displayNameCiphertextBase64: "!!!not-base64!!!",
                                      nameNeedsBackfill: false,
                                      groupKeyVersionID: UUID(), wrappedContentKeyBase64: "d3JhcA==",
                                      optedInAt: Date(timeIntervalSince1970: 1_718_000_000))
        api.people = .success([good, bad])
        let m = model(api: api)

        await m.load()

        XCTAssertEqual(m.displayName(forPerson: good.personID), "Mila")
        XCTAssertNil(m.displayName(forPerson: bad.personID), "a single undecryptable row doesn't blank the others")
    }
}
