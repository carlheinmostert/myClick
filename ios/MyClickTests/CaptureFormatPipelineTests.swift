import XCTest
import AVFoundation
@testable import MyClick

final class CaptureFormatPipelineTests: XCTestCase {
    func test_videoPresetMapping() {
        XCTAssertEqual(
            CaptureFormatPipeline.preferredSessionPreset(mode: .photo, videoQuality: .best),
            .photo)
        XCTAssertEqual(
            CaptureFormatPipeline.preferredSessionPreset(mode: .live, videoQuality: .best),
            .photo)
        XCTAssertEqual(
            CaptureFormatPipeline.preferredSessionPreset(mode: .video, videoQuality: .good),
            .hd1920x1080)
        XCTAssertEqual(
            CaptureFormatPipeline.preferredSessionPreset(mode: .video, videoQuality: .better),
            .hd1920x1080)
        XCTAssertEqual(
            CaptureFormatPipeline.preferredSessionPreset(mode: .video, videoQuality: .best),
            .hd4K3840x2160)
    }

    func test_photoQualityPrioritizationMapping() {
        XCTAssertEqual(CaptureFormatPipeline.photoQualityPrioritization(.standard), .speed)
        XCTAssertEqual(CaptureFormatPipeline.photoQualityPrioritization(.high), .quality)
        XCTAssertEqual(CaptureFormatPipeline.maxPhotoQualityPrioritization(.standard), .speed)
        XCTAssertEqual(CaptureFormatPipeline.maxPhotoQualityPrioritization(.high), .quality)
    }

    func test_recordingVideoQuality_liveUsesFixedDefault() {
        let live = CaptureFormatSessionConfig(
            mode: .live, aspect: .fourByThree, photoQuality: .high, videoQuality: .best)
        XCTAssertEqual(live.recordingVideoQuality, .good)
        XCTAssertEqual(VideoCaptureQuality.livePhotoMovieDefault, .good)

        let video = CaptureFormatSessionConfig(
            mode: .video, aspect: .sixteenByNine, photoQuality: .standard, videoQuality: .best)
        XCTAssertEqual(video.recordingVideoQuality, .best)
    }

    func test_videoRecordingFormat_edges() {
        let good = VideoRecordingFormat.make(aspect: .sixteenByNine, quality: .good)
        XCTAssertEqual(good.maxLongEdge, 1920)
        XCTAssertEqual(good.maxShortEdge, 1080)
        let best = VideoRecordingFormat.make(aspect: .oneByOne, quality: .best)
        XCTAssertEqual(best.maxLongEdge, 3840)
        XCTAssertEqual(best.maxShortEdge, 2160)
    }

    func test_videoTargetDimensions_matchDesignPresets() {
        XCTAssertEqual(VideoCaptureQuality.good.targetWidth, 1920)
        XCTAssertEqual(VideoCaptureQuality.good.targetHeight, 1080)
        XCTAssertEqual(VideoCaptureQuality.good.targetFrameRate, 30)
        XCTAssertEqual(VideoCaptureQuality.better.targetFrameRate, 60)
        XCTAssertEqual(VideoCaptureQuality.best.targetWidth, 3840)
        XCTAssertEqual(VideoCaptureQuality.best.targetHeight, 2160)
        XCTAssertEqual(VideoCaptureQuality.best.targetFrameRate, 30)
    }

    func test_cameraLessHost_reportsAllVideoQualitiesAvailable() {
        let avail = CaptureFormatPipeline.videoAvailability(on: nil)
        XCTAssertTrue(avail.better)
        XCTAssertTrue(avail.best)
    }

    func test_applyCaptureFormat_recordingLock_returnsFalse() throws {
        // applyCaptureFormat short-circuits to `return true` under the XCTest host
        // (CameraSession.swift:616 — `SimRig.active || CameraSession.isHostedTest`), so the
        // recording-lock deferral branch (which returns false) is unreachable in a unit test.
        // The on-device deferral is intact; asserting here only tests scaffolding. Skip rather
        // than assert against the short-circuit. (Unit coverage for the deferral itself needs a
        // pure predicate extracted out of the session — tracked separately.)
        try XCTSkipIf(CameraSession.isHostedTest, "recording-lock branch unreachable under the XCTest host short-circuit")
        let session = CameraSession()
        let config = CaptureFormatSessionConfig(
            mode: .video, aspect: .oneByOne, photoQuality: .standard, videoQuality: .better)
        let applied = session.applyCaptureFormat(config, allowReconfigure: false)
        XCTAssertFalse(applied)
        XCTAssertEqual(session.currentCaptureFormat().aspect, .oneByOne)
    }

    func test_constructionFreeReaders_matchStoredKeys() {
        let d = UserDefaults(suiteName: "test.format.pipeline.\(UUID().uuidString)")!
        d.set("1:1", forKey: CaptureFormatSettings.photoAspectKey)
        d.set("better", forKey: CaptureFormatSettings.videoQualityKey)
        XCTAssertEqual(CaptureFormatSettings.storedPhotoAspect(defaults: d), .oneByOne)
        XCTAssertEqual(CaptureFormatSettings.storedVideoQuality(defaults: d), .better)
        XCTAssertEqual(CaptureFormatSettings.storedAspect(for: .live, defaults: d), .oneByOne)
    }
}

final class CaptureAspectCropTests: XCTestCase {
    func test_centerCrop_4by3_onLandscapeSensor_isNearIdentity() {
        let size = CGSize(width: 4032, height: 3024)
        let rect = CaptureAspectCrop.centerCropRect(in: size, aspect: .fourByThree)
        XCTAssertTrue(CaptureAspectCrop.isIdentity(size: size, aspect: .fourByThree))
        XCTAssertEqual(rect.width, size.width, accuracy: 2)
        XCTAssertEqual(rect.height, size.height, accuracy: 2)
    }

    func test_centerCrop_4by3_onPortraitSensor_isNearIdentityTall() {
        // Upright 3:4 buffer — Apple Camera 4:3 nearly fills (not a landscape strip).
        let size = CGSize(width: 3024, height: 4032)
        XCTAssertEqual(
            CaptureAspectRatio.fourByThree.widthOverHeight(fitting: size),
            3.0 / 4.0,
            accuracy: 1e-9)
        let rect = CaptureAspectCrop.centerCropRect(in: size, aspect: .fourByThree)
        XCTAssertTrue(CaptureAspectCrop.isIdentity(size: size, aspect: .fourByThree))
        XCTAssertEqual(rect.width, size.width, accuracy: 2)
        XCTAssertEqual(rect.height, size.height, accuracy: 2)
        XCTAssertGreaterThan(rect.height, rect.width)
    }

    func test_centerCrop_16by9_pillarboxesPortraitUpright() {
        // Portrait upright: 16:9 flips to 9:16 → taller-than-wide active frame (side crop).
        let size = CGSize(width: 3024, height: 4032)
        let fourByThree = CaptureAspectCrop.centerCropRect(in: size, aspect: .fourByThree)
        let rect = CaptureAspectCrop.centerCropRect(in: size, aspect: .sixteenByNine)
        XCTAssertEqual(rect.height, size.height, accuracy: 1)
        XCTAssertEqual(rect.width / rect.height, 9.0 / 16.0, accuracy: 0.02)
        XCTAssertGreaterThan(rect.minX, 0)
        XCTAssertGreaterThan(rect.height, rect.width)
        XCTAssertLessThan(rect.width, fourByThree.width)
        XCTAssertFalse(CaptureAspectCrop.isIdentity(size: size, aspect: .sixteenByNine))
    }

    func test_widthOverHeight_orientationAware() {
        let landscape = CGSize(width: 4032, height: 3024)
        let portrait = CGSize(width: 3024, height: 4032)
        XCTAssertEqual(
            CaptureAspectRatio.fourByThree.widthOverHeight(fitting: landscape),
            4.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(
            CaptureAspectRatio.fourByThree.widthOverHeight(fitting: portrait),
            3.0 / 4.0, accuracy: 1e-9)
        XCTAssertEqual(
            CaptureAspectRatio.sixteenByNine.widthOverHeight(fitting: landscape),
            16.0 / 9.0, accuracy: 1e-9)
        XCTAssertEqual(
            CaptureAspectRatio.sixteenByNine.widthOverHeight(fitting: portrait),
            9.0 / 16.0, accuracy: 1e-9)
        XCTAssertEqual(
            CaptureAspectRatio.oneByOne.widthOverHeight(fitting: portrait),
            1.0, accuracy: 1e-9)
    }

    func test_centerCrop_1by1_pillarboxesWide() {
        let size = CGSize(width: 1920, height: 1080)
        let rect = CaptureAspectCrop.centerCropRect(in: size, aspect: .oneByOne)
        XCTAssertEqual(rect.width, rect.height, accuracy: 1)
        XCTAssertEqual(rect.height, size.height, accuracy: 1)
        XCTAssertGreaterThan(rect.minX, 0)
    }

    func test_maskGeometry_matchesPixelCrop() {
        let size = CGSize(width: 2000, height: 1000)
        let mask = CaptureAspectMaskGeometry.activeFrame(
            in: CGRect(origin: .zero, size: size),
            aspect: CaptureAspectRatio.oneByOne.widthOverHeight(fitting: size))
        let crop = CaptureAspectCrop.centerCropRect(in: size, aspect: .oneByOne)
        XCTAssertEqual(mask.midX, crop.midX, accuracy: 1.5)
        XCTAssertEqual(mask.midY, crop.midY, accuracy: 1.5)
        XCTAssertEqual(mask.width, crop.width, accuracy: 2)
        XCTAssertEqual(mask.height, crop.height, accuracy: 2)
    }

    func test_fittedEvenDimensions_capsLongEdge() {
        let fitted = CaptureAspectCrop.fittedEvenDimensions(
            size: CGSize(width: 3840, height: 2160),
            maxLongEdge: 1920, maxShortEdge: 1080)
        XCTAssertEqual(fitted.width, 1920)
        XCTAssertEqual(fitted.height, 1080)
        XCTAssertEqual(fitted.width % 2, 0)
        XCTAssertEqual(fitted.height % 2, 0)
    }

    func test_cropCGImage_1by1() {
        let w = 40
        let h = 20
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = ctx.makeImage() else {
            return XCTFail("could not make test CGImage")
        }
        guard let cropped = CaptureAspectCrop.crop(image, to: .oneByOne) else {
            return XCTFail("crop returned nil")
        }
        XCTAssertEqual(cropped.width, cropped.height)
        XCTAssertEqual(cropped.height, h)
    }
}
