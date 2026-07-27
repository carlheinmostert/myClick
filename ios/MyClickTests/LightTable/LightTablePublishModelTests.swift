import XCTest
import CoreGraphics
@testable import MyClick

@MainActor
final class LightTablePublishModelTests: XCTestCase {

    private func tinyImage() -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }

    private func face(personID: PersonID?) -> FaceRecord {
        FaceRecord(rect: CGRect(x: 0, y: 0, width: 1, height: 1), isMatch: true, isHidden: false,
                   source: "detected", shape: "rect", name: nil, personID: personID)
    }

    /// A per-test ISOLATED armed-intent store. `ArmedClicksStore` persists the sticky armed intent (K28) in
    /// `UserDefaults.standard` under one stable key, so a model built with the default store would inherit
    /// (and leak) armed state from any earlier test that armed a destination — breaking isolation and making
    /// arm/disarm-ordering assertions order-dependent. Each model gets a fresh `UserDefaults` suite (removed
    /// first) so every test starts from an empty armed set.
    private func isolatedArmedStore() -> ArmedClicksStore {
        let suite = "test.armed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ArmedClicksStore(defaults: defaults)
    }

    private func model(streamingClickIDs: [UUID],
                       distribute: [ClickID: [PersonID: Bool]] = [:],
                       isFamilyClick: @escaping (UUID) -> Bool = { _ in false }) -> LightTablePublishModel {
        LightTablePublishModel(
            relay: NonPublishingRelay(),
            clickName: { id in "Click-\(id.uuidString.prefix(4))" },
            isFamilyClick: isFamilyClick,
            streamingClickIDs: streamingClickIDs,
            saveToMyPhotos: { _ in true },
            distributeByClick: { click in distribute[click] ?? [:] },
            armedStore: isolatedArmedStore())
    }

    private func awaitDistributeCache(_ model: LightTablePublishModel, clicks: [ClickID]) async {
        for _ in 0..<50 {
            if clicks.allSatisfy({ model.distributeCache[$0] != nil }) { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func test_validBands_showsAllStreamingClicksWhenFrameNil() {
        let streamingA = UUID(), streamingB = UUID()
        let m = model(streamingClickIDs: [streamingA, streamingB])
        let bands = m.validBands(for: nil)
        let clickIDs = Set(bands.filter { !$0.isMyPhotos }.map(\.id))
        XCTAssertEqual(clickIDs, Set([streamingA, streamingB]))
        XCTAssertTrue(bands.contains { $0.isMyPhotos })
    }

    func test_validBands_usesStreamingClicksNotProvenance() async {
        let streamingA = UUID(), streamingB = UUID()
        let provenanceOnly = UUID()
        let m = model(streamingClickIDs: [streamingA, streamingB])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [provenanceOnly],
                                    faces: [])
        m.setCurrentFrame(frame)

        let bandIDs = Set(m.validBands(for: frame).filter { !$0.isMyPhotos }.map(\.id))
        XCTAssertEqual(bandIDs, [streamingA, streamingB])
    }

    func test_isZeroClick_whenNoStreamingDestinations() {
        let m = model(streamingClickIDs: [])
        XCTAssertTrue(m.isZeroClick(nil))
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [UUID()], faces: [])
        XCTAssertTrue(m.isZeroClick(frame))
    }

    func test_coverage_countsFacesForNonContributingStreamingClick() async {
        let streaming = UUID()
        let person = UUID()
        let m = model(streamingClickIDs: [streaming], distribute: [streaming: [person: true]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [],
                                    faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [streaming])

        XCTAssertEqual(m.coverage(of: frame, in: streaming), 1)
        XCTAssertEqual(m.subjectIDs(of: frame, in: streaming), [person])
    }

    func test_validBands_liveStreamsPromoteAboveCoverageSortedNonLiveRows() async {
        let liveZero = UUID(), nonLiveHigh = UUID(), nonLiveLow = UUID()
        let pLow = UUID(), pHighA = UUID(), pHighB = UUID()
        let m = model(streamingClickIDs: [nonLiveLow, liveZero, nonLiveHigh],
                      distribute: [
                        liveZero: [:],
                        nonLiveLow: [pLow: true],
                        nonLiveHigh: [pHighA: true, pHighB: true]
                      ])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [nonLiveLow, liveZero, nonLiveHigh],
                                    faces: [face(personID: pLow), face(personID: pHighA), face(personID: pHighB)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [nonLiveLow, liveZero, nonLiveHigh])
        m.toggleArm(liveZero, for: frame)

        let clickBands = m.validBands(for: frame).filter { !$0.isMyPhotos }
        XCTAssertEqual(clickBands.map(\.id), [liveZero, nonLiveHigh, nonLiveLow])
    }

    func test_validBands_turningLiveOffDropsStreamBackIntoCoverageOrder() async {
        let first = UUID(), liveThenOff = UUID(), high = UUID()
        let pFirst = UUID(), pHighA = UUID(), pHighB = UUID()
        let m = model(streamingClickIDs: [first, liveThenOff, high],
                      distribute: [
                        first: [pFirst: true],
                        liveThenOff: [:],
                        high: [pHighA: true, pHighB: true]
                      ])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [first, liveThenOff, high],
                                    faces: [face(personID: pFirst), face(personID: pHighA), face(personID: pHighB)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [first, liveThenOff, high])

        m.toggleArm(liveThenOff, for: frame)
        XCTAssertEqual(m.validBands(for: frame).filter { !$0.isMyPhotos }.map(\.id),
                       [liveThenOff, high, first])

        m.toggleArm(liveThenOff, for: frame)
        XCTAssertEqual(m.validBands(for: frame).filter { !$0.isMyPhotos }.map(\.id),
                       [high, first, liveThenOff])
    }

    func test_validBands_liveMyPhotosPromotesAboveCoverageSortedNonLiveRows() async {
        let high = UUID(), low = UUID()
        let pHighA = UUID(), pHighB = UUID(), pLow = UUID()
        let m = model(streamingClickIDs: [low, high],
                      distribute: [
                        low: [pLow: true],
                        high: [pHighA: true, pHighB: true]
                      ])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [low, high],
                                    faces: [face(personID: pLow), face(personID: pHighA), face(personID: pHighB)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [low, high])

        m.toggleArm(m.myPhotosID, for: frame)

        XCTAssertEqual(m.validBands(for: frame).map(\.id), [m.myPhotosID, high, low])
    }

    func test_validBands_turningMyPhotosLiveOffDemotesAfterCoverageSortedRows() async {
        let high = UUID(), low = UUID()
        let pHighA = UUID(), pHighB = UUID(), pLow = UUID()
        let m = model(streamingClickIDs: [low, high],
                      distribute: [
                        low: [pLow: true],
                        high: [pHighA: true, pHighB: true]
                      ])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [low, high],
                                    faces: [face(personID: pLow), face(personID: pHighA), face(personID: pHighB)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [low, high])

        m.toggleArm(m.myPhotosID, for: frame)
        XCTAssertEqual(m.validBands(for: frame).map(\.id), [m.myPhotosID, high, low])

        m.toggleArm(m.myPhotosID, for: frame)
        XCTAssertEqual(m.validBands(for: frame).map(\.id), [high, low, m.myPhotosID])
    }

    func test_isZeroClick_hidesFamilyStreamingOnly() {
        let family = UUID()
        let m = model(streamingClickIDs: [family], isFamilyClick: { $0 == family })
        XCTAssertTrue(m.isZeroClick(nil))
    }

    func test_updateStreamingDestinations_addsAndRemovesBands() async {
        let clickA = UUID(), clickB = UUID()
        let m = model(streamingClickIDs: [clickA])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [])
        m.setCurrentFrame(frame)
        m.toggleArm(clickA, for: frame)
        XCTAssertTrue(m.isArmed(clickA))

        m.updateStreamingDestinations([clickB])
        let bandIDs = Set(m.validBands(for: frame).filter { !$0.isMyPhotos }.map(\.id))
        XCTAssertEqual(bandIDs, [clickB])
        XCTAssertFalse(m.isArmed(clickA))
    }

    // MARK: - the fit-to-content panel's default set (spec: light-table-streams-panel-fit-to-content-spec.md)
    //
    // `isCandidate` was declared and called from NOWHERE until the STREAMS panel started fitting its content.
    // It is now the predicate that decides which un-armed Clicks appear at the panel's small stop, which puts it
    // on the same surface as the armed set — the one a flick publishes into. Hence these tests.

    func test_isCandidate_unarmedClickWithFacesInThisPhoto() async {
        let candidate = UUID(), empty = UUID()
        let person = UUID()
        let m = model(streamingClickIDs: [candidate, empty],
                      distribute: [candidate: [person: true], empty: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [candidate, empty])

        let bands = m.validBands(for: frame)
        let candidateBand = bands.first { $0.id == candidate }!
        let emptyBand = bands.first { $0.id == empty }!
        let photosBand = bands.first { $0.isMyPhotos }!

        XCTAssertTrue(m.isCandidate(candidateBand, frame: frame))
        XCTAssertFalse(m.isCandidate(emptyBand, frame: frame), "no faces for this Click in this photo")
        XCTAssertFalse(m.isCandidate(photosBand, frame: frame), "My Photos is a save, not a recognition target")
        XCTAssertFalse(m.isCandidate(candidateBand, frame: nil), "no photo, no candidacy")
    }

    /// ARMED IS NOT CANDIDATE. The two predicates partition the set the panel shows — armed rows come in through
    /// the armed branch — and this is also the line that keeps `isCandidate` distinct from the chip's GREEN
    /// coverage colour, which fires on `coverage > 0` alone and so covers armed chips too (INV-2 freezes that).
    func test_isCandidate_isFalseOnceTheClickIsArmed() async {
        let click = UUID(), person = UUID()
        let m = model(streamingClickIDs: [click], distribute: [click: [person: true]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [click])
        XCTAssertTrue(m.isCandidate(m.validBands(for: frame).first { $0.id == click }!, frame: frame))

        m.toggleArm(click, for: frame)
        XCTAssertFalse(m.isCandidate(m.validBands(for: frame).first { $0.id == click }!, frame: frame))
    }

    /// The default set is LIVE + CANDIDATES + MY PHOTOS, and nothing else. The un-armed Click with no faces in
    /// this photo is the row the small stop exists to leave out.
    func test_defaultBands_liveAndCandidatesAndMyPhotos_inValidBandsOrder() async {
        let armedEmpty = UUID(), candidate = UUID(), hidden = UUID()
        let person = UUID()
        let m = model(streamingClickIDs: [armedEmpty, candidate, hidden],
                      distribute: [armedEmpty: [:], candidate: [person: true], hidden: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [armedEmpty, candidate, hidden])
        m.toggleArm(armedEmpty, for: frame)

        // Armed first, then coverage-descending, then My Photos last while unarmed — the SAME order at both
        // stops; only the membership differs.
        XCTAssertEqual(m.validBands(for: frame).map(\.id),
                       [armedEmpty, candidate, hidden, m.myPhotosID])
        XCTAssertEqual(m.defaultBands(for: frame).map(\.id),
                       [armedEmpty, candidate, m.myPhotosID])
        XCTAssertEqual(m.hiddenBandCount(from: m.validBands(for: frame), frame: frame), 1)
    }

    /// AN ARMED DESTINATION IS NEVER LEFT OUT, even with zero faces in this photo — that is the whole
    /// no-fully-collapsed constraint. A flick publishes into the armed set, so an armed row the photographer
    /// cannot see is a photo they can send somewhere they are not looking.
    func test_defaultBands_alwaysCarriesEveryArmedDestination() async {
        let armedEmpty = UUID(), other = UUID()
        let m = model(streamingClickIDs: [armedEmpty, other], distribute: [armedEmpty: [:], other: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [armedEmpty, other])
        m.toggleArm(armedEmpty, for: frame)
        m.toggleArm(m.myPhotosID, for: frame)

        let shown = Set(m.defaultBands(for: frame).map(\.id))
        XCTAssertTrue(shown.contains(armedEmpty))
        XCTAssertTrue(shown.contains(m.myPhotosID))
        XCTAssertFalse(shown.contains(other))
    }

    /// The handle's GREYED, inert state: nothing is hidden, so there is nothing for it to reveal. This is the
    /// count that must not be rendered as "0 more".
    func test_hiddenBandCount_isZeroWhenTheSmallStopAlreadyHoldsEverything() async {
        let armed = UUID(), candidate = UUID()
        let person = UUID()
        let m = model(streamingClickIDs: [armed, candidate],
                      distribute: [armed: [:], candidate: [person: true]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [], faces: [face(personID: person)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [armed, candidate])
        m.toggleArm(armed, for: frame)

        XCTAssertEqual(m.hiddenBandCount(from: m.validBands(for: frame), frame: frame), 0)
        XCTAssertEqual(m.defaultBands(for: frame).count, m.validBands(for: frame).count)
    }

    /// NOT STICKY IS SAFE BECAUSE ARMING IS DURABLE. Expansion is dropped on every page turn; what the
    /// photographer went looking for when they expanded — an arm — survives the page, the surface exit and the
    /// relaunch (INV-1 / K28). This is the invariant that lets the panel throw the tall state away.
    func test_arming_survivesPaging_soExpansionDoesNotNeedTo() async {
        let click = UUID()
        let m = model(streamingClickIDs: [click], distribute: [click: [:]])
        let first = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
        let next = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
        m.setCurrentFrame(first)
        await awaitDistributeCache(m, clicks: [click])
        m.toggleArm(click, for: first)

        m.setCurrentFrame(next)
        XCTAssertTrue(m.isArmed(click))
        XCTAssertTrue(m.defaultBands(for: next).contains { $0.id == click })
    }

    // MARK: - the two empty states say different things

    func test_isNothingLive_whenClicksExistButNoneIsArmed() async {
        let click = UUID()
        let m = model(streamingClickIDs: [click], distribute: [click: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [click])

        XCTAssertTrue(m.isNothingLive(frame))
        XCTAssertFalse(m.isZeroClick(frame))

        m.toggleArm(click, for: frame)
        XCTAssertFalse(m.isNothingLive(frame))
    }

    /// Arming My Photos alone is still something live — the panel has a destination to show, so the
    /// "choose a Click" nudge would be wrong.
    func test_isNothingLive_isFalseWhenOnlyMyPhotosIsArmed() async {
        let click = UUID()
        let m = model(streamingClickIDs: [click], distribute: [click: [:]])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [click])
        m.toggleArm(m.myPhotosID, for: frame)
        XCTAssertFalse(m.isNothingLive(frame))
    }

    /// The two states are separate and stay separate. Zero-Click never reads as nothing-live, because
    /// "choose a Click" is nonsense when there is no Click to choose.
    func test_isNothingLive_isFalseInTheZeroClickState() {
        let m = model(streamingClickIDs: [])
        XCTAssertTrue(m.isZeroClick(nil))
        XCTAssertFalse(m.isNothingLive(nil))
    }

    func test_failurePresentation_offlineURLError() {
        let offline = URLError(.notConnectedToInternet)
        let copy = LightTablePublishModel.failurePresentation(for: offline,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "No connection")
        XCTAssertTrue(copy.message.contains("offline") || copy.message.contains("Airplane Mode"))
        XCTAssertEqual(copy.shortSummary, "no connection")
    }

    func test_failurePresentation_networkConnectionLost() {
        let lost = URLError(.networkConnectionLost)
        let copy = LightTablePublishModel.failurePresentation(for: lost,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "No connection")
        XCTAssertTrue(copy.message.contains("internet"))
    }

    func test_failurePresentation_timedOut() {
        let timedOut = URLError(.timedOut)
        let copy = LightTablePublishModel.failurePresentation(for: timedOut,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "Connection timed out")
        XCTAssertTrue(copy.message.contains("too long"))
    }

    func test_failurePresentation_staleGroupKey() {
        let copy = LightTablePublishModel.failurePresentation(for: StreamRelayError.staleGroupKeyVersion,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "Click key out of date")
        XCTAssertTrue(copy.message.contains("encryption key"))
    }

    func test_failurePresentation_unwrapsUnderlyingURLError() {
        let wrapped = NSError(domain: "test", code: 1,
                              userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)])
        let copy = LightTablePublishModel.failurePresentation(for: wrapped,
                                                              destination: "Class 3B",
                                                              isMyPhotos: false)
        XCTAssertEqual(copy.title, "No connection")
    }

    func test_failurePresentation_myPhotosSaveFailed() {
        let copy = LightTablePublishModel.failurePresentation(for: nil,
                                                              destination: "My Photos",
                                                              isMyPhotos: true,
                                                              myPhotosSaveFailed: true)
        XCTAssertEqual(copy.title, "Couldn't save to My Photos")
        XCTAssertTrue(copy.message.contains("Nothing was saved"))
    }
}

@MainActor
private final class NonPublishingRelay: StreamRelayApiClient {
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
