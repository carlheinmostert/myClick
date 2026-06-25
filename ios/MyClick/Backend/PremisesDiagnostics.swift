#if MYCLICK_DEVELOPER
import Foundation
import CoreLocation
import Combine
import SwiftUI
import RecognitionKit

/// DEV-ONLY live diagnostic for the premises-gating chain (the on-screen geofence readout behind the
/// gated viewfinder panel). It SURFACES the actual chain state without changing recognition behaviour:
/// it makes the SAME read-only fetches the `BackendRosterProvider` makes (`list_my_clicks` +
/// `list_my_premises`), reads the shared location resolver's authorization / accuracy / last-fix
/// snapshot, runs the SAME pure `PremisesEvaluator.isInScope` per Click, and formats a compact
/// multi-line readout so the place a geofenced match breaks can be SEEN on device.
///
/// It never starts/stops location, never mutates the union, never writes anything. It is wholly
/// observational, exactly as the orientation-diagnostics harness is. Compiled out of release.
///
/// PRIVACY: the coordinate is shown transiently on the developer's own device only; it is NEVER
/// logged, persisted, or transmitted by this type (the value never leaves the device, spec §5.3).
@MainActor
final class PremisesDiagnosticsModel: ObservableObject {
    /// The formatted, ready-to-render readout lines. Empty until the first refresh lands.
    @Published private(set) var lines: [String] = ["premises: waiting…"]

    private let location: CoreLocationProvider
    private let memberships: MembershipListing
    private let premises: PremisesListing
    /// The SAME per-Click decrypt seam the production roster path uses (`Backend.crypto`), so the
    /// probe's `decrypt=` answer is the actual recognition-path decrypt, not a re-implementation.
    private let crypto: RosterDecrypting
    /// The live recognition outcome the model already publishes — read so the panel's "outcome" line
    /// agrees with what the camera actually resolved (the diagnostic recomputes scope independently for
    /// the per-premises lines, but reports the REAL outcome from the model so the two never disagree).
    private let outcome: () -> BackendRosterProvider.RosterOutcome
    private let contributing: () -> [BackendRosterProvider.ClickRef]

    private var timer: Timer?

    init(location: CoreLocationProvider = Backend.location,
         memberships: MembershipListing = Backend.api,
         premises: PremisesListing = Backend.api,
         crypto: RosterDecrypting = Backend.crypto,
         outcome: @escaping () -> BackendRosterProvider.RosterOutcome,
         contributing: @escaping () -> [BackendRosterProvider.ClickRef]) {
        self.location = location
        self.memberships = memberships
        self.premises = premises
        self.crypto = crypto
        self.outcome = outcome
        self.contributing = contributing
    }

    /// Begin polling the chain (~1Hz) so the readout tracks location/roster updates live while the panel
    /// is on. Idempotent. The poll is cheap: one location-snapshot read every tick, and a clicks+premises
    /// re-fetch only every few ticks (the geofences rarely change), with the point-in-polygon recomputed
    /// against the freshest fix each tick.
    func start() {
        guard timer == nil else { return }
        Task { await self.refresh() }
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in await self.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Stop polling — call when the panel is dismissed. Idempotent.
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Cached clicks + premises so a 1Hz tick doesn't hammer the RPCs; refreshed every `fetchEveryTicks`.
    private var cachedClicks: [MyClickRow]?
    private var cachedPremises: [PremisesRow]?
    private var cachedPremisesFailed = false
    private var tick = 0
    private static let fetchEveryTicks = 5

    /// Cached per-Click decrypt-probe rows + the wall-clock time we last ran it. The probe does
    /// Secure-Enclave crypto (one `decryptRoster` per entitled Click), so it MUST NOT run every ~1Hz
    /// tick — we run it at most once per `probeEverySeconds` and re-render the cached rows on the
    /// intervening ticks. The applicable/decrypt result is location-independent enough to read after a
    /// few seconds; freshness within ~5s is plenty for a diagnostic.
    private var cachedProbe: [BackendRosterProvider.DecryptProbeRow] = []
    private var lastProbeAt: Date?
    private static let probeEverySeconds: TimeInterval = 5

    /// Recompute the readout once. Reads the location snapshot every call; re-fetches clicks/premises
    /// only every `fetchEveryTicks` ticks (or on the first pass), then renders.
    func refresh() async {
        let now = Date()
        if cachedClicks == nil || tick % Self.fetchEveryTicks == 0 {
            do { cachedClicks = try await memberships.listMyClicks() }
            catch { cachedClicks = nil }
            do { cachedPremises = try await premises.listMyPremises(); cachedPremisesFailed = false }
            catch { cachedPremises = nil; cachedPremisesFailed = true }
        }
        tick &+= 1

        // Run the per-Click decrypt probe at most every `probeEverySeconds` (it does Secure-Enclave
        // crypto), reusing the freshest clicks/premises caches + the live fix. The cached rows are
        // re-rendered on the intervening ticks.
        if let clicks = cachedClicks,
           lastProbeAt == nil || now.timeIntervalSince(lastProbeAt!) >= Self.probeEverySeconds {
            let entitled = clicks.filter { $0.canCapture && $0.state == .active }
            let byClick = Dictionary(grouping: cachedPremises ?? [], by: { $0.clickID })
            cachedProbe = await BackendRosterProvider.runDecryptProbe(
                entitled: entitled,
                premisesByClick: byClick,
                premisesReadFailed: cachedPremisesFailed,
                coordinate: location.currentCoordinate(),
                crypto: crypto,
                now: now)
            lastProbeAt = now
        }

        lines = Self.render(snapshot: location.diagnosticsSnapshot(now: now),
                            clicks: cachedClicks,
                            premises: cachedPremises,
                            premisesFailed: cachedPremisesFailed,
                            probe: cachedProbe,
                            outcome: outcome(),
                            contributing: contributing(),
                            now: now)
    }

    // MARK: - Pure rendering (the chain → lines)

    /// Build the readout lines from a chain snapshot. Pure + static so it is unit-testable and carries no
    /// device state. The coordinate is formatted to a few decimals for on-screen reading only.
    static func render(snapshot: CoreLocationProvider.DiagnosticsSnapshot,
                       clicks: [MyClickRow]?,
                       premises: [PremisesRow]?,
                       premisesFailed: Bool,
                       probe: [BackendRosterProvider.DecryptProbeRow],
                       outcome: BackendRosterProvider.RosterOutcome,
                       contributing: [BackendRosterProvider.ClickRef],
                       now: Date) -> [String] {
        var out: [String] = []

        // (1) Authorization + accuracy.
        out.append("auth: \(authLabel(snapshot.authorizationStatus)) · \(accuracyLabel(snapshot.accuracyAuthorization))")

        // (2) Armed?
        out.append("armed: updating=\(yn(snapshot.isUpdating)) wants=\(yn(snapshot.wantsUpdates))")

        // (3) Last fix: coordinate, horizontal accuracy (m), age (s).
        if let coord = snapshot.coordinate {
            let acc = snapshot.horizontalAccuracy.map { String(format: "%.0fm", $0) } ?? "?"
            let age = snapshot.fixAge.map { String(format: "%.0fs", $0) } ?? "?"
            out.append("fix: \(fmt(coord.latitude)),\(fmt(coord.longitude)) ±\(acc) age \(age)")
        } else {
            out.append("fix: no fix")
        }

        // (4) Per-premises evaluation. List my entitled (can_capture + active) Clicks; for each that has
        //     premises, show every polygon's vertex count + bounding-box span + isInside against the fix.
        guard let clicks else {
            out.append("clicks: read failed")
            out.append("outcome: \(outcomeLabel(outcome)) · contributing \(contributingLabel(contributing))")
            return out
        }
        let entitled = clicks.filter { $0.canCapture && $0.state == .active }
        if entitled.isEmpty {
            out.append("clicks: none entitled (can_capture+active)")
        }
        if premisesFailed {
            out.append("premises: read FAILED (fail-closed)")
        }
        let byClick = Dictionary(grouping: premises ?? [], by: { $0.clickID })
        // Index the per-Click decrypt-probe rows by id so each entitled Click gets its decrypt line.
        let probeByClick = Dictionary(probe.map { ($0.clickID, $0) }, uniquingKeysWith: { first, _ in first })
        for click in entitled {
            let rows = byClick[click.clickID] ?? []
            let cid = shortID(click.clickID)
            if rows.isEmpty {
                out.append("· \(cid) [\(click.category.rawValue)] no premises → unrestricted (applies)")
            } else {
                for row in rows {
                    let verts = vertexCount(row.polygon)
                    let span = bboxSpanMetres(row.polygon)
                    let active = (row.kind != .event) || PremisesEvaluator.isEventActive(row, now: now)
                    let inside: String
                    if let coord = snapshot.coordinate {
                        if !active {
                            inside = "event-inactive"
                        } else {
                            inside = PremisesEvaluator.isInside(coordinate: coord, polygon: row.polygon) ? "INSIDE" : "outside"
                        }
                    } else {
                        inside = "no-fix"
                    }
                    out.append("· \(cid) “\(row.label)” [\(row.kind.rawValue)] v\(verts) \(span) → \(inside)")
                }
            }
            // The decrypt probe (throttled, ~5s): applicability the LIVE path computes + the actual
            // per-Click roster decrypt result (`ok Np` / `empty` / `FAIL: <reason>`). This is the line
            // that says WHETHER an in-premises Click's roster decrypt silently threw under the
            // fail-closed contract, or simply wasn't marked applicable here.
            if let p = probeByClick[click.clickID] {
                out.append("· \(cid) applic=\(p.applicable ? "Y" : "N") decrypt=\(p.result)")
            } else {
                out.append("· \(cid) applic=? decrypt=…")
            }
        }

        // (5) Outcome + contributing Click ids.
        out.append("outcome: \(outcomeLabel(outcome)) · contributing \(contributingLabel(contributing))")
        return out
    }

    // MARK: - Formatting helpers

    private static func yn(_ b: Bool) -> String { b ? "y" : "n" }

    private static func fmt(_ d: Double) -> String { String(format: "%.5f", d) }

    /// First 4 chars of the UUID — enough to disambiguate a handful of Clicks on screen, never a name.
    private static func shortID(_ id: UUID) -> String { String(id.uuidString.prefix(4)) }

    private static func authLabel(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:       return "notDetermined"
        case .restricted:          return "restricted"
        case .denied:              return "denied"
        case .authorizedAlways:    return "always"
        case .authorizedWhenInUse: return "whenInUse"
        @unknown default:          return "unknown"
        }
    }

    private static func accuracyLabel(_ accuracy: CLAccuracyAuthorization) -> String {
        switch accuracy {
        case .fullAccuracy:    return "PRECISE"
        case .reducedAccuracy: return "REDUCED"
        @unknown default:      return "accuracy?"
        }
    }

    private static func outcomeLabel(_ outcome: BackendRosterProvider.RosterOutcome) -> String {
        switch outcome {
        case .ready:               return "ready"
        case .signedOut:           return "signedOut"
        case .noCaptureClick:      return "noCaptureClick"
        case .outOfPremises:       return "outOfPremises"
        case .preciseLocationOff:  return "preciseLocationOff"
        case .premisesUnavailable: return "premisesUnavailable"
        case .decryptFailed:       return "decryptFailed"
        case .emptyRoster:         return "emptyRoster"
        }
    }

    private static func contributingLabel(_ clicks: [BackendRosterProvider.ClickRef]) -> String {
        clicks.isEmpty ? "none" : clicks.map { shortID($0.clickID) }.joined(separator: ",")
    }

    /// Vertex count of the polygon's exterior ring (the ring the point-in-polygon test actually uses).
    private static func vertexCount(_ polygon: GeoJSONPolygon) -> Int {
        polygon.coordinates.first?.count ?? 0
    }

    /// The exterior ring's bounding-box span as "WxH" in metres, so a too-small or absurdly-large
    /// geofence is obvious at a glance. Latitude → metres is ~111_320 m/deg; longitude is scaled by
    /// cos(latitude). Returns "—" for a degenerate ring.
    private static func bboxSpanMetres(_ polygon: GeoJSONPolygon) -> String {
        guard let ring = polygon.coordinates.first, ring.count >= 2 else { return "—" }
        var minLon = Double.greatestFiniteMagnitude, maxLon = -Double.greatestFiniteMagnitude
        var minLat = Double.greatestFiniteMagnitude, maxLat = -Double.greatestFiniteMagnitude
        for pair in ring where pair.count >= 2 {
            let lon = pair[0], lat = pair[1]
            minLon = min(minLon, lon); maxLon = max(maxLon, lon)
            minLat = min(minLat, lat); maxLat = max(maxLat, lat)
        }
        guard minLat <= maxLat else { return "—" }
        let midLatRad = ((minLat + maxLat) / 2) * .pi / 180
        let metresPerDegLat = 111_320.0
        let widthM = (maxLon - minLon) * metresPerDegLat * cos(midLatRad)
        let heightM = (maxLat - minLat) * metresPerDegLat
        return String(format: "%.0fx%.0fm", widthM, heightM)
    }
}

/// A `@StateObject`-friendly holder for the premises diagnostic. The `ViewfinderView` can't construct a
/// `PremisesDiagnosticsModel` at view-init time (the model needs the live `ViewfinderModel`'s outcome /
/// contributing closures, which aren't available then), so the view holds THIS instead and calls
/// `ensureStarted(model:)` from the gated overlay's `onAppear` / `onChange(true)`. The holder builds the
/// underlying model once (capturing the `ViewfinderModel`), re-publishes its line changes so the overlay
/// re-renders, and tears it down on `stop()`. Dev builds only.
@MainActor
final class PremisesDiagnosticsHolder: ObservableObject {
    /// The current readout lines, mirrored up from the inner model so the view observes ONE object.
    @Published private(set) var lines: [String] = ["premises: waiting…"]

    private var model: PremisesDiagnosticsModel?
    private var sink: AnyCancellable?

    /// Build (once) and start the inner diagnostic model against the live viewfinder model, then begin
    /// polling. Idempotent — a second call while running is a no-op.
    func ensureStarted(model viewfinder: ViewfinderModel) {
        guard model == nil else { model?.start(); return }
        let m = PremisesDiagnosticsModel(
            outcome: { viewfinder.rosterOutcome },
            contributing: { viewfinder.contributingClicks })
        sink = m.$lines.sink { [weak self] in self?.lines = $0 }
        model = m
        m.start()
    }

    /// Stop polling and drop the inner model so a re-enable rebuilds it fresh.
    func stop() {
        model?.stop()
        model = nil
        sink = nil
        lines = ["premises: waiting…"]
    }
}

/// The on-viewfinder PREMISES / GEOFENCE diagnostic overlay, packaged as a `ViewModifier` so its heavy
/// content closure is type-checked in its OWN expression. Chaining it inline onto the already-enormous
/// viewfinder `body` tipped the SwiftUI type-checker over its complexity limit ("unable to type-check
/// this expression in reasonable time"); a modifier keeps the view's body chain short. Top-TRAILING so it
/// never collides with the top-leading camera/orientation lines; bounded + scrollable so a multi-premises
/// chain fits; the poll starts/stops with the gated toggle. Read-only — it drives nothing. Dev builds only.
struct PremisesDiagnosticsOverlay: ViewModifier {
    @ObservedObject var model: ViewfinderModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var holder: PremisesDiagnosticsHolder

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) { overlay }
            .onChange(of: settings.showPremisesDiagnostics) { _, on in
                if on { holder.ensureStarted(model: model) } else { holder.stop() }
            }
    }

    @ViewBuilder private var overlay: some View {
        if settings.showPremisesDiagnostics {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(holder.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
            .frame(maxWidth: 240, maxHeight: 260)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            .padding(.trailing, 10).padding(.top, 8)
            .onAppear { holder.ensureStarted(model: model) }
            .onDisappear { holder.stop() }
        }
    }
}
#endif
