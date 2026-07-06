import XCTest
import CoreGraphics
@testable import MyClick

/// Regression tests for the publish-side subject-id wiring (`fix/publish-subject-person-ids`).
///
/// ROOT CAUSE this guards: the Stream publish pipeline recorded NO subject person ids, so every published
/// blob landed on the relay with zero `stream_blob_subject` rows. That broke `receive_scope='mine'` delivery
/// entirely — a member who should only receive photos of their own children (the `_stream_blob_deliverable_to`
/// gate, which delivers a 'mine'-scope member a blob only if they guardian one of its subjects) got NOTHING,
/// because no blob had subjects. The fix threads the real on-device recognised + sharing-on (kept-clear)
/// subject ids — the SAME face set `coverage(of:in:)` counts — into `StreamCapture.subjectPersonIDsByClick`,
/// and `publishStreamBlob` picks `capture.subjectPersonIDs(in: click)` to pass as `p_subject_person_ids`.
///
/// These prove the on-device populator (`LightTablePublishModel.subjectIDs(of:in:)`, which `streamCapture`
/// builds the capture from) and the per-Click selection (`StreamCapture.subjectPersonIDs(in:)`, the exact
/// expression `publishStreamBlob` passes to the RPC) agree with the coverage count, are non-empty for a Click
/// with kept-clear subjects, and are empty when none — without any network (the real RPC is exercised on
/// device/staging; these isolate the value threading).
@MainActor
final class StreamCaptureSubjectsTests: XCTestCase {

    // A 4×4 white CGImage — a valid thumbnail for the DEBUG `LightTableFrame` memberwise init.
    private func tinyImage() -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }

    private func face(personID: PersonID?, isMatch: Bool = true, isHidden: Bool = false) -> FaceRecord {
        FaceRecord(rect: CGRect(x: 0, y: 0, width: 1, height: 1), isMatch: isMatch, isHidden: isHidden,
                   source: "detected", shape: "rect", name: nil, personID: personID)
    }

    /// A model whose `distributeByClick` returns a fixed per-Click sharing-on map, so `coverage` /
    /// `subjectIDs` read a deterministic cache.
    private func model(distribute: [ClickID: [PersonID: Bool]],
                       streamingClickIDs: [ClickID]? = nil) -> LightTablePublishModel {
        let clickA = UUID(), clickB = UUID()
        let ids = streamingClickIDs ?? [clickA, clickB]
        return LightTablePublishModel(
            relay: NonPublishingRelay(),
            clickName: { _ in "Click" },
            streamingClickIDs: ids,
            saveToMyPhotos: { _ in true },
            distributeByClick: { click in distribute[click] ?? [:] })
    }

    /// Wait (bounded) for the model's async distribute refresh to populate the cache for `clicks`.
    private func awaitDistributeCache(_ model: LightTablePublishModel, clicks: [ClickID]) async {
        for _ in 0..<50 {   // up to ~0.5s
            if clicks.allSatisfy({ model.distributeCache[$0] != nil }) { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: subjectIDs matches coverage, per Click — the populator the capture is built from

    func test_subjectIDs_matchCoverage_perClick() async throws {
        let clickA = UUID(), clickB = UUID()
        let p1 = UUID(), p2 = UUID(), p3 = UUID()
        // clickA: p1 sharing-ON, p2 sharing-OFF.  clickB: p3 sharing-ON.
        let distribute: [ClickID: [PersonID: Bool]] = [
            clickA: [p1: true, p2: false],
            clickB: [p3: true],
        ]
        let m = model(distribute: distribute, streamingClickIDs: [clickA, clickB])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [clickA, clickB],
                                    faces: [
                                        face(personID: p1),                 // A: kept-clear → counts
                                        face(personID: p2),                 // A: sharing-off → excluded
                                        face(personID: p3),                 // B: kept-clear → counts
                                        face(personID: nil),                // no real id → excluded (fail-closed)
                                        face(personID: UUID(), isHidden: true),  // hidden → excluded
                                        face(personID: UUID(), isMatch: false),  // stranger → excluded
                                    ])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [clickA, clickB])

        // Per-Click subject id list == exactly the kept-clear subjects, and its count == coverage.
        XCTAssertEqual(Set(m.subjectIDs(of: frame, in: clickA)), [p1])
        XCTAssertEqual(m.subjectIDs(of: frame, in: clickA).count, m.coverage(of: frame, in: clickA))
        XCTAssertEqual(Set(m.subjectIDs(of: frame, in: clickB)), [p3])
        XCTAssertEqual(m.subjectIDs(of: frame, in: clickB).count, m.coverage(of: frame, in: clickB))
    }

    func test_subjectIDs_emptyWhenNoneSharingOn() async throws {
        let click = UUID()
        let p1 = UUID()
        let m = model(distribute: [click: [p1: false]], streamingClickIDs: [click])
        let frame = LightTableFrame(id: UUID(), thumbnail: tinyImage(),
                                    contributingClickIDs: [click], faces: [face(personID: p1)])
        m.setCurrentFrame(frame)
        await awaitDistributeCache(m, clicks: [click])

        XCTAssertTrue(m.subjectIDs(of: frame, in: click).isEmpty)
        XCTAssertEqual(m.coverage(of: frame, in: click), 0)
    }

    // MARK: StreamCapture.subjectPersonIDs(in:) — the exact value publishStreamBlob passes to the RPC

    func test_capture_perClickSelection_isWhatPublishPasses() {
        let clickA = UUID(), clickB = UUID()
        let p1 = UUID(), p3 = UUID()
        // A capture carrying subjects per Click, mirroring what `streamCapture(for:into:)` builds.
        let capture = StreamCapture(
            contributingClickIDs: [clickA, clickB],
            coverageByClick: [clickA: 1, clickB: 1],
            subjectPersonIDsByClick: [clickA: [p1], clickB: [p3]],
            faceCount: 2, renderSeed: 1)

        // `publishStreamBlob` does `let subjects = capture.subjectPersonIDs(in: click)` — it must pick THIS
        // Click's subjects, NON-empty, so `p_subject_person_ids` is populated and 'mine'-scope delivery works.
        XCTAssertEqual(capture.subjectPersonIDs(in: clickA), [p1])
        XCTAssertEqual(capture.subjectPersonIDs(in: clickB), [p3])
        // A non-contributing / no-subject Click selects an empty list — the blob still lands (visible to
        // `.all` members) but reaches no 'mine'-scope member, which is correct (no own-child subject to match).
        XCTAssertTrue(capture.subjectPersonIDs(in: UUID()).isEmpty)
    }

    func test_capture_emptyByDefault_forMockOrNormalMode() {
        // A capture built without subjects (mock / Normal-Mode / zero-Click) selects empty for every Click —
        // the honest "no recognised subjects to route" state, not a crash.
        let click = UUID()
        let capture = StreamCapture(contributingClickIDs: [click],
                                    coverageByClick: [click: 0], faceCount: 0, renderSeed: 1)
        XCTAssertTrue(capture.subjectPersonIDs(in: click).isEmpty)
    }

    func test_publishStreamBlob_succeedsForNonContributingStreamingClick() async throws {
        let mock = MockStreamRelayApiClient()
        let provenanceOnly = UUID()
        let streamingTarget = mock.swimSquadID
        let capture = StreamCapture(contributingClickIDs: [provenanceOnly],
                                    coverageByClick: [provenanceOnly: 1], faceCount: 1, renderSeed: 99)
        let blob = try await mock.publishStreamBlob(capture: capture, into: streamingTarget,
                                                    publishBatchID: UUID(), onProgress: nil)
        XCTAssertEqual(blob.clickID, streamingTarget)
        XCTAssertEqual(blob.captureID, capture.id)
    }
}

// MARK: - NonPublishingRelay — a minimal StreamRelayApiClient for the model's non-network computations.
//
// `LightTablePublishModel` only touches the relay on a flick (publish); these tests drive coverage/subjectIDs
// only, so every method fails loud if reached (no test here should ever call them).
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
