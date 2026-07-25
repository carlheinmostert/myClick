import XCTest
@testable import MyClick

/// Tests for display-name seeding + member-name reconcile (migration 0027 / issue #609).
@MainActor
final class ProfileNameModelTests: XCTestCase {

    private final class MockDisplayNameApi: DisplayNameWriteApi, @unchecked Sendable {
        private(set) var myDisplayNameCalls: [String] = []
        private(set) var memberNameCalls: [(clickID: UUID, nameCiphertextBase64: String)] = []
        var clicks: [MyClickRow] = []

        /// #813 — the structured params (migration 0079) are part of the requirement now. The model passes
        /// nil for both (the account holder has no first/surname capture surface yet), so only the display
        /// name is recorded here and every existing assertion on `myDisplayNameCalls` stands unchanged.
        func setMyDisplayName(nameCiphertextBase64: String,
                              firstNameCiphertextBase64: String?,
                              surnameCiphertextBase64: String?) async throws {
            myDisplayNameCalls.append(nameCiphertextBase64)
        }

        func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws {
            memberNameCalls.append((clickID, nameCiphertextBase64))
        }

        func listMyClicks() async throws -> [MyClickRow] {
            clicks
        }
    }

    private struct MockSealer: DisplayNameSealing {
        func sealOwnDisplayName(_ name: String) throws -> Data {
            Data("self:\(name)".utf8)
        }

        func sealMemberName(_ name: String, forClick clickID: UUID) async throws -> Data {
            Data("member:\(name):\(clickID.uuidString)".utf8)
        }
    }

    private var accountID: UUID!

    override func setUp() {
        super.setUp()
        accountID = UUID()
    }

    override func tearDown() {
        accountID = nil
        super.tearDown()
    }

    // MARK: - Email → default name derivation

    func test_defaultDisplayName_fromEmail_usesLocalPartBeforeAt() {
        XCTAssertEqual(AccountProvisioner.defaultDisplayName(fromEmail: "carl@school.example"), "carl")
    }

    func test_defaultDisplayName_fromEmail_trimsWhitespace() {
        XCTAssertEqual(AccountProvisioner.defaultDisplayName(fromEmail: "  carl  @example.com  "), "carl")
    }

    func test_defaultDisplayName_fromEmail_fallsBackWhenEmpty() {
        XCTAssertEqual(AccountProvisioner.defaultDisplayName(fromEmail: ""), AccountProvisioner.defaultDisplayName)
        XCTAssertEqual(AccountProvisioner.defaultDisplayName(fromEmail: "   "), AccountProvisioner.defaultDisplayName)
        XCTAssertEqual(AccountProvisioner.defaultDisplayName(fromEmail: "@example.com"), AccountProvisioner.defaultDisplayName)
    }

    func test_defaultDisplayName_fromEmail_withoutAt_usesWholeString() {
        XCTAssertEqual(AccountProvisioner.defaultDisplayName(fromEmail: "localonly"), "localonly")
    }

    // MARK: - ensureDefaultDisplayName

    func test_ensureDefaultDisplayName_persistsAndWritesSelfName_whenUnset() async {
        let api = MockDisplayNameApi()
        let sealer = MockSealer()
        var persisted: (String, UUID)?

        await ProfileNameModel.ensureDefaultDisplayName(
            accountID: accountID,
            email: "phone.b@example.com",
            api: api,
            sealer: sealer,
            persistLocal: { name, id in persisted = (name, id) }
        )

        XCTAssertEqual(persisted?.0, "phone.b")
        XCTAssertEqual(persisted?.1, accountID)
        XCTAssertEqual(api.myDisplayNameCalls.count, 1)
        XCTAssertEqual(String(data: Data(base64Encoded: api.myDisplayNameCalls[0])!, encoding: .utf8),
                       "self:phone.b")
    }

    func test_ensureDefaultDisplayName_isNoOp_whenNameAlreadyStored() async {
        AppSettings.storeDisplayName("Lauren", forAccount: accountID)
        let api = MockDisplayNameApi()
        var persistCount = 0

        await ProfileNameModel.ensureDefaultDisplayName(
            accountID: accountID,
            email: "other@example.com",
            api: api,
            sealer: MockSealer(),
            persistLocal: { _, _ in persistCount += 1 }
        )

        XCTAssertEqual(persistCount, 0)
        XCTAssertTrue(api.myDisplayNameCalls.isEmpty)
        XCTAssertEqual(AppSettings.storedDisplayName(forAccount: accountID), "Lauren")
    }

    // MARK: - reconcileMemberName gate

    func test_reconcileMemberName_noOps_whenNoStoredName() async {
        let api = MockDisplayNameApi()
        api.clicks = [activeClick()]

        await ProfileNameModel.reconcileMemberName(
            accountID: accountID,
            api: api,
            sealer: MockSealer()
        )

        XCTAssertTrue(api.memberNameCalls.isEmpty)
    }

    func test_reconcileMemberName_fansOut_whenStoredNameExists() async {
        AppSettings.storeDisplayName("Carl", forAccount: accountID)
        let api = MockDisplayNameApi()
        let click = activeClick()
        api.clicks = [click]

        await ProfileNameModel.reconcileMemberName(
            accountID: accountID,
            api: api,
            sealer: MockSealer()
        )

        XCTAssertEqual(api.memberNameCalls.count, 1)
        XCTAssertEqual(api.memberNameCalls[0].clickID, click.clickID)
        XCTAssertEqual(
            String(data: Data(base64Encoded: api.memberNameCalls[0].nameCiphertextBase64)!, encoding: .utf8),
            "member:Carl:\(click.clickID.uuidString)"
        )
    }

    private func activeClick() -> MyClickRow {
        MyClickRow(
            clickID: UUID(),
            nameCiphertextBase64: nil,
            nameNeedsBackfill: false,
            category: .peer,
            canCapture: false,
            isAdmin: false,
            state: .active,
            memberCount: 2
        )
    }
}
