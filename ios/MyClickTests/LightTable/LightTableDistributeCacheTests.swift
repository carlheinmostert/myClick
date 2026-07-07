import XCTest
import CoreGraphics
@testable import MyClick

/// The distribute (consent) cache's population timing — the PRIME SUSPECT probes for the build-1513 lens
/// verdict nondeterminism. These tests pin, with gated async reads, exactly how `distributeCache` behaves
/// when reads land partially, out of order, or degraded — and DOCUMENT (not endorse) the two conflations
/// the instrumentation exposes:
///
///   CONFLATION 1 (absence vs not-loaded): `distributeCache[click] ?? [:]` — a Click whose read has not
///   landed (cold, cancelled mid-sweep) is indistinguishable at the decision site from a Click whose read
///   landed with "nobody consented". Both over-blur (fail-closed, no leak), but they render DIFFERENTLY
///   from the settled truth, keyed to per-photo refresh timing.
///
///   CONFLATION 2 (error vs empty): `PublishContext.live`'s `distributeByClick` maps ANY thrown read to
///   `[:]`, and `refreshDistributeForStreamingDestinations` writes that `[:]` INTO the cache — clobbering a
///   previously-good map. One transient read failure during any later photo swap makes a TRUE member
///   render obscured until a subsequent successful refresh, which is exactly a "randomly wrong per photo"
///   signature (over-blur direction only).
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

    /// A per-Click gate: `distributeByClick` suspends until the test releases that Click's read with a map.
    @MainActor
    private final class DistributeGate {
        private var waiting: [UUID: [CheckedContinuation<[UUID: Bool], Never>]] = [:]
        var read: (UUID) async -> [UUID: Bool] {
            { [weak self] clickID in
                await withCheckedContinuation { continuation in
                    guard let self else { continuation.resume(returning: [:]); return }
                    self.waiting[clickID, default: []].append(continuation)
                }
            }
        }
        func land(_ clickID: UUID, map: [UUID: Bool]) async {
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
                       distributeByClick: @escaping (UUID) async -> [UUID: Bool]) -> LightTablePublishModel {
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
        XCTAssertEqual(m.distributeCache[b], [:], "B landed EMPTY — now indistinguishable from a failed read")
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

    // MARK: CONFLATION 2 — a degraded (error->empty) re-read clobbers a good map (DOCUMENTED, not endorsed)

    /// DOCUMENTS the flagged behaviour: the live `distributeByClick` maps any error to `[:]`, and the
    /// refresh writes that `[:]` over a previously-good cache entry. Coverage for a TRUE member drops
    /// 1 -> 0 on a transient failure, and the destination lens re-blurs her, until a later successful
    /// refresh restores the map — the "randomly wrong per photo" over-blur signature. If this behaviour is
    /// ever fixed (e.g. errors preserve the last-good map), THIS test should be updated to pin the fix.
    func test_CONFLATION_failedReread_clobbersGoodMapWithEmpty_memberRendersObscured() async {
        let a = UUID(), lauren = UUID()
        let gate = DistributeGate()
        let m = model(streamingClickIDs: [a], distributeByClick: gate.read)
        let f = frame(faces: [laurenFace(lauren)])

        m.setCurrentFrame(f)
        await gate.land(a, map: [lauren: true])    // good read: Lauren is a confirmed member
        XCTAssertEqual(m.coverage(of: f, in: a), 1)
        XCTAssertEqual(DestinationRender.verdicts(faces: f.faces,
                                                  distributeByPerson: m.distributeCache[a] ?? [:])[0].decision,
                       .keep)

        m.setCurrentFrame(f)                       // any photo re-centre triggers a re-read...
        await gate.land(a, map: [:])               // ...which fails transiently -> the error-as-empty map
        XCTAssertEqual(m.distributeCache[a], [:],
                       "CONFLATION: the failed read CLOBBERED the good map (error indistinguishable from empty)")
        XCTAssertEqual(m.coverage(of: f, in: a), 0)
        let verdict = DestinationRender.verdicts(faces: f.faces,
                                                 distributeByPerson: m.distributeCache[a] ?? [:])[0]
        XCTAssertEqual(verdict.decision, .obscure, "the TRUE member now renders obscured (over-blur, no leak)")
        XCTAssertEqual(verdict.reason, .absentFromMap)

        m.setCurrentFrame(f)
        await gate.land(a, map: [lauren: true])    // the next successful refresh heals it
        XCTAssertEqual(m.coverage(of: f, in: a), 1, "…and heals only on the NEXT successful refresh")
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
