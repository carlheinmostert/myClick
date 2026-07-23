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

    func test_photoQualityLabels_ruleB() {
        XCTAssertEqual(
            PhotoCaptureQuality.standard.cloudLabel(),
            "Standard (smaller files)")
        XCTAssertEqual(
            PhotoCaptureQuality.high.cloudLabel(standardMP: 12, highMP: 24),
            "High (24 MP)")
        XCTAssertEqual(
            PhotoCaptureQuality.standard.cloudLabel(standardMP: 12, highMP: 12),
            "Standard (smaller files)")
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
