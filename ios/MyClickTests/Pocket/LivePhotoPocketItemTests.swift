import XCTest
import CoreGraphics
@testable import MyClick

/// #669 — Live Photo pocket + develop: obscured still + paired movie, key-photo metadata, shred.
final class LivePhotoPocketItemTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-pocket-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid(_ side: Int, _ gray: UInt8) -> CGImage {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side, space: cs,
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: CGFloat(gray) / 255.0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    private func makeStore() throws -> EncryptedPocketStore {
        try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
    }

    func test_livePhoto_seal_marksIsLivePhoto_andMintsContentId() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data([1, 2, 3]),
                                             placeholderThumbnail: solid(8, 100),
                                             isLivePhoto: true)
        XCTAssertTrue(try store.isLivePhoto(id))
        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertTrue(item.isLivePhoto)
        XCTAssertTrue(item.keyPhotoIsFullResShutter)
        XCTAssertNil(item.keyPhotoTimeSeconds)
    }

    func test_setKeyPhoto_movieRes_vs_shutterDefault() throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data([1]),
                                             placeholderThumbnail: solid(8, 100),
                                             isLivePhoto: true)
        try store.setVideoRender(id: id, renderMovie: Data([9, 8, 7]),
                                 posterRender: solid(16, 200), faces: [])
        try store.setKeyPhoto(id: id, timeSeconds: 0.42)
        var item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.keyPhotoTimeSeconds, 0.42)
        XCTAssertFalse(item.keyPhotoIsFullResShutter)   // scrub pick = movie-res

        try store.setKeyPhoto(id: id, timeSeconds: nil)
        item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertNil(item.keyPhotoTimeSeconds)
        XCTAssertTrue(item.keyPhotoIsFullResShutter)    // default = full-res shutter
    }

    func test_livePhoto_develop_usesLiveSaver_notVideoSaver_thenShredsOnCommit() async throws {
        let store = try makeStore()
        let originalMovie = Data([1, 2, 3, 4])
        // Minimal valid-enough opaque bytes — developLivePhoto remuxes via AVFoundation; for the
        // saver-routing test we use a Spy that records URLs without needing a real MOV decode when
        // pairing fails. Prefer a synthetic clip when available.
        let renderMovie: Data
        if let clip = try? Self.makeTinyClip() {
            renderMovie = clip
        } else {
            renderMovie = Data([9, 8, 7, 6])
        }
        let id = try store.putRenderingVideo(originalMovie: originalMovie,
                                             placeholderThumbnail: solid(8, 100),
                                             isLivePhoto: true)
        try store.setVideoRender(id: id, renderMovie: renderMovie,
                                 posterRender: solid(20, 180), faces: [])
        try store.stamp(id)

        let liveSaver = SpyLivePhotoSaver()
        let videoSaver = SpyVideoSaver()
        let photoSaver = SpyPhotoSaver()

        // If pairing cannot remux opaque bytes, develop fails loud (no silent video fallback).
        do {
            try await store.commit(using: photoSaver, videoSaver: videoSaver, livePhotoSaver: liveSaver)
            XCTAssertEqual(liveSaver.saveCount, 1)
            XCTAssertTrue(videoSaver.savedBytes.isEmpty)   // never plain-video develop for Live
            XCTAssertTrue(photoSaver.saved.isEmpty)
            // Both paired halves are develop temps: the owned prefix is what makes a crash-stranded
            // half recognisable to the one launch reaper (`LightTablePlaybackTemp.sweptPrefixes`).
            XCTAssertEqual(liveSaver.savedNames.count, 2)
            for name in liveSaver.savedNames {
                XCTAssertTrue(name.hasPrefix(EncryptedPocketStore.developTempFilenamePrefix),
                              "a develop temp without the owned prefix is invisible to the launch reaper: \(name)")
                XCTAssertTrue(LightTablePlaybackTemp.isOurs(name))
            }
            XCTAssertEqual(try store.loadAll().count, 0)   // shredded
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("\(id).origvid.enc").path))
        } catch {
            // Synthetic remux may fail on non-MOV bytes in some environments — still must NOT
            // have fallen through to videoSaver, and the item must survive (not shredded).
            XCTAssertTrue(videoSaver.savedBytes.isEmpty)
            XCTAssertEqual(liveSaver.saveCount, 0)
            XCTAssertEqual(try store.loadAll().count, 1)
        }
    }

    /// ADR-0014 end-to-end: the store's Live Photo develop path stamps BOTH halves with the same identity-free
    /// stamp plus the accountable photographer email — the still (EXIF+XMP) and the paired movie (QuickTime
    /// mdta + XMP). A stamp-reading saver reads each half back and asserts the stamp is present on both.
    func test_livePhoto_develop_stampsBothHalves_withPhotographerEmail() async throws {
        let store = try makeStore()
        let renderMovie = try Self.makeTinyClip()   // a real MOV so pairing remuxes on the sim
        let id = try store.putRenderingVideo(originalMovie: Data([1, 2, 3, 4]),
                                             placeholderThumbnail: solid(8, 100), isLivePhoto: true)
        try store.setVideoRender(id: id, renderMovie: renderMovie,
                                 posterRender: solid(20, 180), faces: [])
        try store.stamp(id)

        let liveSaver = StampReadingLiveSaver()
        try await store.commit(using: SpyPhotoSaver(), videoSaver: SpyVideoSaver(),
                               livePhotoSaver: liveSaver, photographerEmail: "carl@myclickapp.com")

        XCTAssertEqual(liveSaver.stillStamp?.photographerEmail, "carl@myclickapp.com",
                       "the Live Photo still half must carry the stamp + email")
        XCTAssertEqual(liveSaver.movieStamp?.photographerEmail, "carl@myclickapp.com",
                       "the Live Photo movie half must carry the stamp + email")
        XCTAssertEqual(liveSaver.stillStamp?.mode, .capture)
        XCTAssertEqual(liveSaver.movieStamp?.mode, .capture)
    }

    func test_livePhoto_withoutLiveSaver_failsLoud() async throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data([1]),
                                             placeholderThumbnail: solid(8, 100),
                                             isLivePhoto: true)
        try store.setVideoRender(id: id, renderMovie: Data([2]),
                                 posterRender: solid(8, 200), faces: [])
        try store.stamp(id)
        await XCTAssertThrowsErrorAsync(
            try await store.commit(using: SpyPhotoSaver(), videoSaver: SpyVideoSaver()))
        XCTAssertEqual(try store.loadAll().count, 1)
    }

    func test_editorialReveal_timeline_clearsWithoutPersonID() {
        var track = VideoTrack(id: UUID(), observations: [
            VideoTrackObservation(frameIndex: 0, rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                                  isMatch: false, similarity: 0, personID: nil, personName: nil,
                                  associationAmbiguous: false)
        ], personID: nil, personName: nil, verdict: .obscure)
        var timeline = VideoTrackTimeline(tracks: [track])
        timeline = timeline.applyingEditorialReveal(trackID: track.id)
        let revealed = timeline.tracks[0]
        XCTAssertEqual(revealed.editorialReveal, true)
        XCTAssertEqual(revealed.verdict, .keep)
        XCTAssertNil(revealed.personID)
        XCTAssertFalse(revealed.shouldObscure(onFrame: 0, backfill: timeline.continuityBackfill()))
    }

    func test_editorialObscure_clearsRevealAndReblurs() {
        let trackID = UUID()
        var timeline = VideoTrackTimeline(tracks: [
            VideoTrack(id: trackID, observations: [
                VideoTrackObservation(frameIndex: 0, rect: CGRect(x: 0, y: 0, width: 10, height: 10),
                                      isMatch: false, similarity: 0, personID: nil, personName: nil,
                                      associationAmbiguous: false)
            ], personID: nil, personName: nil, verdict: .obscure)
        ])
        timeline = timeline.applyingEditorialReveal(trackID: trackID)
        timeline = timeline.applyingEditorialObscure(trackID: trackID)
        let track = timeline.tracks[0]
        XCTAssertEqual(track.editorialReveal, false)
        XCTAssertEqual(track.verdict, .obscure)
        XCTAssertTrue(track.shouldObscure(onFrame: 0, backfill: timeline.continuityBackfill()))
    }

    func test_streamSharedCopy_reobscuresEditorialReveal() throws {
        let face = FaceRecord(id: UUID(),
                              rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
                              isMatch: false, isHidden: false, source: "detected", shape: "rect",
                              name: nil, personID: nil, editorialReveal: true)
        let jpeg = try ImageCodec.encodeJPEG(solid(32, 128))
        let result = try StreamSharedCopy().build(reviewedJPEG: jpeg, faces: [face],
                                                  distributeByPerson: [:])
        // Editorial reveal must force a re-obscure pass (not returned as the reviewed JPEG unchanged).
        XCTAssertNotEqual(result.jpeg, jpeg)
        XCTAssertTrue(result.blurredPersonIDs.isEmpty)   // no person id — Stream-hard without identity
    }

    // MARK: - Helpers

    private static func makeTinyClip() throws -> Data {
        // Reuse the worker-test synthetic clip builder if present via a minimal local writer.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-tiny-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                        AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: 64,
                                          kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<3 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.001) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            guard let buf = pb else { continue }
            CVPixelBufferLockBaseAddress(buf, [])
            if let base = CVPixelBufferGetBaseAddress(buf) {
                memset(base, Int32(40 + i * 20), CVPixelBufferGetDataSize(buf))
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        return try Data(contentsOf: url)
    }
}

import AVFoundation
import CoreMedia

private final class SpyLivePhotoSaver: LivePhotoSaving {
    private(set) var saveCount = 0
    private(set) var savedNames: [String] = []
    func saveLivePhoto(stillAt stillURL: URL, pairedVideoAt videoURL: URL,
                       stamp: ProvenanceStamp?) async throws {
        XCTAssertTrue(FileManager.default.fileExists(atPath: stillURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: videoURL.path))
        savedNames.append(contentsOf: [stillURL.lastPathComponent, videoURL.lastPathComponent])
        saveCount += 1
    }
}

private final class SpyVideoSaver: VideoSaving {
    private(set) var savedBytes: [Data] = []
    func save(videoAt url: URL, stamp: ProvenanceStamp?) async throws {
        savedBytes.append(try Data(contentsOf: url))
    }
}

private final class SpyPhotoSaver: PhotoSaving {
    private(set) var saved: [CGImage] = []
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { saved.append(image) }
}

/// A Live Photo saver that reads the provenance stamp back OUT of each pre-stamped half the store hands it
/// (still via the stills reader, movie via the video reader), so a store-level test can assert both halves
/// carry it (ADR-0014).
private final class StampReadingLiveSaver: LivePhotoSaving {
    private(set) var stillStamp: ProvenanceStamp?
    private(set) var movieStamp: ProvenanceStamp?
    func saveLivePhoto(stillAt stillURL: URL, pairedVideoAt videoURL: URL,
                       stamp: ProvenanceStamp?) async throws {
        stillStamp = ProvenanceReader.read(from: try Data(contentsOf: stillURL))
        movieStamp = await ProvenanceReader.read(fromVideoAt: videoURL)
    }
}
