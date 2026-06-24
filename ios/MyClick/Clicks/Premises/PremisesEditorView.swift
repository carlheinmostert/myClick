import SwiftUI
import MapKit
import Combine

/// The net-new premises map editor (premises management UI, Slice 5). It authors ONE premises'
/// polygon — the geofence that scopes WHERE a Click recognises — over Apple's standard (coloured) map
/// tiles, with OUR overlay, handles, and controls kept strictly MONOCHROME / single-accent (house rule:
/// colour is never load-bearing in the app UI).
///
/// ## What it does
///   * Holds a working `[GeoCoordinate]` vertex list, seeded from the premises' saved polygon (re-open)
///     or the just-minted starter polygon (new), converted via the pure `PremisesGeometry`.
///   * An address search (`MKLocalSearchCompleter`) above the map: selecting a result recentres the map
///     camera on it and does NOT touch the polygon (LOCATE-only — the admin then draws there).
///   * The `Map` renders a `MapPolygon` stroked/filled in `.primary` with a draggable handle per vertex.
///     Tapping the map appends a vertex; dragging a handle moves it; the per-vertex menu removes it
///     (never below 3 — fewer isn't a polygon).
///   * Every geometry change auto-commits through the model (`updatePolygon`) — no Save button. The label
///     is an inline dashed-underline field (mirrors `ClickDetailView`'s Name section) auto-committing on
///     submit / focus-loss. For an event premises it hosts `PremisesEventControls`.
///
/// ## What is DEVICE-truth (not sim)
/// The drag-to-refine vertex feel and live-location centring are device-only: the simulator's synthetic
/// drag emits no intermediate moves and the sim has no real GPS fix. The sim verifies the surface
/// (renders, search recentres, tap-to-add, save round-trip); the drag FEEL is Carl's device check.
struct PremisesEditorView: View {
    @ObservedObject var model: PremisesSectionModel
    /// The premises being edited — already minted (mint-with-default on open), so every edit here is an
    /// UPDATE against an existing row. `kind`/`startAt`/`endAt` drive whether the event controls show.
    let premisesID: UUID
    let kind: PremisesKind
    let clickName: String

    private let location: PremisesLocationProviding
    @StateObject private var search = AddressSearchModel()

    /// The working polygon vertices (exterior ring, no closing repeat — `PremisesGeometry` adds it).
    @State private var vertices: [GeoCoordinate]
    @State private var camera: MapCameraPosition
    /// The inline label field's live + last-committed values (mirrors `ClickDetailView`'s rename block).
    @State private var editedLabel: String
    @State private var committedLabel: String
    @FocusState private var labelFocused: Bool

    /// Event-window state (set-at-mint; the editor offers Extend for the end time — `update_premises`
    /// carries only label/polygon, so a full window edit beyond Extend is out of scope this slice).
    @State private var startAt: Date
    @State private var endAt: Date
    @State private var notifyCopy: String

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
        let centre = verts.first ?? location.currentCoordinate ?? Self.neutralCentre
        _camera = State(initialValue: .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centre.latitude, longitude: centre.longitude),
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01))))
        _startAt = State(initialValue: startAt)
        _endAt = State(initialValue: endAt)
        _notifyCopy = State(initialValue: notifyCopy ?? PremisesEventControls.defaultNotifyCopy(clickName: clickName))
    }

    var body: some View {
        List {
            labelSection
            searchSection
            mapSection
            if kind == .event {
                PremisesEventControls(startAt: $startAt, endAt: $endAt, notifyCopy: $notifyCopy,
                                      isExisting: true,
                                      onExtend: { newEnd in
                    endAt = newEnd
                    Task { await model.extend(premisesID: premisesID, newEndAt: newEnd) }
                })
            }
            hintSection
        }
        .navigationTitle("Edit place")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { location.requestWhenInUse() }
        .onDisappear { location.stopUpdating() }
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
                TextField("Name", text: $editedLabel)
                    .font(.title3)
                    .focused($labelFocused)
                    .submitLabel(.done)
                    .onSubmit { commitLabel() }
                DashedUnderline().frame(width: 200)
            }
            .contentShape(Rectangle())
            .onTapGesture { labelFocused = true }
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
            Text("Searching only moves the map there — it doesn't change the shape you've drawn. Draw the place by tapping the map.")
                .font(.caption)
        }
    }

    /// Run the full search for a chosen completion and move the camera to it. LOCATE-only: the polygon
    /// is untouched (the admin then taps to draw). Fail-soft — a search that returns nothing just leaves
    /// the camera where it was (no crash, no fake recentre). The completions list collapses on selection
    /// so the recentred map is immediately visible (the admin then taps the map to draw there).
    private func recentre(on completion: MKLocalSearchCompletion) {
        search.resolve(completion) { region in
            if let region { withAnimation { camera = .region(region) } }
        }
        search.clear()
        labelFocused = false
    }

    // MARK: - Map (monochrome polygon overlay + draggable vertex handles over standard tiles)

    @ViewBuilder private var mapSection: some View {
        Section {
            MapReader { proxy in
                Map(position: $camera) {
                    if vertices.count >= 3 {
                        // The polygon itself — MONOCHROME: a translucent primary fill + a primary stroke.
                        // Never colour; the standard (coloured) tiles stay underneath.
                        MapPolygon(coordinates: vertices.map {
                            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                        })
                        .foregroundStyle(.primary.opacity(0.12))
                        .stroke(.primary, lineWidth: 2)
                    }
                }
                .mapStyle(.standard(elevation: .flat))
                // Tap-to-add: convert the tapped screen point to a coordinate and append a vertex.
                .onTapGesture { screenPoint in
                    guard let coord = proxy.convert(screenPoint, from: .local) else { return }
                    appendVertex(GeoCoordinate(longitude: coord.longitude, latitude: coord.latitude))
                }
                // Draggable handles, one per vertex, positioned at the vertex's current screen point.
                // (The live-drag tracking is DEVICE-truth — the sim's synthetic drag emits no moves.)
                .overlay {
                    ForEach(Array(vertices.enumerated()), id: \.offset) { index, vertex in
                        if let point = proxy.convert(
                            CLLocationCoordinate2D(latitude: vertex.latitude, longitude: vertex.longitude),
                            to: .local) {
                            VertexHandle(canRemove: vertices.count > 3,
                                         onRemove: { removeVertex(at: index) })
                                .position(point)
                                .gesture(
                                    DragGesture(coordinateSpace: .local)
                                        .onChanged { value in
                                            if let moved = proxy.convert(value.location, from: .local) {
                                                vertices[index] = GeoCoordinate(longitude: moved.longitude,
                                                                                latitude: moved.latitude)
                                            }
                                        }
                                        .onEnded { _ in commitPolygon() }
                                )
                        }
                    }
                }
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        } header: {
            Text("The place")
        } footer: {
            Text("Tap the map to add a corner; drag a corner to move it. Recognition fires only inside this shape.")
                .font(.caption)
        }
    }

    @ViewBuilder private var hintSection: some View {
        if vertices.count < 3 {
            Section {
                Text("Tap the map at least three times to make a shape.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Geometry edits (auto-commit through the model)

    private func appendVertex(_ vertex: GeoCoordinate) {
        vertices.append(vertex)
        Haptics.tap()
        if vertices.count >= 3 { commitPolygon() }
    }

    private func removeVertex(at index: Int) {
        guard vertices.count > 3, vertices.indices.contains(index) else { return }
        vertices.remove(at: index)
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

/// One monochrome draggable vertex handle: a small stroked primary dot (no colour). A long-press menu
/// offers Remove (only when removing still leaves a valid polygon — at least 3 corners). The dot is
/// counter-rotation-free (a circle reads the same in both orientations).
private struct VertexHandle: View {
    let canRemove: Bool
    let onRemove: () -> Void

    var body: some View {
        Circle()
            .fill(Color(uiColor: .systemBackground))
            .overlay(Circle().stroke(.primary, lineWidth: 2))
            .frame(width: 20, height: 20)
            .contentShape(Rectangle().size(width: 44, height: 44))   // generous touch target
            .contextMenu {
                if canRemove {
                    Button("Remove this corner", role: .destructive) { onRemove() }
                } else {
                    Text("A place needs at least three corners")
                }
            }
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
