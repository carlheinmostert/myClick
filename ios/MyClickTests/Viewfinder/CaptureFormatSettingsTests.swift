import XCTest
@testable import MyClick

final class CaptureFormatSettingsTests: XCTestCase {

    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "CaptureFormatSettingsTests.\(UUID().uuidString)")!
    }

    func test_defaults_matchLockedSpec() {
        let s = CaptureFormatSettings(defaults: freshDefaults())
        XCTAssertEqual(s.photoAspect, .fourByThree)
        XCTAssertEqual(s.videoAspect, .sixteenByNine)
        XCTAssertEqual(s.photoQuality, .standard)
        XCTAssertEqual(s.videoQuality, .good)
    }

    func test_liveUsesPhotoKeys() {
        let s = CaptureFormatSettings(defaults: freshDefaults())
        s.setAspect(.oneByOne, for: .live, locked: false)
        s.setPhotoQuality(.high, locked: false)
        XCTAssertEqual(s.aspect(for: .live), .oneByOne)
        XCTAssertEqual(s.aspect(for: .photo), .oneByOne)
        XCTAssertEqual(s.photoQuality, .high)
        XCTAssertEqual(s.videoAspect, .sixteenByNine)
    }

    func test_perModeMemory_persistsAcrossRelaunch() {
        let defaults = freshDefaults()
        let a = CaptureFormatSettings(defaults: defaults)
        a.setAspect(.sixteenByNine, for: .photo, locked: false)
        a.setAspect(.oneByOne, for: .video, locked: false)
        a.setPhotoQuality(.high, locked: false)
        a.setVideoQuality(.best, locked: false)

        let b = CaptureFormatSettings(defaults: defaults)
        XCTAssertEqual(b.photoAspect, .sixteenByNine)
        XCTAssertEqual(b.videoAspect, .oneByOne)
        XCTAssertEqual(b.photoQuality, .high)
        XCTAssertEqual(b.videoQuality, .best)
    }

    func test_recordingLock_ignoresChanges() {
        let s = CaptureFormatSettings(defaults: freshDefaults())
        s.setAspect(.oneByOne, for: .video, locked: true)
        s.setVideoQuality(.better, locked: true)
        XCTAssertEqual(s.videoAspect, .sixteenByNine)
        XCTAssertEqual(s.videoQuality, .good)
        XCTAssertTrue(CaptureFormatSettings.isLocked(captureMode: .video, isRecordingVideo: true))
        XCTAssertFalse(CaptureFormatSettings.isLocked(captureMode: .live, isRecordingVideo: true))
        XCTAssertFalse(CaptureFormatSettings.isLocked(captureMode: .photo, isRecordingVideo: false))
    }

    func test_sheetHint_lockedSuffix() {
        XCTAssertEqual(
            CaptureFormatSettings.sheetHint(captureMode: .video, isLocked: true),
            "Video · locked")
        XCTAssertEqual(
            CaptureFormatSettings.sheetHint(captureMode: .live, isLocked: false),
            "Live Photo")
    }

    func test_photoQualityLabels_mbEstimates() {
        XCTAssertEqual(
            PhotoCaptureQuality.standard.cloudLabel(),
            "Standard (~2.1 MB)")
        XCTAssertEqual(
            PhotoCaptureQuality.high.cloudLabel(),
            "High (~3.8 MB)")
        // Larger sensor → proportionally larger estimate; High always above Standard.
        let big = 48_000_000
        let std = PhotoCaptureQuality.standard.estimatedMegabytes(pixelCount: big)
        let high = PhotoCaptureQuality.high.estimatedMegabytes(pixelCount: big)
        XCTAssertGreaterThan(high, std)
        XCTAssertEqual(
            PhotoCaptureQuality.standard.cloudLabel(pixelCount: big),
            String(format: "Standard (~%.1f MB)", std))
        let settings = CaptureFormatSettings(defaults: freshDefaults())
        settings.photoQualityPixelCount = PhotoCaptureQuality.defaultEstimatePixelCount
        XCTAssertEqual(settings.photoQualityCloudLabel(for: .high), "High (~3.8 MB)")
    }

    func test_videoQualityLabels() {
        XCTAssertEqual(VideoCaptureQuality.good.cloudLabel, "Good (1080p30)")
        XCTAssertEqual(VideoCaptureQuality.better.cloudLabel, "Better (1080p60)")
        XCTAssertEqual(VideoCaptureQuality.best.cloudLabel, "Best (4K30)")
    }

    func test_aspectMask_centerCrop() {
        let sensor = CGRect(x: 0, y: 0, width: 3000, height: 4000) // 3:4 portrait
        let square = CaptureAspectMaskGeometry.activeFrame(in: sensor, aspect: 1)
        XCTAssertEqual(square.width, square.height, accuracy: 0.5)
        XCTAssertEqual(square.midX, sensor.midX, accuracy: 0.5)
        XCTAssertEqual(square.midY, sensor.midY, accuracy: 0.5)

        let wide = CaptureAspectMaskGeometry.activeFrame(in: sensor, aspect: 16.0 / 9.0)
        XCTAssertEqual(wide.width, sensor.width, accuracy: 0.5)
        XCTAssertLessThan(wide.height, sensor.height)
        XCTAssertEqual(wide.midY, sensor.midY, accuracy: 0.5)
    }

    /// Portrait phone + upright 16:9 (9:16): active frame is full width, letterbox only — no side gutters.
    func test_presentation_portrait16by9_fullWidthLetterbox() {
        let image = CGSize(width: 3024, height: 4032) // 3:4 upright
        let view = CGSize(width: 390, height: 844)    // phone-ish portrait
        let pair = CaptureAspectMaskGeometry.presentation(
            imageSize: image, viewSize: view, aspect: .sixteenByNine)
        XCTAssertEqual(pair.active.minX, 0, accuracy: 0.5)
        XCTAssertEqual(pair.active.width, view.width, accuracy: 0.5)
        XCTAssertLessThan(pair.active.height, view.height)
        XCTAssertEqual(pair.active.midY, view.height / 2, accuracy: 0.5)
        // Presented image maps the export crop onto the active frame.
        let crop = CaptureAspectCrop.centerCropRect(in: image, aspect: .sixteenByNine)
        let scale = pair.active.width / crop.width
        XCTAssertEqual(
            pair.presentedImage.minX + crop.minX * scale,
            pair.active.minX,
            accuracy: 0.5)
        XCTAssertEqual(
            pair.presentedImage.minY + crop.minY * scale,
            pair.active.minY,
            accuracy: 0.5)
        XCTAssertEqual(crop.width * scale, pair.active.width, accuracy: 0.5)
        XCTAssertEqual(crop.height * scale, pair.active.height, accuracy: 0.5)
        // Side gutters of unused sensor extend past the view width (clipped), not dimmed as pillars.
        XCTAssertLessThan(pair.presentedImage.minX, 0)
        XCTAssertGreaterThan(pair.presentedImage.maxX, view.width)
    }

    /// Landscape phone + 16:9: full height, mask left/right (symmetry of portrait full-width).
    func test_presentation_landscape16by9_fullHeightSideMasks() {
        let image = CGSize(width: 4032, height: 3024)
        let view = CGSize(width: 844, height: 390)
        let pair = CaptureAspectMaskGeometry.presentation(
            imageSize: image, viewSize: view, aspect: .sixteenByNine)
        XCTAssertEqual(pair.active.minY, 0, accuracy: 0.5)
        XCTAssertEqual(pair.active.height, view.height, accuracy: 0.5)
        XCTAssertLessThan(pair.active.width, view.width)
    }

    func test_formatBranch_cloudsSwapByMode() {
        let format = CaptureFormatSettings(defaults: freshDefaults())
        let photo = PillChromeBuilders.viewfinder(
            captureMode: .photo, formatSettings: format,
            micEnabled: { true }, onMicToggle: {}, onSelectMode: { _ in })
        let formatNode = photo.nodes.first { $0.id.hasSuffix(".format") }
        XCTAssertEqual(formatNode?.label, "Format")
        XCTAssertEqual(formatNode?.l2Chrome, .formatClouds)
        let qualityIDs = formatNode?.children
            .first { $0.id.hasSuffix(".quality") }?
            .children.map(\.id) ?? []
        XCTAssertTrue(qualityIDs.contains { $0.contains(".photo.") })
        XCTAssertFalse(qualityIDs.contains { $0.contains(".video.") })

        let video = PillChromeBuilders.viewfinder(
            captureMode: .video, formatSettings: format,
            micEnabled: { true }, onMicToggle: {}, onSelectMode: { _ in })
        let videoQuality = video.nodes.first { $0.id.hasSuffix(".format") }?
            .children.first { $0.id.hasSuffix(".quality") }?
            .children.map(\.label) ?? []
        XCTAssertEqual(videoQuality, [
            "Good (1080p30)", "Better (1080p60)", "Best (4K30)"
        ])

        let live = PillChromeBuilders.viewfinder(
            captureMode: .live, formatSettings: format,
            micEnabled: { true }, onMicToggle: {}, onSelectMode: { _ in })
        let liveQuality = live.nodes.first { $0.id.hasSuffix(".format") }?
            .children.first { $0.id.hasSuffix(".quality") }?
            .children.map(\.id) ?? []
        XCTAssertTrue(liveQuality.allSatisfy { $0.contains(".photo.") })
        XCTAssertFalse(liveQuality.contains { $0.contains("movie") })
    }
}

final class CaptureAspectFaceMarkersTests: XCTestCase {

    /// Portrait upright sensor (3:4) — 16:9 flips to 9:16 (pillarbox sides); 1:1 also pillarboxes.
    private let portrait = CGSize(width: 3000, height: 4000)

    func test_clippedFaceRect_dropsFaceWhollyInPillarbox() {
        let crop = CaptureAspectFaceMarkers.activeCrop(imageSize: portrait, aspect: .sixteenByNine)
        // Face entirely left of the 9:16 crop (masked pillarbox).
        let outside = CGRect(x: 10, y: 1000, width: 200, height: 200)
        XCTAssertLessThan(outside.maxX, crop.minX)
        XCTAssertNil(
            CaptureAspectFaceMarkers.clippedFaceRect(outside, imageSize: portrait, aspect: .sixteenByNine))
    }

    func test_clippedFaceRect_keepsFaceInsideActiveFrame() {
        let crop = CaptureAspectFaceMarkers.activeCrop(imageSize: portrait, aspect: .sixteenByNine)
        let inside = CGRect(x: crop.midX - 50, y: crop.midY - 50, width: 100, height: 100)
        let clipped = CaptureAspectFaceMarkers.clippedFaceRect(
            inside, imageSize: portrait, aspect: .sixteenByNine)
        XCTAssertEqual(clipped, inside)
    }

    func test_clippedFaceRect_trimsStraddlingBoxToCrop() {
        let crop = CaptureAspectFaceMarkers.activeCrop(imageSize: portrait, aspect: .oneByOne)
        // Straddle the left pillar: half outside, half inside.
        let straddling = CGRect(x: crop.minX - 40, y: crop.midY - 40, width: 80, height: 80)
        let clipped = CaptureAspectFaceMarkers.clippedFaceRect(
            straddling, imageSize: portrait, aspect: .oneByOne)
        XCTAssertNotNil(clipped)
        XCTAssertEqual(clipped!.minX, crop.minX, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(clipped!.minY, crop.minY)
        XCTAssertLessThanOrEqual(clipped!.maxX, crop.maxX)
        XCTAssertLessThanOrEqual(clipped!.maxY, crop.maxY)
    }

    func test_activeCrop_matchesExportAndMaskGeometry() {
        let crop = CaptureAspectFaceMarkers.activeCrop(imageSize: portrait, aspect: .sixteenByNine)
        let export = CaptureAspectCrop.centerCropRect(in: portrait, aspect: .sixteenByNine)
        let mask = CaptureAspectMaskGeometry.activeFrame(
            in: CGRect(origin: .zero, size: portrait),
            aspect: CaptureAspectRatio.sixteenByNine.widthOverHeight(fitting: portrait))
        XCTAssertEqual(crop, export)
        XCTAssertEqual(crop.midX, mask.midX, accuracy: 1.5)
        XCTAssertEqual(crop.midY, mask.midY, accuracy: 1.5)
        XCTAssertEqual(crop.width, mask.width, accuracy: 2)
        XCTAssertEqual(crop.height, mask.height, accuracy: 2)
    }

    func test_normalizedInActiveFrame_mapsFullSensorToCropSpace() {
        // Unit square crop on a wider-than-tall normalized sensor for 1:1 → pillarbox.
        // On a landscape unit rect the 1:1 crop is centered with x inset.
        let aspect = CaptureAspectRatio.oneByOne
        let landscape = CGSize(width: 4, height: 3)
        let crop = CaptureAspectMaskGeometry.activeFrame(
            in: CGRect(x: 0, y: 0, width: 1, height: 1),
            aspect: aspect.widthOverHeight(fitting: landscape))
        // Face filling the active crop in full-sensor normalized space → full active frame.
        let mapped = CaptureAspectFaceMarkers.normalizedInActiveFrame(
            crop, aspect: aspect, imageSize: landscape)
        XCTAssertNotNil(mapped)
        XCTAssertEqual(mapped!.minX, 0, accuracy: 1e-6)
        XCTAssertEqual(mapped!.minY, 0, accuracy: 1e-6)
        XCTAssertEqual(mapped!.width, 1, accuracy: 1e-6)
        XCTAssertEqual(mapped!.height, 1, accuracy: 1e-6)
    }

    func test_normalizedInActiveFrame_dropsMaskedRegion() {
        // Top strip: for 16:9 on unit square (landscape-oriented ratio), letterbox is top/bottom.
        let landscape = CGSize(width: 4, height: 3)
        let topLetterbox = CGRect(x: 0.2, y: 0.0, width: 0.2, height: 0.05)
        let crop = CaptureAspectMaskGeometry.activeFrame(
            in: CGRect(x: 0, y: 0, width: 1, height: 1),
            aspect: CaptureAspectRatio.sixteenByNine.widthOverHeight(fitting: landscape))
        XCTAssertLessThanOrEqual(topLetterbox.maxY, crop.minY + 1e-9)
        XCTAssertNil(
            CaptureAspectFaceMarkers.normalizedInActiveFrame(
                topLetterbox, aspect: .sixteenByNine, imageSize: landscape))
    }

    func test_facesInActiveFrame_filtersAndClips() {
        let crop = CaptureAspectFaceMarkers.activeCrop(imageSize: portrait, aspect: .sixteenByNine)
        let inside = RecognisedFace(
            rect: CGRect(x: crop.midX - 20, y: crop.midY - 20, width: 40, height: 40),
            name: "Ada")
        let outside = RecognisedFace(
            rect: CGRect(x: 5, y: 100, width: 40, height: 40),
            name: "Stranger-ish")
        let straddling = RecognisedFace(
            rect: CGRect(x: crop.minX - 20, y: crop.minY + 10, width: 60, height: 60),
            name: "Ben")
        let visible = CaptureAspectFaceMarkers.facesInActiveFrame(
            [inside, outside, straddling], imageSize: portrait, aspect: .sixteenByNine)
        XCTAssertEqual(visible.map(\.name), ["Ada", "Ben"])
        XCTAssertEqual(visible[0].rect, inside.rect)
        XCTAssertEqual(visible[1].rect.minX, crop.minX, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(visible[1].rect.minX, crop.minX)
    }

    func test_identityAspect_passesBoxesThroughUnchanged() {
        // 4:3 on a 3:4 portrait upright is NOT identity; use landscape 4:3 sensor.
        let landscape = CGSize(width: 4000, height: 3000)
        XCTAssertTrue(CaptureAspectCrop.isIdentity(size: landscape, aspect: .fourByThree))
        let face = RecognisedFace(rect: CGRect(x: 10, y: 20, width: 100, height: 120), name: "Ada")
        let visible = CaptureAspectFaceMarkers.facesInActiveFrame(
            [face], imageSize: landscape, aspect: .fourByThree)
        XCTAssertEqual(visible, [face])
    }
}
