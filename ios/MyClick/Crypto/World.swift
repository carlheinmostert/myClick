import Foundation
import NotificationCryptoKit
import os

/// The deployment's world — the cryptographic security domain this install belongs to.
///
/// PROTOCOL.md §2 (canonical model) / §2.1 (the world in practice); ADR-0051.
///
/// ## Why this exists
///
/// `world_id` is the **outermost** field of every cryptographic context binding the protocol
/// defines — the device-key proof and sealed ledger envelope (§6.2), the Stream-epoch recipient
/// wrap (§6.2.2), the biometric group-key recipient wrap (§6.2.3), all three symmetric wrap
/// records (§6.9), and the Stream envelope salts and `AAD_base` (§11.2 / §11.2.1). Nothing in the
/// protocol derives a wrapping key without it.
///
/// It exists so that a key, row, publication or wrap minted in one deployment cannot authenticate
/// in another **even when the ids inside it collide** — and that collision case is the point, not
/// an edge case: restore a production dump into staging and every id collides by construction, so
/// id equality proves nothing and only the world separates them.
///
/// ## The two rules that matter
///
/// **Pin once, never re-pin.** The relay serves this value, and the relay is precisely the party
/// these bindings exist to distrust. The client reads it once at first successful bootstrap and
/// pins it. From then on a *different* answer is refused, never adopted. That bounds a malicious
/// or misconfigured relay to denial of service: it can stop this client working, it cannot silently
/// migrate it into another world. Silently re-pinning would be exactly that migration, which is why
/// ``resolve()`` throws ``WorldError/changed(pinned:served:)`` instead of overwriting.
///
/// **No world, no cryptography.** Because `world_id` is the first field of every context, a client
/// without one can encode no context and derive no wrapping key — so it can perform *no* protocol
/// cryptography at all, not a reduced subset. There is deliberately no default, no fallback
/// constant, no nil UUID and no zero sentinel here: a guessed world produces artifacts that are
/// individually well-formed and permanently unopenable, which is strictly worse than stopping.
/// ``requireCurrent()`` throws rather than substituting anything.
///
/// ## What this wires, and what it does not
///
/// The foundation slice made the value exist, obtainable and pinned. **AN6** then wired it into the
/// **Stream envelope** (§11.2 / §11.2.1): `WorldResolver` is constructed at `Backend`, resolved once at
/// launch, and injected into `SupabaseStreamRelayApiClient`, whose seal and open paths now bind
/// `requireCurrent()` instead of the retired `StreamEnvelopeCrypto` constant — on STAGING. Production
/// (Release) has no `world` row yet (migration 0091 unapplied there), so it deliberately keeps binding the
/// legacy `StreamEnvelopeCrypto.productionFallbackWorldID` until its own §11.2.1 rebootstrap; the repoint
/// therefore cannot break the live backend (`SupabaseStreamRelayApiClient.streamWorldID()`).
///
/// It still does **not** wire the value into the other six context bindings — the device-key proof and
/// sealed ledger envelope (§6.2), the Stream-epoch and group-key recipient wraps (§6.2.2 / §6.2.3), and
/// the three symmetric wrap records (§6.9) — whose records remain unmerged and unreviewed. See ADR-0051.

// MARK: - WorldApi seam

/// The narrow read surface the world resolver depends on — exactly the one RPC (`get_world_id`,
/// migration 0091) — so the resolver is unit-testable with a fake instead of a live
/// `SupabaseClient` (mirrors `ClicksReadApi` / `KeyDistributionApi`). `ApiClient` already
/// implements `getWorldID`, so the conformance adds nothing to its behaviour.
protocol WorldApi: Sendable {
    func getWorldID() async throws -> UUID
}

// MARK: - Errors

enum WorldError: Error, Equatable, CustomStringConvertible {
    /// No world has been pinned yet, so no context can be encoded and no wrapping key derived.
    /// Every protocol crypto path must refuse to proceed on this rather than substitute a value.
    case notResolved

    /// The relay served a world that differs from the pinned one. Three causes are possible and
    /// the client cannot tell them apart — the deployment was destructively rebootstrapped into a
    /// fresh world, this client is pointed at a different deployment than it bootstrapped against,
    /// or the relay is lying. They share one response, which is why the ambiguity is tolerable:
    /// stop, treat all local world-bound material as unreadable, and recover only by an explicit
    /// destructive reset. Never by re-pinning.
    case changed(pinned: UUID, served: UUID)

    var description: String {
        switch self {
        case .notResolved:
            return """
                World not resolved: this client has not pinned a world_id, so it cannot encode any \
                protocol context or derive any wrapping key. No cryptographic operation may proceed \
                (PROTOCOL.md §2.1, ADR-0051 §3.3).
                """
        case let .changed(pinned, served):
            return """
                World changed: pinned \(pinned) but the relay served \(served). Refusing to re-pin. \
                Every locally held key, wrap and cached publication belongs to the pinned world and \
                is now unreadable. Recovery is a destructive local reset and fresh bootstrap, never \
                a silent re-pin (PROTOCOL.md §2.1, ADR-0051 §3.3).
                """
        }
    }
}

// MARK: - Pin storage

/// Where the pinned world id lives across launches.
///
/// The value is **public, not secret** — it is bound into AAD in the clear and appears in the
/// §11.18 relay-visible metadata inventory — so it belongs in the non-sensitive store per the house
/// rule recorded in `PendingInviteStore` ("`AppSettings` uses `UserDefaults` for small non-sensitive
/// preferences; the Keychain is for anything sensitive"). It needs integrity and consistency, never
/// confidentiality.
protocol WorldPinStore: AnyObject, Sendable {
    func loadPin() -> UUID?
    func savePin(_ worldID: UUID)
    /// Clears the pin. Deliberately explicit and separately named — see
    /// ``WorldResolver/resetForDestructiveRebootstrap()``.
    func clearPin()
}

/// `UserDefaults`-backed pin, keyed by deployment.
///
/// **The key carries the deployment host on purpose.** `SupabaseConfig` selects staging or
/// production at compile time, so one build points at exactly one deployment and a single key would
/// work today. Keying by host anyway means that if a build ever *could* point at two deployments,
/// the two pins cannot share a slot and be mistaken for a world change. This is the cheap version of
/// a mistake that would otherwise present as ``WorldError/changed(pinned:served:)`` on every flip.
///
/// **The pin survives sign-out, deliberately.** It is scoped to the *deployment*, not to the
/// account: a device that signs into a different account on the same backend is still in the same
/// world, so clearing on sign-out would force a needless re-resolve and, worse, would make the pin
/// look account-derived to the next reader. ADR-0051 §7 records this as the explicit answer to the
/// sign-out question that the `PendingInviteStore` cross-account-leak lesson requires be answered
/// rather than defaulted.
final class UserDefaultsWorldPinStore: WorldPinStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, deploymentHost: String = SupabaseConfig.url.host ?? "unknown") {
        self.defaults = defaults
        self.key = "world.pinnedID.\(deploymentHost)"
    }

    func loadPin() -> UUID? {
        guard let raw = defaults.string(forKey: key) else { return nil }
        // A malformed stored value is treated as absent rather than repaired or defaulted: the
        // caller then fails closed on `.notResolved` and re-resolves from the relay, which is the
        // correct outcome. Silently coercing it would be inventing a world.
        return UUID(uuidString: raw)
    }

    func savePin(_ worldID: UUID) {
        defaults.set(worldID.uuidString, forKey: key)
    }

    func clearPin() {
        defaults.removeObject(forKey: key)
    }
}

// MARK: - Resolver

/// Resolves this deployment's world id once and pins it.
///
/// Thread-safe. ``requireCurrent()`` is deliberately **synchronous** so it can be called from the
/// synchronous context-derivation paths the seven bindings will use; only ``resolve()``, which
/// touches the network, is async.
final class WorldResolver: @unchecked Sendable {

    private let api: WorldApi
    private let store: WorldPinStore

    private let lock = NSLock()
    private var cached: UUID?

    private static let log = Logger(subsystem: "backend.myclick", category: "World")

    init(api: WorldApi, store: WorldPinStore = UserDefaultsWorldPinStore()) {
        self.api = api
        self.store = store
        self.cached = store.loadPin()
    }

    /// The pinned world, or `nil` if this client has not resolved one yet.
    ///
    /// Prefer ``requireCurrent()`` at crypto call sites — an optional invites a `?? someDefault`,
    /// and there is no correct default for this value.
    var current: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    /// The pinned world, or throws.
    ///
    /// This is what every protocol crypto path calls. It fails loud by design: a client that cannot
    /// determine its world must perform no cryptography at all rather than guess one
    /// (PROTOCOL.md §2.1, ADR-0051 §3.3).
    func requireCurrent() throws -> UUID {
        guard let id = current else { throw WorldError.notResolved }
        return id
    }

    /// Fetches the deployment's world from the relay and reconciles it with the pin.
    ///
    /// - First resolve: pins the served value and returns it.
    /// - Subsequent resolves: returns the pinned value when the relay agrees.
    /// - Disagreement: throws ``WorldError/changed(pinned:served:)`` and **leaves the pin intact**.
    ///
    /// Safe to call on every launch; it is idempotent when the relay is consistent.
    @discardableResult
    func resolve() async throws -> UUID {
        let served = try await api.getWorldID()

        lock.lock()
        defer { lock.unlock() }

        guard let pinned = cached else {
            store.savePin(served)
            cached = served
            Self.log.info("World pinned on first bootstrap: \(served.uuidString, privacy: .public)")
            return served
        }

        guard pinned == served else {
            // Deliberately not re-pinned. Adopting the new value here would be the silent
            // relay-driven world migration the pin exists to prevent (ADR-0051 §5).
            Self.log.error(
                "World mismatch: pinned \(pinned.uuidString, privacy: .public), relay served \(served.uuidString, privacy: .public). Refusing to re-pin."
            )
            throw WorldError.changed(pinned: pinned, served: served)
        }

        return pinned
    }

    /// Resolve-on-demand for the async crypto boundary (Stream seal/open), with transient-failure retry.
    ///
    /// ``requireCurrent()`` stays deliberately synchronous for the pure context-derivation call sites, but
    /// the async seal/open boundary can afford to *await* a resolve when the launch-time pin has not landed
    /// yet. That is exactly the fresh-install regression AN6 shipped: a client that publishes before the
    /// best-effort launch ``resolve()`` completed — or whose single launch resolve hit a transient
    /// `get_world_id` failure with no retry — reached the seal with `current == nil` and threw
    /// ``WorldError/notResolved``, aborting a publish that a working relay could have satisfied.
    ///
    /// Behaviour:
    /// - Already pinned: returns the pin immediately, no network round-trip (the common case, and the one
    ///   that also preserves cross-world safety — an existing pin is never re-resolved here).
    /// - Not pinned: calls ``resolve()`` to pin the served world, retrying up to `maxAttempts` times with a
    ///   short backoff so a *transient* `get_world_id` failure does not permanently wedge publishing for the
    ///   session (the next publish calls this again from scratch regardless).
    ///
    /// Fails loud ONLY on a genuine inability to obtain the world: after `maxAttempts` real network/RPC/
    /// unbootstrapped-DB failures, the last underlying error is rethrown. A ``WorldError/changed`` is never
    /// retried and never re-pinned — a served world that differs from the pin propagates immediately, so the
    /// cross-world guarantee is identical to ``resolve()``.
    @discardableResult
    func ensureResolved(maxAttempts: Int = 3) async throws -> UUID {
        if let pinned = current { return pinned }
        let attempts = max(1, maxAttempts)
        var lastError: Error = WorldError.notResolved
        for attempt in 1...attempts {
            do {
                return try await resolve()
            } catch let error as WorldError {
                // A changed world is a settled refusal, not a transient condition: do not retry, do not
                // re-pin — surface it so the caller fails closed exactly as `resolve()` would.
                if case .changed = error { throw error }
                lastError = error
            } catch {
                lastError = error
            }
            // Backoff before the next attempt (never after the last): 0.3s, 0.6s, …
            if attempt < attempts {
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 300_000_000)
            }
        }
        Self.log.error(
            "ensureResolved exhausted \(attempts) attempt(s) without a world: \(String(describing: lastError), privacy: .public)")
        throw lastError
    }

    /// Drops the pin so the next ``resolve()`` adopts whatever the relay serves.
    ///
    /// **This is the destructive path and it is named to be hard to reach by accident.** It is
    /// correct only as one step of the §11.2.1 rebootstrap, which first erases every world-bound
    /// artifact this client holds — cached keys, wraps, roster material, display caches, outbound
    /// records. Calling it without that erasure leaves material from the old world in place while
    /// the client adopts a new one, which is the corruption the pin exists to prevent, merely
    /// self-inflicted.
    func resetForDestructiveRebootstrap() {
        lock.lock()
        defer { lock.unlock() }
        store.clearPin()
        cached = nil
        Self.log.error("World pin cleared for destructive rebootstrap (PROTOCOL.md §11.2.1).")
    }
}

// MARK: - The world Stream crypto binds

/// The ONE place that decides which world a Stream seal or envelope open binds, so the paths that must agree
/// cannot drift apart. Three do: the relay client's seal/open (`SupabaseStreamRelayApiClient.streamWorldID`),
/// the in-app poke prefetch, and the world stamped into the NSE key cache (`NotifCacheEntry.worldID`) that the
/// Notification Service Extension later enforces. If any of those bound a different value from the seal, every
/// affected open would fail closed with `worldMismatch` — correct, but silently and for the wrong reason.
///
/// **STAGING (Debug / `MYCLICK_STAGING`):** the resolver-pinned deployment world (migration 0091's
/// `get_world_id`). **PRODUCTION (Release):** the legacy `StreamEnvelopeCrypto.productionFallbackWorldID`,
/// because production has no `world` row yet and a resolve there could never succeed — the guardrail that
/// keeps a Release build byte-identical to every prior one until production's own §11.2.1 rebootstrap. The
/// `#if` is deliberate (not a runtime staging check) so the fallback is compiled OUT of staging builds.
enum StreamCryptoWorld {

    /// Resolve-on-demand, for async call sites. Fails loud when the world genuinely cannot be obtained —
    /// never substitutes a value (PROTOCOL §2.1: no world, no cryptography).
    static func resolved(_ resolver: WorldResolver = Backend.worldResolver) async throws -> UUID {
        #if DEBUG || MYCLICK_STAGING
        return try await resolver.ensureResolved()
        #else
        return StreamEnvelopeCrypto.productionFallbackWorldID
        #endif
    }

    /// The already-pinned world, or `nil` — no network, for synchronous call sites. `nil` means "not pinned
    /// yet", and the caller must treat that as an absent value rather than defaulting one.
    static func pinned(_ resolver: WorldResolver = Backend.worldResolver) -> UUID? {
        #if DEBUG || MYCLICK_STAGING
        return resolver.current
        #else
        return StreamEnvelopeCrypto.productionFallbackWorldID
        #endif
    }
}
