import AVFoundation
import CoreGraphics
import CoreVideo
import XCTest
@testable import MyClick

/// Pre-device regression gate for video correction. The fixture is generated pixels and Pass-1
/// metadata only: it has no people, embeddings, camera-roll state, or biometric media.
@MainActor
final class VideoCorrectionVerificationGateTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("video-correction-gate-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func test_correctionLifecycle_replacesReadableAsset_restoresClampedTime_andAdvancesGeneration() async throws {
        let store = try makeStore()
        let firstMovie = try Self.syntheticMovie(durationSeconds: 16, shade: 0.24)
        let secondMovie = try Self.syntheticMovie(durationSeconds: 16, shade: 0.62)
        let trackID = UUID()
        let timeline = fixtureTimeline(trackID: trackID)
        let id = try store.putRenderingVideo(originalMovie: Data("sealed-source".utf8),
                                             placeholderThumbnail: image())
        try store.setVideoRender(id: id, renderMovie: firstMovie, posterRender: image(),
                                 faces: timeline.posterFaces(nativeSize: CGSize(width: 96, height: 64),
                                                             transform: .identity),
                                 videoTracks: timeline)
        let session = LightTableSession(store: store)
        try session.load()
        session.applyVideoRender(id: id, poster: image(),
                                 faces: timeline.posterFaces(nativeSize: CGSize(width: 96, height: 64),
                                                             transform: .identity),
                                 timeline: timeline)
        XCTAssertEqual(session.videoRenderRevision(for: id), 1)

        let controller = EmbeddedRenderMovieController()
        let firstURL = try session.renderMovieTempFileURL(for: id)
        controller.load(url: firstURL, frameID: id, revision: 1, restoringAt: 14)
        try await waitUntil { controller.durationSeconds > 10 }
        XCTAssertLessThanOrEqual(controller.requestedSeconds, controller.durationSeconds)
        let oldPlayer = try XCTUnwrap(controller.player)

        var enqueued: UUID?
        XCTAssertTrue(session.showAnywayTrack(id: id, trackID: trackID, reRender: { enqueued = $0 }))
        XCTAssertEqual(enqueued, id)
        XCTAssertTrue(session.isVideoCorrectionPending(id), "both surfaces must block stale interaction")
        XCTAssertEqual(session.visibleFrames.first?.videoTracks?.tracks.first?.editorialReveal, true)

        // The worker's completed Pass-2 result is the commit point. It supplies new readable bytes
        // and the requested Show-anyway state before either surface replaces its player.
        let revealed = timeline.applyingEditorialReveal(trackID: trackID)
        try store.setVideoRender(id: id, renderMovie: secondMovie, posterRender: image(),
                                 faces: revealed.posterFaces(nativeSize: CGSize(width: 96, height: 64),
                                                             transform: .identity),
                                 videoTracks: revealed)
        session.applyVideoRender(id: id, poster: image(),
                                 faces: revealed.posterFaces(nativeSize: CGSize(width: 96, height: 64),
                                                             transform: .identity),
                                 timeline: revealed)
        XCTAssertFalse(session.isVideoCorrectionPending(id))
        XCTAssertEqual(session.videoRenderRevision(for: id), 2)
        XCTAssertEqual(session.visibleFrames.first?.videoTracks?.tracks.first?.editorialReveal, true,
                       "Show anyway must be in the next render request/result")

        XCTAssertTrue(session.showAnywayTrack(id: id, trackID: trackID, reveal: false, reRender: { enqueued = $0 }))
        XCTAssertEqual(enqueued, id)
        XCTAssertTrue(session.isVideoCorrectionPending(id))
        XCTAssertEqual(session.visibleFrames.first?.videoTracks?.tracks.first?.editorialReveal, false,
                       "Blur again must alter the new render request")
        let blurredAgain = revealed.applyingEditorialObscure(trackID: trackID)
        try store.setVideoRender(id: id, renderMovie: firstMovie, posterRender: image(),
                                 faces: blurredAgain.posterFaces(nativeSize: CGSize(width: 96, height: 64),
                                                                 transform: .identity),
                                 videoTracks: blurredAgain)
        session.applyVideoRender(id: id, poster: image(),
                                 faces: blurredAgain.posterFaces(nativeSize: CGSize(width: 96, height: 64),
                                                                 transform: .identity),
                                 timeline: blurredAgain)
        XCTAssertFalse(session.isVideoCorrectionPending(id))
        XCTAssertEqual(session.videoRenderRevision(for: id), 3)

        let replacementURL = try session.renderMovieTempFileURL(for: id)
        let replacementAsset = AVURLAsset(url: replacementURL)
        let replacementIsPlayable = try await replacementAsset.load(.isPlayable)
        let replacementDuration = try await replacementAsset.load(.duration)
        XCTAssertTrue(replacementIsPlayable)
        XCTAssertGreaterThan(CMTimeGetSeconds(replacementDuration), 10)
        controller.load(url: replacementURL, frameID: id, revision: 3,
                        restoringAt: controller.currentSeconds)
        try await waitUntil { controller.loadedRevision == 3 && controller.durationSeconds > 10 }
        XCTAssertFalse(controller.player === oldPlayer, "old player cannot remain current after a generation change")
        XCTAssertEqual(controller.loadedRevision, 3)
        XCTAssertLessThanOrEqual(controller.currentSeconds, controller.durationSeconds)
        XCTAssertEqual(controller.currentSeconds, 14, accuracy: 0.5)

        #if DEBUG
        let snapshot = controller.correctionDiagnostic(markerCount: 1, renderPhase: "ready")
        XCTAssertEqual(snapshot.generation, 3)
        XCTAssertEqual(snapshot.playerStatus, .ready)
        XCTAssertEqual(snapshot.markerCount, 1)
        XCTAssertEqual(snapshot.renderPhase, "ready")
        XCTAssertNotNil(snapshot.assetIdentity)
        #endif
        controller.tearDown()
    }

    func test_unreadableReplacement_failsExplicitly_withoutKeepingOldPlayer() async throws {
        let controller = EmbeddedRenderMovieController()
        let unreadable = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        FileManager.default.createFile(atPath: unreadable.path, contents: Data(), attributes: nil)
        defer { try? FileManager.default.removeItem(at: unreadable) }

        controller.load(url: unreadable, frameID: UUID(), revision: 7, restoringAt: 6)
        try await waitUntil { controller.loadFailure != nil }
        XCTAssertFalse(controller.isReady)
        XCTAssertNil(controller.player)
        XCTAssertNil(controller.loadedFrameID)
        XCTAssertEqual(controller.loadFailure, "The corrected video couldn't be opened.")

        #if DEBUG
        XCTAssertEqual(controller.correctionDiagnostic(markerCount: 0, renderPhase: "failed").playerStatus, .failed)
        #endif
    }

    func test_fixtureTimeline_selectsFacesAtVisibleTimes_andProjectsForBothSurfaces() throws {
        let trackID = UUID()
        let timeline = fixtureTimeline(trackID: trackID)
        let native = CGSize(width: 960, height: 640)
        let duration = 15.0
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 0, durationSeconds: duration), 0)
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 2, durationSeconds: duration), 2)
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 6, durationSeconds: duration), 6)
        XCTAssertEqual(timeline.nearestFrameIndex(timeSeconds: 14, durationSeconds: duration), 14)
        XCTAssertTrue(timeline.faces(onFrame: 1, nativeSize: native, transform: .identity).isEmpty,
                      "no-face state is only honest where metadata has no observation")
        XCTAssertEqual(timeline.faces(onFrame: 14, nativeSize: native, transform: .identity).map(\.id), [trackID])

        let face = try XCTUnwrap(timeline.faces(onFrame: 6, nativeSize: native, transform: .identity).first)
        let filmStripContentRect = CGRect(x: 28, y: 48, width: 180, height: 260)
        let loupeContentRect = CGRect(x: 0, y: 180, width: 390, height: 480)
        let stripLocal = StripFaceProjection.projectedRect(imageRect: face.rect, imageSize: native,
                                                            picture: filmStripContentRect.size)
        let stripGlobal = stripLocal.offsetBy(dx: filmStripContentRect.minX, dy: filmStripContentRect.minY)
        let loupeFit = aspectFitRect(imageSize: native, in: loupeContentRect.size)
        let loupeLocal = CGRect(x: face.rect.minX * loupeFit.width / native.width,
                                y: face.rect.minY * loupeFit.height / native.height,
                                width: face.rect.width * loupeFit.width / native.width,
                                height: face.rect.height * loupeFit.height / native.height)
        let loupeGlobal = loupeLocal.offsetBy(dx: loupeContentRect.minX + loupeFit.minX,
                                              dy: loupeContentRect.minY + loupeFit.minY)
        XCTAssertTrue(filmStripContentRect.contains(stripGlobal))
        XCTAssertTrue(loupeContentRect.contains(loupeGlobal))
        XCTAssertNotEqual(stripGlobal.origin, loupeGlobal.origin,
                          "Film Strip and loupe must map through their own real content rects")
    }

    func test_failedCorrectionClearsPendingAndLeavesRecoverablePriorRender() throws {
        let store = try makeStore()
        let trackID = UUID()
        let timeline = fixtureTimeline(trackID: trackID)
        let id = try store.putRenderingVideo(originalMovie: Data("sealed-source".utf8),
                                             placeholderThumbnail: image())
        try store.setVideoRender(id: id, renderMovie: Data("prior-render".utf8), posterRender: image(),
                                 faces: [], videoTracks: timeline)
        let session = LightTableSession(store: store)
        try session.load()
        XCTAssertTrue(session.showAnywayTrack(id: id, trackID: trackID, reRender: { _ in }))
        XCTAssertTrue(session.isVideoCorrectionPending(id))
        session.failVideoCorrection(id)
        XCTAssertFalse(session.isVideoCorrectionPending(id))
        XCTAssertEqual(session.lastError,
                       "Couldn't update the protected video. The previous protected version is still in place.")
        XCTAssertEqual(try store.decryptRenderVideo(id), Data("prior-render".utf8))
    }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: directory, keyProvider: InMemoryStoreKeyProvider())
    }

    private func fixtureTimeline(trackID: UUID) -> VideoTrackTimeline {
        let observations = [0, 2, 6, 14].map { second in
            VideoTrackObservation(frameIndex: second,
                                  rect: CGRect(x: 240, y: 160, width: 140, height: 170),
                                  isMatch: false, similarity: 0, personID: nil, personName: nil,
                                  associationAmbiguous: false)
        }
        return VideoTrackTimeline(tracks: [
            VideoTrack(id: trackID, observations: observations, personID: nil, personName: nil, verdict: .obscure)
        ])
    }

    private func image() -> CGImage {
        let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        return context.makeImage()!
    }

    private func waitUntil(_ condition: @escaping () -> Bool,
                           timeout: TimeInterval = 8) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for correction-player handoff")
    }

    private static func syntheticMovie(durationSeconds: Int, shade: CGFloat) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let size = CGSize(width: 96, height: 64)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                        AVVideoWidthKey: Int(size.width),
                                                        AVVideoHeightKey: Int(size.height)])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: Int(size.width),
                                          kCVPixelBufferHeightKey as String: Int(size.height)])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "VideoCorrectionGate", code: 1) }
        writer.startSession(atSourceTime: .zero)
        for second in 0..<durationSeconds {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
            guard let pool = adaptor.pixelBufferPool else { throw NSError(domain: "VideoCorrectionGate", code: 2) }
            var pixelBuffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                  let pixelBuffer else { throw NSError(domain: "VideoCorrectionGate", code: 3) }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let context = CGContext(data: base, width: Int(size.width), height: Int(size.height),
                                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                        space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                            | CGBitmapInfo.byteOrder32Little.rawValue)!
                context.setFillColor(gray: shade, alpha: 1)
                context.fill(CGRect(origin: .zero, size: size))
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1))
        }
        input.markAsFinished()
        let complete = DispatchSemaphore(value: 0)
        writer.finishWriting { complete.signal() }
        complete.wait()
        guard writer.status == .completed else { throw writer.error ?? NSError(domain: "VideoCorrectionGate", code: 4) }
        return try Data(contentsOf: url)
    }
}
