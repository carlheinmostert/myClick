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
