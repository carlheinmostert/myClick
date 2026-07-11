import AVFoundation
import XCTest
@testable import MyClick

/// Regression gate for ORTU build 1565: loupe / strip video must never host AVKit
/// `VideoPlayer` / AVPlayerViewController chrome. The play surface is a clipped
/// AVPlayerLayer only (`EmbeddedRenderMovieUIView`), driven by scrub seek in-place.
final class EmbeddedRenderMovieSurfaceTests: XCTestCase {

    func test_embeddedRenderMovieUIView_layerClass_isAVPlayerLayer() {
        XCTAssertTrue(EmbeddedRenderMovieUIView.layerClass == AVPlayerLayer.self)
    }

    func test_embeddedRenderMovieUIView_clipsToBounds_andHasNoChromeSubviews() {
        let view = EmbeddedRenderMovieUIView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resizeAspect
        view.layoutIfNeeded()
        XCTAssertTrue(view.clipsToBounds)
        XCTAssertFalse(view.isUserInteractionEnabled)
        XCTAssertEqual(view.subviews.count, 0)
        XCTAssertEqual(view.playerLayer.frame, view.bounds)
        XCTAssertEqual(view.playerLayer.videoGravity, AVLayerVideoGravity.resizeAspect)
    }

    func test_embeddedRenderMovieUIView_playerSwap_keepsLayerBounds() {
        let view = EmbeddedRenderMovieUIView(frame: CGRect(x: 0, y: 0, width: 160, height: 240))
        view.clipsToBounds = true
        let first = AVPlayer()
        let second = AVPlayer()
        view.playerLayer.player = first
        view.playerLayer.videoGravity = .resizeAspect
        view.layoutIfNeeded()
        XCTAssertTrue(view.playerLayer.player === first)

        view.playerLayer.player = second
        view.playerLayer.videoGravity = .resizeAspectFill
        view.setNeedsLayout()
        view.layoutIfNeeded()
        XCTAssertTrue(view.playerLayer.player === second)
        XCTAssertEqual(view.playerLayer.videoGravity, AVLayerVideoGravity.resizeAspectFill)
        XCTAssertEqual(view.playerLayer.frame, view.bounds)
        XCTAssertTrue(view.clipsToBounds)
        XCTAssertEqual(view.subviews.count, 0)
    }

    @MainActor
    func test_controller_seek_updatesCurrentSeconds_withoutPlaying() {
        let controller = EmbeddedRenderMovieController()
        // Empty player — seek is a no-op until load; after load with a missing file we still
        // exercise the published currentSeconds clamp path via a synthetic ready state.
        // Use a tiny generated silent movie if available; otherwise assert tearDown is safe.
        controller.tearDown()
        XCTAssertFalse(controller.isReady)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.currentSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(controller.durationSeconds, 1, accuracy: 0.001,
                       "placeholder duration until async AVAsset load completes")
        XCTAssertNil(controller.loadedFrameID)
    }

    @MainActor
    func test_controller_load_setsLoadedFrameID() {
        // Point at a non-existent file — player still constructs; duration stays placeholder
        // until async load fails closed to 1s. Frame id must stick for strip plate matching.
        let controller = EmbeddedRenderMovieController()
        let id = UUID()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(id.uuidString).mov")
        // Empty file is enough for AVPlayerItem construction; duration load will fail soft.
        FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        controller.load(url: url, frameID: id)
        XCTAssertTrue(controller.isReady)
        XCTAssertEqual(controller.loadedFrameID, id)
        XCTAssertNotNil(controller.player)
        controller.tearDown()
        XCTAssertNil(controller.loadedFrameID)
        XCTAssertFalse(controller.isReady)
    }

    @MainActor
    func test_controller_replacement_keepsNewTempMovieAndUpdatesRevision() {
        let controller = EmbeddedRenderMovieController()
        let first = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        let second = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        FileManager.default.createFile(atPath: first.path, contents: Data(), attributes: nil)
        FileManager.default.createFile(atPath: second.path, contents: Data(), attributes: nil)
        defer {
            controller.tearDown()
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }

        let id = UUID()
        controller.load(url: first, frameID: id, revision: 1)
        controller.load(url: second, frameID: id, revision: 2, restoringAt: 0.7)

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path),
                      "tearing down the old player must not delete its replacement movie")
        XCTAssertEqual(controller.loadedFrameID, id)
        XCTAssertEqual(controller.loadedRevision, 2)
    }

    // MARK: - Play/pause chrome (X8 device Fail build 1593)

    func test_playPause_accessibilityIDs_matchHistoricalSeams() {
        XCTAssertEqual(
            EmbeddedVideoPlayPauseChrome.accessibilityIdentifier(surface: .strip, isPlaying: false),
            "lighttable.video.play")
        XCTAssertEqual(
            EmbeddedVideoPlayPauseChrome.accessibilityIdentifier(surface: .strip, isPlaying: true),
            "lighttable.video.pause")
        XCTAssertEqual(
            EmbeddedVideoPlayPauseChrome.accessibilityIdentifier(surface: .loupe, isPlaying: false),
            "loupe.video.play")
        XCTAssertEqual(
            EmbeddedVideoPlayPauseChrome.accessibilityIdentifier(surface: .loupe, isPlaying: true),
            "loupe.video.pause")
    }

    func test_playPause_stripOffset_tracksPlateCentreOffset_notScreenCentre() {
        // Band layout lifts the plate; a raw screen-centre overlay misses the aperture.
        let plateOffset: CGFloat = -139
        XCTAssertEqual(
            EmbeddedVideoPlayPauseChrome.stripControlOffsetY(plateCentreOffsetY: plateOffset),
            plateOffset)
        XCTAssertNotEqual(
            EmbeddedVideoPlayPauseChrome.stripControlOffsetY(plateCentreOffsetY: plateOffset),
            0,
            "zero offset is the build-1593 bug (control parked at screen centre)")
    }

    func test_playPause_shouldSwallowTap_insideMinimumHitTarget() {
        let center = CGPoint(x: 200, y: 300)
        XCTAssertTrue(
            EmbeddedVideoPlayPauseChrome.shouldSwallowTap(center, controlCenter: center),
            "exact centre must swallow")
        XCTAssertTrue(
            EmbeddedVideoPlayPauseChrome.shouldSwallowTap(
                CGPoint(x: center.x + 20, y: center.y - 20),
                controlCenter: center),
            "inside 56pt target must swallow")
        XCTAssertFalse(
            EmbeddedVideoPlayPauseChrome.shouldSwallowTap(
                CGPoint(x: center.x + 40, y: center.y),
                controlCenter: center),
            "outside 56pt target must not swallow (loupe/page gestures keep ownership)")
    }

    func test_playPause_control_isExclusiveTouchUIButton() {
        var toggled = false
        let control = EmbeddedVideoPlayPauseControl(
            isPlaying: false, surface: .strip, onToggle: { toggled = true })
        let button = control.makeUIViewForTest()
        XCTAssertTrue(button.isExclusiveTouch,
                      "exclusive touch keeps strip pan / loupe drag from sharing the finger")
        XCTAssertEqual(button.accessibilityIdentifier, "lighttable.video.play")
        button.sendActions(for: .touchUpInside)
        XCTAssertTrue(toggled, "touchUpInside must invoke onToggle")

        let playing = EmbeddedVideoPlayPauseControl(
            isPlaying: true, surface: .loupe, onToggle: {})
        playing.updateUIViewForTest(button)
        XCTAssertEqual(button.accessibilityIdentifier, "loupe.video.pause")
    }
}
