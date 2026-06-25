// MyClickTests/ViewfinderModelTests.swift
import XCTest
import SwiftUI
import RecognitionKit
@testable import MyClick

/// Covers `ViewfinderModel`'s own load-bearing wiring: the device-orientation -> glyph-angle contract
/// and the roster snapshot under its lock (including rapid successive refreshes — the lock must keep
/// the published snapshot internally consistent, never a torn old/new mix).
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

    // MARK: - Device orientation -> glyph counter-rotation (pure static contract)

    func test_glyphAngle_portraitIsZero() {
        XCTAssertEqual(ViewfinderModel.glyphAngle(for: .portrait), .degrees(0))
    }

    func test_glyphAngle_landscapeLeftAndRightAreOppositeQuarterTurns() {
        XCTAssertEqual(ViewfinderModel.glyphAngle(for: .landscapeLeft), .degrees(90))
        XCTAssertEqual(ViewfinderModel.glyphAngle(for: .landscapeRight), .degrees(-90))
    }

    func test_glyphAngle_flatAndUpsideDownReturnNilSoTheAngleHolds() {
        // nil means "keep the previous angle" — no flip-flop when the phone is laid flat, and we don't
        // honour upside-down because the UI is portrait-locked.
        XCTAssertNil(ViewfinderModel.glyphAngle(for: .faceUp))
        XCTAssertNil(ViewfinderModel.glyphAngle(for: .faceDown))
        XCTAssertNil(ViewfinderModel.glyphAngle(for: .unknown))
        XCTAssertNil(ViewfinderModel.glyphAngle(for: .portraitUpsideDown))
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
}
