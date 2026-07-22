import XCTest
import CoreGraphics
@testable import MyClick

/// feat/lt-overlay-band — the pure models behind the Light Table control band: the playback-kind resolver, the
/// per-photo status dot, and the band layout (heights + the root-overlay frame that must line up EXACTLY with
/// the strip the centred plate reserves at its aperture bottom).
final class LightTableControlBandTests: XCTestCase {

    // MARK: - ControlBandPlaybackKind

    func test_playbackKind_stillPhoto_none() {
        XCTAssertEqual(ControlBandPlaybackKind.resolve(isVideo: false, isLivePhoto: false, isRendering: false), .none)
    }

    func test_playbackKind_plainVideo() {
        XCTAssertEqual(ControlBandPlaybackKind.resolve(isVideo: true, isLivePhoto: false, isRendering: false), .video)
    }

    func test_playbackKind_live_hasNoStripTransport() {
        // AN-T6: Live carries isVideo == true but strip transport is loupe-only (long-press play-once in aperture).
        XCTAssertEqual(ControlBandPlaybackKind.resolve(isVideo: true, isLivePhoto: true, isRendering: false), .none)
        XCTAssertEqual(ControlBandPlaybackKind.resolve(isVideo: false, isLivePhoto: true, isRendering: false), .none)
    }

    func test_playbackKind_midRender_none() {
        // Not yet playable — no transport while the obscured render movie is still being produced.
        XCTAssertEqual(ControlBandPlaybackKind.resolve(isVideo: true, isLivePhoto: false, isRendering: true), .none)
        XCTAssertEqual(ControlBandPlaybackKind.resolve(isVideo: true, isLivePhoto: true, isRendering: true), .none)
    }

    func test_showsPlaybackRow() {
        XCTAssertFalse(ControlBandPlaybackKind.none.showsPlaybackRow)
        XCTAssertTrue(ControlBandPlaybackKind.video.showsPlaybackRow)
    }

    // MARK: - LightTableStatusDot

    func test_statusDot_keptVsPending() {
        XCTAssertEqual(LightTableStatusDot.resolve(isKept: true), .kept)
        XCTAssertEqual(LightTableStatusDot.resolve(isKept: false), .pending)
        XCTAssertEqual(LightTableStatusDot.kept.accessibilityName, "kept")
        XCTAssertEqual(LightTableStatusDot.pending.accessibilityName, "pending")
    }

    // MARK: - Band height

    func test_bandHeight_photo_isBaseRowOnly() {
        XCTAssertEqual(LightTableControlBandLayout.bandHeight(playback: .none),
                       LightTableControlBandLayout.baseRowHeight)
    }

    func test_bandHeight_live_isBaseRowOnly_likeStill() {
        // Live no longer grows a playback row — same height as a still (AN-T6).
        XCTAssertEqual(
            LightTableControlBandLayout.bandHeight(
                playback: ControlBandPlaybackKind.resolve(isVideo: true, isLivePhoto: true, isRendering: false)),
            LightTableControlBandLayout.baseRowHeight)
    }

    func test_bandHeight_video_growsPlaybackRowPlusSeam() {
        let expected = LightTableControlBandLayout.playbackRowHeight
            + LightTableControlBandLayout.seam
            + LightTableControlBandLayout.baseRowHeight
        XCTAssertEqual(LightTableControlBandLayout.bandHeight(playback: .video), expected)
        // The playback band is strictly taller than the still / Live band.
        XCTAssertGreaterThan(LightTableControlBandLayout.bandHeight(playback: .video),
                             LightTableControlBandLayout.bandHeight(playback: .none))
    }

    // MARK: - Band width

    func test_bandWidth_isApertureWidth() {
        let plate = CGSize(width: 320, height: 444)
        // Plate width minus the two black gutters (6 each) = the picture aperture width.
        XCTAssertEqual(LightTableControlBandLayout.bandWidth(plateSize: plate, gutter: 6), 308)
    }

    func test_bandWidth_neverNegative() {
        let tiny = CGSize(width: 4, height: 10)
        XCTAssertEqual(LightTableControlBandLayout.bandWidth(plateSize: tiny, gutter: 6), 0)
    }

    // MARK: - Band position (the load-bearing alignment invariant)

    /// The band overlay's BOTTOM edge must sit exactly on the plate's picture-aperture bottom — the same edge the
    /// centred plate reserves down to. If this drifts, a seam of film black opens between the photo and the band,
    /// or the band overlaps the photo. Expressed from screen centre (the overlay is `alignment: .center`).
    func test_bandBottomEdge_equalsApertureBottom() {
        let plate = CGSize(width: 320, height: 444)
        let rebate: CGFloat = 26
        let centreOffset: CGFloat = -18   // a representative lifted plate offset

        for kind in [ControlBandPlaybackKind.none, .video] {
            let bandH = LightTableControlBandLayout.bandHeight(playback: kind)
            let centreY = LightTableControlBandLayout.bandCentreOffsetY(
                plateCentreOffsetY: centreOffset, plateSize: plate, rebate: rebate, bandHeight: bandH)
            let bandBottom = centreY + bandH / 2
            let apertureBottom = centreOffset + plate.height / 2 - rebate
            XCTAssertEqual(bandBottom, apertureBottom, accuracy: 0.0001,
                           "band bottom must equal aperture bottom for \(kind)")
        }
    }

    /// A taller band (video) reaches HIGHER up the photo (its centre and top move up) while its bottom stays
    /// pinned to the aperture bottom — i.e. the photo lifts more to make room for the playback row.
    func test_tallerBand_liftsPhotoMore() {
        let plate = CGSize(width: 320, height: 444)
        let rebate: CGFloat = 26
        let centreOffset: CGFloat = 0

        let stillH = LightTableControlBandLayout.bandHeight(playback: .none)
        let videoH = LightTableControlBandLayout.bandHeight(playback: .video)
        let stillTop = LightTableControlBandLayout.bandCentreOffsetY(
            plateCentreOffsetY: centreOffset, plateSize: plate, rebate: rebate, bandHeight: stillH) - stillH / 2
        let videoTop = LightTableControlBandLayout.bandCentreOffsetY(
            plateCentreOffsetY: centreOffset, plateSize: plate, rebate: rebate, bandHeight: videoH) - videoH / 2
        XCTAssertLessThan(videoTop, stillTop, "the video band's top must sit higher (photo lifts more)")
    }
}

// MARK: - Strip Live play-once never commits a key photo (AN12 / AN-T6)

/// Strip Live long-press play-once must not call `session.setKeyPhoto`. There is no strip scrub chrome;
/// the loupe prompt is the only key-photo commit path.
@MainActor
final class StripLivePlayOnceKeyPhotoTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("strip-live-playonce-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func solid(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    func test_playThroughOnce_withoutReadyLive_doesNotCommitKeyPhoto() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let id = try store.putRenderingVideo(originalMovie: Data([1]),
                                             placeholderThumbnail: solid(8), isLivePhoto: true)
        try store.setVideoRender(id: id, renderMovie: Data([9, 8, 7]),
                                 posterRender: solid(16), faces: [])
        let session = LightTableSession(store: store)
        try session.load()

        let controller = LivePhotoApertureController()
        // Not prepared / not ready — playThroughOnce must no-op and leave pocket key untouched.
        controller.playThroughOnce()
        XCTAssertFalse(controller.isPlaying)
        controller.playbackDidEnd()

        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertNil(item.keyPhotoTimeSeconds,
                     "strip play-once must never commit a key photo")
        XCTAssertTrue(item.keyPhotoIsFullResShutter)
        let frame = try XCTUnwrap(session.visibleFrames.first { $0.id == id })
        XCTAssertNil(frame.keyPhotoTimeSeconds)
        // Silence unused warning — session proves load path; controller has no session wiring by design.
        _ = session
    }

    func test_playThroughOnce_thenPlaybackDidEnd_returnsToIdleWithoutKeyCommit() {
        let controller = LivePhotoApertureController()
        // Simulate ready state via private path is unavailable — exercise end seam after a forced play flag
        // through the public API only: without a livePhoto, playThroughOnce stays idle.
        controller.playThroughOnce()
        XCTAssertFalse(controller.isPlaying)
        controller.playbackDidEnd()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(controller.isPressing)
    }

    func test_setPressingFalse_doesNotCutStripPlayOnce() {
        // Loupe hold uses setPressing; strip play-once must ignore a late setPressing(false).
        let controller = LivePhotoApertureController()
        controller.debugBeginPlayOncePending()
        XCTAssertTrue(controller.isPlaying)
        controller.setPressing(false)
        XCTAssertTrue(controller.isPlaying, "finger lift must not cut strip play-once")
        controller.playbackDidEnd()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(controller.isPressing)
    }
}
