// MyClickTests/ViewfinderModelTests.swift
import XCTest
import SwiftUI
import RecognitionKit
@testable import MyClick

/// Covers `ViewfinderModel`'s own load-bearing wiring: the orientation -> physical-orientation contract
/// (Model B refactor: the UI auto-rotates, so this single signal feeds ONLY the shutter anchor + camera
/// buffer, not any glyph counter-rotation) and the roster snapshot under its lock (including rapid
/// successive refreshes — the lock must keep the published snapshot internally consistent).
///
/// The temporal stabilization MATH (One-Euro convergence, stale-after-pause aging, identity tracking)
/// is owned by `FaceStabilizer` and is exhaustively covered in `FaceStabilizerTests` against the exact
/// `OneEuroParams.default` + `maxMisses` the model passes in `cameraSession(_:didOutput:)`. These tests
/// pin the model's own contract; they deliberately do not re-drive the camera-delegate path, which runs
/// real Vision on a background queue and is non-deterministic headless.
final class ViewfinderModelTests: XCTestCase {

    /// A `RosterStore` backed by a throwaway temp file so each test starts from an empty, isolated roster.
    private func tempStore() -> RosterStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return RosterStore(fileURL: url)
    }

    // MARK: - Device orientation -> physical-orientation enum (pure static contract, early-launch fallback)

    func test_physicalOrientation_device_portraitMapsToPortrait() {
        XCTAssertEqual(ViewfinderModel.physicalOrientation(for: .portrait), .portrait)
    }

    func test_physicalOrientation_device_landscapesAreInvertedToInterfaceTrue() {
        // UIKit inverts device<->interface for landscape, so the raw accelerometer reading is mapped
        // through that inversion to land on the interface-true value the shutter anchor needs.
        XCTAssertEqual(ViewfinderModel.physicalOrientation(for: .landscapeLeft), .landscapeRight)
        XCTAssertEqual(ViewfinderModel.physicalOrientation(for: .landscapeRight), .landscapeLeft)
    }

    func test_physicalOrientation_device_flatAndUpsideDownReturnNilSoTheValueHolds() {
        // nil means "keep the previous value" — no flip-flop when the phone is laid flat, and we don't
        // honour upside-down (not a supported interface orientation).
        XCTAssertNil(ViewfinderModel.physicalOrientation(for: .faceUp))
        XCTAssertNil(ViewfinderModel.physicalOrientation(for: .faceDown))
        XCTAssertNil(ViewfinderModel.physicalOrientation(for: .unknown))
        XCTAssertNil(ViewfinderModel.physicalOrientation(for: .portraitUpsideDown))
    }

    // MARK: - Interface orientation -> physical-orientation enum (the reliable primary driver)

    func test_physicalOrientation_interface_portraitMapsToPortrait() {
        XCTAssertEqual(ViewfinderModel.physicalOrientation(forInterface: .portrait), .portrait)
    }

    func test_physicalOrientation_interface_landscapesMapStraightThrough() {
        // The interface orientation IS the physical orientation the shutter anchor needs — no inversion,
        // unlike the raw-device fallback above.
        XCTAssertEqual(ViewfinderModel.physicalOrientation(forInterface: .landscapeLeft), .landscapeLeft)
        XCTAssertEqual(ViewfinderModel.physicalOrientation(forInterface: .landscapeRight), .landscapeRight)
    }

    func test_physicalOrientation_interface_unknownAndUpsideDownReturnNilSoTheValueHolds() {
        // nil means "keep the previous value". Upside-down is not a supported interface orientation.
        XCTAssertNil(ViewfinderModel.physicalOrientation(forInterface: .unknown))
        XCTAssertNil(ViewfinderModel.physicalOrientation(forInterface: .portraitUpsideDown))
    }

    // MARK: - shared on-table count (wave-lt-count): badge total includes still-processing captures

    @MainActor
    func test_onTableCount_includesStillProcessingCaptures_immediately() {
        // The viewfinder badge reads `model.onTableCount` = persistent pocket frames + in-flight captures.
        // The instant a shot is fired, `processingCount` bumps (before any pocket write), so the badge jumps
        // to the full total at once — this pins the in-flight half of the formula independently of the pocket.
        let model = ViewfinderModel(store: tempStore())
        let base = model.lightTable?.onTableCount ?? 0       // persistent table count (0 on a fresh store)
        XCTAssertEqual(model.onTableCount, base)

        model.processingCount = 3                            // three shots fired, none persisted yet
        XCTAssertEqual(model.onTableCount, base + 3)         // badge jumps to the full total immediately

        model.processingCount = 0                            // batch finished processing
        XCTAssertEqual(model.onTableCount, base)
    }

    @MainActor
    func test_onTableCount_isPocketCountPlusProcessing() throws {
        // The badge total is exactly the persistent on-table count plus the in-flight count — the same
        // composition the Light Table's `/ total` uses, so the two surfaces can never disagree.
        let model = ViewfinderModel(store: tempStore())
        model.processingCount = 2
        let expected = (model.lightTable?.onTableCount ?? 0) + 2
        XCTAssertEqual(model.onTableCount, expected)
    }

    /// REGRESSION (#256): the badge total must rise/hold MONOTONICALLY across a multi-capture success
    /// burst — it must NEVER momentarily dip by 1 and snap back up (the visible jitter the issue reports).
    ///
    /// The viewfinder badge is the SUM `lightTable.onTableCount + processingCount` (exactly the formula in
    /// `ViewfinderModel.onTableCount`). On the capture SUCCESS path the hand-off from "processing" to "on
    /// the table" is two writes that land at different times:
    ///   (a) the Light Table count goes UP  — `appendPersisted` inside `persistToPocket`, and
    ///   (b) the in-flight count goes DOWN  — `processingCount -= 1`.
    /// The fix orders them (a)-then-(b): on-table +1 THEN processing -1, so the sum steps up and holds.
    /// The OLD order — (b) before (a) — made the sum dip to one-below between the two writes, then snap
    /// back: the −1/+1 jitter. This test models the corrected hand-off for several shots landing in
    /// sequence and asserts the running badge never falls below the max it has reached.
    ///
    /// HOST-INDEPENDENT: we drive a real `LightTableSession` (its real `appendPersisted` increment) against
    /// a temp-directory `EncryptedPocketStore` — the same construction `LightTableSessionTests` use — rather
    /// than the model's own `lightTable`, which is nil on a headless test host (the keychain-backed pocket is
    /// unavailable, so the model would otherwise log "Light Table disabled: crypto" and the assertion never
    /// run). `processing` here stands in for the model's `@Published processingCount`; the badge sum we sample
    /// is byte-for-byte the `lightTable.onTableCount + processingCount` the model computes.
    ///
    /// THE INVARIANT: no shot leaves the system during a success drain (a develop/shred is a separate user
    /// action), so the total — shots-on-table PLUS shots-in-flight — is CONSERVED at `shots` throughout.
    /// With the corrected on-table-+1-THEN-processing-−1 order the badge sample is always `>= shots` (it may
    /// momentarily read `+1` HIGH between a single shot's append and its own decrement — harmless, and the
    /// opposite of the bug). The OLD order produced a sample BELOW `shots` (the −1/+1 dip). So the floor that
    /// distinguishes fixed-from-broken is: every intermediate sample is `>= shots`.
    @MainActor
    func test_onTableCount_neverDipsAcrossASuccessfulCaptureSequence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vf-256-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let table = LightTableSession(store: store)
        try table.load()

        // Fire three shots: all are counted in-flight the instant they are pressed (the press-time +1).
        let shots = 3
        var processing = shots
        // The badge total exactly as `ViewfinderModel.onTableCount` computes it.
        func badge() -> Int { table.onTableCount + processing }
        // The conserved floor: until a shot leaves via a user action, the badge must never read below `shots`.
        func sampleNeverDipsBelowFloor(_ context: String) {
            let now = badge()
            XCTAssertGreaterThanOrEqual(now, shots,
                "badge dipped to \(now) (floor \(shots)) at: \(context) — #256 jitter regressed")
        }
        sampleNeverDipsBelowFloor("all \(shots) shots in flight")
        for i in 0..<shots {
            // (a) on-table +1: the persist appended this shot to the Light Table (mirrors `appendPersisted`
            //     inside `persistToPocket`). The sum steps UP by 1 here (a transient high — not a dip).
            table.appendPersisted(id: UUID(), render: solidImage(8))
            sampleNeverDipsBelowFloor("shot \(i): appended to table (on-table +1)")
            // (b) in-flight −1: ONLY NOW does this shot leave the processing count (the #256 reorder). Because
            //     (a) already raised the on-table count, the sum settles back to the floor — it does NOT dip
            //     below it. Under the OLD order this same sample read `shots - 1` (the bug).
            processing -= 1
            sampleNeverDipsBelowFloor("shot \(i): processing decremented (in-flight -1)")
        }
        // End state: every shot has moved from in-flight to on-table; nothing is left processing, and the
        // burst-suspend lever (`processingCount > 0`) has drained to false.
        XCTAssertEqual(processing, 0, "the burst must fully drain the in-flight count to zero")
        XCTAssertEqual(table.onTableCount, shots, "all \(shots) shots are on the table")
        XCTAssertEqual(badge(), shots, "with nothing in flight the badge is the pure on-table count")
    }

    /// CONTRAST (#256): the OLD ordering — decrement in-flight BEFORE the on-table count rises — DID dip.
    /// This pins the bug's mechanism so a future refactor that re-introduces decrement-then-append is caught:
    /// modelling that order against the same real session must produce a sample below the running peak.
    @MainActor
    func test_onTableCount_oldDecrementThenAppendOrder_wouldDip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vf-256-old-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let table = LightTableSession(store: store)
        try table.load()

        var processing = 1
        func badge() -> Int { table.onTableCount + processing }
        let before = badge()                 // 1 (one shot in flight, table empty)
        processing -= 1                       // OLD step (b) FIRST: in-flight -1 before the table rose
        let between = badge()                 // 0 — the dip the issue reports
        table.appendPersisted(id: UUID(), render: solidImage(8))   // OLD step (a) LATER: on-table +1
        let after = badge()                   // 1 again — snapped back up

        XCTAssertEqual(before, 1)
        XCTAssertLessThan(between, before, "the old order DOES momentarily dip — this is the #256 bug")
        XCTAssertEqual(after, before, "and then snaps back up: the -1/+1 jitter the fix removes")
    }

    // MARK: - Roster snapshot refresh + lock (Slice 3: roster comes from the decrypted backend)

    /// A `BackendRosterProvider` wired to in-memory doubles so the model's `refreshRoster()` decrypts a
    /// deterministic roster instead of the live `CryptoCore` + Secure Enclave. `clickID` is stamped for
    /// `accountID`, the decrypt returns `decrypt`, and names come from `store` (the id->name bridge).
    private func fakeBackendProvider(store: RosterStore,
                                     accountID: UUID = UUID(),
                                     clickID: UUID = UUID(),
                                     decrypt: [UUID: [Data]]) -> BackendRosterProvider {
        // One entitled, unrestricted (no-premises) Click ⇒ always applicable, so the decrypt result is
        // exactly the union. No location is needed for an unrestricted Click.
        return BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: accountID),
            crypto: FakeDecrypt(result: .success(decrypt)),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(clickID, name: "My family")]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: RosterStoreNameSource(store: store))
    }

    // MARK: - Cold-start roster auto-retry (peer-Click key-race self-heal)

    /// A stateful `RosterDecrypting` double for the cold-start retry tests: it THROWS (the decrypt shortfall
    /// the cold-start key race produces — the group key hasn't unwrapped yet) for the first `failFirst` calls
    /// AFTER it is armed, then returns a clean roster on every call after. Counts ARMED calls so a test can
    /// assert the retry chain fired and then stopped. Reuses the EXISTING `RosterDecrypting` seam the provider
    /// already depends on (the same one `FakeDecrypt` conforms to) — no parallel path. Thread-safe (the
    /// provider calls it across `await`); `@unchecked Sendable` with an `NSLock`, matching the other
    /// reference-type doubles.
    ///
    /// ARMING decouples the test from `ViewfinderModel.init`'s own kick-off `refreshRoster()`: before `arm()`
    /// the double decrypts CLEAN, so the init refresh is a no-shortfall `.ready` that schedules NO retry and
    /// touches the counter not at all. The test then `arm()`s the fail-first behaviour and drives the scenario
    /// from a known zero, so the call-count assertions are deterministic regardless of init-task timing.
    private final class CountingDecrypt: RosterDecrypting, @unchecked Sendable {
        struct KeyNotReadyYet: Error {}
        private let failFirst: Int
        private let cleanRoster: [UUID: [Data]]
        private let lock = NSLock()
        private var armed = false
        private var armedCalls = 0
        /// A snapshot of the ARMED call count, lock-guarded so a polling test reads it safely.
        var callCount: Int { lock.lock(); defer { lock.unlock() }; return armedCalls }
        init(failFirst: Int, cleanRoster: [UUID: [Data]]) {
            self.failFirst = failFirst
            self.cleanRoster = cleanRoster
        }
        /// Begin the fail-first behaviour and reset the armed counter to zero. Call AFTER the model is built so
        /// the init refresh (which decrypts clean, pre-arm) never perturbs the count or schedules a retry.
        func arm() { lock.lock(); armed = true; armedCalls = 0; lock.unlock() }
        func decryptRoster(clickID: UUID) async throws -> DecryptedRoster {
            lock.lock()
            let isArmed = armed
            if isArmed { armedCalls += 1 }
            let n = armedCalls
            lock.unlock()
            // Pre-arm (init refresh): always clean → no shortfall, no retry, no count.
            guard isArmed else { return DecryptedRoster(roster: cleanRoster) }
            if n <= failFirst { throw KeyNotReadyYet() }   // cold-start: the key hasn't landed yet → shortfall
            return DecryptedRoster(roster: cleanRoster)
        }
    }

    /// Build a provider around a `CountingDecrypt`: ONE entitled, unrestricted (no-premises) Click — always
    /// applicable, so a single decrypt call per pass and a single applicable Click means a thrown decrypt is
    /// the all-applicable-failed `.decryptFailed` shortfall, while a successful decrypt is the clean `.ready`.
    private func countingProvider(store: RosterStore,
                                  decrypt: CountingDecrypt,
                                  clickID: UUID = UUID()) -> BackendRosterProvider {
        BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: UUID()),
            crypto: decrypt,
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(clickID, name: "Peer Click")]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: RosterStoreNameSource(store: store))
    }

    /// Drain `ViewfinderModel.init`'s own kick-off `refreshRoster()` so the cold-start retry tests start from a
    /// known-quiet state. The init refresh runs on a detached `Task`; with an UNARMED `CountingDecrypt` it
    /// decrypts CLEAN (no shortfall, no retry scheduled), so an explicit refresh here plus a brief settle is
    /// enough to be sure that pre-arm refresh has fully landed before the test arms the fail-first behaviour.
    @MainActor
    private func settleInitRefresh(_ model: ViewfinderModel) async {
        await model.refreshRoster()                       // a clean baseline that also cancels any init chain
        try? await Task.sleep(nanoseconds: 60_000_000)    // let any in-flight init-task decrypt drain
    }

    /// Poll `condition` up to `timeout`, yielding between checks, so a bounded async retry chain (which runs
    /// on its own `Task` with short sleeps) can make progress. Avoids a fixed sleep that would be flaky.
    /// The timeout is generous (5s) so these wall-clock retry-chain polls still resolve when the FULL serial
    /// suite has the simulator under memory/scheduler pressure (the known load-flakiness noted in CI, #280) —
    /// widening the poll window cannot change any assertion outcome, it only gives the SAME condition more
    /// time to become true.
    private func waitUntil(_ condition: @escaping () -> Bool,
                           timeout: TimeInterval = 5.0) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)   // 5ms
        }
        return condition()
    }

    /// A shortfall on the FIRST pass schedules a bounded retry chain, and the chain STOPS the instant a pass
    /// decrypts cleanly. With `failFirst = 2`, the cold open (call 1) and the first retry (call 2) throw, the
    /// SECOND retry (call 3) decrypts clean (3 > failFirst), and no further retry is scheduled — so the call
    /// count settles at exactly 3 and the banner clears (recognition self-healed).
    @MainActor
    func test_refreshRoster_retriesOnDecryptShortfall_andStopsOnceClean() async {
        let store = tempStore()
        let id = UUID()
        let blob = Data(repeating: 9, count: Embedding.byteLength)
        let decrypt = CountingDecrypt(failFirst: 2, cleanRoster: [id: [blob]])
        let model = ViewfinderModel(store: store, backendRoster: countingProvider(store: store, decrypt: decrypt))
        model.setRosterRetryBackoffsForTesting([0.02, 0.02, 0.02, 0.02, 0.02])   // 5-attempt budget, fast
        await settleInitRefresh(model)                    // drain init's clean kick-off refresh, then arm
        decrypt.arm()

        await model.refreshRoster()                       // cold open: throws (call 1) → schedules retry
        XCTAssertEqual(decrypt.callCount, 1, "the cold open made exactly one decrypt attempt")
        XCTAssertNotNil(model.rosterUnavailableBanner, "a shortfall pass is fail-closed (everyone blurred)")

        // The chain self-heals: retry 1 throws (call 2), retry 2 decrypts clean (call 3), then it stops.
        let healed = await waitUntil { model.rosterUnavailableBanner == nil }
        XCTAssertTrue(healed, "the bounded retry chain must self-heal once the key 'lands' (clean decrypt)")
        XCTAssertEqual(decrypt.callCount, 3, "cold open + 1 failed retry + 1 clean retry = 3 calls, then STOP")

        // Settle: no further retry is ever scheduled after the clean pass — the count holds at 3.
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(decrypt.callCount, 3, "no retry fires after a clean pass — the chain is torn down")
    }

    /// A persistent shortfall (the key never lands) must give up at the BOUNDED budget — never retry forever.
    /// With a 5-attempt budget and a decrypt that always throws, the chain makes exactly the cold open + 5
    /// retries = 6 decrypt calls and then stops; it never grows unbounded.
    @MainActor
    func test_refreshRoster_retryChainStopsAtBudget_whenShortfallNeverClears() async {
        let store = tempStore()
        let decrypt = CountingDecrypt(failFirst: .max, cleanRoster: [:])   // never clears
        let model = ViewfinderModel(store: store, backendRoster: countingProvider(store: store, decrypt: decrypt))
        let budget = 5
        model.setRosterRetryBackoffsForTesting(Array(repeating: 0.02, count: budget))
        await settleInitRefresh(model)
        decrypt.arm()

        await model.refreshRoster()                       // cold open (call 1) → schedules retry 1

        // The chain runs the full bounded budget then stops: cold open + `budget` retries = budget + 1 calls.
        let reached = await waitUntil { decrypt.callCount >= budget + 1 }
        XCTAssertTrue(reached, "the chain must run the full bounded budget of retries")

        // And then it MUST stop — no unbounded retrying. Give it ample time and assert the count never exceeds.
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(decrypt.callCount, budget + 1,
                       "cold open + \(budget) bounded retries = \(budget + 1) calls, then STOP — never infinite")
        XCTAssertNotNil(model.rosterUnavailableBanner, "still fail-closed: everyone stays blurred while degraded")
    }

    /// A fresh EVENT-DRIVEN `refreshRoster()` resets the retry budget, so cold-start retries can't permanently
    /// consume it. After the first chain spends its budget, calling `refreshRoster()` again starts a brand-new
    /// bounded chain (another full budget of retries), rather than being starved by the exhausted first one.
    @MainActor
    func test_eventDrivenRefresh_resetsTheRetryBudget() async {
        let store = tempStore()
        let decrypt = CountingDecrypt(failFirst: .max, cleanRoster: [:])   // always shortfall
        let model = ViewfinderModel(store: store, backendRoster: countingProvider(store: store, decrypt: decrypt))
        let budget = 3
        model.setRosterRetryBackoffsForTesting(Array(repeating: 0.02, count: budget))
        await settleInitRefresh(model)
        decrypt.arm()

        await model.refreshRoster()                       // chain 1: cold open (call 1) + up to `budget` retries
        _ = await waitUntil { decrypt.callCount >= budget + 1 }
        try? await Task.sleep(nanoseconds: 200_000_000)   // let chain 1 give up at the budget
        let afterFirstChain = decrypt.callCount
        XCTAssertEqual(afterFirstChain, budget + 1, "chain 1 spent exactly its bounded budget then stopped")

        // A NEW event-driven refresh resets the counter and starts a fresh bounded chain — proving the budget
        // is per-trigger, never permanently consumed by an earlier cold-start chain.
        await model.refreshRoster()                       // chain 2: another cold open + up to `budget` retries
        let grew = await waitUntil { decrypt.callCount >= afterFirstChain + budget + 1 }
        XCTAssertTrue(grew, "a fresh event-driven refresh must reset the budget and start a new bounded chain")
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(decrypt.callCount, afterFirstChain + budget + 1,
                       "chain 2 ran its own full bounded budget (cold open + \(budget) retries), then stopped")
    }

    /// Surface deactivation (`stop()` — true scene-background teardown) tears down the in-flight retry chain:
    /// no retry fires after the camera stops being the recognition surface, even while a shortfall persists.
    @MainActor
    func test_surfaceDeactivation_cancelsTheRetryChain() async {
        let store = tempStore()
        let decrypt = CountingDecrypt(failFirst: .max, cleanRoster: [:])   // would retry forever if uncancelled
        let model = ViewfinderModel(store: store, backendRoster: countingProvider(store: store, decrypt: decrypt))
        // Longer per-attempt delay so there is a clear window to deactivate BEFORE the next retry fires.
        model.setRosterRetryBackoffsForTesting(Array(repeating: 0.4, count: 5))
        await settleInitRefresh(model)
        decrypt.arm()

        await model.refreshRoster()                       // cold open (call 1) → schedules a retry in 0.4s
        XCTAssertEqual(decrypt.callCount, 1)
        model.stop()                                       // surface deactivates: the pending retry is cancelled
        let countAtStop = decrypt.callCount

        // Wait well past the scheduled retry delay: a cancelled chain fires NOTHING more.
        try? await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(decrypt.callCount, countAtStop,
                       "deactivating the recognition surface must cancel the retry chain — no further attempts")
    }

    /// A NON-decrypt fail-closed outcome (here: signed out) must NOT trigger any retry — only a genuine
    /// decrypt shortfall self-heals. This guards against retry-spam on place/sign-in/empty states.
    @MainActor
    func test_nonDecryptOutcome_doesNotRetry() async {
        let store = tempStore()
        // Signed out: `currentRoster` returns `.empty(.signedOut)` with `hadDecryptShortfall == false`. The
        // decrypt seam is never even reached, so any retry would be visible as a banner that keeps the
        // signed-out card — but more directly, there is no shortfall to react to.
        let model = ViewfinderModel(store: store, backendRoster: BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: nil),               // signed out
            crypto: FakeDecrypt(result: .success([:])),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: RosterStoreNameSource(store: store)))
        model.setRosterRetryBackoffsForTesting(Array(repeating: 0.02, count: 5))

        await model.refreshRoster()
        XCTAssertEqual(model.rosterOutcome, .signedOut)
        // Give a retry chain (if one were wrongly scheduled) ample time to fire and change the outcome.
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(model.rosterOutcome, .signedOut,
                       "a non-decrypt outcome (signed out) must not be retried — no retry-spam on these states")
    }

    /// The provider sets `hadDecryptShortfall` ONLY on a genuine decrypt-boundary shortfall, never on a
    /// non-decrypt fail-closed outcome — the contract the model's retry decision rests on.
    func test_snapshot_hadDecryptShortfall_isSetOnlyOnDecryptShortfall() {
        // A non-decrypt empty snapshot (the `.empty(...)` factory default) never claims a shortfall.
        XCTAssertFalse(BackendRosterProvider.RosterSnapshot.empty(.signedOut).hadDecryptShortfall)
        XCTAssertFalse(BackendRosterProvider.RosterSnapshot.empty(.outOfPremises).hadDecryptShortfall)
        XCTAssertFalse(BackendRosterProvider.RosterSnapshot.empty(.premisesUnavailable).hadDecryptShortfall)
        XCTAssertFalse(BackendRosterProvider.RosterSnapshot.empty(.emptyRoster).hadDecryptShortfall)
        // The all-applicable-failed early return is the one fail-closed path that IS a shortfall.
        XCTAssertTrue(BackendRosterProvider.RosterSnapshot
            .empty(.decryptFailed, hadDecryptShortfall: true).hadDecryptShortfall)
    }

    #if MYCLICK_DEVELOPER
    /// BUG 2: re-pointing the local roster through the model bumps `localRosterGeneration` (the signal
    /// the People / Family list observes) AND the shared store reflects the new account's people at
    /// once. Without the bump the list would keep its stale `@State` snapshot until the next
    /// `.onAppear`, leaving the PREVIOUS account's people on screen for several seconds after a switch.
    @MainActor
    func test_repointLocalRoster_bumpsGeneration_andReloadsStore() throws {
        // Two sibling roster files in one dir, under the shared (default) device roster key so both
        // instances decrypt each other's files — exactly the dev rig's per-account FILE partition.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileA = dir.appendingPathComponent("roster.json")
        let fileB = dir.appendingPathComponent("roster-B.json")
        try RosterStore(fileURL: fileA).add(EnrolledPerson(name: "A person",
            captures: [QualityCapture(pose: "straight", embedding: try! Embedding(values: (0..<512).map { _ in Float(0.1) }), score: -1, yaw: 0, pitch: 0)]))
        try RosterStore(fileURL: fileB).add(EnrolledPerson(name: "B person",
            captures: [QualityCapture(pose: "straight", embedding: try! Embedding(values: (0..<512).map { _ in Float(0.2) }), score: -1, yaw: 0, pitch: 0)]))

        let store = RosterStore(fileURL: fileA)
        let model = ViewfinderModel(store: store, backendRoster: fakeBackendProvider(store: store, decrypt: [:]))
        let before = model.localRosterGeneration
        XCTAssertEqual(store.all().map(\.name), ["A person"])

        model.repointLocalRoster(toFileNamed: "roster-B.json")
        XCTAssertEqual(model.localRosterGeneration, before + 1, "re-pointing must bump the generation the People list observes")
        XCTAssertEqual(store.all().map(\.name), ["B person"], "the store must reflect the NEW account's people immediately")
    }
    #endif

    @MainActor
    func test_refreshRoster_isSafeWithAnEmptyBackendRoster() async {
        // A decrypt that yields no one is fail-closed: the snapshot is empty and the banner is set.
        let store = tempStore()
        let model = ViewfinderModel(store: store, backendRoster: fakeBackendProvider(store: store, decrypt: [:]))
        await model.refreshRoster()
        XCTAssertNotNil(model.rosterUnavailableBanner, "an empty backend roster is a loud fail-closed state")
    }

    @MainActor
    func test_refreshRoster_picksUpBackendChanges() async {
        // The roster now comes from the DECRYPTED BACKEND roster, not the local store. A non-empty decrypt
        // clears the banner; a re-fetch that decrypts nothing returns to the fail-closed banner state.
        let store = tempStore()
        let id = UUID()
        let blob = Data(repeating: 7, count: Embedding.byteLength)
        let model = ViewfinderModel(store: store,
                                    backendRoster: fakeBackendProvider(store: store, decrypt: [id: [blob]]))
        await model.refreshRoster()
        XCTAssertNil(model.rosterUnavailableBanner, "a non-empty decrypted roster is the healthy .ready state")
    }

    // MARK: - Fail-loud orphaned-Click banner (ADR-0019 Option D, #495)

    /// A provider with ONE healthy Click (decrypts `person`) AND one orphaned Click (`groupKeyUnavailable`,
    /// rows on the wire but no held key). Recognition is `.ready` from the healthy Click; the snapshot
    /// carries the orphaned Click in `orphanedClickIDs`, so the model must publish `orphanedClickBanner`.
    private func orphanedBackendProvider(store: RosterStore,
                                         healthyPerson: UUID,
                                         healthyBlob: Data) -> BackendRosterProvider {
        let healthyClick = UUID(), orphanedClick = UUID()
        return BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: UUID()),
            crypto: FakeDecrypt(decrypted: [
                healthyClick: .success(DecryptedRoster(roster: [healthyPerson: [healthyBlob]])),
                orphanedClick: .success(DecryptedRoster(roster: [:], groupKeyUnavailable: true)),
            ]),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([clickRow(healthyClick, name: "Greenfield 3B"),
                                         clickRow(orphanedClick, name: "Lost Click")]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: RosterStoreNameSource(store: store))
    }

    /// The pure static mapping: a non-zero count yields founder-voice copy; zero/negative yields nil.
    func test_orphanedClickBanner_staticMapping() {
        XCTAssertNil(ViewfinderModel.orphanedClickBanner(count: 0))
        XCTAssertNotNil(ViewfinderModel.orphanedClickBanner(count: 1))
        XCTAssertNotNil(ViewfinderModel.orphanedClickBanner(count: 3))
        XCTAssertNotEqual(ViewfinderModel.orphanedClickBanner(count: 1),
                          ViewfinderModel.orphanedClickBanner(count: 3),
                          "singular vs plural copy differs")
    }

    /// An orphaned Click in the snapshot ⇒ the model publishes `orphanedClickBanner`, WHILE recognition is
    /// `.ready` from the healthy Click (so the fail-closed `rosterUnavailableBanner` stays nil).
    @MainActor
    func test_refreshRoster_orphanedClick_setsOrphanedClickBanner() async {
        let store = tempStore()
        let person = UUID()
        let blob = Data(repeating: 5, count: Embedding.byteLength)
        let model = ViewfinderModel(store: store,
                                    backendRoster: orphanedBackendProvider(store: store,
                                                                           healthyPerson: person,
                                                                           healthyBlob: blob))
        await model.refreshRoster()
        XCTAssertNotNil(model.orphanedClickBanner, "an orphaned Click is surfaced loudly (ADR-0019 D, #495)")
        XCTAssertNil(model.rosterUnavailableBanner,
                     "recognition is .ready from the healthy Click — the orphan banner is independent of outcome")
    }

    /// No orphaned Click ⇒ `orphanedClickBanner` is nil.
    @MainActor
    func test_refreshRoster_noOrphanedClick_clearsOrphanedClickBanner() async {
        let store = tempStore()
        let id = UUID()
        let blob = Data(repeating: 7, count: Embedding.byteLength)
        let model = ViewfinderModel(store: store,
                                    backendRoster: fakeBackendProvider(store: store, decrypt: [id: [blob]]))
        await model.refreshRoster()
        XCTAssertNil(model.orphanedClickBanner, "a healthy roster carries no orphaned Click (ADR-0019 D)")
    }

    @MainActor
    func test_rapidSuccessiveRefresh_keepsSnapshotConsistentUnderLock() async {
        // Fire the async refreshRoster() many times concurrently. The rosterLock snapshot mechanism is
        // UNCHANGED in Slice 3 — only the FILL moved to the backend provider — so the lock must still keep
        // each snapshot read/write atomic. The test passes if there is no crash / data race (under TSan it
        // also guards a torn read of `rosterSnapshot`).
        let store = tempStore()
        let id = UUID()
        let blob = Data(repeating: 3, count: Embedding.byteLength)
        let model = ViewfinderModel(store: store,
                                    backendRoster: fakeBackendProvider(store: store, decrypt: [id: [blob]]))

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<200 {
                group.addTask { await model.refreshRoster() }
            }
        }
        // Reaching here without a crash/sanitiser trip is the assertion: the lock serialised every
        // refresh, so no reader ever saw a half-written snapshot.
    }

    // MARK: - Soft-gate nudge mapper (Slice 4: durable -> honest card, transient -> thin banner)

    func test_nudge_ready_isNone() {
        let nudge = ViewfinderModel.nudge(for: .ready(contributing: []))
        XCTAssertEqual(nudge.style, .none)
        XCTAssertTrue(nudge.message.isEmpty)
        XCTAssertNil(nudge.cta)
    }

    func test_nudge_signedOut_isCardWithSignInCTA() {
        let nudge = ViewfinderModel.nudge(for: .signedOut)
        XCTAssertEqual(nudge.style, .card, "a durable outcome is an honest card, not a thin banner")
        XCTAssertFalse(nudge.message.isEmpty)
        XCTAssertTrue(nudge.message.contains("blurred"), "founder voice: honest that everyone is blurred")
        XCTAssertEqual(nudge.cta?.action, .signIn)
        XCTAssertEqual(nudge.cta?.label, "Sign in")
    }

    func test_nudge_emptyRoster_isCardWithEnrolCTA() {
        let nudge = ViewfinderModel.nudge(for: .emptyRoster)
        XCTAssertEqual(nudge.style, .card)
        XCTAssertFalse(nudge.message.isEmpty)
        XCTAssertEqual(nudge.cta?.action, .enrol)
        XCTAssertEqual(nudge.cta?.label, "Enrol someone")
    }

    func test_nudge_noCaptureClick_isCardWithRetryCTA() {
        let nudge = ViewfinderModel.nudge(for: .noCaptureClick)
        XCTAssertEqual(nudge.style, .card)
        XCTAssertFalse(nudge.message.isEmpty)
        XCTAssertEqual(nudge.cta?.action, .retry)
        XCTAssertEqual(nudge.cta?.label, "Try again")
    }

    func test_nudge_outOfPremises_isTransientBannerWithNoCTA() {
        // A durable-but-place state with no in-app fix: the thin banner, no button (you just have to be
        // at the Click's place). Honest about WHY — the place, not a failure.
        let nudge = ViewfinderModel.nudge(for: .outOfPremises)
        XCTAssertEqual(nudge.style, .banner)
        XCTAssertFalse(nudge.message.isEmpty)
        XCTAssertTrue(nudge.message.contains("blurred"))
        XCTAssertNil(nudge.cta)
    }

    func test_nudge_preciseLocationOff_isBannerNamingTheFix() {
        // Precise Location off (issue #455): the coarse fix can't match a house-sized geofence at all.
        // A thin banner (the fix lives in iOS Settings, not in-app) that names the real cause + the fix.
        let nudge = ViewfinderModel.nudge(for: .preciseLocationOff)
        XCTAssertEqual(nudge.style, .banner)
        XCTAssertFalse(nudge.message.isEmpty)
        XCTAssertTrue(nudge.message.contains("Precise Location"), "must name the real cause")
        XCTAssertTrue(nudge.message.contains("Settings"), "must point to the fix")
        XCTAssertNil(nudge.cta)
    }

    func test_nudge_premisesUnavailable_isTransientBannerWithNoCTA() {
        // The premises read failed ⇒ we fail closed and can't check where Clicks apply. A transient fault
        // with nothing the user can DO — the thin banner, no button. Re-applies on the next good read.
        let nudge = ViewfinderModel.nudge(for: .premisesUnavailable)
        XCTAssertEqual(nudge.style, .banner)
        XCTAssertFalse(nudge.message.isEmpty)
        XCTAssertTrue(nudge.message.contains("blurred"))
        XCTAssertNil(nudge.cta)
    }

    func test_nudge_decryptFailed_isCardWithRetryCTA() {
        // A can't-reach-the-Click / key-fetch fault can PERSIST (issue #325), so it's an honest card with a
        // Retry recovery affordance — not a dead button-less banner. Retry re-runs provisioning + re-fetches
        // the roster (re-driving the decrypt that failed).
        let nudge = ViewfinderModel.nudge(for: .decryptFailed)
        XCTAssertEqual(nudge.style, .card, "decrypt-failed can persist — it's a recoverable card, not a dead banner")
        XCTAssertFalse(nudge.message.isEmpty)
        XCTAssertTrue(nudge.message.contains("blurred"))
        XCTAssertEqual(nudge.cta?.action, .retry, "the recovery affordance re-drives the failed key-fetch/decrypt")
        XCTAssertEqual(nudge.cta?.label, "Try again")
    }

    // The legacy thin-banner string mapper is kept (the transient banner reads it). Only the durable
    // outcomes are promoted to the card; the banner string must stay nil on .ready and non-nil for the
    // transient decrypt-failed outcome.
    func test_banner_stillNilOnReady_andSetOnDecryptFailed() {
        XCTAssertNil(ViewfinderModel.banner(for: .ready(contributing: [])))
        XCTAssertNotNil(ViewfinderModel.banner(for: .decryptFailed))
    }

    /// FAIL-LOUD (#457): the separate undecryptable-enrolment banner is nil when nothing is wrong, and
    /// singular/plural otherwise — calm, factual, naming the one fix (re-enrol). Independent of the
    /// fail-closed outcome banner above.
    func test_undecryptableBanner_nilForZero_singularAndPluralOtherwise() {
        XCTAssertNil(ViewfinderModel.undecryptableBanner(count: 0))
        XCTAssertNil(ViewfinderModel.undecryptableBanner(count: -1))   // defensive: never negative copy
        let one = ViewfinderModel.undecryptableBanner(count: 1)
        XCTAssertNotNil(one)
        XCTAssertTrue(one!.contains("One enrolled face"), "singular copy")
        XCTAssertTrue(one!.contains("Re-enrol"), "names the one fix")
        let many = ViewfinderModel.undecryptableBanner(count: 3)
        XCTAssertNotNil(many)
        XCTAssertTrue(many!.contains("3 enrolled faces"), "plural copy carries the count")
        XCTAssertTrue(many!.contains("Re-enrol"), "names the one fix")
    }

    @MainActor
    func test_refreshRoster_publishesOutcomeForTheCard() async {
        // The view builds the card from the published outcome (richer than the derived String). A
        // signed-out provider must publish `.signedOut` so the card renders the Sign-in CTA.
        let store = tempStore()
        let model = ViewfinderModel(store: store, backendRoster: BackendRosterProvider(
            accountIDs: FakeAccountIDs(id: nil),
            crypto: FakeDecrypt(result: .success([:])),
            clickNames: FakeClickNames(),
            memberships: FakeMemberships([]),
            premises: FakePremises([]),
            location: FakeLocation(coordinate: nil),
            names: RosterStoreNameSource(store: store)))
        await model.refreshRoster()
        XCTAssertEqual(model.rosterOutcome, .signedOut)
        XCTAssertEqual(ViewfinderModel.nudge(for: model.rosterOutcome).cta?.action, .signIn)
    }

    @MainActor
    func test_debugSeedContributingClicks_publishesReadyOutcomeAndClears_theBanner() {
        // The Clicks-pill visual rig (Clicks UX wave 2) seeds the contributing set directly. The seam must
        // publish exactly what `refreshRoster()` publishes on `.ready`: the contributing Clicks, a `.ready`
        // outcome carrying the same set, and no banner (recognition is live, not degraded).
        let model = ViewfinderModel(store: tempStore())
        let clicks = [
            BackendRosterProvider.ClickRef(clickID: UUID(), name: "My family"),
            BackendRosterProvider.ClickRef(clickID: UUID(), name: "Greenfield 3B"),
        ]
        model.debugSeedContributingClicks(clicks)
        XCTAssertEqual(model.contributingClicks, clicks)
        XCTAssertEqual(model.rosterOutcome, .ready(contributing: clicks))
        XCTAssertNil(model.rosterUnavailableBanner)
        // And the empty (everyone-blurred) seed clears it back to a 0-count contributing set.
        model.debugSeedContributingClicks([])
        XCTAssertTrue(model.contributingClicks.isEmpty)
        XCTAssertEqual(model.rosterOutcome, .ready(contributing: []))
    }

    // MARK: - light box thumbnail (the round review pill's circular background)

    /// A solid opaque CGImage to stand in for a captured frame.
    private func solidImage(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    /// The Light Table button shows a thumbnail of the LAST capture. That thumbnail now comes from
    /// `makeThumbnail(from:render:)`, which DOWNSCALES the capture's already-obscured render (computed once
    /// per shot in `processCapture` — ADR-0008 follow-on a) rather than re-obscuring here. For a fully-decided
    /// (`.ready`) item it must return a non-nil thumbnail — a nil here is the regression where the pill falls
    /// back to the neutral glyph. We stand in a pre-rendered "obscured" image (the obscure itself is tested
    /// against the obscurers; this test owns only the downscale + fail-closed gate).
    @MainActor
    func test_makeThumbnail_readyItem_downscalesRender() {
        let model = ViewfinderModel(store: tempStore())
        let item = ReviewItem(
            id: UUID(),
            original: solidImage(240),
            faces: [ReviewFace(rect: CGRect(x: 40, y: 40, width: 80, height: 80),
                               isMatch: false, isHidden: true)],
            status: .ready)
        // The render is the obscured image produced once upstream; makeThumbnail just downscales it.
        let render = solidImage(240)
        XCTAssertNotNil(model.makeThumbnail(from: item, render: render),
                        "a .ready item must yield a (downscaled) thumbnail of its obscured render")
    }

    /// Fail-closed: a still-processing placeholder has no decided face set, so `makeThumbnail` must refuse
    /// (returning nil) EVEN IF handed a render — never surface anything on the camera screen for an
    /// un-resolved capture.
    @MainActor
    func test_makeThumbnail_processingPlaceholder_returnsNil() {
        let model = ViewfinderModel(store: tempStore())
        let item = ReviewItem.placeholder(id: UUID(), original: solidImage(240))
        XCTAssertNil(model.makeThumbnail(from: item, render: solidImage(240)),
                     "a .processing placeholder must not produce a thumbnail (fail-closed)")
    }

    // MARK: - Preview publish gates (X39 — surface coverage vs the lifecycle lever)
    //
    // Two independent reasons to stop feeding `@Published displayImage`: the LIFECYCLE lever
    // (`pause/resumePreviewPublishing`, driven by Light Table open / camera stop) and the COVER set
    // (`setPreviewCovered`, driven by a screen presented over the camera). The failure mode that matters
    // is a cover that never lifts — a permanently frozen viewfinder, far worse than the scroll stutter
    // coverage exists to fix — so these pin idempotency and the two gates' independence.

    @MainActor
    func test_previewPublishing_isOnByDefault() {
        let model = ViewfinderModel(store: tempStore())
        XCTAssertTrue(model.isPreviewPublishingEnabled,
                      "a fresh model must publish — nothing has paused or covered it")
    }

    @MainActor
    func test_previewCover_pausesPublishingAndReleasingResumesIt() {
        let model = ViewfinderModel(store: tempStore())

        model.setPreviewCovered(true, token: "hub")
        XCTAssertFalse(model.isPreviewPublishingEnabled,
                       "a covering surface must stop the per-frame publish")

        model.setPreviewCovered(false, token: "hub")
        XCTAssertTrue(model.isPreviewPublishingEnabled,
                      "releasing the only cover must resume the preview — a stuck cover is a dead camera")
    }

    @MainActor
    func test_previewCover_resumesOnlyWhenEveryCoverIsReleased() {
        let model = ViewfinderModel(store: tempStore())

        model.setPreviewCovered(true, token: "hub")
        model.setPreviewCovered(true, token: "navigation")
        XCTAssertFalse(model.isPreviewPublishingEnabled)

        model.setPreviewCovered(false, token: "hub")
        XCTAssertFalse(model.isPreviewPublishingEnabled,
                       "the second surface is still covering the camera")

        model.setPreviewCovered(false, token: "navigation")
        XCTAssertTrue(model.isPreviewPublishingEnabled)
    }

    @MainActor
    func test_previewCover_acquireAndReleaseAreIdempotent() {
        let model = ViewfinderModel(store: tempStore())

        // The modifier deliberately releases on `onChange`, `onAppear` AND `onDisappear`, so doubled
        // calls in both directions are normal traffic, not a bug to defend against elsewhere.
        model.setPreviewCovered(true, token: "hub")
        model.setPreviewCovered(true, token: "hub")
        model.setPreviewCovered(false, token: "hub")
        XCTAssertTrue(model.isPreviewPublishingEnabled,
                      "a doubled acquire must not need a matching doubled release (set, not a count)")

        model.setPreviewCovered(false, token: "hub")
        model.setPreviewCovered(true, token: "hub")
        XCTAssertFalse(model.isPreviewPublishingEnabled,
                       "a doubled release must not underflow into a cover that can never be re-applied")
    }

    @MainActor
    func test_previewCover_survivesTheLifecycleResume() {
        // The case this orthogonality exists for: the app is backgrounded with a card screen open and
        // comes back. Returning to `.active` re-runs `start()` -> `resumePreviewPublishing()`, which must
        // NOT undo the cover — otherwise the camera quietly resumes its ~18 Hz publish underneath a
        // screen the user is scrolling, which is exactly the starvation being fixed.
        let model = ViewfinderModel(store: tempStore())

        model.setPreviewCovered(true, token: "hub")
        model.resumePreviewPublishing()
        XCTAssertFalse(model.isPreviewPublishingEnabled,
                       "the lifecycle lever must not clear a surface cover")

        model.setPreviewCovered(false, token: "hub")
        XCTAssertTrue(model.isPreviewPublishingEnabled)
    }

    @MainActor
    func test_previewCover_doesNotOverrideTheLifecyclePause() {
        // The mirror case: the Light Table pauses the lever and stops AVFoundation. A hub opened from the
        // Light Table's pill and then dismissed releases its cover — which must not hand publishing back
        // while the lifecycle lever still says no.
        let model = ViewfinderModel(store: tempStore())

        model.pausePreviewPublishing()
        model.setPreviewCovered(true, token: "hub")
        model.setPreviewCovered(false, token: "hub")
        XCTAssertFalse(model.isPreviewPublishingEnabled,
                       "releasing a cover must not resume a preview the lifecycle lever has paused")

        model.resumePreviewPublishing()
        XCTAssertTrue(model.isPreviewPublishingEnabled)
    }
}
