import Foundation

/// The narrow premises surface `PremisesSectionModel` depends on — the six premises RPCs the
/// "Places" UI calls — so the model is unit-testable with a fake instead of a live `SupabaseClient`
/// (mirrors `RecognisedPeopleApi` / `OptInApprovalApi`). `ApiClient` already implements all six, so
/// the conformance adds nothing to its behaviour. `event_exclude_person` is NOT here — the per-child
/// opt-out is deferred (design §Deferred).
protocol PremisesApi: Sendable {
    func listMyPremises() async throws -> [PremisesRow]
    func addPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon) async throws -> UUID
    func addEventPremises(clickID: UUID, label: String, polygon: GeoJSONPolygon,
                          startAt: Date, endAt: Date, notifyCopy: String?) async throws -> UUID
    func extendEvent(premisesID: UUID, newEndAt: Date) async throws
    func updateEventWindow(premisesID: UUID, startsAt: Date, endsAt: Date) async throws
    func setPremisesWindow(premisesID: UUID, startsAt: Date?, endsAt: Date?) async throws
    func updatePremises(premisesID: UUID, label: String?, polygon: GeoJSONPolygon?) async throws
    func deletePremises(premisesID: UUID) async throws
}

extension ApiClient: PremisesApi {}

/// The model behind `ClickDetailView`'s admin-only "Places" section (premises management UI, Slice 5).
/// It lists ONE Click's premises (filtered from the all-Clicks `list_my_premises` read) and runs the
/// add / edit / extend / delete mutators against the existing RPCs. The polygons are PLAINTEXT GeoJSON
/// (v1); this model only carries them — the conversion to/from the editor's vertices is `PremisesGeometry`.
///
/// Fail-loud on the network (CLAUDE.md "no silent fallbacks"): a failed list lands in `.failed`; a
/// failed mutator surfaces via `mutationFailure` and leaves the list as it was so the admin can retry.
@MainActor
final class PremisesSectionModel: ObservableObject {
    enum State: Equatable {
        case loading
        case loaded([PremisesRow])
        case failed(String)
    }

    @Published private(set) var state: State = .loading
    /// A failed add / edit / delete fails loud here; the caller shows it and the list is unchanged.
    @Published var mutationFailure: String?

    let clickID: UUID
    private let api: PremisesApi

    init(clickID: UUID, api: PremisesApi = Backend.api) {
        self.clickID = clickID
        self.api = api
    }

    /// This Click's loaded premises, or an empty array when not yet loaded / failed.
    var rows: [PremisesRow] {
        if case .loaded(let rows) = state { return rows }
        return []
    }

    /// A Click with ZERO premises recognises everywhere (the unrestricted case the resolver treats as
    /// always-applicable). The Places section uses this to show the stark "recognises everywhere" copy
    /// and to gate the last-premises-delete confirmation.
    var isUnrestricted: Bool { rows.isEmpty }

    /// Is `premisesID` the only premises left? Deleting it leaves the Click unrestricted — the gated
    /// case the confirmation guards.
    func isLastPremises(_ premisesID: UUID) -> Bool {
        rows.count == 1 && rows.first?.premisesID == premisesID
    }

    /// Does deleting `premisesID` require the unrestricted-scope confirmation? True iff it is the LAST
    /// premises — deleting it leaves the Click recognising everywhere, the stark case design §Unrestricted
    /// scope demands an explicit confirmation for. Deleting one of several never needs it.
    func deleteNeedsUnrestrictedConfirmation(_ premisesID: UUID) -> Bool {
        isLastPremises(premisesID)
    }

    /// Plain, monochrome, no-alarm-red copy (the brand's honest-about-limits voice) for the
    /// unrestricted-scope states.
    static let unrestrictedBanner = "This Click recognises everywhere, with no place limit."
    static let deleteLastConfirmTitle = "Remove the last place?"
    static let deleteLastConfirmMessage =
        "With no places left, this Click recognises everywhere, always — the widest scope there is. You can add a place again any time."

    func load() async {
        state = .loading
        do {
            let all = try await api.listMyPremises()
            state = .loaded(all.filter { $0.clickID == clickID })
        } catch {
            state = .failed("Couldn't load this Click's places. Check your connection and try again.")
        }
    }

    func add(label: String, polygon: GeoJSONPolygon) async {
        await mutate { _ = try await self.api.addPremises(clickID: self.clickID, label: label, polygon: polygon) }
    }

    func addEvent(label: String, polygon: GeoJSONPolygon, startAt: Date, endAt: Date, notifyCopy: String?) async {
        await mutate {
            _ = try await self.api.addEventPremises(clickID: self.clickID, label: label, polygon: polygon,
                                                    startAt: startAt, endAt: endAt, notifyCopy: notifyCopy)
        }
    }

    func updateLabel(premisesID: UUID, label: String) async {
        await mutateRowInPlace(premisesID) {
            try await self.api.updatePremises(premisesID: premisesID, label: label, polygon: nil)
        } edit: { row in
            row.with(label: label)
        }
    }

    func updatePolygon(premisesID: UUID, polygon: GeoJSONPolygon) async {
        await mutateRowInPlace(premisesID) {
            try await self.api.updatePremises(premisesID: premisesID, label: nil, polygon: polygon)
        } edit: { row in
            row.with(polygon: polygon)
        }
    }

    func extend(premisesID: UUID, newEndAt: Date) async {
        await mutateRowInPlace(premisesID) {
            try await self.api.extendEvent(premisesID: premisesID, newEndAt: newEndAt)
        } edit: { row in
            row.with(endAt: newEndAt)
        }
    }

    /// Rewrite BOTH ends of an event's window (#438): the start AND the end. Backed by the new
    /// `update_event_window` RPC (event-kind, end>start re-validated server-side). The editor calls this
    /// when either picker settles, so an admin can move the whole window — not just push the end out.
    func updateWindow(premisesID: UUID, startsAt: Date, endsAt: Date) async {
        await mutateRowInPlace(premisesID) {
            try await self.api.updateEventWindow(premisesID: premisesID, startsAt: startsAt, endsAt: endsAt)
        } edit: { row in
            row.with(kind: .event, startAt: startsAt, endAt: endsAt)
        }
    }

    /// Make a place TIME-LIMITED (#438 — the place/event unification): flip a permanent place to an event
    /// with the given window. Backed by `set_premises_window`.
    func makeTimeLimited(premisesID: UUID, startsAt: Date, endsAt: Date) async {
        await mutateRowInPlace(premisesID) {
            try await self.api.setPremisesWindow(premisesID: premisesID, startsAt: startsAt, endsAt: endsAt)
        } edit: { row in
            row.with(kind: .event, startAt: startsAt, endAt: endsAt)
        }
    }

    /// Make a place PERMANENT (#438): clear its window so it always recognises. Backed by
    /// `set_premises_window` with no dates.
    func makePermanent(premisesID: UUID) async {
        await mutateRowInPlace(premisesID) {
            try await self.api.setPremisesWindow(premisesID: premisesID, startsAt: nil, endsAt: nil)
        } edit: { row in
            row.with(kind: .permanent, startAt: nil, endAt: nil)
        }
    }

    func delete(premisesID: UUID) async {
        await mutate { try await self.api.deletePremises(premisesID: premisesID) }
    }

    /// Run a LIST-LEVEL mutator (add / delete — they legitimately change which rows exist), then refresh
    /// the whole list so the section reflects the change. A failure fails loud (a visible message) and
    /// leaves the list untouched.
    private func mutate(_ body: @escaping () async throws -> Void) async {
        do {
            try await body()
            await load()
        } catch {
            mutationFailure = "Couldn't save that change right now. Try again in a moment."
        }
    }

    /// Run an EDITOR-level mutator (a per-row label / polygon / window / kind edit on a place already in
    /// the list) and update the matching row IN PLACE — without a `load()` and without passing through
    /// `.loading`.
    ///
    /// Why this exists (the after-drop re-render bug): the editor auto-commits every vertex drop, label
    /// edit and window change. Routing those through `mutate` (which calls `load()`) re-assigned the
    /// `@Published state` through `.loading` then a fresh `.loaded([...])`. The parent `PlacesSubpageView`
    /// owns this model as a `@StateObject` and its `navigationDestination` content reads `rows` to build
    /// the editor — so that `@Published` churn re-evaluated the closure and RECREATED the pushed editor
    /// from scratch (fresh `openingCamera` + a fresh canvas model ⇒ Map remount / dark reload, ScrollView
    /// jump to top, camera zoom-out). An editor commit must NOT touch which rows exist, so it updates the
    /// one edited row's value in place: same array identity, same count, same camera, no remount.
    ///
    /// On RPC FAILURE we keep the fail-loud behaviour and leave the row untouched (the admin can retry).
    private func mutateRowInPlace(_ premisesID: UUID,
                                  _ body: @escaping () async throws -> Void,
                                  edit: (PremisesRow) -> PremisesRow) async {
        do {
            try await body()
            guard case .loaded(var rows) = state,
                  let index = rows.firstIndex(where: { $0.premisesID == premisesID }) else { return }
            rows[index] = edit(rows[index])
            state = .loaded(rows)
        } catch {
            mutationFailure = "Couldn't save that change right now. Try again in a moment."
        }
    }
}

/// In-place field edits for a loaded `PremisesRow`. `PremisesRow` is an immutable backend value (all
/// `let`s), so an editor commit produces a copy with just the edited fields changed — used by the model's
/// `mutateRowInPlace` path so a per-vertex / label / window edit updates the cached row without a reload.
private extension PremisesRow {
    func with(kind: PremisesKind? = nil,
              label: String? = nil,
              polygon: GeoJSONPolygon? = nil,
              startAt: Date?? = nil,
              endAt: Date?? = nil) -> PremisesRow {
        PremisesRow(premisesID: premisesID,
                    clickID: clickID,
                    kind: kind ?? self.kind,
                    label: label ?? self.label,
                    polygon: polygon ?? self.polygon,
                    startAt: startAt ?? self.startAt,
                    endAt: endAt ?? self.endAt)
    }
}
