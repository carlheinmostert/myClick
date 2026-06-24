import XCTest
@testable import MyClick

/// The unrestricted-scope gate: a Click with no premises recognises everywhere (the riskiest
/// configuration), so deleting the LAST premises must be confirmed, while deleting one of several
/// must not. Pure logic on the model — tested without the map view.
@MainActor
final class PremisesUnrestrictedScopeGateTests: XCTestCase {

    private let clickID = UUID()

    private func row(_ clickID: UUID) -> PremisesRow {
        PremisesRow(premisesID: UUID(), clickID: clickID, kind: .permanent, label: "P",
                    polygon: GeoJSONPolygon(coordinates: [[[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]]),
                    startAt: nil, endAt: nil)
    }

    private final class FakeApi: PremisesApi, @unchecked Sendable {
        var rows: [PremisesRow] = []
        func listMyPremises() async throws -> [PremisesRow] { rows }
        func addPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon) async throws -> UUID { UUID() }
        func addEventPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon, startAt: Date, endAt: Date, notifyCopy: String?) async throws -> UUID { UUID() }
        func extendEvent(premisesID: UUID, newEndAt: Date) async throws {}
        func updateEventWindow(premisesID: UUID, startsAt: Date, endsAt: Date) async throws {}
        func setPremisesWindow(premisesID: UUID, startsAt: Date?, endsAt: Date?) async throws {}
        func updatePremises(premisesID: UUID, label: String?, polygon: GeoJSONPolygon?) async throws {}
        func deletePremises(premisesID: UUID) async throws {}
    }

    func test_noPremises_isReportedUnrestricted() async {
        let api = FakeApi(); api.rows = []
        let m = PremisesSectionModel(clickID: clickID, api: api)
        await m.load()
        XCTAssertTrue(m.isUnrestricted)
        XCTAssertTrue(m.deleteNeedsUnrestrictedConfirmation(UUID()) == false,
                      "with nothing to delete there is no delete to confirm")
    }

    func test_deletingTheOnlyPremises_needsConfirmation() async {
        let only = row(clickID)
        let api = FakeApi(); api.rows = [only]
        let m = PremisesSectionModel(clickID: clickID, api: api)
        await m.load()
        XCTAssertTrue(m.isLastPremises(only.premisesID))
        XCTAssertTrue(m.deleteNeedsUnrestrictedConfirmation(only.premisesID),
                      "deleting the last premises leaves the Click everywhere => confirm")
    }

    func test_deletingOneOfSeveral_noConfirmation() async {
        let a = row(clickID), b = row(clickID)
        let api = FakeApi(); api.rows = [a, b]
        let m = PremisesSectionModel(clickID: clickID, api: api)
        await m.load()
        XCTAssertFalse(m.isLastPremises(a.premisesID))
        XCTAssertFalse(m.deleteNeedsUnrestrictedConfirmation(a.premisesID),
                       "one of several still leaves a premises => no confirmation")
    }
}
