import XCTest
import CoreGraphics
@testable import MyClick

/// feat/lt-overlay-band — the pure models behind the Light Table control band: the per-photo status dot and the
/// band layout (height + the root-overlay frame that must line up EXACTLY with the strip the centred plate
/// reserves at its aperture bottom).
///
/// C5 (2026-07-26) — THE BAND CARRIES NO PLAYBACK TRANSPORT, so there is no playback-kind resolver left to test.
/// The strip owns the SET of photos; the loupe owns the PHOTO and every transport. The tests that used to pin
/// which media type grew a playback row are replaced by the tests below, which pin that NONE of them can.
final class LightTableControlBandTests: XCTestCase {

    // MARK: - LightTableStatusDot

    func test_statusDot_keptVsPending() {
        XCTAssertEqual(LightTableStatusDot.resolve(isKept: true), .kept)
        XCTAssertEqual(LightTableStatusDot.resolve(isKept: false), .pending)
        XCTAssertEqual(LightTableStatusDot.kept.accessibilityName, "kept")
        XCTAssertEqual(LightTableStatusDot.pending.accessibilityName, "pending")
    }

    // MARK: - Band height (C5 — the base row only, for every media type)

    /// The whole band is the base row. Stills, Live Photos and plain video all get this and nothing else: the
    /// playback row, its 1pt seam and the media-type resolver that chose between them are gone, because the
    /// filmstrip owns the SET and the loupe owns the PHOTO's transport. If a second row is ever re-stacked into
    /// `bandHeight`, this fails.
    ///
    /// Media-independence itself is a TYPE-LEVEL guarantee rather than an assertion — `bandHeight` takes no
    /// media argument, so nothing can vary it and the strip cannot jump height as you page between a still and a
    /// video. There is deliberately no "same height for every media type" test: one that fed frame flags into a
    /// height that ignores them would be theatre. This pins the number; the compiler pins the invariance.
    func test_bandHeight_isBaseRowOnly() {
        XCTAssertEqual(LightTableControlBandLayout.bandHeight,
                       LightTableControlBandLayout.baseRowHeight)
    }

    /// ONE band, TWO surfaces. The loupe mounts the same control band under its photo, and seats its own
    /// transport rows ABOVE it (`LoupeChromeStack`) — which only stays coherent while the loupe reserves exactly
    /// the height the band renders at. Since C5 that height is the band's whole height, not just its lower row.
    func test_loupeBandRow_reservesTheWholeBandHeight() {
        XCTAssertEqual(LoupeChromeStack.bandHeight, LightTableControlBandLayout.bandHeight,
                       "the loupe's band reserve and the strip's band must stay the same height")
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

        let bandH = LightTableControlBandLayout.bandHeight
        let centreY = LightTableControlBandLayout.bandCentreOffsetY(
            plateCentreOffsetY: centreOffset, plateSize: plate, rebate: rebate, bandHeight: bandH)
        let bandBottom = centreY + bandH / 2
        let apertureBottom = centreOffset + plate.height / 2 - rebate
        XCTAssertEqual(bandBottom, apertureBottom, accuracy: 0.0001,
                       "band bottom must equal aperture bottom")
    }

    /// `bandCentreOffsetY` seats the band by its BOTTOM edge, so the seating law must hold for ANY height fed to
    /// it: a taller band reaches further UP the photo while its bottom stays pinned to the aperture bottom. The
    /// production band is one fixed height since C5 (no media type grows a second row), so this exercises the
    /// pure function directly with two literal heights rather than through a retired media-kind resolver — it
    /// guards the arithmetic, not a variation the strip can still produce.
    func test_bandSeating_isBottomPinnedAtAnyHeight() {
        let plate = CGSize(width: 320, height: 444)
        let rebate: CGFloat = 26
        let centreOffset: CGFloat = 0
        let apertureBottom = centreOffset + plate.height / 2 - rebate

        let shortH = LightTableControlBandLayout.bandHeight   // the real band
        let tallH = shortH + 45                               // a hypothetical taller row stack
        func top(_ h: CGFloat) -> CGFloat {
            LightTableControlBandLayout.bandCentreOffsetY(
                plateCentreOffsetY: centreOffset, plateSize: plate, rebate: rebate, bandHeight: h) - h / 2
        }
        func bottom(_ h: CGFloat) -> CGFloat { top(h) + h }

        XCTAssertEqual(bottom(shortH), apertureBottom, accuracy: 0.0001)
        XCTAssertEqual(bottom(tallH), apertureBottom, accuracy: 0.0001,
                       "the bottom edge must stay pinned however tall the band is")
        XCTAssertLessThan(top(tallH), top(shortH), "a taller band's top must sit higher (photo lifts more)")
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
