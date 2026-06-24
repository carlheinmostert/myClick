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
    }

    /// Event-window state. The start is authored at create time (the event-window sheet) and is then
    /// read-only here (the backend forbids changing it post-create); the END is editable in the event
    /// controls, routed through `extend_event` (#427 / item 15). `update_premises` still carries only
    /// label/polygon — the window never goes through it.
    @State private var startAt: Date
    @State private var endAt: Date
    @State private var notifyCopy: String

    var body: some View {
        List {
            labelSection
            searchSection
            mapSection
            if kind == .event {
                // #427 / item 15: the existing event's window is editable here — the END via an inline
                // DatePicker committed through extend_event (any end after the start), the START read-only
                // (the backend forbids changing it; we never show a control that would silently fail). The
                // end change is observed + DEBOUNCED below so scrubbing the picker doesn't spam the RPC.
                PremisesEventControls(startAt: $startAt, endAt: $endAt, notifyCopy: $notifyCopy,
                                      isExisting: true)
            }
            hintSection
            dangerZone
        }
        .translucentCardList()
        .navigationTitle(kind == .event ? "Edit event" : "Edit place")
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
        // #427 / item 15: commit an EVENT's edited end time through extend_event, debounced so scrubbing
        // the picker fires one RPC once it settles (not one per tick). Only valid windows (end > start)
        // are committed; the picker already clamps the end to `startAt...`, so this is the safety net.
        .onChange(of: endAt) { _, newEnd in
            guard kind == .event,
                  PremisesEventControls.isWindowValid(start: startAt, end: newEnd) else { return }
            endCommitTask?.cancel()
            endCommitTask = Task {
                try? await Task.sleep(nanoseconds: 600_000_000)   // settle ~0.6s
                if Task.isCancelled { return }
                await model.extend(premisesID: premisesID, newEndAt: newEnd)
            }
        }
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

    // MARK: - Map (satellite tiles + monochrome polygon overlay + draggable handles)

    @ViewBuilder private var mapSection: some View {
        Section {
            VStack(spacing: 8) {
                layerPicker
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
                    }
                    .mapStyle(mapLayer.style)
                    // Item 13: SwiftUI's `Map` doesn't always re-apply `.mapStyle` when the selected
                    // layer changes, so switching Satellite/Standard/Hybrid did nothing. Tying the Map's
                    // identity to the layer forces a rebuild so the new tiles actually take effect.
                    .id(mapLayer)
                    // Item 16: capture the LIVE camera on every continuous pan/zoom tick. This is what
                    // makes the handles overlay re-evaluate and re-project against the current camera so
                    // the handles track zoom and pan instead of detaching from the polygon.
                    .onMapCameraChange(frequency: .continuous) { context in
                        cameraTick = context.camera
                    }
                    // Item 16(b): tapping EMPTY map does nothing to the polygon — it only clears any
                    // corner selection. (Pan/zoom still work; this gesture sees only taps that the map's
                    // own pan/zoom didn't consume.) No accidental points are ever added.
                    .onTapGesture { selectedCorner = nil }
                    // The handles: edge "+", corner, and centre, layered over the map and pinned to each
                    // one's current screen point. The overlay reads `cameraTick` so it re-projects on
                    // every camera move (item 16). (Live drag-tracking is DEVICE-truth — the sim's
                    // synthetic drag emits no intermediate moves.)
                    .overlay { handlesOverlay(proxy: proxy) }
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

    /// All the handles, drawn in z-order: edge "+" (behind), corners (with the selected one's x), and
    /// the centre move-handle on top. Each is positioned at its live screen point via the map proxy.
    ///
    /// Item 16: reading `cameraTick` here makes this overlay a DEPENDENT of the live camera, so every
    /// pan/zoom tick re-runs `screenPoint(for:)` against the current camera and the handles stay pinned
    /// to their vertices. The value is observed (not used arithmetically) — `proxy.convert` already
    /// reads the current camera; the dependency is what forces the re-projection to actually re-run.
    @ViewBuilder private func handlesOverlay(proxy: MapProxy) -> some View {
        let _ = cameraTick   // observe the live camera so the handles re-project on every move.
        ZStack {
            edgeAddHandles(proxy: proxy)
            cornerHandles(proxy: proxy)
            centreHandle(proxy: proxy)
        }
        // The overlay must not eat pan/zoom on empty space — only the handles themselves take gestures.
        .allowsHitTesting(true)
    }

    /// Item 16(d): one "+" handle per edge midpoint. Dragging it inserts a new corner at the midpoint
    /// and drags that freshly-born corner with the gesture, in one motion.
    @ViewBuilder private func edgeAddHandles(proxy: MapProxy) -> some View {
        ForEach(PremisesGeometry.edgeMidpoints(of: vertices), id: \.edgeStart) { edge in
            if let point = screenPoint(for: edge.point, proxy: proxy) {
                EdgeAddHandle()
                    .position(point)
                    .highPriorityGesture(
                        DragGesture(coordinateSpace: .local)
                            .onChanged { value in
                                if newlyBornCorner == nil {
                                    // Birth the corner at the midpoint, remember WHERE it now lives.
                                    let updated = PremisesGeometry.inserting(edge.point,
                                                                             after: edge.edgeStart,
                                                                             into: vertices)
                                    vertices = updated
                                    newlyBornCorner = min(edge.edgeStart + 1, vertices.count - 1)
                                    selectedCorner = newlyBornCorner
                                    Haptics.tap()
                                }
                                if let idx = newlyBornCorner,
                                   let moved = proxy.convert(value.location, from: .local) {
                                    vertices[idx] = GeoCoordinate(longitude: moved.longitude,
                                                                  latitude: moved.latitude)
                                    polygonEdited = true
                                }
                            }
                            .onEnded { _ in
                                newlyBornCorner = nil
                                commitPolygon()
                            }
                    )
            }
        }
    }
    /// Tracks the corner an edge "+" drag is currently birthing/moving (so onChanged stays on one index).
    @State private var newlyBornCorner: Int?

    /// Item 16(c)+(f): one draggable handle per corner. Tap selects it (revealing its "x" delete);
    /// drag moves it. The selected corner draws an "x" delete control beside it (tap to remove,
    /// floored at 3 corners).
    @ViewBuilder private func cornerHandles(proxy: MapProxy) -> some View {
        ForEach(Array(vertices.enumerated()), id: \.offset) { index, vertex in
            if let point = screenPoint(for: vertex, proxy: proxy) {
                CornerHandle(isSelected: selectedCorner == index,
                             canDelete: vertices.count > 3,
                             onTap: { selectedCorner = (selectedCorner == index ? nil : index) },
                             onDelete: { removeVertex(at: index) })
                    .position(point)
                    .highPriorityGesture(
                        DragGesture(coordinateSpace: .local)
                            .onChanged { value in
                                if let moved = proxy.convert(value.location, from: .local) {
                                    vertices[index] = GeoCoordinate(longitude: moved.longitude,
                                                                    latitude: moved.latitude)
                                    polygonEdited = true
                                }
                            }
                            .onEnded { _ in commitPolygon() }
                    )
            }
        }
    }

    /// Item 16(e): the centre move-handle at the polygon centroid. Dragging it translates EVERY vertex
    /// by the same coordinate delta, sliding the whole boundary across the map.
    @ViewBuilder private func centreHandle(proxy: MapProxy) -> some View {
        if let centre = PremisesGeometry.centroid(of: vertices),
           let point = screenPoint(for: centre, proxy: proxy) {
            CentreMoveHandle()
                .position(point)
                .highPriorityGesture(
                    DragGesture(coordinateSpace: .local)
                        .onChanged { value in
                            guard let from = proxy.convert(value.startLocation, from: .local),
                                  let to = proxy.convert(value.location, from: .local) else { return }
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
                )
        }
    }
    /// The vertex snapshot a whole-boundary drag translates from (captured on first move so each frame
    /// applies the FULL delta-from-start, not an accumulating per-frame delta).
    @State private var dragBaseVertices: [GeoCoordinate]?

    /// Item 16 (critical): the LIVE map camera, captured on every pan/zoom via `onMapCameraChange`. The
    /// handles project polygon vertices to screen points with `proxy.convert`, which is only correct
    /// against the CURRENT camera — but SwiftUI does not re-evaluate the overlay when the user pans or
    /// zooms (an interactive camera move never flows back into `$camera`). Without a state dependency on
    /// the camera the handles freeze at their open-time screen points and detach from the polygon. We
    /// bump this on every continuous camera tick so the overlay re-runs `screenPoint(for:)` against the
    /// live camera and the handles stay glued to their vertices through zoom and pan. (Device-truth: the
    /// sim's synthetic gestures emit no intermediate camera moves, so this is verified on a real device.)
    @State private var cameraTick: MapCamera?

    private func screenPoint(for coord: GeoCoordinate, proxy: MapProxy) -> CGPoint? {
        proxy.convert(CLLocationCoordinate2D(latitude: coord.latitude, longitude: coord.longitude),
                      to: .local)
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
            Button(kind == .event ? "Delete this event" : "Delete this place", role: .destructive) {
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
            : (kind == .event ? "Delete this event?" : "Delete this place?")
    }
    private var deleteConfirmButton: String {
        model.deleteNeedsUnrestrictedConfirmation(premisesID)
            ? "Remove the last place"
            : (kind == .event ? "Delete the event" : "Delete the place")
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
