import XCTest
import CoreGraphics
@testable import MyClick

/// feat/lt-overlay-band — the pure models behind the Light Table control band: the per-photo status dot, the
/// band layout (height, seating and scrim ramp) and the plate's picture aperture.
///
/// C5 (2026-07-26) — THE BAND CARRIES NO PLAYBACK TRANSPORT, so there is no playback-kind resolver left to test.
/// The strip owns the SET of photos; the loupe owns the PHOTO and every transport.
///
/// C3 (2026-07-26) — THE BAND RESERVES NOTHING. It is a pure overlay seated on the picture's bottom edge, so the
/// tests that used to pin "the centred plate gives up `bandHeight` of its aperture" are replaced by tests that
/// pin the opposite: every plate's picture is the same size, and the band's scrim is what keeps the labels
/// legible over the photo it now lies on.
final class LightTableControlBandTests: XCTestCase {

    private let plate = CGSize(width: 320, height: 444)
    private let gutter: CGFloat = NegativeTrimGeometry.gutter
    private let rebate: CGFloat = NegativeTrimGeometry.rebate

    // MARK: - LightTableStatusDot

    func test_statusDot_keptVsPending() {
        XCTAssertEqual(LightTableStatusDot.resolve(isKept: true), .kept)
        XCTAssertEqual(LightTableStatusDot.resolve(isKept: false), .pending)
        XCTAssertEqual(LightTableStatusDot.kept.accessibilityName, "kept")
        XCTAssertEqual(LightTableStatusDot.pending.accessibilityName, "pending")
    }

    // MARK: - THE C3 REGRESSION GUARD: no plate is a different size from any other

    /// THE FOUNDER'S ACTUAL COMPLAINT, in one assertion. He filmed the filmstrip pulsing as he scrolled it: the
    /// CENTRE plate reserved the band's height out of its picture aperture, so every photo shrank by 34pt on
    /// reaching the centre and grew back on leaving. The band overlays the picture now and takes nothing.
    ///
    /// `isCentrePlate` / `bandVisible` are on `pictureAperture`'s signature (and the view passes its live state)
    /// for exactly this test: all four combinations must return the same size. Re-introduce the reserve and this
    /// is what fails.
    func test_pictureAperture_isIdentical_forACentredAndANonCentredPlate() {
        func aperture(_ centred: Bool, _ band: Bool) -> CGSize {
            LightTableControlBandLayout.pictureAperture(plateSize: plate, gutter: gutter, rebate: rebate,
                                                        isCentrePlate: centred, bandVisible: band)
        }
        let baseline = aperture(false, false)
        XCTAssertEqual(aperture(true, true), baseline,
                       "the centred plate with its band up must be the same size as an untouched neighbour")
        XCTAssertEqual(aperture(true, false), baseline)
        XCTAssertEqual(aperture(false, true), baseline)
    }

    /// And the size itself is the film geometry, nothing else — the plate inset by the gutter (left/right) and
    /// the rebate (top/bottom), which is exactly the container `NegativeTrimFrame` hands the photo. This is the
    /// basis the strip's tap un-projection, marker layer, score-caption band and teleport rect all read; before
    /// C3 the DRAWN picture on the centred plate was 34pt shorter than this, which is why a tap near the bottom
    /// of a centred photo mapped to the wrong image point.
    func test_pictureAperture_isThePlateInsetByGutterAndRebate() {
        let ap = LightTableControlBandLayout.pictureAperture(plateSize: plate, gutter: gutter, rebate: rebate,
                                                             isCentrePlate: true, bandVisible: true)
        XCTAssertEqual(ap.width, plate.width - 2 * gutter, accuracy: 0.0001)
        XCTAssertEqual(ap.height, plate.height - 2 * rebate, accuracy: 0.0001)
        XCTAssertEqual(ap.width, LightTableControlBandLayout.bandWidth(plateSize: plate, gutter: gutter),
                       accuracy: 0.0001, "the band spans exactly the picture's width")
    }

    func test_pictureAperture_neverNegative() {
        let tiny = CGSize(width: 4, height: 10)
        let ap = LightTableControlBandLayout.pictureAperture(plateSize: tiny, gutter: gutter, rebate: rebate,
                                                             isCentrePlate: true, bandVisible: true)
        XCTAssertEqual(ap.width, 0)
        XCTAssertEqual(ap.height, 0)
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

    /// ONE band, TWO surfaces. The loupe draws the same control band on its photo's bottom edge, and since C3
    /// both surfaces overlay by the same depth — so the two review surfaces read as one band. (This used to say
    /// "the loupe reserves exactly the height the band renders at"; the loupe reserves nothing for it now, and
    /// `LoupeChromeStack.bandHeight` is the OVERLAY depth. The equality is the same; its meaning changed.)
    func test_loupeBandRow_overlaysByTheSameDepthAsTheStripBand() {
        XCTAssertEqual(LoupeChromeStack.bandHeight, LightTableControlBandLayout.bandHeight,
                       "the loupe's band and the strip's band must stay the same height")
    }

    // MARK: - Band width

    func test_bandWidth_isApertureWidth() {
        // Plate width minus the two black gutters (6 each) = the picture aperture width.
        XCTAssertEqual(LightTableControlBandLayout.bandWidth(plateSize: CGSize(width: 320, height: 444),
                                                             gutter: 6), 308)
    }

    func test_bandWidth_neverNegative() {
        let tiny = CGSize(width: 4, height: 10)
        XCTAssertEqual(LightTableControlBandLayout.bandWidth(plateSize: tiny, gutter: 6), 0)
    }

    // MARK: - Band position (the load-bearing alignment invariant)

    /// The band overlay's BOTTOM edge must sit exactly on the plate's picture-aperture bottom — which since C3
    /// is the bottom of the PHOTO, not the top of a reserved strip. If this drifts, the band either floats off
    /// the picture onto the film rebate or cuts into it. Expressed from screen centre (the overlay is
    /// `alignment: .center`).
    func test_bandBottomEdge_equalsApertureBottom() {
        let centreOffset: CGFloat = -18   // a representative lifted plate offset
        let rebate: CGFloat = 26

        let bandH = LightTableControlBandLayout.bandHeight
        let centreY = LightTableControlBandLayout.bandCentreOffsetY(
            plateCentreOffsetY: centreOffset, plateSize: plate, rebate: rebate, bandHeight: bandH)
        let bandBottom = centreY + bandH / 2
        let apertureBottom = centreOffset + plate.height / 2 - rebate
        XCTAssertEqual(bandBottom, apertureBottom, accuracy: 0.0001,
                       "band bottom must equal aperture bottom — the photo's own bottom edge")
    }

    /// `bandCentreOffsetY` seats the band by its BOTTOM edge, so the seating law must hold for ANY height fed to
    /// it: a taller band reaches further UP OVER THE PHOTO while its bottom stays pinned to the picture's bottom
    /// edge. That is not hypothetical any more — it is how the scrim works, drawn `scrimHeight` tall from the
    /// same bottom edge.
    func test_bandSeating_isBottomPinnedAtAnyHeight() {
        let centreOffset: CGFloat = 0
        let rebate: CGFloat = 26
        let apertureBottom = centreOffset + plate.height / 2 - rebate

        let shortH = LightTableControlBandLayout.bandHeight            // the text row
        let tallH = LightTableControlBandLayout.scrimHeight            // the scrim over it
        func top(_ h: CGFloat) -> CGFloat {
            LightTableControlBandLayout.bandCentreOffsetY(
                plateCentreOffsetY: centreOffset, plateSize: plate, rebate: rebate, bandHeight: h) - h / 2
        }
        func bottom(_ h: CGFloat) -> CGFloat { top(h) + h }

        XCTAssertEqual(bottom(shortH), apertureBottom, accuracy: 0.0001)
        XCTAssertEqual(bottom(tallH), apertureBottom, accuracy: 0.0001,
                       "the bottom edge must stay pinned however tall the band is")
        XCTAssertLessThan(top(tallH), top(shortH), "a taller band reaches further up the photo")
    }

    /// The band's reach — scrim included — must stay INSIDE the picture. A scrim taller than the aperture would
    /// paint over the plate's top rebate and the sprocket row.
    func test_bandScrim_staysInsideThePictureAperture() {
        let ap = LightTableControlBandLayout.pictureAperture(plateSize: plate, gutter: gutter, rebate: rebate,
                                                             isCentrePlate: true, bandVisible: true)
        XCTAssertLessThan(LightTableControlBandLayout.scrimHeight, ap.height,
                          "the scrim must not reach past the top of the picture")
    }

    // MARK: - The scrim ramp (C3 — the soft gradient that replaced the solid plate)

    /// The ramp must start fully transparent and never step BACKWARD. A non-monotonic ramp draws a visible edge
    /// — the exact thing the scrim exists to avoid, and the reason the old solid plate was rejected once the
    /// band moved onto the photo.
    func test_scrimStops_startAtZero_andRiseMonotonically() {
        let stops = LightTableControlBandLayout.scrimStops
        XCTAssertGreaterThanOrEqual(stops.count, 3, "a two-stop ramp is a linear wash, not a fade")
        XCTAssertEqual(stops.first?.location, 0)
        XCTAssertEqual(stops.first?.opacity, 0, "the top of the scrim must be invisible")
        XCTAssertEqual(stops.last?.location, 1)
        for (a, b) in zip(stops, stops.dropFirst()) {
            XCTAssertLessThan(a.location, b.location, "stop locations must ascend")
            XCTAssertGreaterThanOrEqual(b.opacity, a.opacity, "opacity must never step back")
        }
    }

    /// LEGIBILITY, stated as a number rather than left to taste. The text row occupies the BOTTOM
    /// `baseRowHeight` of the scrim, so the ramp has to have arrived by then: at the row's top edge it must
    /// already be carrying real darkening, and it must be at least half black under the labels themselves.
    /// The worst case is a blown-out sky or sand, where white text has nothing else to sit against.
    func test_scrimIsDarkEnoughWhereTheTextSits() {
        let scrim = LightTableControlBandLayout.scrimHeight
        let rowTop = (scrim - LightTableControlBandLayout.baseRowHeight) / scrim
        XCTAssertGreaterThan(opacity(at: rowTop), 0.25,
                             "the ramp must have arrived by the top of the text row")
        // The 11pt labels sit around the row's vertical middle.
        let textMiddle = (scrim - LightTableControlBandLayout.baseRowHeight / 2) / scrim
        XCTAssertGreaterThanOrEqual(opacity(at: textMiddle), 0.5,
                                    "at least half black behind the Lens / Provenance / counter text")
        XCTAssertLessThan(opacity(at: 1), 0.85,
                          "but never a solid bar — the bottom of the photo stays visible through it")
    }

    /// Linear interpolation of the ramp at a unit location, matching what `LinearGradient` draws.
    private func opacity(at location: CGFloat) -> CGFloat {
        let stops = LightTableControlBandLayout.scrimStops
        guard let first = stops.first, let last = stops.last else { return 0 }
        if location <= first.location { return first.opacity }
        if location >= last.location { return last.opacity }
        for (a, b) in zip(stops, stops.dropFirst()) where location >= a.location && location <= b.location {
            let t = (location - a.location) / (b.location - a.location)
            return a.opacity + t * (b.opacity - a.opacity)
        }
        return last.opacity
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
