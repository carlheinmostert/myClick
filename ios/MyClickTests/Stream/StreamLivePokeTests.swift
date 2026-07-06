import XCTest
@testable import MyClick

/// Flavor B (ADR-0029): foreground Stream poke reloads the open feed without pull-to-refresh.
@MainActor
final class StreamLivePokeTests: XCTestCase {
    private let clickID = UUID()
    private let blobID = UUID()

    override func setUp() {
        AppSettings.storeStreamSide(.inbound)
        AppSettings.storeStreamHiddenClicks([])
    }

    func test_handleLivePoke_noOpWhenStreamOffScreen() async {
        let api = ListingCountRelay(clickID: clickID)
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.setStreamOnScreen(false)
        vm.setAppActive(true)

        await vm.handleLivePoke(makePoke())

        XCTAssertEqual(api.listCount, 1, "only the initial load should list")
    }

    func test_handleLivePoke_reloadsWhenStreamOnScreen() async {
        let api = ListingCountRelay(clickID: clickID)
        let vm = StreamViewModel(api: api, readState: ReadStateStore())
        await vm.load()
        vm.setStreamOnScreen(true)
        vm.setAppActive(true)

        await vm.handleLivePoke(makePoke())

        XCTAssertGreaterThanOrEqual(api.listCount, 2, "poke should trigger a reload list")
    }

    private func makePoke() -> StreamPokePayload {
        let userInfo: [AnyHashable: Any] = [
            "click_id": clickID.uuidString,
            "blob_id": blobID.uuidString,
            "signed_url": "https://example.test/blob",
            "wrapped_blob_key": "AA==",
            "gkv_id": UUID().uuidString,
            "count": 1,
        ]
        return StreamPokePayload(userInfo: userInfo)!
    }
}

@MainActor
private final class ListingCountRelay: StreamRelayApiClient {
    let clickID: ClickID
    private(set) var listCount = 0

    init(clickID: ClickID) { self.clickID = clickID }

    func listAllStreams(side: StreamSide) async throws -> [StreamEntry] {
        listCount += 1
        return []
    }
    func listStream(clickID: ClickID, side: StreamSide, cursor: String?) async throws -> StreamPage {
        StreamPage(entries: [], waitingCount: 0, nextCursor: nil, entitlementGated: false)
    }
    func subscribedClicks() async throws -> [StreamClick] {
        [StreamClick(id: clickID, name: "Class", streamTTLDays: 30)]
    }
    func fetchStreamBlobCiphertext(blobID: BlobID, knownClickID: ClickID? = nil) async throws -> StreamBlobCiphertextRef {
        throw StreamRelayError.malformedResponse
    }
    func retractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws {}
    func publishStreamBlob(capture: StreamCapture, into click: ClickID, publishBatchID: UUID,
                           onProgress: (@Sendable (Double) -> Void)?) async throws -> PublishedBlob {
        throw StreamRelayError.malformedResponse
    }
    func adminRetractStreamBlob(blobID: BlobID, expectedVersion: Int) async throws {
        throw StreamRelayError.malformedResponse
    }
    func republishStreamBlob(oldBlobID: BlobID, correctedFrom capture: StreamCapture, expectedVersion: Int) async throws -> PublishedBlob {
        throw StreamRelayError.malformedResponse
    }
    func fetchForReblur(blobID: BlobID) async throws -> StreamBlobCiphertextRef {
        throw StreamRelayError.malformedResponse
    }
    func setDistribution(personID: PersonID, clickID: ClickID, distribute: Bool) async throws {
        throw StreamRelayError.malformedResponse
    }
    func withdrawDistribution(personID: PersonID, clickID: ClickID) async throws {
        throw StreamRelayError.malformedResponse
    }
    func setReceiveScope(clickID: ClickID, scope: ReceiveScope) async throws {
        throw StreamRelayError.malformedResponse
    }
    func syncStreamSubscription(provider: String, externalRef: String, tier: String,
                                renewsAt: Date?, trialEndsAt: Date?) async throws -> EntitlementStatus {
        throw StreamRelayError.malformedResponse
    }
    func lightTableCaptures() async throws -> [StreamCapture] { [] }
}
