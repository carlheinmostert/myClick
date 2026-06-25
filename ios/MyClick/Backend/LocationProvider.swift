import Foundation
import CoreLocation
import os

/// The on-device location seam the recognition union depends on — "where is the device right now,
/// for the point-in-polygon test?" (recognition-union spec §5). A one-method-plus-lifecycle
/// protocol so the union's scope resolver is unit-testable with a SEEDED coordinate (or a seeded
/// "no fix") instead of a live `CLLocationManager` — the geo half is the sim-testable truth, and
/// this seam is how the tests inject it.
///
/// ## The privacy + fail-closed contract every conformer must honour
///
///   * **On-device only.** The resolved coordinate is an input to the LOCAL geo test and nothing
///     else. It is NEVER sent to the server, NEVER logged, NEVER persisted, NEVER attached to a
///     photo (recognition-union spec §5.3 / PROTOCOL.md §7.9).
///   * **Foreground + camera-active only.** Location is sampled only while the camera is the active
///     recognition surface (`startUpdating`) and stopped the instant it is not (`stopUpdating`).
///     No background location, no `Always` authorization, no geofence wake.
///   * **Requested only when needed.** `requestAuthorizationIfNeeded(hasPremisesGatedClick:)` asks
///     for *When In Use* ONLY when at least one entitled Click has premises. A user whose Clicks
///     are all unrestricted never triggers a location prompt (the all-friends, zero-permission case).
///   * **Fail-closed.** `currentCoordinate()` returns `nil` when there is no usable fix (permission
///     denied/restricted, or no fix yet). A `nil` makes premises-gated Clicks NON-contributing in
///     the union (never "assumed inside") — the safe direction (everyone obscured) on any doubt.
protocol LocationResolving: Sendable {
    /// Whether the current authorization permits a fix at all (When-In-Use or Always granted). The
    /// union uses this to tell "location is OFF" (an honest banner) apart from "on, but no fix yet."
    var isAuthorized: Bool { get }

    /// Whether the user has switched iOS "Precise Location" OFF for this app
    /// (`accuracyAuthorization == .reducedAccuracy`). A reduced fix is ~kilometre-scale and can
    /// NEVER land inside a house-sized geofence, so a premises-gated Click would always fail-closed
    /// out — but for a DIFFERENT reason than "you're physically elsewhere." The union reads this to
    /// surface the honest "Precise Location is off — your places can't be matched" banner instead of
    /// the generic out-of-premises copy. The conformer requests one-off full accuracy when it can
    /// (`requestTemporaryFullAccuracyAuthorization`); this stays `true` only if the user declines that too.
    /// Defaulted `false` for test doubles that don't model accuracy (they seed a coordinate directly).
    var hasReducedAccuracy: Bool { get }

    /// Request *When In Use* authorization — but ONLY when a premises-gated Click exists. Pass
    /// `false` (no entitled Click has premises) and this is a NO-OP, so the all-unrestricted user is
    /// never prompted. Idempotent: a repeat call once decided is a no-op.
    func requestAuthorizationIfNeeded(hasPremisesGatedClick: Bool)

    /// Begin sampling location — call when the camera becomes the active recognition surface. A
    /// coarse fix is enough (we test membership of a school-sized polygon, not navigation), so the
    /// conformer uses a low-accuracy/coarse mode. Idempotent.
    func startUpdating()

    /// Stop sampling location — call the instant the camera is no longer the active recognition
    /// surface. No location is sampled after this. Idempotent.
    func stopUpdating()

    /// The latest coarse fix, or `nil` when there is none (denied/restricted, or no fix yet). The
    /// coordinate never leaves the device. `nil` is fail-closed: premises-gated Clicks do not
    /// contribute without a proven fix.
    func currentCoordinate() -> GeoCoordinate?

    /// The missing edge from the location feed back to the recognition union (#455): a hook the
    /// camera sets so a fresh fix RE-COMPUTES the premises-scoped union. On a cold camera open the
    /// union resolves while `currentCoordinate()` is still `nil` (fail-closed `.outOfPremises`); the
    /// first fix lands ~1s later, and without this hook NOTHING re-scopes, so an inside-polygon Click
    /// stays "outside the fence" forever. The conformer invokes this on the MAIN actor after storing a
    /// new fix (coalesced — see `CoreLocationProvider`). It NEVER carries the coordinate value (the
    /// value never leaves the device, spec §5.3): it is a bare "re-scope now" signal. Set when the
    /// camera arms location, cleared (`nil`) when it stops.
    var onCoordinateUpdate: (@Sendable () -> Void)? { get set }
}

extension LocationResolving {
    /// Test doubles seed a coordinate directly and don't model iOS accuracy authorization, so the
    /// reduced-accuracy signal defaults OFF. The production `CoreLocationProvider` overrides it.
    var hasReducedAccuracy: Bool { false }
}

/// The production `LocationResolving`: a thin wrapper over `CLLocationManager`, foreground-only,
/// *When In Use* only. It holds the most recent coarse fix in memory and hands it to the union's
/// scope resolver; nothing is written to disk, sent over the wire, or logged with a value.
///
/// Concurrency: the manager and its delegate callbacks live on the main run loop; the held fix is
/// guarded by an `os_unfair_lock` so the union (which may read it off the main actor) sees a
/// consistent value. `@unchecked Sendable` for the same reason the other app-wide reference
/// collaborators are — the mutable state is lock-guarded.
final class CoreLocationProvider: NSObject, LocationResolving, @unchecked Sendable {
    private let manager: CLLocationManager
    private var lock = os_unfair_lock_s()
    private var lastCoordinate: GeoCoordinate?
    private var didRequestAuthorization = false
    private var isUpdating = false

    #if MYCLICK_DEVELOPER
    /// DEV-ONLY diagnostic state for the on-screen premises/geofence readout (the gated viewfinder
    /// panel). The horizontal accuracy (metres) and the wall-clock instant of the last fix, held
    /// transiently in memory ALONGSIDE `lastCoordinate` — never logged, never persisted, never
    /// transmitted (the same in-memory-only contract `lastCoordinate` already honours, spec §5.3).
    /// The panel reads them to show "fix accuracy + age," which is exactly the signal needed to see
    /// why a ~10m geofence test is or isn't landing inside on device. Compiled out of release.
    private var lastFixAccuracy: CLLocationAccuracy?
    private var lastFixAt: Date?
    #endif

    /// The recompute-on-fix hook (#455). Lock-guarded like the held fix: the camera sets it from the
    /// main actor, the delegate reads it on the location run loop. Never carries the coordinate value.
    private var coordinateUpdateHook: (@Sendable () -> Void)?
    /// Coalescing state for the recompute hook so a stream of coarse fixes does not spam `refreshRoster()`.
    /// We fire on the FIRST fix after arming, then throttle: only when the coordinate has moved MATERIALLY
    /// since the last notify, or at most once every `notifyThrottle` seconds. `nil` until the first fix.
    private var lastNotifiedCoordinate: GeoCoordinate?
    private var lastNotifiedAt: Date?
    /// At most one recompute per this interval (coalesces a burst of fixes that haven't moved much).
    private static let notifyThrottle: TimeInterval = 3
    /// "Moved materially" bar, in degrees — ~hundreds of metres, matching the coarse `kCLLocationAccuracyHundredMeters`
    /// fix. A jitter below this within the throttle window does not re-fire (a stationary photographer
    /// re-scopes once, not on every coarse sample).
    private static let materialMoveDegrees = 0.001
    /// Whether the recognition surface has ASKED to be updating (the camera is the active surface). Set
    /// by `startUpdating`, cleared by `stopUpdating`. Distinct from `isUpdating` (whether the manager is
    /// actually sampling) so that a `startUpdating` that arrived while authorization was still
    /// undetermined is REMEMBERED: when the When-In-Use grant lands, the delegate begins sampling
    /// immediately instead of waiting for an unrelated next refresh.
    private var wantsUpdates = false

    /// Privacy-safe logger: it records LIFECYCLE only (authorization state changes, start/stop) and
    /// NEVER a coordinate value — the location must not appear in any log (spec §5.3).
    private static let log = Logger(subsystem: "camera.myclick", category: "Location")

    override init() {
        self.manager = CLLocationManager()
        super.init()
        manager.delegate = self
        // ~10m, NOT ~100m. We test membership of a HOUSE-sized polygon (the starter premises is
        // 150m/side and admins shrink it tighter), so a ~100m fix routinely lands outside the fence
        // even when the device is physically inside — the point-in-polygon test then fail-closes to
        // out-of-premises and recognition never engages (issue #455). Ten-metre accuracy is the
        // right granularity for geofences this size. Sampling is foreground- and camera-active-only,
        // so the extra precision costs battery only while the camera is the active premises surface.
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    var isAuthorized: Bool {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: return true
        default: return false
        }
    }

    /// `true` when iOS "Precise Location" is OFF for this app (`reducedAccuracy`). A reduced fix is
    /// ~kilometre-scale and can never match a house-sized geofence, so the union surfaces a distinct
    /// honest banner rather than the generic out-of-premises copy. We try `requestTemporaryFullAccuracyAuthorization`
    /// in `startUpdating`; this stays `true` only if that one-off grant is declined or still pending.
    var hasReducedAccuracy: Bool {
        manager.accuracyAuthorization == .reducedAccuracy
    }

    func requestAuthorizationIfNeeded(hasPremisesGatedClick: Bool) {
        // The all-unrestricted user is NEVER prompted: no premises-gated Click ⇒ no location need.
        guard hasPremisesGatedClick else { return }
        guard !didRequestAuthorization else { return }
        // Only ask when the status is still undetermined; a prior decision is respected as-is.
        if manager.authorizationStatus == .notDetermined {
            didRequestAuthorization = true
            // When In Use ONLY — never Always; no background location (spec §5.2).
            manager.requestWhenInUseAuthorization()
        }
    }

    func startUpdating() {
        // Record the intent first: the recognition surface wants updates. Even if we cannot start yet
        // (authorization still undetermined), remembering this lets `locationManagerDidChangeAuthorization`
        // begin sampling the moment the grant lands.
        wantsUpdates = true
        guard !isUpdating, isAuthorized else { return }
        isUpdating = true
        manager.startUpdatingLocation()
        Self.log.info("location updates started (foreground, camera-active)")
        // Premises matching needs a fix tight enough for a house-sized geofence. If the user has
        // Precise Location OFF (reducedAccuracy), a one-off full-accuracy grant is the only way the
        // point-in-polygon test can ever succeed — request it now, scoped to the "PremisesRecognition"
        // purpose string (Info.plist NSLocationTemporaryUsageDescriptionDictionary). iOS shows the
        // prompt once; if the user declines, `hasReducedAccuracy` stays true and the union surfaces the
        // honest "Precise Location is off" banner. No coordinate is involved in this request.
        requestTemporaryFullAccuracyIfReduced()
    }

    /// Ask iOS for a one-off FULL-accuracy fix when the user has Precise Location off — the only path
    /// by which premises matching can succeed in that case. A no-op when accuracy is already full. The
    /// purpose key matches the Info.plist `NSLocationTemporaryUsageDescriptionDictionary` entry; iOS
    /// presents the purpose string and remembers the decision. Lifecycle-only logging — no coordinate.
    private func requestTemporaryFullAccuracyIfReduced() {
        guard manager.accuracyAuthorization == .reducedAccuracy else { return }
        Self.log.info("requesting temporary full accuracy for premises matching")
        // Completion is lifecycle-only: it never carries a coordinate, just whether the one-off grant
        // resolved. A granted full-accuracy authorization flips `accuracyAuthorization`, which fires
        // `locationManagerDidChangeAuthorization` — already wired to (re)start sampling — so the next
        // refresh re-scopes with a tight fix. A decline leaves `hasReducedAccuracy` true (honest banner).
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "PremisesRecognition") { error in
            if let error {
                Self.log.error("temporary full accuracy request failed: \(error.localizedDescription, privacy: .public)")
            } else {
                Self.log.info("temporary full accuracy request resolved")
            }
        }
    }

    func stopUpdating() {
        // The surface no longer wants updates; clear the intent so a late authorization grant does not
        // resurrect sampling after the camera is gone.
        wantsUpdates = false
        guard isUpdating else { return }
        isUpdating = false
        manager.stopUpdatingLocation()
        // Drop the held fix the instant we stop — nothing lingers after the recognition session. Reset
        // the coalescing state too, so re-arming fires the recompute hook on its FIRST fix again (#455).
        os_unfair_lock_lock(&lock)
        lastCoordinate = nil
        lastNotifiedCoordinate = nil
        lastNotifiedAt = nil
        #if MYCLICK_DEVELOPER
        lastFixAccuracy = nil
        lastFixAt = nil
        #endif
        os_unfair_lock_unlock(&lock)
        Self.log.info("location updates stopped; held fix cleared")
    }

    func currentCoordinate() -> GeoCoordinate? {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        return lastCoordinate
    }

    var onCoordinateUpdate: (@Sendable () -> Void)? {
        get { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return coordinateUpdateHook }
        set { os_unfair_lock_lock(&lock); coordinateUpdateHook = newValue; os_unfair_lock_unlock(&lock) }
    }

    #if MYCLICK_DEVELOPER
    /// DEV-ONLY snapshot of the live location lifecycle for the on-screen premises diagnostic — the
    /// raw chain state ("am I authorized? precise? armed? do I have a fix, how accurate, how old?")
    /// the gated viewfinder panel renders. Read-only: it samples the manager's authorization +
    /// accuracy and the lock-guarded last fix WITHOUT mutating anything (it never starts/stops
    /// updates). The coordinate it carries is shown transiently on Carl's own device only; it is
    /// NEVER logged/persisted/transmitted here (the value never leaves the device, spec §5.3).
    /// Compiled out of release.
    struct DiagnosticsSnapshot {
        let authorizationStatus: CLAuthorizationStatus
        let accuracyAuthorization: CLAccuracyAuthorization
        let isUpdating: Bool
        let wantsUpdates: Bool
        /// The last coarse fix, or `nil` when there is none yet (the panel shows "no fix").
        let coordinate: GeoCoordinate?
        /// The last fix's reported horizontal accuracy in metres, or `nil` when there is no fix.
        let horizontalAccuracy: CLLocationAccuracy?
        /// Seconds since the last fix arrived (computed against `now`), or `nil` when there is no fix.
        let fixAge: TimeInterval?
    }

    /// Sample the location chain for the dev diagnostic. `now` is injected so the caller's refresh
    /// tick controls the fix-age clock. Reads the authorization/accuracy off the manager (main run
    /// loop) and the last fix under the same lock the union reads — purely observational.
    func diagnosticsSnapshot(now: Date = Date()) -> DiagnosticsSnapshot {
        os_unfair_lock_lock(&lock)
        let coordinate = lastCoordinate
        let accuracy = lastFixAccuracy
        let at = lastFixAt
        let updating = isUpdating
        let wants = wantsUpdates
        os_unfair_lock_unlock(&lock)
        return DiagnosticsSnapshot(
            authorizationStatus: manager.authorizationStatus,
            accuracyAuthorization: manager.accuracyAuthorization,
            isUpdating: updating,
            wantsUpdates: wants,
            coordinate: coordinate,
            horizontalAccuracy: coordinate == nil ? nil : accuracy,
            fixAge: at.map { now.timeIntervalSince($0) })
    }
    #endif
}

extension CoreLocationProvider: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last else { return }
        let coordinate = GeoCoordinate(longitude: fix.coordinate.longitude,
                                       latitude: fix.coordinate.latitude)
        let now = Date()
        // Store the new fix and decide — UNDER THE LOCK — whether this fix should re-scope the union
        // (#455). Coalesce so a stream of coarse fixes can't spam `refreshRoster()`: fire on the FIRST
        // fix after arming, then only when the coordinate has moved materially OR the throttle window
        // has elapsed. The decision (a bare bool + the captured hook) is made here; the hook is invoked
        // AFTER releasing the lock so we never call out under it.
        os_unfair_lock_lock(&lock)
        lastCoordinate = coordinate
        #if MYCLICK_DEVELOPER
        // DEV-ONLY: stash the fix's accuracy + arrival instant for the on-screen diagnostic. Held in
        // memory only, never logged/persisted/transmitted (same contract as `lastCoordinate`).
        lastFixAccuracy = fix.horizontalAccuracy
        lastFixAt = now
        #endif
        let hook = coordinateUpdateHook
        let firstFix = lastNotifiedCoordinate == nil
        let movedMaterially: Bool = {
            guard let last = lastNotifiedCoordinate else { return true }
            return abs(coordinate.latitude - last.latitude) >= Self.materialMoveDegrees
                || abs(coordinate.longitude - last.longitude) >= Self.materialMoveDegrees
        }()
        let throttleElapsed: Bool = {
            guard let at = lastNotifiedAt else { return true }
            return now.timeIntervalSince(at) >= Self.notifyThrottle
        }()
        let shouldNotify = hook != nil && (firstFix || movedMaterially || throttleElapsed)
        if shouldNotify {
            lastNotifiedCoordinate = coordinate
            lastNotifiedAt = now
        }
        os_unfair_lock_unlock(&lock)
        // NEVER log the coordinate value (spec §5.3) — only that a fix arrived.
        Self.log.debug("coarse location fix updated")
        // The recompute edge: a bare "re-scope now" signal on the main actor, no coordinate value carried.
        if shouldNotify, let hook {
            DispatchQueue.main.async { hook() }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // A transient failure leaves the last fix as-is (or nil) — the union is already fail-closed
        // on a nil fix. Log the lifecycle, never a value.
        Self.log.error("location update failed: \(error.localizedDescription, privacy: .public)")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Self.log.info("location authorization changed to \(manager.authorizationStatus.rawValue, privacy: .public)")
        // If When-In-Use just landed while the recognition surface still wants updates (the camera is
        // active and a Click is premises-gated), begin sampling immediately — don't wait for an
        // unrelated next refresh. `startUpdating` is idempotent and re-checks `isAuthorized`/`isUpdating`.
        if isAuthorized, wantsUpdates, !isUpdating {
            startUpdating()
        }
    }
}
