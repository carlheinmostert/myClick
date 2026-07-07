import XCTest
import CoreGraphics
@testable import MyClick

/// The distribute (consent) cache's population timing — the build-1513 lens verdict nondeterminism probes,
/// now pinning the FIX for the two conflations the original instrumentation exposed:
///
///   FIXED CONFLATION 1 (not-loaded vs loaded-empty): the cache distinguishes them — a Click ABSENT from
///   `distributeCache` has never had a successful read land (not loaded); a Click PRESENT with `[:]` was
///   successfully read as "nobody consented" (valid data). `distributeLoadState(for:)` exposes the
///   distinction (`.notLoaded` / `.loaded` / `.stale`). Both still obscure-by-default (fail-closed, no
///   leak) until a successful load whose map confirms the member.
///
///   FIXED CONFLATION 2 (error vs empty): `PublishContext.live`'s `distributeByClick` now returns nil on a
///   FAILED read (distinct from a successful empty map), and the refresh sweep NEVER writes a failure into
///   the cache — the last-known-good map is KEPT (the Click is marked stale via `distributeStaleClicks`)
///   and only a SUCCESSFUL read may replace a Click's map. A transient read failure during a photo
///   re-centre can no longer clobber a good map and re-blur a true member (the old "randomly wrong per
///   photo" over-blur signature).
@MainActor
final class LightTableDistributeCacheTests: XCTestCase {

    private func tinyImage() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    private func isolatedArmedStore() -> ArmedClicksStore {
        let suite = "test.distcache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ArmedClicksStore(defaults: defaults)
    }

    /// A per-Click gate: `distributeByClick` suspends until the test releases that Click's read with a map
    /// (or `nil` — a FAILED read, distinct from a successful empty map).
    @MainActor
    private final class DistributeGate {
        private var waiting: [UUID: [CheckedContinuation<[UUID: Bool]?, Never>]] = [:]
        var read: (UUID) async -> [UUID: Bool]? {
            { [weak self] clickID in
                await withCheckedContinuation { continuation in
                    guard let self else { continuation.resume(returning: [:]); return }
                    self.waiting[clickID, default: []].append(continuation)
                }
            }
        }
        func land(_ clickID: UUID, map: [UUID: Bool]?) async {
            var attempts = 0
            while waiting[clickID, default: []].isEmpty, attempts < 200 { await Task.yield(); attempts += 1 }
            guard var queue = waiting[clickID], !queue.isEmpty else {
                return XCTFail("no pending distribute read for \(clickID)")
            }
            queue.removeFirst().resume(returning: map)
            waiting[clickID] = queue
            attempts = 0
            while attempts < 20 { await Task.yield(); attempts += 1 }
        }
    }

    private func model(streamingClickIDs: [UUID],
                       distributeByClick: @escaping (UUID) async -> [UUID: Bool]?) -> LightTablePublishModel {
        LightTablePublishModel(
            relay: DistributeCacheTestRelay(),
            clickName: { _ in "Click" },
            streamingClickIDs: streamingClickIDs,
            saveToMyPhotos: { _ in true },
            distributeByClick: distributeByClick,
            armedStore: isolatedArmedStore())
    }

    private func frame(faces: [FaceRecord] = []) -> LightTableFrame {
        LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: faces)
    }

    private func laurenFace(_ personID: UUID?) -> FaceRecord {
        FaceRecord(rect: CGRect(x: 0, y: 0, width: 10, height: 10), isMatch: true, isHidden: false,
                   source: "detected", shape: "rect", name: "Lauren", personID: personID)
    }

    /// The refresh sweep runs in a spawned Task — yield until its in-flight counter registers.
    private func waitForRefreshInFlight(_ m: LightTablePublishModel) async {
        var attempts = 0
        while m.distributeRefreshesInFlight == 0, attempts < 200 { await Task.yield(); attempts += 1 }
    }

    // MARK: Partial population (the sweep is sequential; each Click lands independently)

    /// While Click A's read has landed and Click B's has not, the cache holds A only — B reads as absent
    /// (coverage 0, "absent" in the diagnostic label). Fail-closed, but PARTIAL: the two lenses disagree
    /// about freshness at this instant, which the ledger's distSource now makes visible.
    func test_partialPopulation_landedClickCached_unlandedClickAbsent() async {
        let a = UUID(), b = UUID(), lauren = UUID()
        let gate = DistributeGate()
        let m = model(streamingClickIDs: [a, b], distributeByClick: gate.read)
        let f = frame(faces: [laurenFace(lauren)])

        m.setCurrentFrame(f)
        await waitForRefreshInFlight(m)
        XCTAssertEqual(m.distributeDiagnosticSource(for: a), "absent+refreshing")
        XCTAssertEqual(m.distributeDiagnosticSource(for: b), "absent+refreshing")

        await gate.land(a, map: [lauren: true])
        XCTAssertEqual(m.distributeCache[a], [lauren: true])
        XCTAssertNil(m.distributeCache[b], "B's read has not landed — absent, NOT empty")
        XCTAssertEqual(m.coverage(of: f, in: a), 1)
        XCTAssertEqual(m.coverage(of: f, in: b), 0, "fail-closed: unlanded read counts zero")
        XCTAssertEqual(m.distributeDiagnosticSource(for: a), "cached(1)+refreshing")
        XCTAssertEqual(m.distributeDiagnosticSource(for: b), "absent+refreshing")

        await gate.land(b, map: [:])
        XCTAssertEqual(m.distributeCache[b], [:], "B landed a SUCCESSFUL empty read — loaded-empty, not failed")
        XCTAssertEqual(m.distributeLoadState(for: b), .loaded([:]))
        XCTAssertEqual(m.distributeDiagnosticSource(for: b), "cached(0)")
    }

    /// A new centred frame cancels the in-flight sweep. A cancellation BETWEEN Click landings leaves the
    /// cache partially refreshed — the stale/absent remainder only heals on the NEXT sweep. (The
    /// cancelled read's landing must not write into the cache.)
    func test_cancelledSweep_staleReadNeverClobbersCache() async {
        let a = UUID(), lauren = UUID()
        let gate = DistributeGate()
        let m = model(streamingClickIDs: [a], distributeByClick: gate.read)

        m.setCurrentFrame(frame())          // sweep 1 starts, read pending
        m.setCurrentFrame(frame())          // sweep 2 replaces it -> sweep 1 cancelled, but its read is in flight

        await gate.land(a, map: [lauren: false])   // sweep 1's CANCELLED read lands — must be discarded
        XCTAssertNil(m.distributeCache[a], "a cancelled sweep's landing must not write into the cache")

        await gate.land(a, map: [lauren: true])    // sweep 2's live read lands
        XCTAssertEqual(m.distributeCache[a], [lauren: true])
    }

    // MARK: FIXED CONFLATION 2 — a FAILED re-read keeps the last-known-good map (never clobbers)

    /// PINS THE FIX (this test previously documented the bug as
    /// `test_CONFLATION_failedReread_clobbersGoodMapWithEmpty_memberRendersObscured`): a FAILED re-read
    /// (the live `distributeByClick` now returns nil on error) NEVER overwrites a previously-good cached
    /// map. Coverage for a TRUE member stays 1 across the transient failure, the destination lens keeps
    /// her clear, and the Click is merely marked STALE until the next successful refresh — no more
    /// "randomly wrong per photo" over-blur. A genuinely-empty SUCCESSFUL read still replaces the map
    /// ("nobody consented" is valid data — asserted at the end).
    func test_failedReread_keepsLastKnownGoodMap_memberStillRendersKept() async {
        let a = UUID(), lauren = UUID()
        let gate = DistributeGate()
        let m = model(streamingClickIDs: [a], distributeByClick: gate.read)
        let f = frame(faces: [laurenFace(lauren)])

        m.setCurrentFrame(f)
        await gate.land(a, map: [lauren: true])    // good read: Lauren is a confirmed member
        XCTAssertEqual(m.coverage(of: f, in: a), 1)
        XCTAssertEqual(m.distributeLoadState(for: a), .loaded([lauren: true]))
        XCTAssertEqual(DestinationRender.verdicts(faces: f.faces,
                                                  distributeByPerson: m.distributeCache[a] ?? [:])[0].decision,
                       .keep)

        m.setCurrentFrame(f)                       // any photo re-centre triggers a re-read...
        await gate.land(a, map: nil)               // ...which FAILS transiently (nil, not an empty map)
        XCTAssertEqual(m.distributeCache[a], [lauren: true],
                       "THE FIX: the failed re-read did NOT clobber the last-known-good map")
        XCTAssertEqual(m.distributeLoadState(for: a), .stale([lauren: true]),
                       "the Click is marked stale — last-known-good data, honestly labelled")
        XCTAssertEqual(m.coverage(of: f, in: a), 1, "the TRUE member's coverage survives the transient failure")
        let verdict = DestinationRender.verdicts(faces: f.faces,
                                                 distributeByPerson: m.distributeCache[a] ?? [:])[0]
        XCTAssertEqual(verdict.decision, .keep, "the TRUE member still renders KEPT through the lens")
        XCTAssertEqual(verdict.reason, .member)
        XCTAssertEqual(m.distributeDiagnosticSource(for: a), "cached(1)+stale")

        // FINGERPRINT: the kept last-known-good map does NOT change the lens-engine key — the cached lens
        // render stays addressable across the failed refresh (no spurious re-resolve, no veil flicker).
        // A SUCCESSFUL update that changes the map DOES mint a new key (the lens re-resolves).
        let reviewed = tinyImage()
        func lensKey() -> DestinationLensEngine.Key {
            DestinationLensEngine.Key(photoID: f.id, destinationID: a, style: .mosaic(.square),
                                      faces: f.faces, distribute: m.distributeCache[a] ?? [:],
                                      reviewed: reviewed)
        }
        let keyAfterFailedRefresh = lensKey()

        m.setCurrentFrame(f)
        await gate.land(a, map: [lauren: true])    // the next successful refresh clears the staleness
        XCTAssertEqual(m.distributeLoadState(for: a), .loaded([lauren: true]))
        XCTAssertEqual(m.distributeDiagnosticSource(for: a), "cached(1)")
        XCTAssertEqual(lensKey(), keyAfterFailedRefresh,
                       "same map (kept through the failure, then re-confirmed) -> same key/fingerprint")

        m.setCurrentFrame(f)
        await gate.land(a, map: [:])               // a SUCCESSFUL genuinely-empty read is valid data...
        XCTAssertEqual(m.distributeCache[a], [:], "...and MAY replace the map (nobody consented)")
        XCTAssertEqual(m.distributeLoadState(for: a), .loaded([:]))
        XCTAssertEqual(m.coverage(of: f, in: a), 0)
        XCTAssertNotEqual(lensKey(), keyAfterFailedRefresh,
                          "a SUCCESSFUL update changed the map -> new key -> the lens re-resolves")
    }

    /// NOT-LOADED vs LOADED-EMPTY are distinguishable (`distributeLoadState`), both obscure-by-default
    /// (fail-closed) until a successful load — and a successful load with the member present keeps her.
    func test_notLoadedVsLoadedEmpty_distinguishable_bothObscure_untilSuccessfulLoadKeepsMember() async {
        let a = UUID(), lauren = UUID()
        let gate = DistributeGate()
        let m = model(streamingClickIDs: [a], distributeByClick: gate.read)
        let f = frame(faces: [laurenFace(lauren)])

        // NOT LOADED: no read has ever landed — absent from the cache, obscure-by-default.
        XCTAssertEqual(m.distributeLoadState(for: a), .notLoaded)
        XCTAssertEqual(m.coverage(of: f, in: a), 0)
        XCTAssertEqual(DestinationRender.verdicts(faces: f.faces,
                                                  distributeByPerson: m.distributeCache[a] ?? [:])[0].decision,
                       .obscure, "not-loaded: unconfirmed -> obscure (fail-closed)")

        // A FAILED first read is still NOT LOADED (no data ever) — never a phantom loaded-empty map.
        m.setCurrentFrame(f)
        await gate.land(a, map: nil)
        XCTAssertEqual(m.distributeLoadState(for: a), .notLoaded,
                       "a failed read on a never-loaded Click leaves it not-loaded (no error artefact cached)")
        XCTAssertNil(m.distributeCache[a])
        XCTAssertEqual(m.distributeDiagnosticSource(for: a), "absent+stale")

        // LOADED EMPTY: a successful "nobody consented" read — distinguishable from not-loaded, same obscure.
        m.setCurrentFrame(f)
        await gate.land(a, map: [:])
        XCTAssertEqual(m.distributeLoadState(for: a), .loaded([:]),
                       "loaded-empty is REAL data, distinct from not-loaded")
        XCTAssertEqual(m.coverage(of: f, in: a), 0)
        XCTAssertEqual(DestinationRender.verdicts(faces: f.faces,
                                                  distributeByPerson: m.distributeCache[a] ?? [:])[0].decision,
                       .obscure, "loaded-empty: membership lookup decides -> absent -> obscure")

        // A successful load WITH the member present keeps her clear.
        m.setCurrentFrame(f)
        await gate.land(a, map: [lauren: true])
        XCTAssertEqual(m.distributeLoadState(for: a), .loaded([lauren: true]))
        XCTAssertEqual(m.coverage(of: f, in: a), 1)
        XCTAssertEqual(DestinationRender.verdicts(faces: f.faces,
                                                  distributeByPerson: m.distributeCache[a] ?? [:])[0].decision,
                       .keep, "a successful load with the member present KEEPS her")
    }

    /// The refresh-in-flight diagnostic counter returns to zero once a sweep finishes (and survives
    /// cancel-and-replace without going negative or sticking positive).
    func test_distributeRefreshesInFlight_settlesToZero() async {
        let a = UUID()
        let gate = DistributeGate()
        let m = model(streamingClickIDs: [a], distributeByClick: gate.read)
        m.setCurrentFrame(frame())
        await waitForRefreshInFlight(m)
        XCTAssertGreaterThanOrEqual(m.distributeRefreshesInFlight, 1)
        m.setCurrentFrame(frame())   // cancel + replace: the cancelled sweep still decrements on exit
        await gate.land(a, map: [:]) // cancelled sweep's read returns -> it exits
        await gate.land(a, map: [:]) // live sweep's read lands -> it exits
        var attempts = 0
        while m.distributeRefreshesInFlight != 0, attempts < 200 { await Task.yield(); attempts += 1 }
        XCTAssertEqual(m.distributeRefreshesInFlight, 0)
        XCTAssertEqual(m.distributeDiagnosticSource(for: a), "cached(0)")
    }
}

@MainActor
private final class DistributeCacheTestRelay: StreamRelayApiClient {
    func listAllStreams(side: StreamSide) async throws -> [StreamEntry] { [] }
    func listStream(clickID: ClickID, side: StreamSide, cursor: String?) async throws -> StreamPage {
        StreamPage(entries: [], waitingCount: 0, nextCursor: nil, entitlementGated: false)
    }
    func subscribedClicks() async throws -> [StreamClick] { [] }
    func lightTableCaptures() async throws -> [StreamCapture] { [] }
    func fetchStreamBlobCiphertext(blobID: BlobID, knownClickID: ClickID? = nil) async throws -> StreamBlobCiphertextRef {
        throw StreamRelayError.malformedResponse
    }
    func publishStreamBlob(capture: StreamCapture, into click: ClickID, publishBatchID: UUID,
                           onProgress: (@Sendable (Double) -> Void)?) async throws -> PublishedBlob {
        throw StreamRelayError.malformedResponse
    }
    func retractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws { throw StreamRelayError.malformedResponse }
    func adminRetractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws { throw StreamRelayError.malformedResponse }
    func republishStreamBlob(oldBlobID: BlobID, correctedFrom capture: StreamCapture, expectedVersion: Int) async throws -> PublishedBlob {
        throw StreamRelayError.malformedResponse
    }
    func fetchForReblur(blobID: BlobID) async throws -> StreamBlobCiphertextRef { throw StreamRelayError.malformedResponse }
    func setDistribution(personID: PersonID, clickID: ClickID, distribute: Bool) async throws { throw StreamRelayError.malformedResponse }
    func withdrawDistribution(personID: PersonID, clickID: ClickID) async throws { throw StreamRelayError.malformedResponse }
    func setReceiveScope(clickID: ClickID, scope: ReceiveScope) async throws { throw StreamRelayError.malformedResponse }
    func syncStreamSubscription(provider: String, externalRef: String, tier: String,
                                renewsAt: Date?, trialEndsAt: Date?) async throws -> EntitlementStatus {
        throw StreamRelayError.malformedResponse
    }
}
