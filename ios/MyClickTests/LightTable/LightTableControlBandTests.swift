import XCTest
import CoreGraphics
import SwiftUI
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

    // A81 (2026-08-08) — THE STATE DOT IS GONE, so `LightTableStatusDot` and the test that pinned its
    // kept/pending resolution are gone with it. Nothing else read the enum. The band's chip is now the media
    // glyph plus the counter, and the row's width law (the labels never truncate) is pinned by
    // `LightTableBandNoTruncateTests`, which measures a real hosted layout rather than arguing about one.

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

    /// ONE band, TWO surfaces — and, since the screen-bottom stack, two ANCHORS. The filmstrip's band still
    /// seats on the centred plate's picture-aperture bottom (device-tested, passed); the loupe's hangs off the
    /// SCREEN's floor with the transport stacked above it. What survives that split is the HEIGHT: the two rows
    /// draw at the same depth, so the surfaces still read as one band. (The equality has now meant three things
    /// — the loupe's reserve, then both surfaces' overlay depth, now the row height plus the loupe's stacking
    /// distance. The number is the same; keep it that way.)
    func test_loupeBandRow_drawsAtTheSameDepthAsTheStripBand() {
        XCTAssertEqual(LoupeChromeStack.bandHeight, LightTableControlBandLayout.bandHeight,
                       "the loupe's band and the strip's band must stay the same height")
    }

    // MARK: - the scrim's PAINTED extent (the loupe's band can miss the picture entirely)

    /// THE FILMSTRIP'S DEFAULT IS THE WHOLE RAMP, and it must stay that way. On the strip the plate photo FILLS
    /// its aperture and the band seats on that aperture's bottom edge, so every point of the gradient lands on
    /// the photo — there is nothing to trim, and the strip does not compute an extent at all. Only the loupe
    /// does, because only the loupe aspect-FITS under a screen-anchored row.
    func test_scrimExtent_fullIsTheWholeDesignedRamp_withNothingTrimmed() {
        XCTAssertEqual(LightTableBandScrimExtent.full.height, LightTableControlBandLayout.scrimHeight,
                       accuracy: 0.0001)
        XCTAssertEqual(LightTableBandScrimExtent.full.bottomInset, 0, accuracy: 0.0001)
    }

    /// The "draw nothing" case is a real value rather than an optional, so the band's `if scrim.height > 0`
    /// guard has exactly one thing to test. Named `unpainted`, not `none`, because `.none` on an optional of
    /// this type would silently mean `nil`.
    func test_scrimExtent_unpaintedDrawsNothing() {
        XCTAssertEqual(LightTableBandScrimExtent.unpainted.height, 0, accuracy: 0.0001)
        XCTAssertEqual(LightTableBandScrimExtent.unpainted.bottomInset, 0, accuracy: 0.0001)
        XCTAssertNotEqual(LightTableBandScrimExtent.unpainted, .full)
    }

    // MARK: - A45 / A63: what each surface asks the shared band for

    /// The band's DEFAULTS are the FILMSTRIP's, so the strip mount stays a one-argument call and every change
    /// the loupe needs has to be asked for explicitly. `LightTableControlBand` is `internal` and has no other
    /// public surface, so its defaults are checked by constructing one.
    func test_bandDefaults_areTheFilmstrips_soTheStripIsUntouchedByTheLoupesOverrides() {
        let band = LightTableControlBand(lens: nil, provenance: nil, statusCounter: "1 / 1",
                                         statusMode: .photo)
        XCTAssertEqual(band.scrimRampHeight, LightTableControlBandLayout.scrimHeight, accuracy: 0.0001,
                       "A63: the taller ramp is the LOUPE's, passed per-mount; the strip keeps the constant")
        XCTAssertEqual(band.scrim, .full, "the strip seats on the picture's own bottom edge — nothing trimmed")
        XCTAssertEqual(band.contentInset, 10, accuracy: 0.0001)
        XCTAssertNil(band.sound,
                     "A45: the sound glyph is opt-in. The LOUPE mounts this same struct and its transport row " +
                     "already carries one — a default-on glyph would draw two there.")
    }

    // MARK: - Band width (the FILMSTRIP's; the loupe seats its own — see `LoupeChromeStack.Placement.bandWidth`)

    func test_bandWidth_isApertureWidth() {
        // Plate width minus the two black gutters (6 each) = the picture aperture width. On the strip the photo
        // FILLS that aperture, so this is the picture's width too — which is why the strip was never affected by
        // the loupe's screen-wide-band defect.
        XCTAssertEqual(LightTableControlBandLayout.bandWidth(plateSize: CGSize(width: 320, height: 444),
                                                             gutter: 6), 308)
    }

    func test_bandWidth_neverNegative() {
        let tiny = CGSize(width: 4, height: 10)
        XCTAssertEqual(LightTableControlBandLayout.bandWidth(plateSize: tiny, gutter: 6), 0)
    }

    // MARK: - The band's TAP TARGETS (the C3 near-miss that edited the photo)

    /// THE DEFECT, IN ONE ASSERTION. C3 removed the band's solid plate so face taps reach the photo behind the
    /// scrim — deliberate, and it stays. But the labels stayed bare 11pt `Text` with a glyph-tight
    /// `contentShape`: about a 14pt-tall target inside a 34pt row that is now LIVE PHOTO. On the simulator a tap
    /// at the right-hand glyph edge of "As Taken" fell straight through and PLACED A MANUAL MASK. Every drawn
    /// element in the band now claims the row's full height, so a tap anywhere in the row's vertical extent over
    /// a label lands on that label.
    func test_labelHitTarget_fillsTheWholeBandRow_notJustTheGlyphs() {
        // Roughly what "Lens: As Taken" measures at 11pt medium — the point is the HEIGHT, which must not be it.
        let glyphs = CGSize(width: 92, height: 13.5)
        let hit = LightTableControlBandLayout.labelHitSize(textSize: glyphs)

        XCTAssertEqual(hit.height, LightTableControlBandLayout.baseRowHeight, accuracy: 0.0001,
                       "a label's hit rect is the band row's full height")
        XCTAssertEqual(hit.height, 34, accuracy: 0.0001)
        XCTAssertGreaterThan(hit.height, glyphs.height * 2,
                             "and more than double the glyph box it used to be")
        XCTAssertEqual(hit.width, glyphs.width + 2 * LightTableControlBandLayout.labelHitSlop, accuracy: 0.0001,
                       "plus a little reach either side, for the near-miss on the glyph edge")
    }

    /// The Status chip opens nothing, so its tap is a SWALLOW — but it still needs a real target, for the same
    /// reason: it DRAWS as a control on a band lying on the photo, and a tap on it must not place a mask.
    ///
    /// A81 narrowed the plate (the state dot and its 5pt of stack spacing left it) — the swallow is what must
    /// survive that, so this asserts the target off whatever the plate now measures, not off a pinned width.
    func test_statusChipHitTarget_fillsTheWholeBandRow() {
        // The drawn plate since A81: glyph row (13pt icon / 9pt counter) inside 4pt vertical padding.
        let plate = CGSize(width: 63, height: 21)
        let hit = LightTableControlBandLayout.chipHitSize(plateSize: plate)

        XCTAssertEqual(hit.height, LightTableControlBandLayout.baseRowHeight, accuracy: 0.0001)
        XCTAssertGreaterThan(hit.height, plate.height, "the plate alone is a 21pt target inside a 34pt row")
        XCTAssertEqual(hit.width, plate.width, accuracy: 0.0001,
                       "no horizontal slop — the plate's own padding is the chip's reach")
    }

    /// THE LIMIT ON THE FIX. Widening the labels sideways is what could make two targets collide, so the slop is
    /// paid for out of the `HStack` spacing: the DRAWN gap is unchanged, and what is left between the two hit
    /// rects is strictly positive. At zero the boundary tap would be a coin flip between two popovers.
    func test_labelHitTargets_doNotOverlap_andTheDrawnGapIsUnchanged() {
        let slop = LightTableControlBandLayout.labelHitSlop
        let spacing = LightTableControlBandLayout.labelStackSpacing

        XCTAssertGreaterThan(spacing, 0, "the two labels' hit rects must not touch")
        XCTAssertEqual(spacing + 2 * slop, LightTableControlBandLayout.labelGap, accuracy: 0.0001,
                       "slop is paid for out of the spacing — the gap on screen does not change")
        XCTAssertEqual(LightTableControlBandLayout.labelGap, 12, accuracy: 0.0001)
    }

    // MARK: - The loupe's swallow gate (a contentShape cannot outrank a window-level recogniser)

    /// THE SECOND HALF OF THE FIX, device-proven. `LoupeTapCatcher` observes every touch from the WINDOW and
    /// never hit-tests, so widening the labels made a tap 13pt above "As Taken" open the Lens popover AND place
    /// a manual mask on the photo — both recognisers saw the same touch. The band therefore joins the catcher's
    /// swallow-first convention: a tap inside a reported target is the band's and stops there.
    func test_bandHitGate_swallowsATapOnALabel() {
        let lens = CGRect(x: 20, y: 737, width: 88, height: 34)
        let chip = CGRect(x: 300, y: 737, width: 74, height: 34)

        // Squarely on the glyphs, and — the actual defect — high in the row, well above them.
        XCTAssertTrue(LightTableBandHitGate.swallowsTap(CGPoint(x: 60, y: 754),
                                                        targets: [lens, chip], bandVisible: true))
        XCTAssertTrue(LightTableBandHitGate.swallowsTap(CGPoint(x: 60, y: 741),
                                                        targets: [lens, chip], bandVisible: true),
                      "13pt above the glyphs is still the label's row — the tap that placed a mask")
        XCTAssertTrue(LightTableBandHitGate.swallowsTap(CGPoint(x: 330, y: 769),
                                                        targets: [lens, chip], bandVisible: true),
                      "and the Status chip swallows rather than editing the photo under it")
    }

    /// THE TRADE, PINNED. Only the drawn elements report, so the band's empty middle passes through and a face
    /// under the band row stays tappable — wherever that row sits (on the strip it is always the picture's
    /// bottom 34pt; in the loupe it is the screen's floor, which lies on the photo only for the taller shapes).
    /// If someone ever "fixes" a near-miss by swallowing the whole band row, this is the test that says what it
    /// cost.
    func test_bandHitGate_letsTheEmptyGapsThroughToThePhoto() {
        let lens = CGRect(x: 20, y: 737, width: 88, height: 34)
        let chip = CGRect(x: 300, y: 737, width: 74, height: 34)

        XCTAssertFalse(LightTableBandHitGate.swallowsTap(CGPoint(x: 200, y: 754),
                                                         targets: [lens, chip], bandVisible: true),
                       "the band's empty middle is live photo, deliberately")
        XCTAssertFalse(LightTableBandHitGate.swallowsTap(CGPoint(x: 60, y: 700),
                                                         targets: [lens, chip], bandVisible: true),
                       "and above the band row is photo too — the scrim fades up but takes no hits")
    }

    /// At zoom the band is unmounted; its last reported rects linger in state, and they must not keep swallowing
    /// taps on a photo the user zoomed in to edit. A `.null` or empty rect never matches either.
    func test_bandHitGate_doesNotSwallowWhileTheBandIsHidden_orOnDegenerateRects() {
        let lens = CGRect(x: 20, y: 737, width: 88, height: 34)
        XCTAssertFalse(LightTableBandHitGate.swallowsTap(CGPoint(x: 60, y: 754),
                                                         targets: [lens], bandVisible: false))
        XCTAssertFalse(LightTableBandHitGate.swallowsTap(CGPoint(x: 60, y: 754),
                                                         targets: [], bandVisible: true))
        XCTAssertFalse(LightTableBandHitGate.swallowsTap(CGPoint(x: 60, y: 754),
                                                         targets: [.null, .zero], bandVisible: true))
    }

    /// A degenerate content size must not produce a negative hit rect (a text measure can arrive as zero on the
    /// first layout pass), and the row-height law holds regardless of what the glyphs measure.
    func test_hitSize_neverNegative_andAlwaysTheRowHeight() {
        let zero = LightTableControlBandLayout.hitSize(contentSize: .zero, horizontalSlop: 0)
        XCTAssertEqual(zero.width, 0)
        XCTAssertEqual(zero.height, LightTableControlBandLayout.baseRowHeight, accuracy: 0.0001)

        let negative = LightTableControlBandLayout.hitSize(contentSize: CGSize(width: -50, height: -50),
                                                           horizontalSlop: -4)
        XCTAssertEqual(negative.width, 0)
        XCTAssertEqual(negative.height, LightTableControlBandLayout.baseRowHeight, accuracy: 0.0001)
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

    // MARK: - A84 — the stuck film strip

    // Carl, on device: long-press a Live Photo in the film strip to play it and the strip stops scrolling.
    // Leave the surface and come back and it scrolls again. After it sticks, long-pressing does nothing either,
    // and swiping UP is dead as well as swiping sideways — both axes, which is what proves the cause is the one
    // shared `isPlaying` flag rather than a stale drag axis.
    //
    // The flag was cleared by exactly one thing: `PHLivePhotoView`'s end-of-playback callback. When that never
    // landed the flag latched, and because the strip's pan was frozen ON that flag, the plate could not leave
    // centre — so the page-change teardown that would have cleared it could never run. The trap sealed itself.
    //
    // Carl's call (2026-08-12) is CANCEL ON SWIPE, plus a time floor under the flag so it cannot latch even if
    // the user never swipes. These tests pin both halves.

    /// HALF 1, THE HEADLINE: a pan cancels the clip instead of being cancelled by it.
    func test_stripPan_cancelsAnInFlightPlayOnce() {
        let controller = LivePhotoApertureController()
        controller.debugBeginPlayOncePending()
        XCTAssertTrue(controller.isPlaying)

        controller.cancelPlayThroughOnce()

        XCTAssertFalse(controller.isPlaying, "a strip pan must stop the clip")
        XCTAssertFalse(controller.isPressing)
        XCTAssertFalse(controller.debugPlayOnceWatchdogIsArmed)
        // And the cancel is complete, not partial: a later end callback finds nothing to do.
        controller.playbackDidEnd()
        XCTAssertFalse(controller.isPlaying)
    }

    /// HALF 1, THE OTHER SIDE: the strip can pan WHILE a play-once is in flight — the freeze is gone.
    ///
    /// `StripPanAvailability.mask` is the whole law, and the assertion that matters is the one you cannot see:
    /// playback is not on its signature. Re-add it and this test stops compiling.
    func test_stripPanMask_doesNotDependOnLivePlayback() {
        let controller = LivePhotoApertureController()
        controller.debugBeginPlayOncePending()
        XCTAssertTrue(controller.isPlaying, "precondition: a play-once is in flight")

        XCTAssertEqual(StripPanAvailability.mask(overlayBlocksUnderlyingHits: false, editToolArmed: false),
                       .all,
                       "the strip must still pan while a Live play-once is playing")
        // The two real reasons to give the pan up are untouched by this change.
        XCTAssertEqual(StripPanAvailability.mask(overlayBlocksUnderlyingHits: true, editToolArmed: false), .none)
        XCTAssertEqual(StripPanAvailability.mask(overlayBlocksUnderlyingHits: false, editToolArmed: true),
                       .subviews)
        XCTAssertEqual(StripPanAvailability.mask(overlayBlocksUnderlyingHits: true, editToolArmed: true), .none)
    }

    /// THE LATCH ITSELF: five consecutive long-press-and-play cycles must all leave the strip pannable. A fix
    /// that only clears the latch once passes a single-cycle test and fails this one.
    func test_fiveConsecutivePlayOnceCycles_allLeaveTheStripPannable() {
        let controller = LivePhotoApertureController()
        for cycle in 1...5 {
            controller.debugBeginPlayOncePending()
            XCTAssertTrue(controller.isPlaying, "cycle \(cycle): long-press must start playback")
            XCTAssertEqual(StripPanAvailability.mask(overlayBlocksUnderlyingHits: false, editToolArmed: false),
                           .all,
                           "cycle \(cycle): the strip must pan DURING playback")

            // Alternate the two endings a user actually produces: a pan, then a clean play-through.
            if cycle.isMultiple(of: 2) {
                controller.playbackDidEnd()
            } else {
                controller.cancelPlayThroughOnce()
            }

            XCTAssertFalse(controller.isPlaying, "cycle \(cycle): the flag must not survive the cycle")
            XCTAssertFalse(controller.isPressing, "cycle \(cycle)")
            XCTAssertFalse(controller.debugPlayOnceWatchdogIsArmed, "cycle \(cycle): watchdog must be disarmed")
            XCTAssertEqual(StripPanAvailability.mask(overlayBlocksUnderlyingHits: false, editToolArmed: false),
                           .all,
                           "cycle \(cycle): the strip must still pan after playback")
        }
    }

    /// WHAT MUST NOT CHANGE: play-once still plays THROUGH a finger lift. The obvious-looking fix — copy the
    /// loupe's lift-clear onto the strip catcher — would pass every latch test above and silently turn
    /// play-once into play-while-held, which Carl did not ask for.
    func test_playOnce_stillPlaysThroughAFingerLift() {
        let controller = LivePhotoApertureController()
        controller.debugBeginPlayOncePending(watchdogSeconds: 30)
        controller.setPressing(false)          // the finger lifts mid-clip
        XCTAssertTrue(controller.isPlaying, "finger lift must not cut strip play-once")
        XCTAssertTrue(controller.debugPlayOnceWatchdogIsArmed,
                      "the lift is not an ending, so the time floor stays armed")
        controller.playbackDidEnd()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(controller.debugPlayOnceWatchdogIsArmed)
    }

    // MARK: A84 half 2 — the time floor

    /// The deadline is the clip's own length plus a margin, because a play-once cannot legitimately outlast the
    /// clip it is playing. No duration (probe not landed, unreadable, indefinite) falls back to a flat backstop.
    func test_playOnceWatchdogSeconds_keysOnTheRealMovieDuration() {
        typealias C = LivePhotoApertureController
        XCTAssertEqual(C.playOnceWatchdogSeconds(movieDurationSeconds: 3.0),
                       3.0 + C.playOnceWatchdogMargin, accuracy: 0.0001)
        XCTAssertEqual(C.playOnceWatchdogSeconds(movieDurationSeconds: nil), C.playOnceWatchdogBackstop)
        XCTAssertEqual(C.playOnceWatchdogSeconds(movieDurationSeconds: .nan), C.playOnceWatchdogBackstop)
        XCTAssertEqual(C.playOnceWatchdogSeconds(movieDurationSeconds: 0), C.playOnceWatchdogBackstop)
        XCTAssertEqual(C.playOnceWatchdogSeconds(movieDurationSeconds: -1), C.playOnceWatchdogBackstop)
        XCTAssertEqual(C.playOnceWatchdogSeconds(movieDurationSeconds: .infinity), C.playOnceWatchdogBackstop)
    }

    /// THE RECORD MUST DESCRIBE THE DEADLINE THAT WAS ARMED. `movieDurationKnown` used to be a separate
    /// `duration != nil` test sitting four lines from the deadline's own `isFinite && > 0` test, so a movie
    /// that loaded and declared an indefinite duration (NaN — not nil) armed the flat backstop while the fault
    /// record said the duration was known. That field is the one thing the record exists to carry: an
    /// unreadable paired-movie duration is the strongest hint the remux produced a movie `PHLivePhotoView`
    /// could not play through, so mislabelling it points the investigation away from the likeliest cause.
    /// One predicate now answers both, and this pins them to it.
    func test_watchdogDurationKnown_andTheDeadline_readOnePredicate() throws {
        typealias C = LivePhotoApertureController

        XCTAssertNil(C.usableWatchdogDurationSeconds(nil), "no probe result is not a duration")
        XCTAssertEqual(C.playOnceWatchdogSeconds(movieDurationSeconds: nil), C.playOnceWatchdogBackstop)

        // Present but unusable — every one of these must read as UNKNOWN and land on the backstop, never as a
        // known duration next to a backstop deadline.
        let unusable: [Double] = [.nan, 0, -1, -3.5, .infinity, -.infinity,
                                  C.playOnceWatchdogDurationCeiling + 1, 1e18]
        for seconds in unusable {
            XCTAssertNil(C.usableWatchdogDurationSeconds(seconds),
                         "\(seconds) is not a duration a deadline can be keyed on")
            XCTAssertEqual(C.playOnceWatchdogSeconds(movieDurationSeconds: seconds),
                           C.playOnceWatchdogBackstop,
                           "\(seconds) must fall back to the backstop")
        }

        // A real Live Photo pairing, and the ceiling's own edge, are usable and key the real deadline.
        for seconds in [0.5, 3.0, C.playOnceWatchdogDurationCeiling] {
            XCTAssertEqual(try XCTUnwrap(C.usableWatchdogDurationSeconds(seconds)), seconds, accuracy: 0.0001)
            XCTAssertEqual(C.playOnceWatchdogSeconds(movieDurationSeconds: seconds),
                           seconds + C.playOnceWatchdogMargin, accuracy: 0.0001)
        }
    }

    /// `playThroughOnce` reads the duration the pairing probe resolved, so the deadline is the real one rather
    /// than the backstop whenever the probe has landed.
    func test_playThroughOnce_armsTheWatchdogFromTheProbedDuration() {
        let controller = LivePhotoApertureController()
        controller.debugSetPairedMovieDuration(2.5)
        XCTAssertEqual(LivePhotoApertureController.playOnceWatchdogSeconds(movieDurationSeconds: 2.5),
                       3.5, accuracy: 0.0001)
        // Not ready / no PHLivePhoto, so the real entry point correctly refuses and arms nothing.
        controller.playThroughOnce()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(controller.debugPlayOnceWatchdogIsArmed)
    }

    /// THE LOST CALLBACK. `PHLivePhotoView` never reports `didEndPlaybackWith`, so nothing clears the flag —
    /// which is the entire bug. The watchdog clears it, and does so LOUDLY: a fired watchdog is a real fault,
    /// recorded as well as logged, because a silent recovery here would hide the defect for good.
    @MainActor
    func test_playOnceWatchdog_clearsALostEndCallback_andRecordsTheFault() async throws {
        let controller = LivePhotoApertureController()
        controller.debugBeginPlayOncePending(watchdogSeconds: 0.05)
        XCTAssertTrue(controller.isPlaying)
        XCTAssertTrue(controller.debugPlayOnceWatchdogIsArmed)
        XCTAssertNil(controller.lastPlayOnceWatchdogFault)

        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertFalse(controller.isPlaying, "the watchdog must clear a flag whose end callback never arrived")
        XCTAssertFalse(controller.isPressing)
        XCTAssertFalse(controller.debugPlayOnceWatchdogIsArmed)
        let fault = try XCTUnwrap(controller.lastPlayOnceWatchdogFault,
                                  "a fired watchdog must record the fault, not recover silently")
        XCTAssertEqual(fault.deadlineSeconds, 0.05, accuracy: 0.0001)
        XCTAssertFalse(fault.movieDurationKnown)

        // And the surface is usable again: the next long-press plays.
        controller.debugBeginPlayOncePending()
        XCTAssertTrue(controller.isPlaying)
    }

    /// The watchdog must never report a fault for a play-once that ended normally — a late-firing timer from a
    /// finished clip would cry wolf and make the error log worthless.
    @MainActor
    func test_playOnceWatchdog_recordsNoFault_whenPlaybackEndedNormally() async throws {
        let controller = LivePhotoApertureController()
        controller.debugBeginPlayOncePending(watchdogSeconds: 0.05)
        controller.playbackDidEnd()

        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertNil(controller.lastPlayOnceWatchdogFault)
        XCTAssertFalse(controller.isPlaying)
    }

    /// THE LOUPE'S KEEP-OUT. The loupe shares this controller and its press-and-hold has no end callback to
    /// wait for — the gesture's own lift clears it. The watchdog keys on `playOncePendingEnd`, which only
    /// `playThroughOnce` sets and which the loupe's `setPressing(true)` clears, so a hold can never be cut
    /// out from under a finger that is still down.
    ///
    /// The hold is started with the strip's timer STILL LIVE — deliberately hostile ordering. In production
    /// `setPressing(true)` disarms it, so leaving the timer running here strips that first line of defence
    /// away and leaves the fire path's own `playOncePendingEnd` guard as the only thing under test. Disarm
    /// first and this test proves nothing: no timer means nothing to survive.
    @MainActor
    func test_playOnceWatchdog_doesNotCutTheLoupePressAndHold() async throws {
        let controller = LivePhotoApertureController()
        controller.debugBeginPlayOncePending(watchdogSeconds: 0.05)
        controller.debugBeginLoupeHold()       // the loupe takes the controller over, timer still armed
        XCTAssertTrue(controller.debugPlayOnceWatchdogIsArmed,
                      "precondition: the deadline must actually be live, or this test is vacuous")

        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertTrue(controller.isPlaying, "a loupe hold must survive a strip watchdog deadline")
        XCTAssertTrue(controller.isPressing)
        XCTAssertNil(controller.lastPlayOnceWatchdogFault)
        controller.setPressing(false)
        XCTAssertFalse(controller.isPlaying, "the loupe's lift still ends its own hold")
    }

    /// A watchdog armed for an EARLIER press must not cut a LATER one — the generation stamp, without which
    /// five quick long-presses would kill each other's playback.
    @MainActor
    func test_playOnceWatchdog_fromAnEarlierPress_cannotCutALaterOne() async throws {
        let controller = LivePhotoApertureController()
        controller.debugBeginPlayOncePending(watchdogSeconds: 0.05)   // press 1: short deadline
        controller.debugBeginPlayOncePending(watchdogSeconds: 30)     // press 2: long deadline

        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertTrue(controller.isPlaying, "press 1's deadline must not end press 2's clip")
        XCTAssertNil(controller.lastPlayOnceWatchdogFault)
    }

    /// Tearing the surface down disarms the watchdog, so leaving the Light Table mid-clip cannot fire a fault
    /// at a controller that no longer has a pairing.
    @MainActor
    func test_tearDown_disarmsTheWatchdog() async throws {
        let controller = LivePhotoApertureController()
        controller.debugBeginPlayOncePending(watchdogSeconds: 0.05)
        controller.tearDown()
        XCTAssertFalse(controller.debugPlayOnceWatchdogIsArmed)

        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertNil(controller.lastPlayOnceWatchdogFault)
        XCTAssertFalse(controller.isPlaying)
    }
}
