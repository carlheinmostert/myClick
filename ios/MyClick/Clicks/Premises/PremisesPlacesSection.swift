import SwiftUI

/// The admin-only "Places" Section in `ClickDetailView`: the polygons that scope WHERE a Click
/// recognises (premises management UI, Slice 5). It lists the Click's premises (permanent + event with
/// their windows), mints a new one with a default label + a starter polygon and opens the map editor
/// (never-blank-forms), edits a label inline (dashed underline, no Save), deletes (with the
/// unrestricted-scope confirmation on the LAST one), and shows the "recognises everywhere" banner when
/// the Click has no premises. Monochrome throughout; works in both orientations (a plain List section).
///
/// Owns its own `@StateObject` `PremisesSectionModel` (mirrors `PendingMembersSection`) so the rest of
/// `ClickDetailView` stays untouched; it loads on appear and fails loud. The caller gates it
/// `if !isFamily` / `if isAdmin`, exactly like the other governance sections — a family Click has no
/// premises concept, and premises CRUD is admin-only.
///
/// Not `private` so a DEBUG rig can mount it with a seeded model; the production caller
/// (`ClickDetailView`) is its only reference.
struct PremisesPlacesSection: View {
    let clickID: UUID
    let isAdmin: Bool
    /// The Click's decrypted name — used as the default label seed and the event-copy template.
    var clickName: String

    @StateObject private var model: PremisesSectionModel
    private let location: PremisesLocationProviding

    /// The premises the editor is currently open on (drives `navigationDestination`). Set when the admin
    /// taps a row or right after a mint (so the editor opens on the just-created premises). A `Hashable`
    /// id wrapper rather than the row itself — `PremisesRow` is a backend `Decodable` value type that
    /// isn't `Hashable`, and we re-resolve the live row from the model on open anyway (so the editor sees
    /// the freshest label/polygon, not a stale captured copy).
    @State private var editing: EditingPremises?

    /// A `Hashable`, `Identifiable` navigation selection — just the premises id. The destination looks
    /// the live row up from the model.
    private struct EditingPremises: Identifiable, Hashable {
        let id: UUID
    }
    /// A pending last-premises delete awaiting the unrestricted-scope confirmation.
    @State private var pendingDelete: PremisesRow?
    /// Guards the mint affordances while a create is in flight (one at a time).
    @State private var isMinting = false
    /// Drives the create-time event-window picker (#427 / item 15): set when the admin taps "Add an
    /// event", cleared when they create or cancel. An event is authored with its full window BEFORE it
    /// is minted (the one point the backend accepts a custom start), unlike a permanent place which mints
    /// straight away.
    @State private var authoringEvent = false

    /// A neutral starter centre when there is no live fix (the sim case): the editor opens here and the
    /// admin searches / pans. Same value the editor uses, kept in sync.
    private static let neutralCentre = GeoCoordinate(longitude: 18.42, latitude: -33.92)   // Cape Town-ish

    init(clickID: UUID, isAdmin: Bool, clickName: String = "this Click",
         location: PremisesLocationProviding = PremisesLocationProvider()) {
        self.clickID = clickID
        self.isAdmin = isAdmin
        self.clickName = clickName
        self.location = location
        _model = StateObject(wrappedValue: PremisesSectionModel(clickID: clickID))
    }

    #if DEBUG
    /// DEBUG seam: inject a model already seeded by a fake + a fixed location so a camera-less rig can
    /// render the Places list (and the editor) without a live `SupabaseClient` or a device GPS fix.
    init(clickID: UUID, isAdmin: Bool, clickName: String, model: PremisesSectionModel,
         location: PremisesLocationProviding) {
        self.clickID = clickID
        self.isAdmin = isAdmin
        self.clickName = clickName
        self.location = location
        _model = StateObject(wrappedValue: model)
    }
    #endif

    var body: some View {
        // The rows are DIRECT children of the Section (not nested inside a `switch` branch) so each
        // premises is its own List row — that's what makes per-row swipe-to-delete target a single row
        // rather than dragging the whole section as one cell.
        Section {
            if case .loading = model.state {
                HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            }
            if case .failed(let message) = model.state {
                VStack(alignment: .leading, spacing: 6) {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                    Button("Try again") { Task { await model.load() } }
                }
            }
            if case .loaded = model.state {
                if model.isUnrestricted {
                    // The stark, honest, NO-alarm-red banner: no premises ⇒ recognises everywhere.
                    Text(PremisesSectionModel.unrestrictedBanner)
                        .font(.callout).foregroundStyle(.secondary)
                }
                // First-class rows: one List row per premises. Swipe-to-delete is a per-row
                // `.swipeActions` Delete button (item 14): the previous `.onDelete` on the ForEach was
                // starved by the row's own tap Button (the swipe pan and the row tap fought over the same
                // touch), so the swipe never fired. A trailing `.swipeActions` button gives the swipe its
                // OWN gesture lane that doesn't contend with the row tap, while the explicit "Delete this
                // place" danger-zone button in the editor stays the reliable primary. Both route through
                // `requestDelete` so the LAST premises still hits the unrestricted-scope confirmation.
                ForEach(model.rows) { row in
                    placeRow(row)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                requestDelete(row)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
                // The add actions are visually separated from the places above them (item 11): a thin
                // divider and their own grouped block, so "the places" and "add" never read as one tap
                // target. Each button carries `.borderless` so the List gives it its OWN hit region
                // (item 15) — without it, multiple Buttons in one row/section share a single tap target
                // and tapping "Add an event" would fire "Add a place".
                if !model.rows.isEmpty {
                    Divider().listRowSeparator(.hidden)
                }
                addPlaceButton
                addEventButton
            }
        } header: {
            Text("Places")
        } footer: {
            Text("The places this Click recognises in. With no places, it recognises everywhere — add one to limit it to the grounds you choose.")
                .font(.caption)
        }
        .task { await model.load() }
        // Item 12: start location AS SOON AS the Places section appears (not only when the editor opens),
        // so a fix is ready at mint time and a new place defaults to the user's current location. The
        // admin is authoring a premises-gated Click — exactly the case the provider prompts for. Stopped
        // on disappear so location isn't held once the section is gone.
        .onAppear { location.requestWhenInUse() }
        .onDisappear { location.stopUpdating() }
        // Open the map editor on the selected / just-minted premises. We re-resolve the live row from
        // the model so the editor always opens on the freshest label/polygon (not a stale captured copy).
        .navigationDestination(item: $editing) { selection in
            if let row = model.rows.first(where: { $0.premisesID == selection.id }) {
                PremisesEditorView(
                    model: model,
                    premisesID: row.premisesID,
                    kind: row.kind,
                    clickName: clickName,
                    label: row.label,
                    seededVertices: PremisesGeometry.vertices(of: row.polygon),
                    startAt: row.startAt ?? Date(),
                    endAt: row.endAt ?? Date().addingTimeInterval(3600),
                    location: location)
            }
        }
        // The unrestricted-scope confirmation: only fires when deleting the LAST premises.
        .confirmationDialog(PremisesSectionModel.deleteLastConfirmTitle,
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Remove the last place", role: .destructive) {
                if let row = pendingDelete { Task { await model.delete(premisesID: row.premisesID) } }
                pendingDelete = nil
            }
            Button("Keep it", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(PremisesSectionModel.deleteLastConfirmMessage)
        }
        // A failed add / edit / delete fails loud; the list is unchanged so the admin can retry.
        .alert("Couldn't do that",
               isPresented: Binding(get: { model.mutationFailure != nil },
                                    set: { if !$0 { model.mutationFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.mutationFailure ?? "")
        }
        // #427 / item 15: the create-time event-window picker. Pre-filled defaults the admin adjusts
        // (never a blank form), then "Create event" mints with the authored window and opens the editor.
        .sheet(isPresented: $authoringEvent) {
            EventWindowAuthoringSheet(clickName: clickName) { startAt, endAt, notifyCopy in
                mintEvent(startAt: startAt, endAt: endAt, notifyCopy: notifyCopy)
            }
        }
    }

    /// One premises row: its label (tap to open the editor) + a kind/window subtitle. Delete has TWO
    /// paths: the per-row `.swipeActions` Delete (item 14 — a secondary shortcut Carl wants kept) AND the
    /// explicit "Delete this place" danger-zone button inside the editor (the reliable primary). The row
    /// is a plain `Button` (`.borderless`), NOT a raw `.onTapGesture` — a raw tap gesture on the row's
    /// content shape STARVED the List's swipe (the swipe pan and the tap fought over the same touch). A
    /// real List Button gives the row its own hit region and leaves the system swipe untouched. A
    /// trailing chevron signals it opens the editor.
    @ViewBuilder private func placeRow(_ row: PremisesRow) -> some View {
        Button {
            editing = EditingPremises(id: row.premisesID)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.label.isEmpty ? "Unnamed place" : row.label).font(.body)
                        .foregroundStyle(.primary)
                    Text(subtitle(for: row)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Item 11: breathe — extra vertical padding so the rows aren't cramped against each other.
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
    }

    /// A plain, monochrome subtitle: the kind, and for an event its window in the device's locale.
    private func subtitle(for row: PremisesRow) -> String {
        switch row.kind {
        case .permanent:
            return "Always on"
        case .event:
            guard let start = row.startAt, let end = row.endAt else { return "Event" }
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            return "Event · \(f.string(from: start)) – \(f.string(from: end))"
        }
    }

    @ViewBuilder private var addPlaceButton: some View {
        Button {
            mint(kind: .permanent)
        } label: {
            Label("Add a place", systemImage: "mappin.and.ellipse")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // `.borderless` gives this button its OWN tap target (item 15) so it can't share a hit region
        // with the "Add an event" button below it. Without it, the List treats co-located Buttons as
        // one — tapping "Add an event" minted a place.
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
        .disabled(isMinting)
    }

    @ViewBuilder private var addEventButton: some View {
        Button {
            // #427 / item 15: an event authors its full window FIRST (the create-time picker), then
            // mints — unlike a permanent place, which mints straight away.
            guard isAdmin else { return }
            authoringEvent = true
        } label: {
            Label("Add an event", systemImage: "calendar.badge.clock")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.borderless)   // its own hit region (item 15) — see addPlaceButton.
        .padding(.vertical, 4)
        .disabled(isMinting)
    }

    // MARK: - Actions

    /// Mint-with-default (never-blank-forms): create the permanent premises immediately with a sensible
    /// default label + a starter polygon at the current location (or a neutral centre), then open the
    /// editor on the freshly-created row so the admin refines it in place. Events go through `mintEvent`
    /// instead (they author their window first). We find the new row by diffing the ids before/after the
    /// refresh (the model's add is void).
    private func mint(kind: PremisesKind) {
        guard !isMinting, isAdmin else { return }
        isMinting = true
        Haptics.tap()
        let centre = location.currentCoordinate ?? Self.neutralCentre
        let polygon = PremisesGeometry.starterPolygon(around: centre, metres: 150)
        let label = Self.defaultLabel(for: kind)
        let before = Set(model.rows.map(\.premisesID))
        Task {
            defer { isMinting = false }
            switch kind {
            case .permanent:
                await model.add(label: label, polygon: polygon)
            case .event:
                // Events are authored via mintEvent (window-first); fall back to a default window if this
                // path is ever reached directly so we never silently drop the create.
                let start = Date()
                await model.addEvent(label: label, polygon: polygon,
                                     startAt: start, endAt: start.addingTimeInterval(3600),
                                     notifyCopy: PremisesEventControls.defaultNotifyCopy(clickName: clickName))
            }
            // Open the editor on the new row (the one id that wasn't there before). On a failure the
            // model already surfaced it; there's no new row, so we just don't navigate.
            if model.mutationFailure == nil,
               let new = model.rows.first(where: { !before.contains($0.premisesID) }) {
                editing = EditingPremises(id: new.premisesID)
            }
        }
    }

    /// Mint an event with an admin-authored window (#427 / item 15): the create-time picker has already
    /// chosen the start/end (the one point the backend accepts a custom start), so we mint with exactly
    /// that window + a starter polygon, then open the editor on the new row to shape the place and edit
    /// the parent-note. Same id-diff-to-find-the-new-row trick as `mint`.
    private func mintEvent(startAt: Date, endAt: Date, notifyCopy: String) {
        guard !isMinting, isAdmin else { return }
        isMinting = true
        Haptics.tap()
        let centre = location.currentCoordinate ?? Self.neutralCentre
        let polygon = PremisesGeometry.starterPolygon(around: centre, metres: 150)
        let label = Self.defaultLabel(for: .event)
        let before = Set(model.rows.map(\.premisesID))
        Task {
            defer { isMinting = false }
            await model.addEvent(label: label, polygon: polygon,
                                 startAt: startAt, endAt: endAt, notifyCopy: notifyCopy)
            if model.mutationFailure == nil,
               let new = model.rows.first(where: { !before.contains($0.premisesID) }) {
                editing = EditingPremises(id: new.premisesID)
            }
        }
    }

    /// A sensible starter label per kind — the admin renames it inline in the editor.
    static func defaultLabel(for kind: PremisesKind) -> String {
        switch kind {
        case .permanent: return "New place"
        case .event:     return "New event"
        }
    }

    /// Route a delete: the LAST premises goes through the unrestricted-scope confirmation (it leaves the
    /// Click recognising everywhere); one of several deletes directly.
    private func requestDelete(_ row: PremisesRow) {
        if model.deleteNeedsUnrestrictedConfirmation(row.premisesID) {
            pendingDelete = row
        } else {
            Task { await model.delete(premisesID: row.premisesID) }
        }
    }
}
