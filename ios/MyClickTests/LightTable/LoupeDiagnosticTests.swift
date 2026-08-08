#if DEBUG
import XCTest
import CoreGraphics
import SwiftUI
import UIKit
@testable import MyClick

/// Pure builders for the `-LoupeDiagnostic` / `loupe-device-truth.json` dump (AN-T4 chrome + face numbers).
/// The loupe view wiring stays on device; these pin the numbers the dump claims to record.
final class LoupeDiagnosticTests: XCTestCase {

    // MARK: - chrome dump

    func test_chromeDump_recordsReservePlacementScrimAndMeasuredHeight() {
        let region = CGRect(x: 0, y: 59, width: 402, height: 781)
        // A fitted picture NARROWER than the region and ending well above its floor — the letterboxed case that
        // exercises both halves of the scrim guarantee (a picture-width band, and a row over the backdrop).
        let picture = CGRect(x: 40, y: 100, width: 322, height: 550)
        let photoBottomY: CGFloat = picture.maxY
        let placement = LoupeChromeStack.placement(pictureRect: picture, region: region)
        let reserve = LoupeChromeStack.apertureReserve(hasTransport: true, hasBand: true)
        let dump = LoupeDiagnostic.chromeDump(
            chromeBottomReserve: reserve,
            photoBottomY: photoBottomY,
            placement: placement,
            hasTransport: true,
            hasBand: true,
            measuredTransportHeight: 65.333,
            region: region,
            interfaceOrientation: .portrait
        )
        XCTAssertEqual(dump.chromeBottomReserve, 0, accuracy: 0.0001,
                       "the aperture reserves nothing — a non-zero here is the reserve coming back")
        XCTAssertEqual(dump.photoBottomY, Double(photoBottomY), accuracy: 0.0001)
        XCTAssertEqual(dump.bandPictureOverlap, Double(placement.bandPictureOverlap), accuracy: 0.0001)
        XCTAssertEqual(dump.transportPictureOverlap, Double(placement.transportPictureOverlap), accuracy: 0.0001)
        XCTAssertEqual(dump.transportBottomY ?? -1, Double(placement.transportBottomY), accuracy: 0.0001)
        XCTAssertEqual(dump.bandBottomY ?? -1, Double(placement.bandBottomY), accuracy: 0.0001)
        // BOTH ROWS SIT ON THE SCREEN'S FLOOR, and the dump has to say so — the numbers that would show a
        // regression back to a picture-anchored seat.
        XCTAssertEqual(dump.bandBottomY ?? -1, Double(region.maxY), accuracy: 0.0001)
        XCTAssertEqual(dump.transportBottomY ?? -1, Double(region.maxY - LoupeChromeStack.bandHeight),
                       accuracy: 0.0001)
        // THE BAND'S HORIZONTAL EXTENT IS THE PICTURE'S, and the dump says so — the field exists because C3
        // shipped a band seated at the screen's width and no device-truth number showed it.
        XCTAssertEqual(dump.bandMinX ?? -1, Double(picture.minX), accuracy: 0.0001)
        XCTAssertEqual(dump.bandWidth ?? -1, Double(picture.width), accuracy: 0.0001)
        XCTAssertNotEqual(dump.bandWidth ?? -1, Double(region.width), accuracy: 0.0001,
                          "a height-limited fit must NOT record the region/screen width")
        // AND THE VERTICAL HALF. This picture ends 190pt above the floor, so the row is entirely over the
        // frosted backdrop: no scrim, no overlap. The two must agree — one without the other is the bug.
        XCTAssertEqual(dump.bandScrimHeight ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(dump.bandPictureOverlap, 0, accuracy: 0.0001)
        XCTAssertEqual(dump.composedTransportHeight, Double(LoupeChromeStack.transportHeight), accuracy: 0.0001)
        XCTAssertEqual(dump.measuredTransportHeight ?? -1, 65.333, accuracy: 0.0001)
        XCTAssertEqual(dump.regionOrientation, "portrait")
        XCTAssertEqual(dump.interfaceOrientation, "portrait")
        XCTAssertEqual(dump.region["w"] ?? -1, 402, accuracy: 0.0001)
        XCTAssertEqual(dump.region["h"] ?? -1, 781, accuracy: 0.0001)
    }

    /// The other end of the scrim story: a picture that reaches the region floor. Both rows lie on the photo and
    /// the whole ramp paints, so the dump records a full scrim and non-zero overlaps. Recorded because "how much
    /// photo is under chrome" is the AN-T4 question and the founder's accepted trade.
    func test_chromeDump_recordsAFullScrimAndRealOverlap_whenThePictureReachesTheFloor() {
        let region = CGRect(x: 0, y: 4, width: 874, height: 373)
        let picture = CGRect(x: 105.4444, y: 4, width: 663.1111, height: 373)
        let placement = LoupeChromeStack.placement(pictureRect: picture, region: region)
        let dump = LoupeDiagnostic.chromeDump(
            chromeBottomReserve: LoupeChromeStack.apertureReserve(hasTransport: true, hasBand: true),
            photoBottomY: picture.maxY,
            placement: placement,
            hasTransport: true,
            hasBand: true,
            measuredTransportHeight: 65,
            region: region,
            interfaceOrientation: .landscapeLeft
        )
        XCTAssertEqual(dump.bandScrimHeight ?? -1, Double(LightTableControlBandLayout.scrimHeight),
                       accuracy: 0.0001)
        XCTAssertEqual(dump.bandScrimBottomInset ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(dump.bandPictureOverlap, Double(LoupeChromeStack.bandHeight), accuracy: 0.0001)
        XCTAssertEqual(dump.transportPictureOverlap, Double(LoupeChromeStack.transportHeight), accuracy: 0.0001)
        XCTAssertEqual(dump.regionOrientation, "landscape")
    }

    func test_chromeDump_landscapeRegion_labelsOrientation() {
        let region = CGRect(x: 0, y: 0, width: 800, height: 350)
        let dump = LoupeDiagnostic.chromeDump(
            chromeBottomReserve: 0,
            photoBottomY: 300,
            placement: nil,
            hasTransport: false,
            hasBand: false,
            measuredTransportHeight: nil,
            region: region,
            interfaceOrientation: .landscapeLeft
        )
        XCTAssertEqual(dump.regionOrientation, "landscape")
        XCTAssertEqual(dump.interfaceOrientation, "landscapeLeft")
        XCTAssertNil(dump.transportBottomY)
        XCTAssertNil(dump.bandMinX)
        XCTAssertNil(dump.bandWidth)
        XCTAssertNil(dump.bandScrimHeight)
        XCTAssertNil(dump.bandScrimBottomInset)
        XCTAssertNil(dump.measuredTransportHeight)
        XCTAssertEqual(dump.bandPictureOverlap, 0, accuracy: 0.0001)
        XCTAssertEqual(dump.transportPictureOverlap, 0, accuracy: 0.0001)
    }

    /// Build 2070 regression: a Live dump must still encode when measured transport height is nil
    /// (transport prefs late / previously invisible to the collector). Never gate JSON on that field.
    func test_chromeDump_allowsNilMeasuredTransportHeight_forLiveWrite() {
        let region = CGRect(x: 0, y: 59, width: 402, height: 781)
        let dump = LoupeDiagnostic.chromeDump(
            chromeBottomReserve: LoupeChromeStack.apertureReserve(hasTransport: true, hasBand: true),
            photoBottomY: 650,
            placement: LoupeChromeStack.placement(
                pictureRect: CGRect(x: 40, y: 100, width: 322, height: 550), region: region),
            hasTransport: true,
            hasBand: true,
            measuredTransportHeight: nil,
            region: region,
            interfaceOrientation: .portrait
        )
        XCTAssertTrue(dump.hasTransport)
        XCTAssertNil(dump.measuredTransportHeight)
        XCTAssertEqual(dump.composedTransportHeight, Double(LoupeChromeStack.transportHeight), accuracy: 0.0001)
    }

    // MARK: - faces dump

    func test_facesDump_scalesPosterVsMovieAndCapsAtTwoFaces() {
        let poster = CGSize(width: 4032, height: 3024)
        let movie = CGSize(width: 1440, height: 1080)
        let id1 = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let id2 = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let id3 = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let edit = [
            (id: id1, rect: CGRect(x: 100, y: 200, width: 50, height: 60)),
            (id: id2, rect: CGRect(x: 300, y: 400, width: 70, height: 80)),
            (id: id3, rect: CGRect(x: 500, y: 600, width: 90, height: 100))
        ]
        let display = [
            (id: id1, rect: CGRect(x: 10, y: 20, width: 5, height: 6)),
            (id: id2, rect: CGRect(x: 30, y: 40, width: 7, height: 8))
        ]
        let dump = LoupeDiagnostic.facesDump(
            posterPx: poster,
            movieExtent: movie,
            editFaces: edit,
            displayFaces: display,
            liveScrubParked: true,
            keyPhotoBranch: LoupeDiagnostic.Trigger.reset.rawValue,
            usingTrackProjection: true
        )
        XCTAssertEqual(dump.posterPx["w"] ?? -1, 4032, accuracy: 0.0001)
        XCTAssertEqual(dump.posterPx["h"] ?? -1, 3024, accuracy: 0.0001)
        XCTAssertEqual(dump.movieExtent?["w"] ?? -1, 1440, accuracy: 0.0001)
        XCTAssertEqual(dump.sx ?? -1, Double(4032.0 / 1440.0), accuracy: 0.0001)
        XCTAssertEqual(dump.sy ?? -1, Double(3024.0 / 1080.0), accuracy: 0.0001)
        XCTAssertEqual(dump.editFaces.count, 2, "dump keeps 1–2 faces, not the whole set")
        XCTAssertEqual(dump.displayFaces.count, 2)
        XCTAssertEqual(dump.editFaces[0].id, id1.uuidString)
        XCTAssertEqual(dump.editFaces[0].rect["x"] ?? -1, 100, accuracy: 0.0001)
        XCTAssertTrue(dump.liveScrubParked)
        XCTAssertEqual(dump.keyPhotoBranch, "reset")
        XCTAssertTrue(dump.usingTrackProjection)
    }

    func test_facesDump_withoutMovieExtent_omitsScale() {
        let dump = LoupeDiagnostic.facesDump(
            posterPx: CGSize(width: 1000, height: 800),
            movieExtent: nil,
            editFaces: [],
            displayFaces: [],
            liveScrubParked: false,
            keyPhotoBranch: LoupeDiagnostic.Trigger.makeKeyPhoto.rawValue,
            usingTrackProjection: false
        )
        XCTAssertNil(dump.movieExtent)
        XCTAssertNil(dump.sx)
        XCTAssertNil(dump.sy)
        XCTAssertEqual(dump.keyPhotoBranch, "makeKeyPhoto")
        XCTAssertFalse(dump.usingTrackProjection)
        XCTAssertFalse(dump.liveScrubParked)
    }

    func test_snapshot_roundTripsChromeAndFacesThroughJSON() throws {
        let region = CGRect(x: 0, y: 59, width: 402, height: 781)
        let chrome = LoupeDiagnostic.chromeDump(
            chromeBottomReserve: LoupeChromeStack.apertureReserve(hasTransport: true, hasBand: true),
            photoBottomY: 650,
            placement: LoupeChromeStack.placement(
                pictureRect: CGRect(x: 40, y: 100, width: 322, height: 550), region: region),
            hasTransport: true,
            hasBand: true,
            measuredTransportHeight: 65,
            region: region,
            interfaceOrientation: .portrait
        )
        let faces = LoupeDiagnostic.facesDump(
            posterPx: CGSize(width: 4032, height: 3024),
            movieExtent: CGSize(width: 1440, height: 1080),
            editFaces: [(id: UUID(), rect: CGRect(x: 1, y: 2, width: 3, height: 4))],
            displayFaces: [(id: UUID(), rect: CGRect(x: 5, y: 6, width: 7, height: 8))],
            liveScrubParked: false,
            keyPhotoBranch: nil,
            usingTrackProjection: true
        )
        let snap = LoupeDiagnostic.Snapshot(
            capturedAt: "2026-07-22T00:00:00Z",
            trigger: LoupeDiagnostic.Trigger.loupeOpen.rawValue,
            screen: LoupeDiagnostic.s(CGSize(width: 402, height: 874)),
            resolvedScreen: LoupeDiagnostic.s(CGSize(width: 402, height: 874)),
            threadedSafeArea: LoupeDiagnostic.i(EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)),
            nestedSafeArea: LoupeDiagnostic.i(.init()),
            frameRegion: LoupeDiagnostic.r(region),
            aperture: LoupeDiagnostic.s(CGSize(width: 380, height: 600)),
            displayedImageSource: "persisted-render",
            displayedImagePixels: LoupeDiagnostic.s(CGSize(width: 4032, height: 3024)),
            originalPixels: nil,
            persistedRenderPixels: LoupeDiagnostic.s(CGSize(width: 4032, height: 3024)),
            aspectFitRect: LoupeDiagnostic.r(CGRect(x: 0, y: 0, width: 380, height: 285)),
            fitZoom: 1,
            zoom: 1,
            frameScale: 1,
            exitButtonRect: LoupeDiagnostic.r(.zero),
            exitButtonRectRegionLocal: LoupeDiagnostic.r(.zero),
            frameChipRect: LoupeDiagnostic.r(.zero),
            frameChipRectRegionLocal: LoupeDiagnostic.r(.zero),
            photoLayerRect: LoupeDiagnostic.r(CGRect(x: 10, y: 20, width: 380, height: 285)),
            photoLayerRectRegionLocal: LoupeDiagnostic.r(CGRect(x: 10, y: 20, width: 380, height: 285)),
            // A66 — the developing clip's picture and the chrome traced on it. Deliberately DIFFERENT rects here:
            // equal ones would round-trip identically whether or not the two fields were wired to the same value,
            // which is exactly the mistake this encode test exists to catch.
            loupePictureRect: LoupeDiagnostic.r(CGRect(x: 11, y: 21, width: 380, height: 214)),
            loupeRenderChromeRect: LoupeDiagnostic.r(CGRect(x: 0, y: 0, width: 402, height: 600)),
            loupeRenderHasLiveFrame: true,
            frameNumber: "1",
            positionLabel: "1 of 1",
            negativeCount: 1,
            currentIndex: 0,
            constants: ["frameRebate": 26],
            chrome: chrome,
            faces: faces
        )
        // Same encoder policy as `LoupeDiagnostic.write` (pretty + sorted keys).
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snap)
        let decoded = try JSONDecoder().decode(LoupeDiagnostic.Snapshot.self, from: data)
        XCTAssertEqual(decoded.trigger, "loupeOpen")
        XCTAssertEqual(decoded.chrome.measuredTransportHeight ?? -1, 65, accuracy: 0.0001)
        XCTAssertEqual(decoded.chrome.bandWidth ?? -1, 322, accuracy: 0.0001,
                       "the band's picture-wide extent survives the JSON round trip")
        XCTAssertEqual(decoded.chrome.bandMinX ?? -1, 40, accuracy: 0.0001)
        XCTAssertEqual(decoded.faces.sx ?? -1, Double(4032.0 / 1440.0), accuracy: 0.0001)
        XCTAssertNil(decoded.faces.keyPhotoBranch)

        // A66 — both rects survive, and survive as DISTINCT values. The two are separately wired at the call site
        // (`loupePictureRect` is the fitted picture, `loupeRenderChromeRect` is what the ring is actually drawn
        // against, which is the whole APERTURE until a live frame lands), so a reading has to be able to tell them
        // apart. Feeding equal rects here would pass even if both fields were sourced from the same one.
        XCTAssertEqual(decoded.loupePictureRect?["w"] ?? -1, 380, accuracy: 0.0001)
        XCTAssertEqual(decoded.loupePictureRect?["h"] ?? -1, 214, accuracy: 0.0001)
        XCTAssertEqual(decoded.loupeRenderChromeRect?["w"] ?? -1, 402, accuracy: 0.0001,
                       "the chrome rect must round-trip independently of the picture rect")
        XCTAssertEqual(decoded.loupeRenderChromeRect?["h"] ?? -1, 600, accuracy: 0.0001)
        XCTAssertEqual(decoded.loupeRenderHasLiveFrame, true)
    }
}
#endif
