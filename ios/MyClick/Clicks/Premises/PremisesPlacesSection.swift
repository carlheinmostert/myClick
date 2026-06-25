import SwiftUI

/// The Click's **Places** — its own full-space subpage (#438), drilled into from a single "Places ›" row
/// on `ClickDetailView` (declutters the cramped inline glass card it used to be). A NORMAL grouped-settings
/// `List`: the unified list of LOCATIONS, a single inline "Add a place", the recognises-everywhere
/// explanation, and a danger-zone footer. App colour standard: blue is the ACTION accent, white is DATA —
/// the place rows (labels, state pills, subtitles) read white; the "Add a place" action reads blue. Works
/// in both orientations.
///
/// ## One unified list — places, not "place vs event" (#438)
/// A location is shown as ONE thing. On the row a small badge tags its state: "Always on" (permanent) or
/// the time window (an event). There is a SINGLE "Add a place" action (house inline-create pattern): it
/// mints a new permanent place immediately with a default name and opens the editor, where the admin
/// renames it inline, shapes the polygon, and — via a "Time-limited" toggle — can turn it into an event
/// with a start/end window. No separate "add an event"; no blank form; no Save button.
///
/// Owns its own `@StateObject` `PremisesSectionModel` (mirrors `PendingMembersSection`); loads on appear
/// and fails loud. The caller gates the drill-in row on `isAdmin` / `!isFamily`, exactly like the other
/// governance sections — premises CRUD is admin-only and a family Click has no premises concept.
///
/// Not `private` so a DEBUG rig can mount it with a seeded model; the production caller (`ClickDetailView`)
/// is its only reference.
struct PlacesSubpageView: View {
    let clickID: UUID
    let isAdmin: Bool
    /// The Click's decrypted name — used as the default label seed and the event-copy template.
    var clickName: String

    @StateObject private var model: PremisesSectionModel
    private let location: PremisesLocationProviding

    /// The premises the editor is currently open on (drives `navigationDestination`). Set when the admin
    /// taps a row or right after a mint (so the editor opens on the just-created premises).
    ///
    /// It carries a ONE-SHOT SNAPSHOT of the seed values (label / polygon / window / kind), resolved from
    /// the live row at open time — NOT a re-read of `model.rows` inside the destination builder. That
    /// matters: the destination closure must not depend on `model.rows`, or any `@Published` churn on the
    /// model (e.g. an in-editor auto-commit) would re-evaluate the closure and RECREATE the pushed editor
    /// from scratch (the after-drop Map remount / scroll-jump / zoom-out bug). Resolving once here, plus
    /// `.id(selection.id)` on the content, keeps the open editor's (and the Map's) identity stable. The
    /// editor still opens on fresh data because the snapshot is taken at the moment of open.
    @State private var editing: EditingPremises?
    private struct EditingPremises: Identifiable, Hashable {
        let id: UUID
        let kind: PremisesKind
        let label: String
        let polygon: GeoJSONPolygon
        let startAt: Date?
        let endAt: Date?

        init(_ row: PremisesRow) {
            self.id = row.premisesID
            self.kind = row.kind
            self.label = row.label
            self.polygon = row.polygon
            self.startAt = row.startAt
            self.endAt = row.endAt
        }

        // Identity is the stable premises id — `navigationDestination(item:)` keys the pushed editor on
        // it, never on the seed snapshot's value. (`GeoJSONPolygon` isn't `Hashable`, and we don't want it
        // to be — the editor's identity should be the place, not its momentary shape.)
        static func == (lhs: EditingPremises, rhs: EditingPremises) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    /// A pending last-premises delete awaiting the unrestricted-scope confirmation.
    @State private var pendingDelete: PremisesRow?
    /// Guards the mint affordance while a create is in flight (one at a time).
    @State private var isMinting = false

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
    /// render the Places subpage (and the editor) without a live `SupabaseClient` or a device GPS fix.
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
        List {
            // The locations, the add action, and the unrestricted banner all live in ONE Section now
            // that this is a real `List` page — each location is its own List row, which is exactly what
            // gives per-row swipe-to-delete a single-row target (Bug 2: in the old inline glass card the
            // swipe grabbed the whole card and showed two Deletes at once).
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
                        // The stark, honest, NO-alarm-red banner: no places ⇒ recognises everywhere.
                        Text(PremisesSectionModel.unrestrictedBanner)
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    // One List row per location; each gets its OWN trailing swipe-to-delete lane (Bug 2).
                    // The explicit "Delete this place" in the editor stays the reliable primary; swipe is
                    // the secondary shortcut Carl wants kept. Both route through `requestDelete` so the
                    // LAST place still hits the unrestricted-scope confirmation.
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
                    if isAdmin {
                        addPlaceButton
                    }
                }
            } header: {
                Text("Places")
            } footer: {
                Text("The places this Click recognises in. With no places, it recognises everywhere — add one to limit it to the grounds you choose. A place can be always on, or limited to an event window.")
                    .font(.caption)
            }
        }
        .translucentCardList()
        .navigationTitle("Places")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
        // Start location AS SOON AS the Places page appears so a fix is ready at mint time and a new place
        // defaults to the user's current location. Stopped on disappear so location isn't held once gone.
        .onAppear { location.requestWhenInUse() }
        .onDisappear { location.stopUpdating() }
        // Open the map editor on the selected / just-minted place. The seed values come from the ONE-SHOT
        // snapshot captured in `EditingPremises` at open time — NOT a re-read of `model.rows`. Reading
        // `model.rows` here made this closure depend on the `@Published` model, so an in-editor auto-commit
        // re-evaluated it and recreated the pushed editor from scratch (Map remount / scroll-jump /
        // zoom-out). `.id(selection.id)` additionally keys the editor on the stable premises UUID, so even
        // a parent re-render can't tear the open editor down. The editor opens on fresh data because the
        // snapshot is taken at the moment of open; later edits live in the editor's own state + the model.
        .navigationDestination(item: $editing) { selection in
            PremisesEditorView(
                model: model,
                premisesID: selection.id,
                kind: selection.kind,
                clickName: clickName,
                label: selection.label,
                seededVertices: PremisesGeometry.vertices(of: selection.polygon),
                startAt: selection.startAt ?? Date(),
                endAt: selection.endAt ?? Date().addingTimeInterval(3600),
                location: location)
                .id(selection.id)
        }
        // The unrestricted-scope confirmation: only fires when deleting the LAST place.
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
    }

    /// One location row: its label (tap to open the editor) + a state badge ("Always on" / the window).
    /// A plain `Button` (`.borderless`), NOT a raw `.onTapGesture` — a raw tap gesture starved the List's
    /// swipe (the swipe pan and the tap fought over the same touch). A real List Button gives the row its
    /// own hit region and leaves the system swipe untouched. A trailing chevron signals it opens the editor.
    @ViewBuilder private func placeRow(_ row: PremisesRow) -> some View {
        Button {
            editing = EditingPremises(row)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    // White, not the link/accent blue a List Button would otherwise tint the label
                    // (house rule: the app is monochrome). The subtitle stays white but de-emphasised
                    // via opacity, so it reads as secondary without introducing a second colour.
                    Text(row.label.isEmpty ? "Unnamed place" : row.label).font(.body)
                        .foregroundStyle(.white)
                    Text(subtitle(for: row)).font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 8)
                // The state BADGE — monochrome text + weight, never colour (house rule). "Always on" for a
                // permanent place; "Timed" for a time-limited one (the full window is in the subtitle).
                Text(row.kind == .permanent ? "Always on" : "Timed")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .overlay(Capsule().stroke(.white.opacity(0.4), lineWidth: 1))
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.white.opacity(0.4))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        // Override the link/accent tint so the row CONTENT renders white (monochrome), not iOS blue.
        .tint(.white)
    }

    /// A plain, monochrome subtitle: the kind, and for a time-limited place its window in the device's
    /// locale.
    private func subtitle(for row: PremisesRow) -> String {
        switch row.kind {
        case .permanent:
            return "Recognises here whenever you capture"
        case .event:
            guard let start = row.startAt, let end = row.endAt else { return "Time-limited" }
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            return "\(f.string(from: start)) – \(f.string(from: end))"
        }
    }

    /// The SINGLE add action (#438): mint a permanent place straight away (never-blank-forms) and open the
    /// editor on it. The admin renames it inline and — if they want a window — flips the "Time-limited"
    /// toggle there. There is no separate "Add an event": an event is just a place with a window.
    @ViewBuilder private var addPlaceButton: some View {
        Button {
            mint()
        } label: {
            Label("Add a place", systemImage: "mappin.and.ellipse")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.borderless)
        // App colour standard: blue is the ACTION accent (data stays white). "Add a place" is an action,
        // so its label + SF Symbol read in the app accent blue — no white override here.
        .tint(.blue)
        .padding(.vertical, 4)
        .disabled(isMinting)
    }

    // MARK: - Actions

    /// Mint-with-default (never-blank-forms): create a PERMANENT place immediately with a sensible default
    /// label + a starter polygon at the current location (or a neutral centre), then open the editor on
    /// the freshly-created row so the admin refines it in place — including, if they want, turning it
    /// time-limited. We find the new row by diffing ids before/after the refresh (the model's add is void).
    private func mint() {
        guard !isMinting, isAdmin else { return }
        isMinting = true
        Haptics.tap()
        let centre = location.currentCoordinate ?? Self.neutralCentre
        let polygon = PremisesGeometry.starterPolygon(around: centre, metres: 150)
        let before = Set(model.rows.map(\.premisesID))
        Task {
            defer { isMinting = false }
            await model.add(label: Self.defaultLabel, polygon: polygon)
            // Open the editor on the new row (the one id that wasn't there before). On a failure the
            // model already surfaced it; there's no new row, so we just don't navigate.
            if model.mutationFailure == nil,
               let new = model.rows.first(where: { !before.contains($0.premisesID) }) {
                editing = EditingPremises(new)
            }
        }
    }

    /// A sensible starter label — the admin renames it inline in the editor.
    static let defaultLabel = "New place"

    /// Route a delete: the LAST place goes through the unrestricted-scope confirmation (it leaves the
    /// Click recognising everywhere); one of several deletes directly.
    private func requestDelete(_ row: PremisesRow) {
        if model.deleteNeedsUnrestrictedConfirmation(row.premisesID) {
            pendingDelete = row
        } else {
            Task { await model.delete(premisesID: row.premisesID) }
        }
    }
}
