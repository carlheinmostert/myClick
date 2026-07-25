import XCTest
import CoreGraphics
@testable import MyClick

@MainActor
final class LightTablePublishModelLensTests: XCTestCase {

    private func tinyImage() -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }

    private func isolatedArmedStore() -> ArmedClicksStore {
        let suite = "test.lens.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ArmedClicksStore(defaults: defaults)
    }

    private func model(streamingClickIDs: [UUID]) -> LightTablePublishModel {
        LightTablePublishModel(
            relay: LensTestRelay(),
            clickName: { id in "Click-\(id.uuidString.prefix(4))" },
            streamingClickIDs: streamingClickIDs,
            saveToMyPhotos: { _ in true },
            armedStore: isolatedArmedStore())
    }

    private func frame() -> LightTableFrame {
        LightTableFrame(id: UUID(), thumbnail: tinyImage(), contributingClickIDs: [], faces: [])
    }

    /// At rest nothing is viewed (your copy). setViewing arms nothing — viewing is independent of arming.
    func test_viewing_independentOfArming() {
        let a = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        XCTAssertNil(m.viewingDestinationID)
        m.setViewing(a, for: f)
        XCTAssertTrue(m.isViewing(a))
        XCTAssertFalse(m.armedClicks.contains(a), "viewing must not arm")
    }

    /// RADIO: activating another destination switches the view; at most one active view at a time.
    func test_viewing_radio_atMostOne() {
        let a = UUID(), b = UUID()
        let m = model(streamingClickIDs: [a, b])
        let f = frame()
        m.setViewing(a, for: f)
        m.setViewing(b, for: f)
        XCTAssertTrue(m.isViewing(b))
        XCTAssertFalse(m.isViewing(a))
    }

    /// Re-activating the current view (or clearing) returns to your copy.
    func test_toggleViewing_returnsToYourCopy() {
        let a = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        m.toggleViewing(a, for: f)
        XCTAssertTrue(m.isViewing(a))
        m.toggleViewing(a, for: f)
        XCTAssertNil(m.viewingDestinationID)
        XCTAssertNil(m.activeLensName)
    }

    /// Arming does not change the view; the two are orthogonal.
    func test_arming_doesNotChangeView() {
        let a = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        m.toggleArm(a, for: f)
        XCTAssertTrue(m.armedClicks.contains(a))
        XCTAssertNil(m.viewingDestinationID, "arming must not start a view")
    }

    /// The active lens NAME feeds the corner label ("Lens: <name>"); nil for your copy ("Lens: As Taken").
    func test_activeLensName_namesCurrentView() {
        let a = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        XCTAssertNil(m.activeLensName)
        m.setViewing(a, for: f)
        XCTAssertEqual(m.activeLensName, m.name(for: a))
    }

    /// Viewing an invalid destination (not a valid band) is ignored (fail-safe, no phantom lens).
    func test_setViewing_invalidDestination_ignored() {
        let a = UUID(), bogus = UUID()
        let m = model(streamingClickIDs: [a])
        let f = frame()
        m.setViewing(bogus, for: f)
        XCTAssertNil(m.viewingDestinationID)
    }
}

@MainActor
private final class LensTestRelay: StreamRelayApiClient {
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
