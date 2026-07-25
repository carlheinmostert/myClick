import XCTest
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
@testable import MyClick

/// Row E — hide-from-timeline display filter (mirrors heart persistence posture).
@MainActor
final class StreamHideTests: XCTestCase {
    private var dir: URL!
    private let cacheKey = InMemoryStoreKeyProvider()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("stream-hide-\(UUID().uuidString)")
        AppSettings.storeStreamShowHiddenPhotos(false)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeCache() throws -> StreamDisplayCacheStore {
        try StreamDisplayCacheStore(directory: dir, keyProvider: cacheKey)
    }
    /// PROTOCOL.md §8.22 — hide now lives in the durable user-state store (keyed by the publication), not the
    /// §8.10 display cache. Relocated (not inverted): the same persistence assertions, against the new store.
    private func makeUserState() throws -> StreamUserStateStore {
        try StreamUserStateStore(directory: dir.appendingPathComponent("userstate"), keyProvider: cacheKey)
    }

    private func tinyJPEG() throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let cg = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    func test_setHiddenFromStream_persistsInSidecar() throws {
        let id = UUID()
        let userState = try makeUserState()
        // §8.22 mints on demand — no display-cache store required for the mark to land.
        try userState.setHiddenFromStream(id, true)
        XCTAssertTrue(userState.hiddenFromStream(id))
        XCTAssertTrue(userState.hiddenPhotoIDs().contains(id))
    }

    func test_hidePhoto_updatesViewModelAndSidecar() throws {
        let id = UUID()
        let userState = try makeUserState()

        let vm = StreamViewModel(api: HideTestRelay(), readState: ReadStateStore(), userState: userState)
        vm.hidePhoto(id)

        XCTAssertTrue(vm.isPhotoHidden(id))
        XCTAssertTrue(userState.hiddenFromStream(id))
    }

    func test_photoTimelineOpacity_dimmedWhenShowingHidden() throws {
        let id = UUID()
        let userState = try makeUserState()

        let vm = StreamViewModel(api: HideTestRelay(), readState: ReadStateStore(), userState: userState)
        vm.hidePhoto(id)
        vm.showHiddenPhotos = true

        XCTAssertEqual(vm.photoTimelineOpacity(id), 0.42, accuracy: 0.001)
    }
}

@MainActor
private final class HideTestRelay: StreamRelayApiClient {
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
