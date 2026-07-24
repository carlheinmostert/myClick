import XCTest
@testable import MyClick

/// Tests for `WorldResolver` — resolving this deployment's `world_id` once and pinning it.
/// PROTOCOL.md §2 / §2.1; ADR-0051.
///
/// The properties worth testing here are not "can it fetch a UUID". They are the two rules the
/// seven context bindings rest on:
///
///   * **Pin once, never re-pin.** A relay that changes its answer must be refused, not followed.
///     Following it is a silent world migration, and the client would then mint artifacts under a
///     world it did not choose while still holding material from the world it did.
///   * **No world, no cryptography.** A client that cannot determine its world must fail rather
///     than substitute anything, because a guessed world yields well-formed, permanently
///     unopenable artifacts — a failure that surfaces later and elsewhere.
final class WorldResolverTests: XCTestCase {

    // MARK: - Doubles

    private final class FakeWorldApi: WorldApi, @unchecked Sendable {
        var result: Result<UUID, Error>
        private(set) var callCount = 0

        init(serving worldID: UUID) { self.result = .success(worldID) }

        func getWorldID() async throws -> UUID {
            callCount += 1
            return try result.get()
        }
    }

    private final class InMemoryPinStore: WorldPinStore, @unchecked Sendable {
        private(set) var pin: UUID?
        private(set) var saveCount = 0
        private(set) var clearCount = 0

        init(pin: UUID? = nil) { self.pin = pin }

        func loadPin() -> UUID? { pin }
        func savePin(_ worldID: UUID) { pin = worldID; saveCount += 1 }
        func clearPin() { pin = nil; clearCount += 1 }
    }

    private struct TransportFailure: Error {}

    private let worldA = UUID(uuidString: "1b4e28ba-2fa1-4d3f-b3f5-4c2a1e0d9a7c")!
    private let worldB = UUID(uuidString: "6ba7b810-9dad-4d1e-80b4-00c04fd430c8")!

    // MARK: - First resolve pins

    func test_firstResolve_pinsAndReturnsTheServedWorld() async throws {
        let api = FakeWorldApi(serving: worldA)
        let store = InMemoryPinStore()
        let resolver = WorldResolver(api: api, store: store)

        let resolved = try await resolver.resolve()

        XCTAssertEqual(resolved, worldA)
        XCTAssertEqual(store.pin, worldA)
        XCTAssertEqual(resolver.current, worldA)
    }

    func test_repeatedResolve_withAgreeingRelay_isStableAndDoesNotRepin() async throws {
        let api = FakeWorldApi(serving: worldA)
        let store = InMemoryPinStore()
        let resolver = WorldResolver(api: api, store: store)

        _ = try await resolver.resolve()
        let second = try await resolver.resolve()

        XCTAssertEqual(second, worldA)
        // Pinned exactly once. A resolver that re-saved on every agreeing call would be harmless
        // here but would mean the pin is being written on a path that also runs when the relay
        // disagrees — the property under test is that saving happens only on first resolve.
        XCTAssertEqual(store.saveCount, 1)
    }

    // MARK: - The rule that matters: a changed world is refused, never adopted

    func test_resolve_whenRelayServesADifferentWorld_throwsAndLeavesThePinIntact() async throws {
        let api = FakeWorldApi(serving: worldA)
        let store = InMemoryPinStore()
        let resolver = WorldResolver(api: api, store: store)
        _ = try await resolver.resolve()

        api.result = .success(worldB)

        do {
            _ = try await resolver.resolve()
            XCTFail("expected WorldError.changed; the relay served a different world and it was accepted")
        } catch let error as WorldError {
            XCTAssertEqual(error, .changed(pinned: worldA, served: worldB))
        }

        // The pin is untouched, and the resolver still reports the world it originally chose.
        // This is the whole point: the relay can deny service, it cannot migrate this client.
        XCTAssertEqual(store.pin, worldA)
        XCTAssertEqual(store.saveCount, 1)
        XCTAssertEqual(resolver.current, worldA)
        XCTAssertEqual(try resolver.requireCurrent(), worldA)
    }

    func test_resolve_afterAMismatch_stillRefusesWhenTheRelayKeepsServingTheNewWorld() async throws {
        let api = FakeWorldApi(serving: worldA)
        let store = InMemoryPinStore()
        let resolver = WorldResolver(api: api, store: store)
        _ = try await resolver.resolve()

        api.result = .success(worldB)

        // Persistence must not wear the pin down: repeating the wrong answer is exactly what a
        // misconfigured or malicious relay would do.
        for _ in 0..<3 {
            do {
                _ = try await resolver.resolve()
                XCTFail("expected WorldError.changed on every attempt")
            } catch let error as WorldError {
                XCTAssertEqual(error, .changed(pinned: worldA, served: worldB))
            }
        }

        XCTAssertEqual(store.pin, worldA)
        XCTAssertEqual(store.clearCount, 0)
    }

    // MARK: - No world, no cryptography

    func test_requireCurrent_beforeAnyResolve_throwsNotResolved() {
        let resolver = WorldResolver(api: FakeWorldApi(serving: worldA), store: InMemoryPinStore())

        XCTAssertNil(resolver.current)
        XCTAssertThrowsError(try resolver.requireCurrent()) { error in
            XCTAssertEqual(error as? WorldError, .notResolved)
        }
    }

    func test_requireCurrent_afterAFailedResolve_stillThrowsRatherThanSubstituting() async {
        let api = FakeWorldApi(serving: worldA)
        api.result = .failure(TransportFailure())
        let resolver = WorldResolver(api: api, store: InMemoryPinStore())

        do {
            _ = try await resolver.resolve()
            XCTFail("expected the transport failure to propagate")
        } catch is TransportFailure {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        // The crypto layer's gate: nothing was invented to stand in for the world.
        XCTAssertThrowsError(try resolver.requireCurrent()) { error in
            XCTAssertEqual(error as? WorldError, .notResolved)
        }
    }

    // MARK: - The pin survives relaunch

    func test_aFreshResolver_adoptsThePinAlreadyInTheStore() throws {
        let store = InMemoryPinStore(pin: worldA)

        // No resolve() call — this models a cold launch, where the crypto layer may need the world
        // before any network round-trip has happened.
        let resolver = WorldResolver(api: FakeWorldApi(serving: worldB), store: store)

        XCTAssertEqual(resolver.current, worldA)
        XCTAssertEqual(try resolver.requireCurrent(), worldA)
    }

    // MARK: - The destructive path exists, is explicit, and works

    func test_resetForDestructiveRebootstrap_clearsThePinSoTheNextResolveAdoptsTheNewWorld() async throws {
        let api = FakeWorldApi(serving: worldA)
        let store = InMemoryPinStore()
        let resolver = WorldResolver(api: api, store: store)
        _ = try await resolver.resolve()

        resolver.resetForDestructiveRebootstrap()

        XCTAssertNil(store.pin)
        XCTAssertNil(resolver.current)
        XCTAssertThrowsError(try resolver.requireCurrent())

        api.result = .success(worldB)
        let rebootstrapped = try await resolver.resolve()

        XCTAssertEqual(rebootstrapped, worldB)
        XCTAssertEqual(store.pin, worldB)
    }

    // MARK: - UserDefaults-backed store

    func test_userDefaultsStore_roundTripsAndScopesTheKeyByDeployment() throws {
        let suite = "WorldResolverTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let staging = UserDefaultsWorldPinStore(defaults: defaults, deploymentHost: "staging.example.co")
        let production = UserDefaultsWorldPinStore(defaults: defaults, deploymentHost: "production.example.co")

        staging.savePin(worldA)
        production.savePin(worldB)

        // Two deployments, two pins, no collision. If they shared a slot, flipping between them
        // would surface as WorldError.changed on every launch rather than as two settled worlds.
        XCTAssertEqual(staging.loadPin(), worldA)
        XCTAssertEqual(production.loadPin(), worldB)

        staging.clearPin()
        XCTAssertNil(staging.loadPin())
        XCTAssertEqual(production.loadPin(), worldB, "clearing one deployment's pin must not touch another's")
    }

    func test_userDefaultsStore_treatsAMalformedStoredValueAsAbsent() throws {
        let suite = "WorldResolverTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("not-a-uuid", forKey: "world.pinnedID.example.co")
        let store = UserDefaultsWorldPinStore(defaults: defaults, deploymentHost: "example.co")

        // Absent, not repaired and not defaulted. The caller then fails closed on `.notResolved`
        // and re-resolves from the relay, which is correct; coercing it would be inventing a world.
        XCTAssertNil(store.loadPin())

        let resolver = WorldResolver(api: FakeWorldApi(serving: worldA), store: store)
        XCTAssertThrowsError(try resolver.requireCurrent()) { error in
            XCTAssertEqual(error as? WorldError, .notResolved)
        }
    }

    // MARK: - ensureResolved — resolve-on-demand at the async seal/open boundary (AN6 regression fix)
    //
    // The seal and open paths are async, so they await `ensureResolved()` instead of failing loud on a
    // launch seam that had not fired. The properties that matter: it pins on demand when the launch resolve
    // had not landed (the fresh-install regression), it fails loud ONLY on a genuine inability to obtain the
    // world, a transient failure self-heals via retry, and it NEVER re-pins a changed world.

    /// Fails its first `failuresBeforeSuccess` calls, then serves `worldID`. Models a relay whose
    /// `get_world_id` is transiently unavailable at launch but recovers by the time the user publishes.
    private final class FlakyWorldApi: WorldApi, @unchecked Sendable {
        private let worldID: UUID
        private var remainingFailures: Int
        private(set) var callCount = 0

        init(serving worldID: UUID, failuresBeforeSuccess: Int) {
            self.worldID = worldID
            self.remainingFailures = failuresBeforeSuccess
        }

        func getWorldID() async throws -> UUID {
            callCount += 1
            if remainingFailures > 0 {
                remainingFailures -= 1
                throw TransportFailure()
            }
            return worldID
        }
    }

    func test_ensureResolved_whenNotYetPinned_resolvesAndPins() async throws {
        // The seal reached the boundary before the launch resolve landed. ensureResolved pins on demand,
        // so the publish proceeds (resolves then seals, no throw) instead of aborting on `.notResolved`.
        let api = FakeWorldApi(serving: worldA)
        let store = InMemoryPinStore()
        let resolver = WorldResolver(api: api, store: store)

        XCTAssertNil(resolver.current, "precondition: no launch-time pin")
        let resolved = try await resolver.ensureResolved()

        XCTAssertEqual(resolved, worldA)
        XCTAssertEqual(store.pin, worldA)
        XCTAssertEqual(resolver.current, worldA)
        XCTAssertEqual(api.callCount, 1)
    }

    func test_ensureResolved_whenAlreadyPinned_returnsPinWithoutHittingTheRelay() async throws {
        // The common case: the launch resolve already pinned. The seal must not pay a round-trip, and must
        // not give the relay a chance to serve anything else.
        let api = FakeWorldApi(serving: worldA)
        let resolver = WorldResolver(api: api, store: InMemoryPinStore(pin: worldA))

        let resolved = try await resolver.ensureResolved()

        XCTAssertEqual(resolved, worldA)
        XCTAssertEqual(api.callCount, 0, "an already-pinned world must be returned without a relay call")
    }

    func test_ensureResolved_whenGetWorldIDGenuinelyFails_throwsAfterRetriesAndInventsNothing() async {
        // A genuine, persistent `get_world_id` failure (network/RPC/unbootstrapped DB) must fail loud: the
        // publish surfaces an error, never a silent success, and nothing is substituted for the world.
        let api = FakeWorldApi(serving: worldA)
        api.result = .failure(TransportFailure())
        let store = InMemoryPinStore()
        let resolver = WorldResolver(api: api, store: store)

        do {
            _ = try await resolver.ensureResolved(maxAttempts: 3)
            XCTFail("expected ensureResolved to fail loud when the world genuinely cannot be obtained")
        } catch is TransportFailure {
            // expected — the real underlying failure is surfaced, not masked as a success
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        XCTAssertEqual(api.callCount, 3, "a persistent failure must be retried up to maxAttempts")
        XCTAssertNil(store.pin, "nothing pinned")
        XCTAssertNil(resolver.current)
        XCTAssertThrowsError(try resolver.requireCurrent()) { error in
            XCTAssertEqual(error as? WorldError, .notResolved)
        }
    }

    func test_ensureResolved_retriesATransientFailureThenSucceeds() async throws {
        // A transient failure must not permanently wedge publishing for the session: two failures then a
        // success still pins the world.
        let api = FlakyWorldApi(serving: worldA, failuresBeforeSuccess: 2)
        let store = InMemoryPinStore()
        let resolver = WorldResolver(api: api, store: store)

        let resolved = try await resolver.ensureResolved(maxAttempts: 3)

        XCTAssertEqual(resolved, worldA)
        XCTAssertEqual(store.pin, worldA)
        XCTAssertEqual(api.callCount, 3, "failed twice, succeeded on the third attempt")
    }

    func test_ensureResolved_neverAdoptsAChangedWorld() async throws {
        // Cross-world safety is unchanged: with a world already pinned, a relay that would serve a DIFFERENT
        // world is never consulted and never re-pins. The fast path returns the pin.
        let api = FakeWorldApi(serving: worldB)
        let store = InMemoryPinStore(pin: worldA)
        let resolver = WorldResolver(api: api, store: store)

        let resolved = try await resolver.ensureResolved()

        XCTAssertEqual(resolved, worldA, "the pinned world wins; the relay's different answer is never adopted")
        XCTAssertEqual(store.pin, worldA)
        XCTAssertEqual(store.saveCount, 0)
        XCTAssertEqual(api.callCount, 0)
    }

    // MARK: - Error surface

    func test_worldErrorDescriptions_nameTheValuesAndTheRefusal() {
        XCTAssertTrue(WorldError.notResolved.description.contains("has not pinned"))

        let changed = WorldError.changed(pinned: worldA, served: worldB).description
        XCTAssertTrue(changed.contains(worldA.uuidString))
        XCTAssertTrue(changed.contains(worldB.uuidString))
        XCTAssertTrue(changed.contains("Refusing to re-pin"))
    }
}
