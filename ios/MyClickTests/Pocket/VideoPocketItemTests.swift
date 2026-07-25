import XCTest
import CoreGraphics
@testable import MyClick

/// Stage A of the video / Live-Photo spine: the encrypted-pocket + Photos-saving layer for VIDEO items.
/// A video pocket item mirrors a still item but holds MOVIE blobs — an UNOBSCURED original movie that is only
/// ever sealed ciphertext, and an OBSCURED render movie that is the only movie ever developed to Apple Photos.
/// Movie "bytes" here are arbitrary Data (the store treats them as opaque blobs); no AVFoundation is involved.
final class VideoPocketItemTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("video-pocket-\(UUID().uuidString)")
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

    private func blobExists(_ id: UUID, _ suffix: String) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(id).\(suffix)").path)
    }

    // MARK: - Full round-trip: rendering -> render -> develop -> shred

    func test_videoRoundTrip_rendering_render_develop_shred() async throws {
        let store = try makeStore()
        // Distinct opaque byte patterns so we can prove the develop path saw the RENDER, never the ORIGINAL.
        let originalMovie = Data((0..<256).map { UInt8($0) })
        let renderMovie = Data((0..<256).map { UInt8(255 - $0) })

        // 1) putRenderingVideo -> state .rendering, original movie decrypts, no render movie yet.
        let id = try store.putRenderingVideo(originalMovie: originalMovie,
                                             placeholderThumbnail: solid(16, 128),
                                             mode: "c", clickRefs: nil)
        XCTAssertEqual(try store.loadAll().first?.state, .rendering)
        XCTAssertEqual(try store.decryptOriginalVideo(id), originalMovie)
        XCTAssertThrowsError(try store.decryptRenderVideo(id))          // render not produced yet
        XCTAssertThrowsError(try store.decryptRender(id))              // no render IMAGE (poster) yet either

        // 2) setVideoRender -> state .undecided, render movie decrypts, obscured poster + thumbnail present,
        //    and the original movie is still sealed and intact under the same content key.
        try store.setVideoRender(id: id, renderMovie: renderMovie, posterRender: solid(40, 200), faces: [])
        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertEqual(item.state, .undecided)
        XCTAssertEqual(try store.decryptRenderVideo(id), renderMovie)
        XCTAssertEqual(try store.decryptOriginalVideo(id), originalMovie)
        XCTAssertEqual(try store.decryptRender(id).width, 40)          // obscured poster image blob
        XCTAssertEqual(item.thumbnail.width, 40)                       // thumbnail regenerated from the poster

        // 3) develop via a mock VideoSaving — it must receive the RENDER movie bytes, NEVER the original, and
        //    the still photo saver must not be touched (a video develops its movie, not its poster image).
        let videoSaver = SpyVideoSaver()
        let photoSaver = SpyPhotoSaver()
        try await store.saveOneToPhotos(id, using: photoSaver, videoSaver: videoSaver)
        XCTAssertEqual(videoSaver.savedBytes, [renderMovie])
        XCTAssertNotEqual(videoSaver.savedBytes.first, originalMovie)  // privacy invariant: never the original
        // Video develop now carries the unified identity-free provenance stamp (ADR-0014), same as a still.
        // This record was sealed as a capture ("c"), so the develop path stamps mode `.capture`.
        let stamp = try XCTUnwrap(videoSaver.lastStamp, "video develop must hand the provenance stamp to the saver")
        XCTAssertEqual(stamp.mode, .capture)
        XCTAssertTrue(photoSaver.saved.isEmpty)

        // 4) shred -> ALL blobs of the item are gone: both movie blobs, the render image, the thumbnail, and
        //    the sidecar. The per-item key went with the sidecar, so the original movie is unrecoverable.
        try store.shred(id)
        XCTAssertEqual(try store.loadAll().count, 0)
        for suffix in ["origvid.enc", "rendervid.enc", "render.enc", "thumb.enc", "meta.enc"] {
            XCTAssertFalse(blobExists(id, suffix), "\(suffix) should be shredded")
        }
        XCTAssertThrowsError(try store.decryptOriginalVideo(id))       // record + key gone
    }

    // MARK: - commit path develops the RENDER movie and shreds

    func test_commit_developsStampedVideo_viaVideoSaver_thenShreds() async throws {
        let store = try makeStore()
        let originalMovie = Data([1, 2, 3, 4])
        let renderMovie = Data([9, 8, 7, 6, 5])
        let id = try store.putRenderingVideo(originalMovie: originalMovie, placeholderThumbnail: solid(8, 100))
        try store.setVideoRender(id: id, renderMovie: renderMovie, posterRender: solid(8, 200), faces: [])
        try store.stamp(id)

        let videoSaver = SpyVideoSaver()
        let photoSaver = SpyPhotoSaver()
        try await store.commit(using: photoSaver, videoSaver: videoSaver)

        XCTAssertEqual(videoSaver.savedBytes, [renderMovie])          // the obscured render movie, once
        XCTAssertTrue(photoSaver.saved.isEmpty)                       // never the poster image
        XCTAssertEqual(try store.loadAll().count, 0)                  // committed + shredded
        XCTAssertFalse(blobExists(id, "origvid.enc"))                 // original movie destroyed by the shred
    }

    /// The develop temp's disk contract: the `.mov` handed to the saver was readable DURING the save
    /// (the `savedBytes` read above proves it), carries the OWNED prefix that makes a crash-stranded
    /// copy recognisable to the one launch reaper (`LightTablePlaybackTemp.sweptPrefixes`), and is
    /// eagerly deleted once the consumer finishes — the reaper is the backstop, not the mechanism.
    func test_commit_developTemp_isPrefixOwned_sweepRecognisable_andEagerlyDeleted() async throws {
        let store = try makeStore()
        let renderMovie = Data([9, 8, 7])
        let id = try store.putRenderingVideo(originalMovie: Data([1, 2]), placeholderThumbnail: solid(8, 100))
        try store.setVideoRender(id: id, renderMovie: renderMovie, posterRender: solid(8, 200), faces: [])
        try store.stamp(id)

        let videoSaver = SpyVideoSaver()
        try await store.commit(using: SpyPhotoSaver(), videoSaver: videoSaver)

        let url = try XCTUnwrap(videoSaver.savedURLs.first)
        XCTAssertEqual(videoSaver.savedBytes, [renderMovie],
                       "the develop path must still produce a readable file for its consumer")
        XCTAssertTrue(url.lastPathComponent.hasPrefix(EncryptedPocketStore.developTempFilenamePrefix),
                      "a develop temp without the owned prefix is invisible to the launch reaper")
        XCTAssertTrue(LightTablePlaybackTemp.isOurs(url.lastPathComponent),
                      "the launch sweep would not recognise a crash-stranded develop temp")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "the develop temp must be eagerly deleted once the save completes")
    }

    /// A `.rendering` video item is not developable: `commit` (which only touches `.stamped`) must skip it.
    func test_commit_skipsRenderingVideo() async throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data([1]), placeholderThumbnail: solid(8, 100))
        let videoSaver = SpyVideoSaver()
        try await store.commit(using: SpyPhotoSaver(), videoSaver: videoSaver)
        XCTAssertTrue(videoSaver.savedBytes.isEmpty)                  // nothing developed
        XCTAssertEqual(try store.loadAll().map(\.id), [id])          // the rendering item is untouched
    }

    /// Develop of a stamped video with NO video saver fails loud (no silent fallback); the item is not shredded.
    func test_commit_stampedVideo_withoutVideoSaver_failsLoud() async throws {
        let store = try makeStore()
        let id = try store.putRenderingVideo(originalMovie: Data([1]), placeholderThumbnail: solid(8, 100))
        try store.setVideoRender(id: id, renderMovie: Data([2]), posterRender: solid(8, 200), faces: [])
        try store.stamp(id)
        await XCTAssertThrowsErrorAsync(try await store.commit(using: SpyPhotoSaver()))   // no videoSaver
        XCTAssertEqual(try store.loadAll().count, 1)                  // not developed, not shredded — survives
        XCTAssertTrue(blobExists(id, "origvid.enc"))
    }

    // MARK: - reconcile keeps video items and protects their movie blobs

    func test_reconcile_keepsRenderingVideo_andProtectsMovieBlobs() throws {
        let store = try makeStore()
        // A .rendering item's load-bearing blob is the ORIGINAL MOVIE (render not yet produced).
        let id = try store.putRenderingVideo(originalMovie: Data([1, 2, 3]), placeholderThumbnail: solid(8, 100))
        try store.reconcile()
        XCTAssertEqual(try store.loadAll().map(\.id), [id])          // kept, not dropped as a torn write
        XCTAssertTrue(blobExists(id, "origvid.enc"))                 // and its movie blob was NOT swept
        XCTAssertEqual(try store.decryptOriginalVideo(id), Data([1, 2, 3]))

        // After render, reconcile must protect BOTH movie blobs from the orphan sweep.
        try store.setVideoRender(id: id, renderMovie: Data([4, 5, 6]), posterRender: solid(8, 200), faces: [])
        try store.reconcile()
        XCTAssertEqual(try store.loadAll().map(\.id), [id])
        XCTAssertTrue(blobExists(id, "origvid.enc"))
        XCTAssertTrue(blobExists(id, "rendervid.enc"))
        XCTAssertEqual(try store.decryptRenderVideo(id), Data([4, 5, 6]))
    }
}

// MARK: - Test doubles

private final class SpyVideoSaver: VideoSaving {
    private(set) var savedBytes: [Data] = []
    private(set) var savedURLs: [URL] = []
    private(set) var lastStamp: ProvenanceStamp?
    func save(videoAt url: URL, stamp: ProvenanceStamp?) async throws {
        savedBytes.append(try Data(contentsOf: url))   // read the temp .mov the store handed us
        savedURLs.append(url)
        lastStamp = stamp
    }
}

private final class SpyPhotoSaver: PhotoSaving {
    private(set) var saved: [CGImage] = []
    func save(_ image: CGImage, stamp: ProvenanceStamp?) async throws { saved.append(image) }
}
