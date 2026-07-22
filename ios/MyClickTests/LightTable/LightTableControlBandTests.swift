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

    func test_playbackKind_live_winsOverVideoFlag() {
        // A Live Photo pocket frame also carries isVideo == true; Live must win.
        XCTAssertEqual(ControlBandPlaybackKind.resolve(isVideo: true, isLivePhoto: true, isRendering: false), .live)
    }

    func test_playbackKind_midRender_none() {
        // Not yet playable — no transport while the obscured render movie is still being produced.
        XCTAssertEqual(ControlBandPlaybackKind.resolve(isVideo: true, isLivePhoto: false, isRendering: true), .none)
        XCTAssertEqual(ControlBandPlaybackKind.resolve(isVideo: true, isLivePhoto: true, isRendering: true), .none)
    }

    func test_showsPlaybackRow() {
        XCTAssertFalse(ControlBandPlaybackKind.none.showsPlaybackRow)
        XCTAssertTrue(ControlBandPlaybackKind.video.showsPlaybackRow)
        XCTAssertTrue(ControlBandPlaybackKind.live.showsPlaybackRow)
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

    func test_bandHeight_videoAndLive_growPlaybackRowPlusSeam() {
        let expected = LightTableControlBandLayout.playbackRowHeight
            + LightTableControlBandLayout.seam
            + LightTableControlBandLayout.baseRowHeight
        XCTAssertEqual(LightTableControlBandLayout.bandHeight(playback: .video), expected)
        XCTAssertEqual(LightTableControlBandLayout.bandHeight(playback: .live), expected)
        // The playback band is strictly taller than the still band.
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

        for kind in [ControlBandPlaybackKind.none, .video, .live] {
            let bandH = LightTableControlBandLayout.bandHeight(playback: kind)
            let centreY = LightTableControlBandLayout.bandCentreOffsetY(
                plateCentreOffsetY: centreOffset, plateSize: plate, rebate: rebate, bandHeight: bandH)
            let bandBottom = centreY + bandH / 2
            let apertureBottom = centreOffset + plate.height / 2 - rebate
            XCTAssertEqual(bandBottom, apertureBottom, accuracy: 0.0001,
                           "band bottom must equal aperture bottom for \(kind)")
        }
    }

    /// A taller band (video/live) reaches HIGHER up the photo (its centre and top move up) while its bottom stays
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

// MARK: - The band scrubber's look-only law (OCD55)

/// fix/band-scrub-keyphoto-autocommit — band scrubbing is LOOKING, never committing (founder ruling, OCD55).
/// Lifting the finger on the band's Live scrubber must park the display and change NOTHING in the pocket: the
/// loupe's explicit prompt is the only key-photo commit path. A silently committed key photo re-derives the
/// developed key still from the movie, un-blurring a face fixed on the old still — the device-reproduced leak.
/// These tests drive the row's real scrub-end seam (`BandLivePlaybackRow.scrubEditingChanged`) against a real
/// store-backed session, so restoring the old scrub-end `session.setKeyPhoto` auto-commit fails here by name.
@MainActor
final class BandLiveScrubLookOnlyTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("band-live-scrub-\(UUID().uuidString)")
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

    /// A reviewable Live frame in a real pocket, the session loaded over it, a full scrub gesture (finger down,
    /// finger up) through the row's seam — and the stored key photo must not have moved: still the full-res
    /// shutter default, no committed time, in BOTH the pocket record and the session's frame.
    func test_bandScrubEnd_neverCommitsAKeyPhoto() throws {
        let store = try EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let id = try store.putRenderingVideo(originalMovie: Data([1]),
                                             placeholderThumbnail: solid(8), isLivePhoto: true)
        try store.setVideoRender(id: id, renderMovie: Data([9, 8, 7]),
                                 posterRender: solid(16), faces: [])
        let session = LightTableSession(store: store)
        try session.load()

        let row = BandLivePlaybackRow(frameID: id, session: session,
                                      controller: EmbeddedRenderMovieController(),
                                      currentTimeSeconds: nil, isFullResShutter: true)
        row.scrubEditingChanged(true)    // finger down
        row.scrubEditingChanged(false)   // finger up — parks the display, must commit nothing

        let item = try XCTUnwrap(try store.loadAll().first { $0.id == id })
        XCTAssertNil(item.keyPhotoTimeSeconds,
                     "band scrub-end must NOT commit a key photo — the loupe prompt is the only commit path")
        XCTAssertTrue(item.keyPhotoIsFullResShutter,
                      "the full-res shutter default must survive a band scrub untouched")
        let frame = try XCTUnwrap(session.visibleFrames.first { $0.id == id })
        XCTAssertNil(frame.keyPhotoTimeSeconds,
                     "the session's frame must not carry a scrub-committed key time either")
    }
}
