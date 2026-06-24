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
///   * **Edge "+" handle** (one at each edge midpoint): dragging it BIRTHS a new corner at that midpoint
///     and drags the freshly-born corner into place in one gesture.
///   * **Centre move-handle** (one, at the polygon's centroid): drag to move the WHOLE boundary across
///     the map (every vertex translates by the same delta).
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

    /// The working polygon vertices (exterior ring, no closing repeat — `PremisesGeometry` adds it).
    @State private var vertices: [GeoCoordinate]
    @State private var camera: MapCameraPosition
    /// The inline label field's live + last-committed values (mirrors `ClickDetailView`'s rename block).
    @State private var editedLabel: String
    @State private var committedLabel: String
    @FocusState private var labelFocused: Bool
    /// Measured rendered width of the premises-name text, so its dashed underline HUGS the name (item 3)
    /// rather than spanning a fixed width that overshoots a short name. Seeded small-but-non-zero so the
    /// dash never collapses before the first measurement; tracks the live text after.
    @State private var labelUnderlineWidth: CGFloat = 80

    /// The currently SELECTED corner (tap-to-select), or `nil`. A selected corner shows its "x" delete
    /// control; any other corner-tap moves the selection; tapping the map background clears it.
    @State private var selectedCorner: Int?

    /// Whether we have already recentred onto the first live fix. Item 12: the Places section starts
    /// location early, but a fix can land a beat AFTER the editor opens; when it does we recentre the
    /// camera once and slide the starter shape onto it (only while the shape is still the untouched
    /// starter — never stomping an edit the admin has already made).
    @State private var didCentreOnFix = false
    @State private var polygonEdited = false
    /// Drives the one-shot late-fix poll (the provider isn't observable; we poll a few times after open).
    private let fixPoll = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    @State private var pollTicks = 0

    /// A pending delete awaiting confirmation. The LAST premises confirmation is starker (it leaves the
    /// Click recognising everywhere); a non-last delete still confirms (a destructive, navigation-ending
    /// action deserves a tap of friction).
    @State private var confirmDelete = false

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
         location: PremisesLocationProviding = PremisesLocationProvider()) {
        self.model = model
        self.premisesID = premisesID
        self.kind = kind
        self.clickName = clickName
        self.location = location
        _editedLabel = State(initialValue: label)
        _committedLabel = State(initialValue: label)
        let verts = seededVertices
        _vertices = State(initialValue: verts)
        let centre = PremisesGeometry.centroid(of: verts) ?? location.currentCoordinate ?? Self.neutralCentre
        _camera = State(initialValue: .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centre.latitude, longitude: centre.longitude),
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01))))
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

    var body: some View {
        List {
            labelSection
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
        .navigationTitle("Edit place")
        .navigationBarTitleDisplayMode(.inline)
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
        // The last-premises / general delete confirmation.
        .confirmationDialog(deleteConfirmTitle,
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(deleteConfirmButton, role: .destructive) { performDelete() }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text(deleteConfirmMessage)
        }
        // A failed auto-commit fails loud (no silent fallback): the model surfaces it here.
        .alert("Couldn't save that change",
               isPresented: Binding(get: { model.mutationFailure != nil },
                                    set: { if !$0 { model.mutationFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.mutationFailure ?? "")
        }
    }

    // MARK: - Label (inline dashed-underline rename, no Save — mirrors ClickDetailView)

    @ViewBuilder private var labelSection: some View {
        Section("Name") {
            VStack(alignment: .leading, spacing: 4) {
                // `.fixedSize()` renders the field at its intrinsic TEXT width (left-aligned, starting at
                // the row's leading edge); `.measuresInlineNameWidth()` publishes it so the dash below
                // HUGS the name (item 3) instead of a fixed 200pt that overshot a short premises name.
                TextField("Name", text: $editedLabel)
                    .font(.title3)
                    .fixedSize()
                    .focused($labelFocused)
                    .submitLabel(.done)
                    .onSubmit { commitLabel() }
                    .measuresInlineNameWidth()
                DashedUnderline().frame(width: labelUnderlineWidth)
            }
            .contentShape(Rectangle())
            .onTapGesture { labelFocused = true }
            // Track the rendered name width so the dash hugs it; floor it so the dash never vanishes.
            .onPreferenceChange(InlineNameWidthKey.self) { labelUnderlineWidth = max($0, 24) }
        }
        .onChange(of: labelFocused) { _, focused in
            if !focused { commitLabel() }
        }
    }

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
            Text("Find a place")
        } footer: {
            Text(locationDenied
                 ? "Location is off, so the map can't centre on where you are. Search for the place here, then drag the corner handles to shape it."
                 : "Searching only moves the map there — it doesn't change the shape you've drawn. Drag the corner handles to shape it.")
                .font(.caption)
        }
    }

    /// Run the full search for a chosen completion and move the camera to it. LOCATE-only: the polygon
    /// is untouched (the admin then drags the handles). Fail-soft — a search that returns nothing just
    /// leaves the camera where it was (no crash, no fake recentre). The completions list collapses on
    /// selection so the recentred map is immediately visible.
    private func recentre(on completion: MKLocalSearchCompletion) {
        search.resolve(completion) { region in
            if let region { withAnimation { camera = .region(region) } }
        }
        search.clear()
        labelFocused = false
    }

    // MARK: - Map (satellite tiles + monochrome polygon overlay + NATIVE-ANNOTATION handles)

    @ViewBuilder private var mapSection: some View {
        Section {
            VStack(spacing: 8) {
                layerPicker
                // Bug 1 fix (#438): the vertex handles are NATIVE map annotations placed at each vertex's
                // real-world COORDINATE, INSIDE the Map — so MapKit positions them itself and they track
                // zoom/pan exactly like the polygon does. The previous approach projected handles to screen
                // points in an .overlay and re-ran `proxy.convert` on every `.onMapCameraChange`; that
                // FAILED on device (the overlay detached from the polygon after a zoom). As annotations
                // there is no screen-space projection to keep in sync — the map owns their placement.
                MapReader { proxy in
                    Map(position: $camera, interactionModes: [.pan, .zoom]) {
                        if vertices.count >= 3 {
                            // The polygon itself — MONOCHROME: a translucent primary fill + a primary
                            // stroke. Never colour; the satellite tiles stay underneath.
                            MapPolygon(coordinates: vertices.map {
                                CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                            })
                            .foregroundStyle(.primary.opacity(0.12))
                            .stroke(.primary, lineWidth: 2)
                        }

                        // Edge "+" handles (behind the corners), one per edge midpoint. Annotated at the
                        // midpoint coordinate; dragging births a corner there and drags it into place.
                        ForEach(PremisesGeometry.edgeMidpoints(of: vertices), id: \.edgeStart) { edge in
                            Annotation("", coordinate: CLLocationCoordinate2D(latitude: edge.point.latitude,
                                                                             longitude: edge.point.longitude)) {
                                EdgeAddHandle()
                                    .highPriorityGesture(edgeDrag(edge: edge, proxy: proxy))
                            }
                            .annotationTitles(.hidden)
                        }

                        // Corner handles, one per vertex. Tap selects (reveals its "x"); drag moves it.
                        ForEach(Array(vertices.enumerated()), id: \.offset) { index, vertex in
                            Annotation("", coordinate: CLLocationCoordinate2D(latitude: vertex.latitude,
                                                                             longitude: vertex.longitude)) {
                                CornerHandle(isSelected: selectedCorner == index,
                                             canDelete: vertices.count > 3,
                                             onTap: { selectedCorner = (selectedCorner == index ? nil : index) },
                                             onDelete: { removeVertex(at: index) })
                                    .highPriorityGesture(cornerDrag(index: index, proxy: proxy))
                            }
                            .annotationTitles(.hidden)
                        }

                        // Centre move-handle at the centroid: drag translates the whole boundary.
                        if let centre = PremisesGeometry.centroid(of: vertices) {
                            Annotation("", coordinate: CLLocationCoordinate2D(latitude: centre.latitude,
                                                                             longitude: centre.longitude)) {
                                CentreMoveHandle()
                                    .highPriorityGesture(centreDrag(proxy: proxy))
                            }
                            .annotationTitles(.hidden)
                        }
                    }
                    .mapStyle(mapLayer.style)
                    // Bug 3 fix (#438): tie the Map's identity to the selected layer so switching
                    // Standard/Hybrid/Satellite forces a rebuild and the new `.mapStyle` actually takes
                    // effect. The picker's `set:` writes `mapLayerRaw`, `.mapStyle` reads the same state,
                    // and `.id(mapLayer)` guarantees the swap is applied even when SwiftUI would otherwise
                    // skip re-reading `.mapStyle`. Sim-verifiable (MapKit renders + switches styles).
                    .id(mapLayer)
                    // Tapping EMPTY map clears any corner selection; it never adds a point.
                    .onTapGesture { selectedCorner = nil }
                    .frame(height: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
        } header: {
            Text("The place")
        } footer: {
            Text("Drag a corner to move it; drag a + on an edge to add a corner; drag the centre dot to move the whole shape. Tap a corner to delete it. Recognition fires only inside this shape.")
                .font(.caption)
        }
    }

    // MARK: - Handle drags (annotation-hosted; the gesture converts the touch point to a coordinate)
    //
    // Each handle is a native annotation, so MapKit positions it at its vertex coordinate and it tracks
    // zoom/pan for free. The DRAG still needs the map proxy to turn the gesture's local touch point into a
    // coordinate (`proxy.convert(_:from:.local)`). The live drag FEEL is DEVICE-truth — the simulator's
    // synthetic drag emits no intermediate moves, so the tracking is verified on a real device.

    private func edgeDrag(edge: (edgeStart: Int, point: GeoCoordinate), proxy: MapProxy) -> some Gesture {
        DragGesture(coordinateSpace: .global)
            .onChanged { value in
                if newlyBornCorner == nil {
                    let updated = PremisesGeometry.inserting(edge.point, after: edge.edgeStart, into: vertices)
                    vertices = updated
                    newlyBornCorner = min(edge.edgeStart + 1, vertices.count - 1)
                    selectedCorner = newlyBornCorner
                    Haptics.tap()
                }
                if let idx = newlyBornCorner,
                   let moved = proxy.convert(value.location, from: .global) {
                    vertices[idx] = GeoCoordinate(longitude: moved.longitude, latitude: moved.latitude)
                    polygonEdited = true
                }
            }
            .onEnded { _ in
                newlyBornCorner = nil
                commitPolygon()
            }
    }

    private func cornerDrag(index: Int, proxy: MapProxy) -> some Gesture {
        DragGesture(coordinateSpace: .global)
            .onChanged { value in
                guard vertices.indices.contains(index),
                      let moved = proxy.convert(value.location, from: .global) else { return }
                vertices[index] = GeoCoordinate(longitude: moved.longitude, latitude: moved.latitude)
                polygonEdited = true
            }
            .onEnded { _ in commitPolygon() }
    }

    private func centreDrag(proxy: MapProxy) -> some Gesture {
        DragGesture(coordinateSpace: .global)
            .onChanged { value in
                guard let from = proxy.convert(value.startLocation, from: .global),
                      let to = proxy.convert(value.location, from: .global) else { return }
                let dLon = to.longitude - from.longitude
                let dLat = to.latitude - from.latitude
                vertices = PremisesGeometry.translating(dragBaseVertices ?? vertices,
                                                        byLongitude: dLon, byLatitude: dLat)
                if dragBaseVertices == nil { dragBaseVertices = vertices }
                polygonEdited = true
            }
            .onEnded { _ in
                dragBaseVertices = nil
                commitPolygon()
            }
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

    /// Tracks the corner an edge "+" drag is currently birthing/moving (so onChanged stays on one index).
    @State private var newlyBornCorner: Int?

    /// The vertex snapshot a whole-boundary drag translates from (captured on first move so each frame
    /// applies the FULL delta-from-start, not an accumulating per-frame delta).
    @State private var dragBaseVertices: [GeoCoordinate]?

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
                Text("This place is always on — it recognises here whenever someone captures under this Click.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("When")
        } footer: {
            Text(isTimeLimited
                 ? "Recognition only fires inside this place, and only during this window. You can move both the start and the end. After it ends, the place stops recognising automatically."
                 : "Turn this on to limit the place to a set window — a sports day, an open evening — instead of being on all the time.")
                .font(.caption)
        }

        if isTimeLimited {
            Section {
                TextField("What parents see", text: $notifyCopy, axis: .vertical)
                    .lineLimit(2...5)
            } header: {
                Text("Note for parents")
            } footer: {
                Text("We'll show parents this note when the event's notifications go out. Sending isn't switched on yet — for now this is saved with the event, ready for when it is.")
                    .font(.caption)
            }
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

    @ViewBuilder private var hintSection: some View {
        if vertices.count < 3 {
            Section {
                Text("A place needs at least three corners. Drag a + on an edge to add one.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Danger zone (explicit delete — mirrors ClickDetailView's Leave/Archive block)

    @ViewBuilder private var dangerZone: some View {
        Section {
            Button("Delete this place", role: .destructive) {
                confirmDelete = true
            }
        } header: {
            Text("Danger zone")
        } footer: {
            Text(model.deleteNeedsUnrestrictedConfirmation(premisesID)
                 ? "This is the last place. Deleting it leaves this Click recognising everywhere, always."
                 : "Deleting this place stops recognition inside it. You can add it again any time.")
                .font(.caption)
        }
    }

    private var deleteConfirmTitle: String {
        model.deleteNeedsUnrestrictedConfirmation(premisesID)
            ? PremisesSectionModel.deleteLastConfirmTitle
            : "Delete this place?"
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
        guard !didCentreOnFix, !polygonEdited, let fix = location.currentCoordinate else { return }
        didCentreOnFix = true
        // Reposition the starter shape onto the fix (preserve its size by recomputing a fresh starter),
        // and recentre the camera. If the admin had already edited, `polygonEdited` would have bailed us.
        vertices = PremisesGeometry.vertices(of: PremisesGeometry.starterPolygon(around: fix, metres: 150))
        withAnimation {
            camera = .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude),
                span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))
        }
        commitPolygon()
    }

    // MARK: - Geometry edits (auto-commit through the model)

    private func removeVertex(at index: Int) {
        guard vertices.count > 3, vertices.indices.contains(index) else { return }
        vertices.remove(at: index)
        if selectedCorner == index { selectedCorner = nil }
        polygonEdited = true
        Haptics.tap()
        commitPolygon()
    }

    /// Convert the working vertices to a closed GeoJSON polygon and auto-commit. Fire-and-forget; a
    /// failure fails loud via `model.mutationFailure` (surfaced by the alert above).
    private func commitPolygon() {
        guard vertices.count >= 3 else { return }
        let polygon = PremisesGeometry.polygon(from: vertices)
        Task { await model.updatePolygon(premisesID: premisesID, polygon: polygon) }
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
