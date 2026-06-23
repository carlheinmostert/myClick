import Foundation

/// The current-location seam the premises editor centres on (and the mint path seeds the starter
/// polygon from). A protocol so the editor is honest when location is unavailable — it still allows
/// search-and-draw, it just can't centre on "here" — and so a rig can inject a fixed coordinate
/// without a device fix. The coordinate is `GeoCoordinate` so it flows straight into `PremisesGeometry`
/// and never imports CoreLocation upward into the editor / pure layer.
///
/// This is deliberately NARROW: the editor only needs "where am I now, for centring the map" plus a
/// one-shot "ask for permission". It is NOT a second location stack — the production conformer
/// (`PremisesLocationProvider`) WRAPS the app's single existing on-device resolver (`Backend.location`,
/// a `CoreLocationProvider`/`LocationResolving`), so there is one `CLLocationManager` and one
/// `NSLocationWhenInUseUsageDescription` in the app, shared with the recognition union (CLAUDE.md:
/// reuse the existing location seam, don't duplicate it).
protocol PremisesLocationProviding: AnyObject {
    /// The last known coordinate, or `nil` if location is denied / not yet fixed (the editor falls
    /// back to a neutral region and search). On the simulator (no real GPS) this is `nil`, which is
    /// the expected sim behaviour — the editor opens on its neutral default and the admin searches.
    var currentCoordinate: GeoCoordinate? { get }
    /// Ask for when-in-use permission and begin a foreground fix (no-op if already decided / sampling).
    /// The editor calls this on appear. Idempotent.
    func requestWhenInUse()
    /// Stop sampling — the editor calls this when it disappears, so location isn't held after the
    /// editor is gone. Idempotent.
    func stopUpdating()
}

/// The production provider: a thin ADAPTER over the app's single existing on-device location resolver
/// (`LocationResolving`, default `Backend.location`). It does NOT construct its own `CLLocationManager`
/// — that would duplicate the location stack and force a second usage-description; instead it borrows
/// the same coarse fix the recognition union already maintains, so the editor's "centre on here" reuses
/// one permission and one manager.
///
/// The underlying resolver only samples while it has been asked to (`startUpdating`) and an entitled
/// premises-gated Click exists; the editor's `requestWhenInUse()` asks unconditionally (the admin IS
/// authoring premises — a premises-gated Click is exactly what they're making), then `startUpdating()`
/// so a fix arrives for centring. The coordinate never leaves the device (the resolver's contract).
final class PremisesLocationProvider: PremisesLocationProviding {
    private let resolver: LocationResolving

    /// Defaults to the app-wide shared resolver so the editor reuses the one location stack; injectable
    /// so a rig can pass a seeded `LocationResolving` (or the editor a `FixedPremisesLocation`) instead.
    init(resolver: LocationResolving = Backend.location) {
        self.resolver = resolver
    }

    var currentCoordinate: GeoCoordinate? { resolver.currentCoordinate() }

    func requestWhenInUse() {
        // The admin is authoring a premises-gated Click right now, so we DO want a fix: pass `true` so
        // the request actually fires (the union's all-unrestricted no-prompt guard doesn't apply here),
        // then begin sampling so a coarse fix lands for centring.
        resolver.requestAuthorizationIfNeeded(hasPremisesGatedClick: true)
        resolver.startUpdating()
    }

    func stopUpdating() {
        resolver.stopUpdating()
    }

    /// The coordinate the editor opens on: the current fix if we have one, else a neutral default so
    /// the map is never blank (the admin can search or pan from there). Pure — no side effects.
    func openingCentre(default fallback: GeoCoordinate) -> GeoCoordinate {
        currentCoordinate ?? fallback
    }
}

/// A fixed-coordinate provider for rigs / previews and the editor's neutral fallback: it reports a set
/// coordinate (or `nil`) and treats permission as already decided. No device, no `CLLocationManager` —
/// so the editor can mount camera-less in a DEBUG rig and a unit/preview path can assert the
/// centre-on-here vs fall-back-to-search decision without a real fix.
final class FixedPremisesLocation: PremisesLocationProviding {
    var currentCoordinate: GeoCoordinate?
    init(currentCoordinate: GeoCoordinate? = nil) { self.currentCoordinate = currentCoordinate }
    func requestWhenInUse() {}
    func stopUpdating() {}
}
