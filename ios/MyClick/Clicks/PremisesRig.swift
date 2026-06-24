#if DEBUG
import SwiftUI

/// THE PREMISES "PLACES" VISUAL RIG. Mounts the REAL `PlacesSubpageView` (the admin-only places
/// list + the map editor it opens) for a school Click, seeded by a fake `PremisesApi` + a fixed
/// location, so the Places list, the mint-with-default → editor open, the address search, the
/// permanent/time-limited badge, and the unrestricted-scope delete confirmation render camera-less —
/// without the live premises RPCs (migration 0021 lives on the Supabase staging branch; production lacks
/// it) and without a device GPS fix. The fake holds mutable rows so add / delete actually refresh the
/// list, exactly like the backend would.
///
/// Two states:
///   * default — one permanent + one event premises seeded (the populated list + windows).
///   * `-PremisesRigEmpty` — zero premises (the "recognises everywhere" unrestricted banner).
///
/// Gated by `-PremisesRig`; DEBUG-only, never in a release build. Mirrors `PendingMembersRig` /
/// `WhoIsInRig`.
struct PremisesRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-PremisesRig")
    }
    private static var startEmpty: Bool {
        ProcessInfo.processInfo.arguments.contains("-PremisesRigEmpty")
    }

    private static let clickID = UUID()

    var body: some View {
        NavigationStack {
            // The Places subpage IS a full `List` page now (#438) — mount it directly so the rig shows the
            // real subpage exactly as the drill-in from ClickDetailView would.
            PlacesSubpageView(
                clickID: Self.clickID,
                isAdmin: true,
                clickName: "Greenfield 3B",
                model: PremisesSectionModel(
                    clickID: Self.clickID,
                    api: FakePremisesRigApi(clickID: Self.clickID, startEmpty: Self.startEmpty)),
                // No real GPS on the sim: a fixed Cape Town-ish fix so the starter polygon + the editor's
                // opening centre are deterministic for the proof shot.
                location: FixedPremisesLocation(
                    currentCoordinate: GeoCoordinate(longitude: 18.4241, latitude: -33.9249)))
        }
        .environmentObject(AuthSessionModel())
    }
}

/// A deterministic, MUTABLE fake `PremisesApi` for the rig: it holds rows in memory so add / addEvent /
/// delete actually change what the next `listMyPremises` returns — the same observable refresh the real
/// backend gives, so the rig exercises the full mint → list → delete loop. The polygons are real-shaped
/// closed GeoJSON rings the editor can re-open.
private final class FakePremisesRigApi: PremisesApi, @unchecked Sendable {
    private let clickID: UUID
    private var rows: [PremisesRow]

    init(clickID: UUID, startEmpty: Bool) {
        self.clickID = clickID
        if startEmpty {
            self.rows = []
        } else {
            let centre = GeoCoordinate(longitude: 18.4241, latitude: -33.9249)
            self.rows = [
                PremisesRow(premisesID: UUID(), clickID: clickID, kind: .permanent,
                            label: "Main campus",
                            polygon: PremisesGeometry.starterPolygon(around: centre, metres: 200),
                            startAt: nil, endAt: nil),
                PremisesRow(premisesID: UUID(), clickID: clickID, kind: .event,
                            label: "Sports day",
                            polygon: PremisesGeometry.starterPolygon(around: centre, metres: 150),
                            startAt: Date(timeIntervalSince1970: 1_750_000_000),
                            endAt: Date(timeIntervalSince1970: 1_750_010_000)),
            ]
        }
    }

    func listMyPremises() async throws -> [PremisesRow] { rows }

    func addPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon) async throws -> UUID {
        let id = UUID()
        rows.append(PremisesRow(premisesID: id, clickID: clickID, kind: .permanent, label: label,
                                polygon: polygon, startAt: nil, endAt: nil))
        return id
    }

    func addEventPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon,
                          startAt: Date, endAt: Date, notifyCopy: String?) async throws -> UUID {
        let id = UUID()
        rows.append(PremisesRow(premisesID: id, clickID: clickID, kind: .event, label: label,
                                polygon: polygon, startAt: startAt, endAt: endAt))
        return id
    }

    func extendEvent(premisesID: UUID, newEndAt: Date) async throws {
        if let i = rows.firstIndex(where: { $0.premisesID == premisesID }), let r = rows[safe: i] {
            rows[i] = PremisesRow(premisesID: r.premisesID, clickID: r.clickID, kind: r.kind,
                                  label: r.label, polygon: r.polygon, startAt: r.startAt, endAt: newEndAt)
        }
    }

    func updateEventWindow(premisesID: UUID, startsAt: Date, endsAt: Date) async throws {
        if let i = rows.firstIndex(where: { $0.premisesID == premisesID }), let r = rows[safe: i] {
            rows[i] = PremisesRow(premisesID: r.premisesID, clickID: r.clickID, kind: r.kind,
                                  label: r.label, polygon: r.polygon, startAt: startsAt, endAt: endsAt)
        }
    }

    func setPremisesWindow(premisesID: UUID, startsAt: Date?, endsAt: Date?) async throws {
        if let i = rows.firstIndex(where: { $0.premisesID == premisesID }), let r = rows[safe: i] {
            // Both dates set ⇒ event; neither ⇒ permanent (mirrors the RPC's kind flip).
            let kind: PremisesKind = (startsAt != nil && endsAt != nil) ? .event : .permanent
            rows[i] = PremisesRow(premisesID: r.premisesID, clickID: r.clickID, kind: kind,
                                  label: r.label, polygon: r.polygon, startAt: startsAt, endAt: endsAt)
        }
    }

    func updatePremises(premisesID: UUID, label: String?, polygon: GeoJSONPolygon?) async throws {
        if let i = rows.firstIndex(where: { $0.premisesID == premisesID }), let r = rows[safe: i] {
            rows[i] = PremisesRow(premisesID: r.premisesID, clickID: r.clickID, kind: r.kind,
                                  label: label ?? r.label, polygon: polygon ?? r.polygon,
                                  startAt: r.startAt, endAt: r.endAt)
        }
    }

    func deletePremises(premisesID: UUID) async throws {
        rows.removeAll { $0.premisesID == premisesID }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
#endif
