import SwiftUI

/// The Click's **Places** — expressed through the shared List-Item Pattern (`CollectionRow` +
/// `CollectionSubscreen`). `PlacesCollectionRow` is the call-site row on `ClickDetailView` ("Places [n]"
/// with the description in the card, a chevron); `PlacesSubpageView` is the subscreen it drills into —
/// the unified list of LOCATIONS with the "Add a place" action at the TOP.
///
/// ## One unified list — places, not "place vs event" (#438)
/// A location is shown as ONE thing. On the row a small badge tags its state: "Always on" (permanent) or
/// the time window (an event). There is a SINGLE "Add a place" action (house inline-create pattern): it
/// mints a new permanent place immediately with a default name and opens the editor, where the admin
/// renames it inline, shapes the polygon, and — via a "Time-limited" toggle — can turn it into an event
/// with a start/end window. No separate "add an event"; no blank form; no Save button.
///
/// Both halves share ONE `PremisesSectionModel` instance: the row owns it (loads on appear so the count
/// is live without opening the subscreen), and hands the SAME instance to the subscreen so it doesn't
/// reload on push. The caller gates the row on `isAdmin` / `!isFamily`, exactly like the other governance
/// collections — premises CRUD is admin-only and a family Click has no premises concept.
///
/// Not `private` so a DEBUG rig can mount the subscreen with a seeded model; the production caller
/// (`ClickDetailView`, via `PlacesCollectionRow`) is its only reference.

/// The call-site row for Places (List-Item Pattern A). Owns the `PremisesSectionModel`, loads on appear so
/// "Places [n]" shows the live count, and drills into `PlacesSubpageView` sharing the SAME model. No
/// attention badge — a place never "needs action" the way a pending queue does.
struct PlacesCollectionRow: View {
    let clickID: UUID
    let isAdmin: Bool
    /// The Click's decrypted name — threaded to the subpage for the default label seed + event copy.
    var clickName: String
    /// F6-H1: pop-to-root closure threaded from ClickDetailView for nested navigationDestination pushes.
    var popToFlowRoot: (() -> Void)? = nil

    @StateObject private var model: PremisesSectionModel
    private let location: PremisesLocationProviding

    init(clickID: UUID, isAdmin: Bool, clickName: String = "this Click",
         location: PremisesLocationProviding = PremisesLocationProvider(),
         popToFlowRoot: (() -> Void)? = nil) {
        self.clickID = clickID
        self.isAdmin = isAdmin
        self.clickName = clickName
        self.location = location
        self.popToFlowRoot = popToFlowRoot
        _model = StateObject(wrappedValue: PremisesSectionModel(clickID: clickID))
    }

    /// The loaded count, or `nil` while loading / failed (the brackets are omitted rather than lying "[0]").
    private var count: Int? {
        if case .loaded(let rows) = model.state { return rows.count }
        return nil
    }

    var body: some View {
        CollectionRow(
            systemImage: "mappin.and.ellipse",
            pluralName: "Places",
            count: count,
            description: "Where this Click recognises — the grounds and event windows you set. With no places, it recognises everywhere."
        ) {
            PlacesSubpageView(clickID: clickID, isAdmin: isAdmin, clickName: clickName,
                              model: model, location: location, popToFlowRoot: popToFlowRoot)
        }
        .task { await model.load() }
    }
}

struct PlacesSubpageView: View {
    let clickID: UUID
    let isAdmin: Bool
    /// The Click's decrypted name — used as the default label seed and the event-copy template.
    var clickName: String
    /// F6-H1: pop-to-root closure threaded from ClickDetailView. Installed on the pushed premises editor
    /// because custom `@Environment` values do not propagate through `.navigationDestination` on iOS 17+.
    var popToFlowRoot: (() -> Void)? = nil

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
        /// #5 — true when this open is a FRESHLY-MINTED place (the mint-with-default path), so the editor
        /// auto-focuses + selects-all the default name. False for tapping an existing row (re-open / edit).
        let justMinted: Bool

        init(_ row: PremisesRow, justMinted: Bool = false) {
            self.id = row.premisesID
            self.kind = row.kind
            self.label = row.label
            self.polygon = row.polygon
            self.startAt = row.startAt
            self.endAt = row.endAt
            self.justMinted = justMinted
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
         location: PremisesLocationProviding = PremisesLocationProvider(),
         popToFlowRoot: (() -> Void)? = nil) {
        self.clickID = clickID
        self.isAdmin = isAdmin
        self.clickName = clickName
        self.location = location
        self.popToFlowRoot = popToFlowRoot
        _model = StateObject(wrappedValue: PremisesSectionModel(clickID: clickID))
    }

    /// Mount the subpage on a SHARED model — the one `PlacesCollectionRow` already owns and loaded, so the
    /// push doesn't trigger a second load. Also the DEBUG-rig seam (a fake-seeded model + fixed location)
    /// so a camera-less rig can render the subpage without a live `SupabaseClient` or a device GPS fix.
    init(clickID: UUID, isAdmin: Bool, clickName: String, model: PremisesSectionModel,
         location: PremisesLocationProviding, popToFlowRoot: (() -> Void)? = nil) {
        self.clickID = clickID
        self.isAdmin = isAdmin
        self.clickName = clickName
        self.location = location
        self.popToFlowRoot = popToFlowRoot
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        // The subscreen scaffold (List-Item Pattern B): app-bar title "Places", the "Add a place" action
        // pinned to the TOP (it moved up from the bottom — house rule), then the locations. No collection
        // description here — it lives only on the call-site row (`PlacesCollectionRow`).
        CollectionSubscreen(
            title: "Places",
            addLabel: isAdmin ? "Add a place" : nil,
            addSystemImage: "mappin.and.ellipse",
            addAction: isAdmin ? { mint() } : nil,
            addDisabled: isMinting
        ) {
            // X45 — REMOVE-LAST-PLACE confirms INLINE (no modal popup): the swipe-to-delete on the last
            // place is the ARM; this in-place banner is the deliberate second confirm (deleting it leaves
            // the Click recognising everywhere). Confirm / Cancel (or the window expiring) clears it.
            if let row = pendingDelete {
                Section {
                    InlineConfirmBanner(
                        message: PremisesSectionModel.deleteLastConfirmMessage,
                        confirmTitle: "Remove the last place",
                        confirmSystemImage: "trash",
                        cancelTitle: "Keep it",
                        accessibilityID: "remove-last-place",
                        onConfirm: {
                            pendingDelete = nil
                            Task { await model.delete(premisesID: row.premisesID) }
                        },
                        onCancel: { pendingDelete = nil })
                }
                .cardSurface()
            }

            Section {
                if case .loading = model.state {
                    HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
                }
                if case .failed(let message) = model.state {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                        // Opaque blue fill + white label: a tint-following style would inherit the
                        // `.tint(CardSurfacePalette.panel)` that `translucentCardList()` puts in the
                        // environment for the nav bar and render this near-black on the near-black card
                        // plate. Content-width — an inline recovery, not the screen's main action.
                        Button("Try again") { Task { await model.load() } }
                            .buttonStyle(StableProminentButtonStyle(expandsToFullWidth: false))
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
                }
            }
            .cardSurface()
        }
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
                autoFocusName: selection.justMinted,   // #5 — focus + select-all the default name on a fresh mint
                location: location)
                // F6-H1: install pop-to-root directly on the pushed editor (custom @Environment values do
                // not propagate through `.navigationDestination` on iOS 17+ — same fix as CreateClickView).
                .popToFlowRootAction(popToFlowRoot)
                .id(selection.id)
        }
        // X45 — the unrestricted-scope (last-place) delete confirms INLINE now (the arm-then-confirm banner
        // at the top of the list), so there is no modal confirmation dialog here.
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
                // White-on-grey, per the card standard: the dark `translucentCardList` colorScheme renders
                // `.primary` white and `.secondary` light grey on the solid dark-grey panel. Both the title
                // and the description below it are LEFT-aligned (frame + multiline alignment both set leading)
                // so the subtitle never centres under the wider row — the house standard for a list item.
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.label.isEmpty ? "Unnamed place" : row.label).font(.body)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(subtitle(for: row)).font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 8)
                // The state BADGE — monochrome text + weight, never colour (house rule). "Always on" for a
                // permanent place; "Timed" for a time-limited one (the full window is in the subtitle).
                Text(row.kind == .permanent ? "Always on" : "Timed")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .overlay(Capsule().stroke(.secondary.opacity(0.4), lineWidth: 1))
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        // `.plain`, NOT `.borderless`: a `.borderless` (or List-default) button tints its whole label with the
        // accent, so the place name + subtitle rendered BLUE despite their `.primary`/`.secondary` styles. The
        // place name is DATA, not an action — it must read white-on-grey (house rule: blue = actions only).
        // `.plain` drops the tint and keeps the natural foreground, while still giving the row its own tap
        // region (so the List swipe-to-delete is not starved — the original reason a raw tap gesture was avoided).
        .buttonStyle(.plain)
    }

    /// A plain, monochrome subtitle: the kind, and for a time-limited place its window in the device's
    /// locale.
    private func subtitle(for row: PremisesRow) -> String {
        switch row.kind {
        case .permanent:
            // A77 — the user-facing act is taking a photo; "capture" is the internal word.
            return "Recognises here whenever you take a photo"
        case .event:
            guard let start = row.startAt, let end = row.endAt else { return "Time-limited" }
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            return "\(f.string(from: start)) – \(f.string(from: end))"
        }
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
                editing = EditingPremises(new, justMinted: true)   // #5 — auto-focus the default name on open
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
