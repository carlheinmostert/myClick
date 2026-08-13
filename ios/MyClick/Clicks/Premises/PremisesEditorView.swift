import SwiftUI
import MapKit
import Combine

/// The net-new premises map editor (premises management UI, Slice 5). It authors ONE premises'
/// polygon — the geofence that scopes WHERE a Click recognises — over a SATELLITE map (Apple's hybrid
/// tiles: imagery + place labels), with OUR overlay, handles, and controls kept strictly MONOCHROME /
/// single-accent (house rule: colour is never load-bearing in the app UI).
///
/// ## Handle-based polygon editing (the approved model — replaces tap-to-add-vertex entirely)
///
/// A polygon is edited by direct manipulation of HANDLES pinned to real-world coordinates — never by
/// tapping empty map (tapping empty map does NOTHING; the map stays pannable: drag empty = pan, pinch =
/// zoom). A new place opens as a default RECTANGLE on the device's current location.
///
///   * **Corner handle** (one per vertex): drag to move that corner. Tapping it SELECTS it and reveals a
///     small "x" delete control beside it; tap the x to remove the corner. A floor of 3 corners is
///     enforced — you cannot delete below a triangle (the x is hidden / inert at 3).
///   * **Edge "+" handle** (one at each edge midpoint): TAP it to birth a new corner at that midpoint, or
///     DRAG from it to birth the corner and pull it into place in one gesture.
///   * **Centre move-handle** (one, at the polygon's centroid): drag to move the WHOLE boundary across
///     the map (every vertex translates by the same delta).
///
/// The drag is hit-tested at the MAP level, not per-handle (see `PremisesMapEditorCanvas`): one
/// `DragGesture` on the Map grabs the nearest handle within a screen-radius on drag-begin, so MapKit's own
/// pan can't swallow it (the prior per-annotation gestures failed on device). Two view controls sit under
/// the map: **Full screen** (presents the same canvas full-screen for precise work, with a Done button
/// back) and **Reset zoom** (re-frames the camera on the whole polygon). The camera is a persistent
/// binding kept in lock-step with the live map (`.onMapCameraChange`), so a vertex edit never rebuilds the
/// Map or resets the zoom.
///
/// Every geometry change auto-commits through the model (`updatePolygon`) — no Save button. The label is
/// an inline dashed-underline field (mirrors `ClickDetailView`'s Name section) auto-committing on submit
/// / focus-loss. For an event premises it hosts `PremisesEventControls`. A bottom "danger zone" offers an
/// explicit "Delete this place / event" (mirrors `ClickDetailView`'s Leave/Archive block) — the LAST
/// premises still hits the unrestricted-scope confirmation. The polygon↔GeoJSON conversion is the pure
/// `PremisesGeometry`.
///
/// ## What is DEVICE-truth (not sim)
/// The handle drag-tracking feel and live-location centring are device-only: the simulator's synthetic
/// drag emits no intermediate moves and the sim has no real GPS fix. The sim verifies the surface
/// (renders, search recentres, satellite tiles, delete round-trip); the drag FEEL and live recentre are
/// Carl's device check.
/// The editor's LIVE map state (Bug 1 fix — the after-drop re-render). The polygon vertices, the
/// persistent camera, the selected corner, and the "has the admin touched the shape?" flag live here
/// — NOT as `@State` on `PremisesEditorView`. Why: a vertex drop has to mutate the polygon, and if that
/// state sat on the parent struct, the mutation would invalidate the WHOLE `PremisesEditorView` body —
/// re-rendering the outer `List` (jumping it back to the top) and rebuilding the `Map` (the dark reload
/// + zoom-out the screen-recording showed). By owning it in a reference-type `ObservableObject` that
/// only the map canvas observes, a vertex (or camera) change publishes ONLY to the canvas — the parent
/// body never reads these fields, so it never re-renders and the `Map` is never remounted on a commit.
final class PremisesEditorCanvasModel: ObservableObject {
    /// The working polygon vertices (exterior ring, no closing repeat — `PremisesGeometry` adds it).
    @Published var vertices: [GeoCoordinate]
    /// The persistent camera. Kept in lock-step with the live map (`.onMapCameraChange`) so a vertex
    /// commit re-reads the SAME camera and the map holds its zoom/centre.
    @Published var camera: MapCameraPosition
    /// The currently SELECTED corner (tap-to-select), or `nil`.
    @Published var selectedCorner: Int?
    /// Whether the admin has edited the polygon (gates the late-fix recentre, which must never stomp
    /// an edit in progress).
    @Published var polygonEdited = false
    /// Bug A (full-screen): while TRUE, the canvas's continuous `.onMapCameraChange` must NOT write
    /// `camera` back. The full-screen open performs a one-shot reframe (`frameFullScreenOnPolygon`)
    /// to sit the camera tight on the polygon; without this guard the very next `.onMapCameraChange`
    /// (fired as the Map settles onto the new region) would immediately overwrite `camera` with the
    /// OLD wide region — the device-observed "zooms in then comes back out". So we suppress the
    /// write-back for the reframe window, then re-open it on the first user gesture (pan/pinch/handle
    /// drag) or a short safety delay, after which the inline no-rebuild write-back resumes normally.
    /// This is set ONLY by the full-screen reframe; the inline canvas never suppresses, so its
    /// pan/zoom tracking (the no-rebuild guarantee) is untouched.
    @Published var suppressCameraWriteBack = false

    init(vertices: [GeoCoordinate], camera: MapCameraPosition) {
        self.vertices = vertices
        self.camera = camera
    }
}

struct PremisesEditorView: View {
    @ObservedObject var model: PremisesSectionModel
    /// The premises being edited — already minted (mint-with-default on open), so every edit here is an
    /// UPDATE against an existing row. `kind`/`startAt`/`endAt` drive whether the event controls show.
    let premisesID: UUID
    let kind: PremisesKind
    let clickName: String

    @Environment(\.dismiss) private var dismiss
    private let location: PremisesLocationProviding
    @StateObject private var search = AddressSearchModel()

    /// #5 — AUTO-FOCUS ON CREATE. True only when this editor was opened on a FRESHLY-MINTED place (the
    /// mint-with-default path), so the app-bar name field auto-focuses + selects-all "New place" + pops the
    /// keyboard ONCE on first appear. False when re-opening an existing place (tapping a row) — focusing and
    /// selecting an existing name would be jarring and risk an accidental rename.
    private let autoFocusName: Bool
    /// One-shot latch so the create-transition auto-focus fires exactly once (never on a re-render / appear).
    @State private var didAutoFocusName = false

    /// The live map state (vertices + camera + selection + edited-flag) lives in a reference-type model
    /// so a vertex drop publishes ONLY to the map canvas, never re-rendering this parent body or
    /// remounting the `Map` (Bug 1 — the after-drop re-render). `@StateObject` gives it a STABLE identity
    /// across the parent's lifetime, so the canvas subview is created once and never torn down by an edit.
    @StateObject private var editor: PremisesEditorCanvasModel
    /// The inline label field's live + last-committed values (mirrors `ClickDetailView`'s rename block).
    @State private var editedLabel: String
    @State private var committedLabel: String
    @FocusState private var labelFocused: Bool
    /// Measured rendered width of the premises-name text, so its dashed underline HUGS the name (item 3)
    /// rather than spanning a fixed width that overshoots a short name. Seeded small-but-non-zero so the
    /// dash never collapses before the first measurement; tracks the live text after.
    @State private var labelUnderlineWidth: CGFloat = 80

    /// Whether we have already recentred onto the first live fix. Item 12: the Places section starts
    /// location early, but a fix can land a beat AFTER the editor opens; when it does we recentre the
    /// camera once and slide the starter shape onto it (only while the shape is still the untouched
    /// starter — never stomping an edit the admin has already made).
    @State private var didCentreOnFix = false
    /// Drives the one-shot late-fix poll (the provider isn't observable; we poll a few times after open).
    private let fixPoll = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    @State private var pollTicks = 0

    // X45 — the place DELETE arm-then-confirms inline in the danger-zone row (no modal dialog), so its old
    // `confirmDelete` flag is gone; `performDelete()` is called directly from the inline confirm row. The
    // LAST-place case is still starker via `deleteConfirmButton` / `deleteConfirmMessage`.

    /// #7 — a pending "Place boundary here" awaiting confirmation. Dropping a FRESH default boundary at the
    /// current map centre throws away whatever shape is there, so when the admin has already CUSTOMISED the
    /// polygon (`editor.polygonEdited`) we confirm-replace first; an untouched starter relocates with no
    /// friction. Relocation is ALWAYS explicit (this button), never a side effect of searching/panning.
    @State private var confirmReplaceBoundary = false

    /// Debounces the existing-event end-time commit (#427 / item 15): scrubbing the "Ends" DatePicker
    /// fires many `endAt` changes, but we only want ONE `extend_event` once the admin settles. Each
    /// change cancels the previous pending commit and schedules a fresh one a beat later.
    @State private var endCommitTask: Task<Void, Never>?

    /// The persisted map layer choice (item 13): satellite by default (pre-authorised: HYBRID default).
    @AppStorage("premises.mapLayer") private var mapLayerRaw: String = MapLayer.hybrid.rawValue
    private var mapLayer: MapLayer { MapLayer(rawValue: mapLayerRaw) ?? .hybrid }

    /// A neutral opening centre when there is no live fix (mid-latitude land, not 0,0 ocean) so the map
    /// is never blank — the admin searches or pans from here.
    private static let neutralCentre = GeoCoordinate(longitude: 18.42, latitude: -33.92)   // Cape Town-ish

    init(model: PremisesSectionModel,
         premisesID: UUID,
         kind: PremisesKind,
         clickName: String,
         label: String,
         seededVertices: [GeoCoordinate],
         startAt: Date = Date(),
         endAt: Date = Date().addingTimeInterval(3600),
         notifyCopy: String? = nil,
         autoFocusName: Bool = false,
         location: PremisesLocationProviding = PremisesLocationProvider()) {
        self.model = model
        self.premisesID = premisesID
        self.kind = kind
        self.clickName = clickName
        self.location = location
        self.autoFocusName = autoFocusName
        _editedLabel = State(initialValue: label)
        _committedLabel = State(initialValue: label)
        let verts = seededVertices
        let centre = PremisesGeometry.centroid(of: verts) ?? location.currentCoordinate ?? Self.neutralCentre
        let openingCamera: MapCameraPosition = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centre.latitude, longitude: centre.longitude),
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))
        _editor = StateObject(wrappedValue: PremisesEditorCanvasModel(vertices: verts, camera: openingCamera))
        _startAt = State(initialValue: startAt)
        _endAt = State(initialValue: endAt)
        _notifyCopy = State(initialValue: notifyCopy ?? PremisesEventControls.defaultNotifyCopy(clickName: clickName))
        _isTimeLimited = State(initialValue: kind == .event)
    }

    /// Window state. #438: a time-limited place's window is FULLY editable here — both the start AND the
    /// end — committed (debounced) through `update_event_window`. `update_premises` still carries only
    /// label/polygon; the window goes through its own RPC, and the permanent⟷time-limited flip through
    /// `set_premises_window`.
    @State private var startAt: Date
    @State private var endAt: Date
    @State private var notifyCopy: String

    /// #438 — whether this place is TIME-LIMITED (an event window) vs PERMANENT (always on). Seeded from
    /// the row's kind; the toggle flips it and routes the kind change through the model. While `true`, the
    /// schedule pickers show and the debounced window-commit is live.
    @State private var isTimeLimited: Bool
    /// Guards the toggle while a permanent⟷time-limited flip is in flight (so a double-tap can't race two
    /// RPCs). The toggle reflects the in-flight intent immediately (optimistic) and reverts on failure.
    @State private var flippingKind = false

    /// Item 17 (#438): the small embedded map is a tight square — precise corner work wants room. This
    /// presents the SAME canvas full-screen (same vertices/camera/selection bindings), so an edit made
    /// full-screen is already committed when you come back, and the camera (bound persistently) survives
    /// the dismiss without resetting.
    @State private var showFullScreenMap = false

    var body: some View {
        List {
            searchSection
            mapSection
            // #438 — UNIFIED place/event: a place is one thing the admin makes PERMANENT (always on) or
            // TIME-LIMITED (an event window). The toggle flips the kind via `set_premises_window`; when
            // on, BOTH the start AND the end are editable (the new `update_event_window` RPC), so the
            // window can be moved, not just extended. No separate "event" entity in the UI.
            scheduleSection
            hintSection
            dangerZone
        }
        .translucentCardList()
        .navigationBarTitleDisplayMode(.inline)
        // #6 — INLINE-EDIT THE PLACE NAME IN THE APP-BAR TITLE (the canonical model is ClickDetailView).
        // The premises name IS the editable title, with the app's standard inline-edit affordance (a dashed
        // underline, no Save button — it auto-commits when focus leaves, house rule). This REPLACES the old
        // body "Name" Section + the static "Edit place" navigationTitle: the app bar shows the editable
        // entity name, for create AND edit.
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 2) {
                    TextField("Name", text: $editedLabel)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .fixedSize()
                        .focused($labelFocused)
                        .submitLabel(.done)
                        .onSubmit { commitLabel() }
                        .measuresInlineNameWidth()
                    DashedUnderline().frame(width: labelUnderlineWidth)
                }
                .onPreferenceChange(InlineNameWidthKey.self) { labelUnderlineWidth = max($0, 24) }
                .onChange(of: labelFocused) { _, focused in
                    if !focused { commitLabel() }
                }
                // #5 — on a freshly-minted place only, focus + select-all "New place" + pop the keyboard
                // once, so the admin types a real name straight over the default. Never when re-opening.
                .autoFocusSelectAllOnCreate(autoFocusName, focus: $labelFocused, didRun: $didAutoFocusName)
            }
        }
        // DONE-TO-ROOT (#4): the place editor sits three deep (hub → Click → Places → here) — the express
        // "Done" pops the whole stack back to the flow root. Self-hides in a rig (no host).
        .doneToFlowRoot()
        .onAppear { location.requestWhenInUse() }
        .onDisappear { location.stopUpdating() }
        // Item 12: the provider isn't observable, so poll a handful of times after open for a late fix.
        // The instant one lands (and the admin hasn't started editing) recentre + slide the starter
        // rectangle onto it. We stop polling after ~6s either way.
        .onReceive(fixPoll) { _ in
            pollTicks += 1
            centreOnFixIfReady()
            if didCentreOnFix || pollTicks > 12 { fixPoll.upstream.connect().cancel() }
        }
        // #438: commit an edited window (BOTH ends) through update_event_window, debounced so scrubbing a
        // picker fires one RPC once it settles. Only valid windows (end > start) and only while the place
        // is time-limited are committed; the end picker already clamps to `startAt...`, this is the net.
        .onChange(of: startAt) { _, _ in scheduleWindowCommit() }
        .onChange(of: endAt) { _, _ in scheduleWindowCommit() }
        // X45 — the place DELETE confirms INLINE now (the arm-then-confirm danger-zone row), so there is no
        // modal delete dialog. The "Replace the boundary?" confirm below is left as a dialog for now: it is
        // armed from a compact map-overlay pill with no inline room for a banner (see report).
        // #7 — PLACE-BOUNDARY-HERE replace confirmation: only when the admin has already customised the
        // shape (dropping a fresh default would throw that work away). An untouched starter skips this.
        .confirmationDialog("Replace the boundary?",
                            isPresented: $confirmReplaceBoundary, titleVisibility: .visible) {
            Button("Replace it here", role: .destructive) { placeBoundaryAtMapCentre() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This drops a fresh default boundary at the centre of the map and discards the shape you've drawn. You can reshape it from there.")
        }
        // A failed auto-commit fails loud (no silent fallback): the model surfaces it here.
        .alert("Couldn't save that change",
               isPresented: Binding(get: { model.mutationFailure != nil },
                                    set: { if !$0 { model.mutationFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.mutationFailure ?? "")
        }
        // Item 17: the full-screen editor. Same bindings, so it edits the live polygon directly and the
        // persistent camera carries over both ways (no rebuild / no zoom reset on enter or exit).
        .fullScreenCover(isPresented: $showFullScreenMap, onDismiss: nil) {
            PremisesFullScreenMapEditor(
                editor: editor,
                mapLayerRaw: $mapLayerRaw,
                onCommit: commitPolygon,
                onResetZoom: resetZoomToPolygon,
                onAppearFrameOnPolygon: frameFullScreenOnPolygon)
        }
    }

    // MARK: - Label (#6 — inline dashed-underline rename in the APP BAR, no Save; mirrors ClickDetailView)
    //
    // The name field moved OUT of the body and INTO the app-bar `ToolbarItem(.principal)` above (item #6) —
    // exactly as ClickDetailView does. The body no longer carries a "Name" Section; only the commit logic
    // below remains, now driven by the toolbar field's submit / focus-loss.

    private func commitLabel() {
        let trimmed = editedLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != committedLabel else {
            editedLabel = committedLabel   // revert blank / unchanged edits
            return
        }
        committedLabel = trimmed
        editedLabel = trimmed
        Task { await model.updateLabel(premisesID: premisesID, label: trimmed) }
    }

    // MARK: - Address search (locate-only — recentres the camera, never the polygon)

    @ViewBuilder private var searchSection: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search for a place or address", text: $search.queryText)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
            }
            if !search.completions.isEmpty {
                ForEach(search.completions, id: \.self) { completion in
                    Button {
                        recentre(on: completion)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(completion.title).font(.callout)
                            if !completion.subtitle.isEmpty {
                                Text(completion.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            // K12: standard grey header treatment (matches the app's other card screens) instead of the
            // plain white default the "Section(title:)" string init would otherwise render.
            Text("Find a place")
                .onFrostedBackdrop(.header)
        } footer: {
            Text(locationDenied
                 ? "Location is off, so the map can't centre on where you are. Search for the place here, then drag the corner handles to shape it."
                 : "Searching only moves the map there — it doesn't change the shape you've drawn. Drag the corner handles to shape it.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
    }

    /// Run the full search for a chosen completion and move the camera to it. LOCATE-only: the polygon
    /// is untouched (the admin then drags the handles). Fail-soft — a search that returns nothing just
    /// leaves the camera where it was (no crash, no fake recentre). The completions list collapses on
    /// selection so the recentred map is immediately visible.
    private func recentre(on completion: MKLocalSearchCompletion) {
        search.resolve(completion) { region in
            if let region { withAnimation { editor.camera = .region(region) } }
        }
        search.clear()
        labelFocused = false
    }

    // MARK: - Map (satellite tiles + monochrome polygon overlay + MAP-LEVEL hit-test drag)

    @ViewBuilder private var mapSection: some View {
        Section {
            VStack(spacing: 8) {
                layerPicker
                // The canvas is a single shared subview (used inline here AND full-screen). Bug 1/3 fix:
                // it no longer relies on per-annotation drag gestures (MapKit's own pan swallowed those on
                // device). Instead ONE map-level DragGesture hit-tests the nearest handle on drag-begin and
                // drives it — empty-space drags fall through to a normal pan. Handles stay rendered as
                // annotations so MapKit owns their POSITION and they track zoom/pan exactly.
                PremisesMapEditorCanvas(
                    editor: editor,
                    mapLayer: mapLayer,
                    onCommit: commitPolygon)
                    .frame(height: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                // K13 — Item 17 + reset-zoom (item 18) + #7 place-boundary-here: three compact, elegant
                // pill controls under the map (`MapActionButtonStyle`), all three actions kept, in place
                // of the old `.bordered` style — that rendered as oversized system-grey capsules stretched
                // to fill the row with near-black text, illegible over the dark card surface. The pills are
                // content-sized (never `maxWidth: .infinity`) and laid out in a `FlowLayout` (below) so that
                // when they don't all fit on one line they WRAP onto the next line rather than scrolling —
                // never a horizontal scroll. Reads correctly in both portrait (more likely to wrap) and
                // landscape (usually fits on one line). The in-canvas drag feel is device-truth; this row's
                // layout and taps are sim-verifiable.
                FlowLayout(spacing: 8) {
                    Button {
                        showFullScreenMap = true
                    } label: {
                        Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(MapActionButtonStyle())

                    // #7 — RECENTER ON BOUNDARY: snap the camera back to frame the polygon. After
                    // searching/panning the map away, this brings the shape back into view (the
                    // snap-back half of the "bring the boundary here" fix). Same geometry as the old
                    // "Reset zoom", renamed so its job — re-finding the boundary — reads plainly.
                    // Shortened to "Recenter" (K13: elegant/compact) — the footer below already spells
                    // out what it does.
                    Button {
                        resetZoomToPolygon()
                    } label: {
                        Label("Recenter", systemImage: "scope")
                    }
                    .buttonStyle(MapActionButtonStyle())

                    // #7 — PLACE BOUNDARY HERE: drop a FRESH default boundary at the current map
                    // centre, so after searching/panning to a new area the admin can BRING the shape
                    // there to fine-tune (the bug was that there was no way to). Relocation is EXPLICIT
                    // (this button) — never a side effect of searching. An already-customised shape
                    // confirms-replace first; an untouched starter relocates with no friction.
                    Button {
                        if editor.polygonEdited {
                            confirmReplaceBoundary = true
                        } else {
                            placeBoundaryAtMapCentre()
                        }
                    } label: {
                        Label("Place boundary here", systemImage: "mappin.and.ellipse")
                    }
                    .buttonStyle(MapActionButtonStyle())
                }
                .padding(.vertical, 1)
            }
        } header: {
            Text("The place")
                .onFrostedBackdrop(.header)
        } footer: {
            Text("Drag a corner to move it; drag a + on an edge to add a corner; drag the centre dot to move the whole shape. Tap a corner to delete it. Searched somewhere new? Tap Place boundary here to drop a fresh shape at the map centre, or Recenter on boundary to find the one you've got. Recognition fires only inside this shape.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
    }

    /// The map layer toggle (item 13): Satellite / Hybrid / Standard, persisted via `@AppStorage`.
    /// A plain segmented picker; selecting just swaps the tiles — the overlay/handles are unaffected.
    @ViewBuilder private var layerPicker: some View {
        Picker("Map layer", selection: Binding(
            get: { mapLayer },
            set: { mapLayerRaw = $0.rawValue })) {
            ForEach(MapLayer.allCases) { layer in
                Text(layer.label).tag(layer)
            }
        }
        .pickerStyle(.segmented)
    }

    // MARK: - Reset zoom (item 18 — frame the polygon)

    /// Recentre + rescale the camera so the WHOLE polygon is framed with a little breathing room. Pure
    /// geometry (`PremisesGeometry.boundingBox`) → an `MKCoordinateRegion`. Sim-verifiable (no drag, no
    /// device GPS). Bound camera, so this never rebuilds the Map — it just animates the existing camera.
    private func resetZoomToPolygon() {
        guard let region = regionFramingPolygon() else { return }
        withAnimation { editor.camera = .region(region) }
    }

    /// The `MKCoordinateRegion` that frames the whole polygon with breathing room — pure geometry from
    /// `PremisesGeometry.boundingBox`. Shared by reset-zoom (item 18) AND the full-screen open (item 2):
    /// both want the camera sat tight on the shape. `nil` only when there are no vertices.
    private func regionFramingPolygon() -> MKCoordinateRegion? {
        guard let box = PremisesGeometry.boundingBox(of: editor.vertices) else { return nil }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: box.centre.latitude,
                                           longitude: box.centre.longitude),
            span: MKCoordinateSpan(latitudeDelta: box.spanLatitude, longitudeDelta: box.spanLongitude))
    }

    // MARK: - Place boundary here (#7 — bring a fresh shape to the searched-to area)

    /// #7 — drop a FRESH default boundary at the current map CENTRE, so after the admin searches/pans to a
    /// new area they can bring the shape there to fine-tune. This is the EXPLICIT relocation the bug was
    /// missing (searching only moved the camera, never the shape). The current centre is the live camera's
    /// region centre, else the last live fix, else the neutral opening centre — never nil, so the button
    /// always does something. A fresh ~150m starter rectangle replaces the working vertices, the edited flag
    /// is set (so the late-fix recentre never stomps it), the change auto-commits through the model, and the
    /// camera frames the new shape. A customised shape routes through the replace-confirm first (the caller).
    private func placeBoundaryAtMapCentre() {
        let centreCoord = editor.camera.region?.center
        let centre = centreCoord.map { GeoCoordinate(longitude: $0.longitude, latitude: $0.latitude) }
            ?? location.currentCoordinate
            ?? Self.neutralCentre
        editor.vertices = PremisesGeometry.vertices(of: PremisesGeometry.starterPolygon(around: centre, metres: 150))
        editor.selectedCorner = nil
        editor.polygonEdited = true   // an explicit relocation is an edit — never let the late-fix recentre undo it
        Haptics.tap()
        commitPolygon()
        // Frame the camera on the freshly-placed shape so it sits ready to fine-tune.
        resetZoomToPolygon()
    }

    /// Fix 2 + Bug A: when the full-screen editor opens, frame the camera TIGHT on the polygon (it
    /// previously opened at the wide inline zoom). Sets the shared camera to the bounding-box region so
    /// the shape fills the screen at a usable editing zoom. The persistent camera carries back to inline
    /// on dismiss as before, so this is a one-shot reframe at open, not a permanent override.
    ///
    /// Bug A: the canvas's continuous `.onMapCameraChange` would otherwise stomp this reframe right back
    /// to the wide region as the Map settles. We OPEN the write-back suppression window before setting
    /// the camera, then schedule a safety close after the camera has had time to settle. A user gesture
    /// (pan/pinch/handle drag) closes it earlier (handled in `PremisesMapEditorCanvas`), so the inline
    /// no-rebuild write-back resumes the moment the admin touches the map.
    private func frameFullScreenOnPolygon() {
        guard let region = regionFramingPolygon() else { return }
        editor.suppressCameraWriteBack = true
        editor.camera = .region(region)
        // Safety close: if the admin never touches the map, re-open the write-back after the settle so
        // the camera doesn't stay frozen. A user gesture closes it sooner via the canvas.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            editor.suppressCameraWriteBack = false
        }
    }

    // MARK: - Schedule (#438 — permanent vs time-limited, the unified place/event control)

    /// The one schedule control: a "Time-limited" toggle (PERMANENT ⟷ event), and — when on — the start
    /// and end DatePickers (BOTH editable) plus the parent note. Permanent shows just the toggle and an
    /// "always on" line; turning it on reveals the window. The toggle drives `set_premises_window`; the
    /// pickers drive the debounced `update_event_window`. No "start is fixed" copy any more.
    @ViewBuilder private var scheduleSection: some View {
        Section {
            Toggle("Time-limited", isOn: Binding(
                get: { isTimeLimited },
                set: { toggleTimeLimited(to: $0) }))
                .disabled(flippingKind)
            if isTimeLimited {
                DatePicker("Starts", selection: $startAt)
                // The end is clamped at/after the start so the window can never invert.
                DatePicker("Ends", selection: $endAt, in: startAt...)
                if !PremisesEventControls.isWindowValid(start: startAt, end: endAt) {
                    Text("The end needs to be after the start.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                // A77 — "captures under this Click" is the internal `can_capture` idiom; the user-facing act is
                // taking a photo.
                Text("This place is always on — it recognises here whenever someone takes a photo under this Click.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("When")
                .onFrostedBackdrop(.header)
        } footer: {
            Text(isTimeLimited
                 ? "Recognition only fires inside this place, and only during this window. You can move both the start and the end. After it ends, the place stops recognising automatically."
                 : "Turn this on to limit the place to a set window — a sports day, an open evening — instead of being on all the time.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()

        if isTimeLimited {
            Section {
                TextField("What parents see", text: $notifyCopy, axis: .vertical)
                    .lineLimit(2...5)
            } header: {
                Text("Note for parents")
                    .onFrostedBackdrop(.header)
            } footer: {
                Text("We'll show parents this note when the event's notifications go out. Sending isn't switched on yet — for now this is saved with the event, ready for when it is.")
                    .onFrostedBackdrop(.body)
            }
            .cardSurface()
        }
    }

    /// Flip the place between permanent and time-limited (#438). Turning ON sets a sensible default
    /// window (if the current one isn't valid) and calls `makeTimeLimited`; turning OFF clears the window
    /// via `makePermanent`. Optimistic: the toggle reflects the intent immediately and reverts on failure
    /// (fail-loud via the model's `mutationFailure` alert).
    private func toggleTimeLimited(to on: Bool) {
        guard !flippingKind, on != isTimeLimited else { return }
        flippingKind = true
        isTimeLimited = on
        Haptics.tap()
        Task {
            defer { flippingKind = false }
            if on {
                // Seed a tidy default window when the current one isn't a valid future window.
                if !PremisesEventControls.isWindowValid(start: startAt, end: endAt) {
                    let start = EventWindowAuthoringSheet.defaultStart()
                    startAt = start
                    endAt = start.addingTimeInterval(3600)
                }
                await model.makeTimeLimited(premisesID: premisesID, startsAt: startAt, endsAt: endAt)
            } else {
                await model.makePermanent(premisesID: premisesID)
            }
            // Revert the optimistic toggle if the flip failed (the model already surfaced the error).
            if model.mutationFailure != nil { isTimeLimited = !on }
        }
    }

    /// Commit an edited window (BOTH ends) through `update_event_window`, debounced. Only fires while the
    /// place is time-limited, not mid-flip, and only for a valid window — so a kind flip and a window edit
    /// never race, and an invalid window is never sent.
    private func scheduleWindowCommit() {
        guard isTimeLimited, !flippingKind,
              PremisesEventControls.isWindowValid(start: startAt, end: endAt) else { return }
        let start = startAt, end = endAt
        endCommitTask?.cancel()
        endCommitTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)   // settle ~0.6s
            if Task.isCancelled { return }
            await model.updateWindow(premisesID: premisesID, startsAt: start, endsAt: end)
        }
    }

    /// The too-few-corners hint. It reads `editor.vertices.count`, so it lives in its OWN small subview
    /// that observes the canvas model — the PARENT body must never read `editor.vertices`, or a vertex
    /// commit would invalidate the whole editor and re-render/remount the map (Bug 1). Only this tiny
    /// view re-evaluates when the count crosses three.
    private var hintSection: some View {
        PremisesCornerCountHint(editor: editor)
    }

    // MARK: - Danger zone (explicit delete — mirrors ClickDetailView's Leave/Archive block)

    @ViewBuilder private var dangerZone: some View {
        Section {
            // X45 — arm-then-confirm INLINE (no modal popup): first tap arms the row (naming the consequence
            // beneath — including the stark "last place" wording), a second tap deletes.
            InlineConfirmButton(
                title: "Delete this place",
                confirmVerb: deleteConfirmButton,
                message: deleteConfirmMessage,
                accessibilityID: "delete-place",
                action: { performDelete() })
        } header: {
            Text("Danger zone")
                .onFrostedBackdrop(.header)
        } footer: {
            Text(model.deleteNeedsUnrestrictedConfirmation(premisesID)
                 ? "This is the last place. Deleting it leaves this Click recognising everywhere, always."
                 : "Deleting this place stops recognition inside it. You can add it again any time.")
                .onFrostedBackdrop(.body)
        }
        .cardSurface()
    }

    private var deleteConfirmButton: String {
        model.deleteNeedsUnrestrictedConfirmation(premisesID)
            ? "Remove the last place"
            : "Delete the place"
    }
    private var deleteConfirmMessage: String {
        model.deleteNeedsUnrestrictedConfirmation(premisesID)
            ? PremisesSectionModel.deleteLastConfirmMessage
            : "Recognition will stop inside this place. You can add it again any time."
    }

    /// Route the delete through the model (the same path the swipe uses), then dismiss back to the list.
    private func performDelete() {
        Task {
            await model.delete(premisesID: premisesID)
            if model.mutationFailure == nil { dismiss() }
        }
    }

    // MARK: - Location centring (item 12 — recentre on a late fix)

    private var locationDenied: Bool { location.currentCoordinate == nil && pollTicks > 6 }

    /// Recentre the camera on the first live fix and slide the starter rectangle onto it — but only
    /// while the shape is still the untouched starter (never stomp an edit). One-shot.
    private func centreOnFixIfReady() {
        guard !didCentreOnFix, !editor.polygonEdited, let fix = location.currentCoordinate else { return }
        didCentreOnFix = true
        // Reposition the starter shape onto the fix (preserve its size by recomputing a fresh starter),
        // and recentre the camera. If the admin had already edited, `polygonEdited` would have bailed us.
        editor.vertices = PremisesGeometry.vertices(of: PremisesGeometry.starterPolygon(around: fix, metres: 150))
        withAnimation {
            editor.camera = .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude),
                span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))
        }
        commitPolygon()
    }

    // MARK: - Geometry edits (auto-commit through the model)

    /// Convert the working vertices to a closed GeoJSON polygon and auto-commit. Fire-and-forget; a
    /// failure fails loud via `model.mutationFailure` (surfaced by the alert above). The actual vertex
    /// add/move/delete now happens inside `PremisesMapEditorCanvas`, which calls this back to commit.
    private func commitPolygon() {
        guard editor.vertices.count >= 3 else { return }
        let polygon = PremisesGeometry.polygon(from: editor.vertices)
        Task { await model.updatePolygon(premisesID: premisesID, polygon: polygon) }
    }
}

/// The corner-count hint, pulled into its OWN view (Bug 1): it observes `PremisesEditorCanvasModel`
/// and reads `vertices.count`, so it — and ONLY it — re-evaluates when corners cross the floor of three.
/// Keeping this read out of `PremisesEditorView.body` is what stops a vertex commit from invalidating
/// the whole editor (which would re-render the `List` and remount the `Map`).
private struct PremisesCornerCountHint: View {
    @ObservedObject var editor: PremisesEditorCanvasModel

    var body: some View {
        if editor.vertices.count < 3 {
            Section {
                Text("A place needs at least three corners. Drag a + on an edge to add one.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .cardSurface()
        }
    }
}

// MARK: - The shared editor canvas (inline + full-screen) — map-level hit-test drag

/// The polygon-editing map, used BOTH inline (a 320pt square) and full-screen (item 17). One subview so
/// the two surfaces are identical and an edit made in either is the same `vertices`/`camera` state.
///
/// ## Why a map-level hit-test drag (Bug 1 + Bug 3 fix)
///
/// The earlier build hung a `DragGesture` off each handle annotation. On device, MapKit's own pan
/// gesture won the competition and the handle drags almost never fired (Bug 1), and the edge "+" never
/// did either (Bug 3). The fix: attach ONE `DragGesture(minimumDistance:)` to the Map itself (inside a
/// `MapReader`). On drag-begin we convert the touch's screen point to a coordinate and hit-test the
/// NEAREST handle within a small screen-radius (corner, edge-"+", or centre). If we grabbed a handle, the
/// drag drives it (converting the live touch point to a coordinate each move); if nothing is near, we do
/// nothing and let the map's own pan run. Handles stay rendered as annotations purely for POSITION, so
/// they still track zoom/pan exactly.
///
/// ## Why the camera never resets on a commit (Bug 2 fix)
///
/// The camera is a persistent binding owned by the editor. `.onMapCameraChange` writes every pan/zoom the
/// user makes BACK into that binding, so the stored camera always equals what's on screen. A vertex edit
/// only mutates `vertices` — it never touches `camera` — so SwiftUI re-rendering after a commit re-reads
/// the SAME camera and the map holds its zoom/centre. The only `.id` on the Map depends on the layer
/// alone (never the vertices), so a vertex edit can't force a teardown / white flash / zoom reset.
private struct PremisesMapEditorCanvas: View {
    /// The shared live map state (Bug 1). The canvas OBSERVES this model, so a vertex / camera mutation
    /// re-renders only the canvas — never the parent editor (which doesn't observe it). The same model
    /// instance is shared with the full-screen presentation, so an edit in either is the same state.
    @ObservedObject var editor: PremisesEditorCanvasModel
    let mapLayer: MapLayer
    let onCommit: () -> Void

    /// A plain `Binding` into the model's camera for `Map(position:)`. `.onMapCameraChange` writes every
    /// pan/zoom back through it, keeping the stored camera == the live camera (the heart of the no-reset
    /// guarantee — a later vertex commit never touches the camera, so the map holds its zoom/centre).
    private var cameraBinding: Binding<MapCameraPosition> {
        Binding(get: { editor.camera }, set: { editor.camera = $0 })
    }

    /// The active hit-test drag target, decided once on drag-begin and held for the whole gesture. A drag
    /// that grabs nothing becomes `.pan` (Fix 1): the custom gesture OWNS panning so it can win the
    /// single-finger arbitration that MapKit's own `.pan` kept losing on device — `mapInteractionModes`
    /// is now `[]` always (the custom gestures own pan AND zoom).
    private enum DragTarget: Equatable {
        case corner(Int)
        case centre
        case pan
    }
    @State private var dragTarget: DragTarget?
    /// The vertex snapshot a whole-boundary (centre) drag translates from, captured on grab so each frame
    /// applies the FULL delta-from-start rather than an accumulating per-frame delta.
    @State private var dragBaseVertices: [GeoCoordinate]?
    /// The coordinate under the finger when a centre drag was grabbed. The boundary translates by
    /// (current touch coordinate − this), so the shape follows the finger 1:1 without snapping its
    /// centroid to the grab point (the finger may grab slightly off the centroid).
    @State private var dragStartCoordinate: GeoCoordinate?
    /// Fix 1 — manual pan: the LAST screen point a pan frame handled. A pan moves the camera, so the proxy
    /// shifts every frame; we can't use a stable delta-from-grab coordinate the way the centre drag does.
    /// Instead each frame converts the current AND the last screen point against the SAME (current) proxy,
    /// takes the small coordinate delta between them, and shifts the camera centre by its negative (content
    /// follows the finger). Both conversions share one proxy per frame, so any camera lag cancels.
    @State private var lastPanPoint: CGPoint?

    /// How near (in points) a touch must land to a handle to grab it instead of panning the map.
    private static let grabRadius: CGFloat = 32

    /// Bug B: the region span at the START of a pinch, captured on the first `MagnifyGesture` change.
    /// MapKit's built-in `.zoom` keeps getting pre-empted by the handle drag, so we own the zoom: each
    /// pinch frame scales this base span by `1 / magnification` (pinch OUT, magnification > 1 → smaller
    /// span → zoom IN). Cleared when the gesture ends so the next pinch re-captures a fresh base.
    @State private var pinchBaseSpan: MKCoordinateSpan?
    /// The map centre at the START of a pinch, held steady so the zoom pivots about the centre rather
    /// than drifting (we rebuild the region from this centre + the scaled span each frame).
    @State private var pinchBaseCentre: CLLocationCoordinate2D?

    /// Clamp the span so a pinch can't zoom past sane bounds (degrees of lat/lon). The lower bound keeps
    /// a few metres of detail; the upper keeps the map from zooming out past a continent.
    private static let minSpanDelta: CLLocationDegrees = 0.0005
    private static let maxSpanDelta: CLLocationDegrees = 60.0

    var body: some View {
        MapReader { proxy in
            Map(position: cameraBinding, interactionModes: mapInteractionModes) {
                if editor.vertices.count >= 3 {
                    // The polygon — MONOCHROME: a translucent primary fill + a primary stroke. Never
                    // colour; the satellite tiles stay underneath.
                    MapPolygon(coordinates: editor.vertices.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    })
                    .foregroundStyle(.primary.opacity(0.12))
                    .stroke(.primary, lineWidth: 2)
                }

                // Edge "+" handles (behind the corners), one per edge midpoint, for POSITION only — the
                // map-level drag births + drives the corner. Tapping a "+" also births a corner.
                ForEach(PremisesGeometry.edgeMidpoints(of: editor.vertices), id: \.edgeStart) { edge in
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: edge.point.latitude,
                                                                     longitude: edge.point.longitude)) {
                        EdgeAddHandle()
                            .onTapGesture { birthCorner(at: edge) }
                    }
                    .annotationTitles(.hidden)
                }

                // Corner handles, one per vertex, for POSITION. Tap selects (reveals its "x"); the
                // map-level drag moves the nearest one.
                ForEach(Array(editor.vertices.enumerated()), id: \.offset) { index, vertex in
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: vertex.latitude,
                                                                     longitude: vertex.longitude)) {
                        CornerHandle(isSelected: editor.selectedCorner == index,
                                     canDelete: editor.vertices.count > 3,
                                     onTap: { editor.selectedCorner = (editor.selectedCorner == index ? nil : index) },
                                     onDelete: { removeVertex(at: index) })
                    }
                    .annotationTitles(.hidden)
                }

                // Centre move-handle at the centroid (position only; the map-level drag translates).
                if let centre = PremisesGeometry.centroid(of: editor.vertices) {
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: centre.latitude,
                                                                     longitude: centre.longitude)) {
                        CentreMoveHandle()
                    }
                    .annotationTitles(.hidden)
                }
            }
            .mapStyle(mapLayer.style)
            // Bug 3-era fix kept: tie the Map's identity to the LAYER ONLY so switching tiles applies the
            // new `.mapStyle`. It must NOT depend on the vertices/polygon — that would rebuild the Map on
            // every vertex edit and reset the camera (the Bug 2 white-flash). Layer-only is the guard.
            .id(mapLayer)
            // Keep the persistent camera binding in lock-step with what's actually on screen. This is the
            // heart of the Bug 2 fix: after any user pan/zoom the stored camera == the live camera, so a
            // later vertex commit (which never touches `camera`) re-renders with the same camera and holds.
            //
            // Bug A: during the full-screen open's one-shot reframe we SUPPRESS this write-back. Without
            // the guard, the change this very reframe triggers would write the OLD wide region straight
            // back over the new tight one (device: "zooms in then comes back out"). The full-screen
            // reframe opens the window; a user gesture (or a short safety delay) closes it, after which
            // tracking resumes. The inline canvas never suppresses, so its no-rebuild tracking is intact.
            .onMapCameraChange(frequency: .continuous) { context in
                // Two guards: the explicit suppression flag (full-screen reframe + the live pinch), AND
                // `pinchBaseSpan != nil` which means a pinch is in progress. The second is belt-and-braces
                // so that even if some stray path flipped the flag back to false mid-pinch, the write-back
                // still can't stomp the pinch's intended region.
                guard !editor.suppressCameraWriteBack, pinchBaseSpan == nil else { return }
                editor.camera = .region(context.region)
            }
            // Bug B: own the pinch-to-zoom explicitly. MapKit's built-in `.zoom` keeps losing to the
            // handle `DragGesture`, so a two-finger pinch did nothing on device. This `MagnifyGesture`
            // (iOS 17+) sits ABOVE the handle drag at high priority and drives the camera span directly,
            // so pinch zooms in BOTH the inline and full-screen canvas (shared subview). Single-finger
            // drag still flows to `handleDrag` below for grabbing handles / panning.
            .highPriorityGesture(pinchZoom)
            // ONE map-level hit-test drag. Grabs the nearest handle on begin; otherwise no-op (the map's
            // own pan, enabled only when nothing is grabbed, runs instead). DEVICE-truth: the sim's
            // synthetic drag emits no intermediate moves, so the live tracking is a real-device check.
            .highPriorityGesture(handleDrag(proxy: proxy))
            // Tapping EMPTY map clears any corner selection; it never adds a point.
            .onTapGesture { editor.selectedCorner = nil }
        }
    }

    /// Fix 1: the custom gestures own BOTH pan and zoom, so MapKit gets NO interaction modes at all. The
    /// single-finger `handleDrag` drives handles when one is grabbed and pans the camera otherwise (a
    /// `.pan` target); the `MagnifyGesture` (`pinchZoom`) owns zoom. Leaving MapKit's own `.pan`/`.zoom`
    /// on let it drive the camera from the same touches, losing the arbitration and double-driving the
    /// camera (the device-observed "can't pan" and pinch snap-back). Empty `[]` makes the custom gestures
    /// the single source of truth for the camera.
    private var mapInteractionModes: MapInteractionModes {
        []
    }

    // MARK: - The single hit-test drag

    private func handleDrag(proxy: MapProxy) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .local)
            .onChanged { value in
                if dragTarget == nil {
                    // Decide the target ONCE, on the first move. If a handle is near, drive it; if nothing
                    // is near, this is a PAN (Fix 1) — the custom gesture owns panning the camera so it can
                    // win the single-finger arbitration MapKit's own `.pan` kept losing on device.
                    let target = hitTest(value.startLocation, proxy: proxy) ?? .pan
                    dragTarget = target
                    switch target {
                    case .centre:
                        // A deliberate grab is real intent — end the full-screen reframe suppression so the
                        // camera write-back resumes (Bug A).
                        editor.suppressCameraWriteBack = false
                        dragBaseVertices = editor.vertices
                        if let start = proxy.convert(value.startLocation, from: .local) {
                            dragStartCoordinate = GeoCoordinate(longitude: start.longitude,
                                                                latitude: start.latitude)
                        }
                        Haptics.tap()
                    case .corner:
                        editor.suppressCameraWriteBack = false
                        Haptics.tap()
                    case .pan:
                        // A pan writes `camera` directly (like the pinch), so SUPPRESS the continuous
                        // write-back for the whole pan — otherwise `.onMapCameraChange` fires on the
                        // lagging on-screen region every frame and fights the pan. Re-opened on `.onEnded`.
                        editor.suppressCameraWriteBack = true
                        lastPanPoint = value.startLocation
                    }
                }
                drive(dragTarget, to: value.location, proxy: proxy)
            }
            .onEnded { value in
                if let target = dragTarget {
                    drive(target, to: value.location, proxy: proxy)
                    // A handle edit commits the polygon; a pan only moved the camera (nothing to commit),
                    // and re-opens the camera write-back AFTER the map settles on the panned region so the
                    // first post-pan `.onMapCameraChange` captures the settled region as truth (same shape
                    // as the pinch end).
                    switch target {
                    case .corner, .centre:
                        onCommit()
                    case .pan:
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            editor.suppressCameraWriteBack = false
                        }
                    }
                }
                dragTarget = nil
                dragBaseVertices = nil
                dragStartCoordinate = nil
                lastPanPoint = nil
            }
    }

    // MARK: - Explicit pinch-to-zoom (Bug B)

    /// Bug B: drive the camera zoom from a `MagnifyGesture` because MapKit's built-in `.zoom` keeps
    /// losing the gesture race to the handle `DragGesture`. On the first change we capture the current
    /// region's centre + span (the pinch base); each subsequent change rebuilds the region from that
    /// base centre with the span scaled by `1 / magnification` — pinch OUT (magnification > 1) shrinks
    /// the span (zooms IN), pinch IN (magnification < 1) grows it (zooms OUT) — clamped to sane bounds.
    /// A user pinch is real intent, so it ALSO closes the full-screen reframe suppression window so the
    /// camera write-back resumes immediately (the pinch itself writes `camera`, never suppressed).
    private var pinchZoom: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                // While the fingers are down the pinch must be the SOLE writer of `camera`. Hold the
                // suppression flag TRUE so the continuous `.onMapCameraChange` (which writes the LAGGING
                // on-screen region every frame) can't stomp the intended zoom and snap it back. This also
                // seamlessly continues any full-screen reframe window that was already open; `.onEnded`
                // re-opens write-back once the camera settles on the zoomed region.
                editor.suppressCameraWriteBack = true
                let base: (centre: CLLocationCoordinate2D, span: MKCoordinateSpan)
                if let centre = pinchBaseCentre, let span = pinchBaseSpan {
                    base = (centre, span)
                } else {
                    // Capture the live region as the base on the first change of this pinch.
                    guard let region = editor.camera.region else { return }
                    pinchBaseCentre = region.center
                    pinchBaseSpan = region.span
                    base = (region.center, region.span)
                }
                let scale = max(value.magnification, 0.01)
                let lat = (base.span.latitudeDelta / scale)
                    .clamped(to: Self.minSpanDelta...Self.maxSpanDelta)
                let lon = (base.span.longitudeDelta / scale)
                    .clamped(to: Self.minSpanDelta...Self.maxSpanDelta)
                editor.camera = .region(MKCoordinateRegion(
                    center: base.centre,
                    span: MKCoordinateSpan(latitudeDelta: lat, longitudeDelta: lon)))
            }
            .onEnded { _ in
                // Drop the base so the next pinch re-captures from the settled camera.
                pinchBaseSpan = nil
                pinchBaseCentre = nil
                // Re-open the camera write-back only AFTER the map settles on the zoomed region. If we
                // cleared it synchronously the very first post-pinch `.onMapCameraChange` could fire on a
                // mid-animation frame and persist that lagging region as truth. A short delay lets the
                // settled (zoomed) region be the first one captured back.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    editor.suppressCameraWriteBack = false
                }
            }
    }

    /// Find the nearest grabbable handle to a screen point, within `grabRadius`, and return what the drag
    /// should drive. Order of preference by distance: an existing CORNER, an edge "+" (which births a new
    /// corner at the midpoint right here and grabs it — that is what makes drag-from-a-"+" work, Bug 3),
    /// else the CENTRE move-handle. Returns `nil` when nothing is within reach, so the drag stays inert and
    /// the map pans normally.
    private func hitTest(_ point: CGPoint, proxy: MapProxy) -> DragTarget? {
        var best: (target: DragTarget, dist: CGFloat)?

        for index in editor.vertices.indices {
            let v = editor.vertices[index]
            if let screen = proxy.convert(CLLocationCoordinate2D(latitude: v.latitude, longitude: v.longitude),
                                          to: .local) {
                let d = distance(point, screen)
                if d <= Self.grabRadius, best == nil || d < best!.dist {
                    best = (.corner(index), d)
                }
            }
        }

        // The "+" edge handles: if the nearest thing is an edge midpoint, birth a corner there and grab
        // it. This makes drag-from-a-"+" work too (Bug 3) even without a separate tap.
        for edge in PremisesGeometry.edgeMidpoints(of: editor.vertices) {
            if let screen = proxy.convert(CLLocationCoordinate2D(latitude: edge.point.latitude,
                                                                 longitude: edge.point.longitude),
                                          to: .local) {
                let d = distance(point, screen)
                if d <= Self.grabRadius, best == nil || d < best!.dist {
                    // Birth the corner now and grab the freshly-born one.
                    let updated = PremisesGeometry.inserting(edge.point, after: edge.edgeStart, into: editor.vertices)
                    let newIndex = min(edge.edgeStart + 1, updated.count - 1)
                    editor.vertices = updated
                    editor.selectedCorner = newIndex
                    editor.polygonEdited = true
                    best = (.corner(newIndex), d)
                }
            }
        }

        if best == nil, let centre = PremisesGeometry.centroid(of: editor.vertices),
           let screen = proxy.convert(CLLocationCoordinate2D(latitude: centre.latitude, longitude: centre.longitude),
                                      to: .local) {
            let d = distance(point, screen)
            if d <= Self.grabRadius { best = (.centre, d) }
        }

        return best?.target
    }

    /// Apply the live touch point to whatever handle the drag grabbed.
    private func drive(_ target: DragTarget?, to point: CGPoint, proxy: MapProxy) {
        guard let target else { return }
        switch target {
        case .corner(let index):
            guard editor.vertices.indices.contains(index),
                  let moved = proxy.convert(point, from: .local) else { return }
            editor.vertices[index] = GeoCoordinate(longitude: moved.longitude, latitude: moved.latitude)
            editor.polygonEdited = true
        case .centre:
            guard let base = dragBaseVertices,
                  let from = dragStartCoordinate,
                  let to = proxy.convert(point, from: .local) else { return }
            // Translate the whole boundary by the touch's coordinate delta from where it was grabbed, so
            // the shape follows the finger 1:1 (no centroid-snap if the grab was slightly off-centre).
            let dLon = to.longitude - from.longitude
            let dLat = to.latitude - from.latitude
            editor.vertices = PremisesGeometry.translating(base, byLongitude: dLon, byLatitude: dLat)
            editor.polygonEdited = true
        case .pan:
            // Fix 1 — manual pan. The camera moves every frame, so the proxy shifts and a stable
            // delta-from-grab (the centre-drag trick) would diverge. Instead take the INCREMENTAL delta
            // between the last screen point and this one, converted against the SAME (current) proxy —
            // any camera lag cancels across the two conversions — and shift the camera centre by its
            // NEGATIVE so the content under the finger follows the finger. Works at any zoom because the
            // conversion is in coordinate space (the span is preserved; only the centre moves).
            guard let last = lastPanPoint,
                  let fromC = proxy.convert(last, from: .local),
                  let toC = proxy.convert(point, from: .local),
                  let region = editor.camera.region else {
                lastPanPoint = point
                return
            }
            let dLon = toC.longitude - fromC.longitude
            let dLat = toC.latitude - fromC.latitude
            let newCentre = CLLocationCoordinate2D(latitude: region.center.latitude - dLat,
                                                   longitude: region.center.longitude - dLon)
            editor.camera = .region(MKCoordinateRegion(center: newCentre, span: region.span))
            lastPanPoint = point
        }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x, dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }

    // MARK: - Tap-driven corner birth + delete

    /// Birth a corner at an edge midpoint (the "+" tap). The corner appears at the midpoint and is
    /// selected; the admin then drags it (or the whole shape) to shape it. Commits immediately.
    private func birthCorner(at edge: (edgeStart: Int, point: GeoCoordinate)) {
        let updated = PremisesGeometry.inserting(edge.point, after: edge.edgeStart, into: editor.vertices)
        editor.vertices = updated
        editor.selectedCorner = min(edge.edgeStart + 1, updated.count - 1)
        editor.polygonEdited = true
        Haptics.tap()
        onCommit()
    }

    private func removeVertex(at index: Int) {
        guard editor.vertices.count > 3, editor.vertices.indices.contains(index) else { return }
        editor.vertices.remove(at: index)
        if editor.selectedCorner == index { editor.selectedCorner = nil }
        editor.polygonEdited = true
        Haptics.tap()
        onCommit()
    }
}

/// The full-screen presentation of the editor canvas (item 17). It wraps the SAME `PremisesMapEditorCanvas`
/// sharing the SAME `PremisesEditorCanvasModel`, so an edit here is the live polygon, and the persistent
/// camera carries over on enter AND exit (no rebuild, no zoom reset). Fix 2: on appear it frames the camera
/// TIGHT on the polygon (`onAppearFrameOnPolygon`), so full-screen opens at a usable editing zoom rather
/// than the wide inline zoom. A "Done" button is the clear way back; "Reset zoom" re-frames the polygon;
/// the layer picker is repeated so the admin can switch tiles full-screen too.
private struct PremisesFullScreenMapEditor: View {
    @ObservedObject var editor: PremisesEditorCanvasModel
    @Binding var mapLayerRaw: String
    let onCommit: () -> Void
    let onResetZoom: () -> Void
    /// Fix 2: called once when full-screen appears to frame the camera on the polygon's bounding box.
    let onAppearFrameOnPolygon: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var mapLayer: MapLayer { MapLayer(rawValue: mapLayerRaw) ?? .hybrid }

    var body: some View {
        NavigationStack {
            PremisesMapEditorCanvas(
                editor: editor,
                mapLayer: mapLayer,
                onCommit: onCommit)
                .ignoresSafeArea(edges: .bottom)
                // Fix 2: frame the polygon as full-screen opens — tight bounding-box zoom, not the wide
                // inline one. One-shot on appear; the camera carries back to inline on dismiss as before.
                .onAppear { onAppearFrameOnPolygon() }
                .safeAreaInset(edge: .bottom) {
                    Picker("Map layer", selection: Binding(
                        get: { mapLayer },
                        set: { mapLayerRaw = $0.rawValue })) {
                        ForEach(MapLayer.allCases) { layer in
                            Text(layer.label).tag(layer)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding()
                    .background(.ultraThinMaterial)
                }
                .navigationTitle("Edit place")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            onResetZoom()
                        } label: {
                            Label("Reset zoom", systemImage: "scope")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

/// Small clamp helper for the pinch-zoom span bounds (Bug B). Keeps the scaled lat/lon deltas inside
/// sane limits so a pinch can't zoom past a few metres or out past a continent.
private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

/// The map layer choice for the editor (item 13). HYBRID is the default (pre-authorised: satellite +
/// labels). `.standard` is the plain street map; `.imagery` is satellite without labels.
enum MapLayer: String, CaseIterable, Identifiable {
    case hybrid       // satellite imagery + place labels (default)
    case satellite    // satellite imagery only
    case standard     // plain street map

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hybrid:    return "Hybrid"
        case .satellite: return "Satellite"
        case .standard:  return "Standard"
        }
    }

    var style: MapStyle {
        switch self {
        case .hybrid:    return .hybrid(elevation: .flat)
        case .satellite: return .imagery(elevation: .flat)
        case .standard:  return .standard(elevation: .flat)
        }
    }
}

/// K13 — the compact map-overlay action pill ("Full screen", "Recenter", "Place boundary here"): a small
/// icon+label capsule with a dark translucent fill and explicit WHITE text/icon, mirroring the existing
/// floating flip-camera control's idiom (`EnrolmentView`'s `.black.opacity(0.35)` circle) rather than the
/// system `.bordered` style, which rendered as a full-width grey capsule with near-black text — illegible
/// against the app's dark card surface. Content-sized (never stretched to fill the row), so three of these
/// sit as a tidy compact toolbar under the map in both portrait and landscape; a pressed state dims the
/// fill slightly for feedback. Monochrome (house rule) — no colour, just weight/opacity.
/// K13 — a reusable wrapping/flow container for the map-overlay action pills. No existing flow/wrap
/// layout helper was found elsewhere in `ios/` (searched for `FlowLayout`, `WrapLayout`, and `Layout`
/// conformances — `StreamGridLayout` and the Stream grid's Layout use is a fixed-column photo grid,
/// unrelated), so this is a small, generic implementation using SwiftUI's `Layout` protocol (iOS 16+).
/// It lays children left-to-right, wrapping to a new row whenever the next child would overflow the
/// proposed width — the same idiom as a CSS flex-wrap row. Orientation-agnostic: it just reacts to
/// whatever width the container proposes, so portrait (narrower, wraps sooner) and landscape (wider,
/// usually fits in one row) both fall out of the same measurement pass with no special-casing.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rows = rowsThatFit(maxWidth: maxWidth, subviews: subviews)
        if rows.isEmpty { rows = [[]] }
        var width: CGFloat = 0
        var height: CGFloat = 0
        var isFirstRow = true
        for row in rows {
            var rowWidth: CGFloat = 0
            var rowHeight: CGFloat = 0
            for subview in row {
                let size: CGSize = subview.sizeThatFits(.unspecified)
                rowWidth += size.width
                if size.height > rowHeight { rowHeight = size.height }
            }
            let gapCount: Int = max(row.count - 1, 0)
            rowWidth += spacing * CGFloat(gapCount)
            if rowWidth > width { width = rowWidth }
            if !isFirstRow { height += lineSpacing }
            height += rowHeight
            isFirstRow = false
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = rowsThatFit(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            let rowHeight = row.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
            var x = bounds.minX
            for subview in row {
                let size = subview.sizeThatFits(.unspecified)
                subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += rowHeight + lineSpacing
        }
    }

    /// Greedily buckets subviews into rows: a subview starts a new row when adding it to the current
    /// row would exceed `maxWidth`. The first item in a row is always placed, even if it alone exceeds
    /// `maxWidth`, so a single oversized child can't produce an infinite/empty row.
    private func rowsThatFit(maxWidth: CGFloat, subviews: Subviews) -> [[LayoutSubviews.Element]] {
        var rows: [[LayoutSubviews.Element]] = []
        var currentRow: [LayoutSubviews.Element] = []
        var currentWidth: CGFloat = 0
        for subview in subviews {
            let width = subview.sizeThatFits(.unspecified).width
            let neededWidth = currentRow.isEmpty ? width : currentWidth + spacing + width
            if !currentRow.isEmpty && neededWidth > maxWidth {
                rows.append(currentRow)
                currentRow = [subview]
                currentWidth = width
            } else {
                currentRow.append(subview)
                currentWidth = neededWidth
            }
        }
        if !currentRow.isEmpty { rows.append(currentRow) }
        return rows
    }
}

private struct MapActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.black.opacity(configuration.isPressed ? 0.55 : 0.35), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
    }
}

/// One monochrome draggable CORNER handle. A small stroked primary dot; when selected it grows a ring
/// and shows an "x" delete control beside it (tap to remove, only when removing still leaves ≥3
/// corners). The dot reads the same in both orientations (a circle is rotation-free).
private struct CornerHandle: View {
    let isSelected: Bool
    let canDelete: Bool
    let onTap: () -> Void
    let onDelete: () -> Void

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(uiColor: .systemBackground))
                .overlay(Circle().stroke(.primary, lineWidth: isSelected ? 3 : 2))
                .frame(width: isSelected ? 24 : 20, height: isSelected ? 24 : 20)
                .contentShape(Rectangle().size(width: 44, height: 44))   // generous touch target
                .onTapGesture { onTap() }
            // The "x" delete control sits up-and-right of a selected corner; inert below the 3-corner
            // floor (a place needs at least a triangle).
            if isSelected && canDelete {
                Button {
                    onDelete()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color(uiColor: .systemBackground), .primary)
                }
                .buttonStyle(.plain)
                .offset(x: 22, y: -22)
            }
        }
    }
}

/// The "+" handle at an edge midpoint (item 16d). Dragging it births a corner there. A small stroked
/// primary circle with a plus glyph, dimmer than a corner so the corners read as the primary handles.
private struct EdgeAddHandle: View {
    var body: some View {
        Image(systemName: "plus.circle.fill")
            .font(.body)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.primary, Color(uiColor: .systemBackground))
            .opacity(0.7)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle().size(width: 44, height: 44))
    }
}

/// The centre move-handle (item 16e): drag to move the whole boundary. A monochrome move glyph, set
/// apart from the corner dots so it reads as "move everything", not "a corner".
private struct CentreMoveHandle: View {
    var body: some View {
        Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(6)
            .background(Circle().fill(Color(uiColor: .systemBackground)).opacity(0.9))
            .overlay(Circle().stroke(.primary, lineWidth: 1.5))
            .contentShape(Rectangle().size(width: 44, height: 44))
    }
}

/// A small `MKLocalSearchCompleter` wrapper for the editor's address search: it turns the live query
/// text into a list of completions and resolves a chosen completion to a map region (locate-only). On
/// the main actor; `@unchecked Sendable` is not needed because it's `@MainActor` and used only from the
/// view. Address-of-interest only — no points are persisted; the device location never enters here.
@MainActor
final class AddressSearchModel: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var queryText: String = "" { didSet { completer.queryFragment = queryText } }
    @Published private(set) var completions: [MKLocalSearchCompletion] = []

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        Task { @MainActor in self.completions = results }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.completions = [] }   // fail-soft: clear, don't crash
    }

    /// Collapse the search after a selection: clear the query + the completions so the list folds away
    /// and the recentred map is visible. Setting `queryText` empty also clears the completer fragment.
    func clear() {
        queryText = ""
        completions = []
    }

    /// Resolve a completion to a region for the camera. Calls back on the main actor with the region,
    /// or `nil` if the search found nothing (the caller leaves the camera where it was).
    func resolve(_ completion: MKLocalSearchCompletion, then: @escaping (MKCoordinateRegion?) -> Void) {
        let request = MKLocalSearch.Request(completion: completion)
        MKLocalSearch(request: request).start { response, _ in
            Task { @MainActor in then(response?.boundingRegion ?? response?.mapItems.first.map {
                MKCoordinateRegion(center: $0.placemark.coordinate,
                                   span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01))
            }) }
        }
    }
}
