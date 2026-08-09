import AVFoundation
import XCTest
@testable import MyClick

final class EmbeddedRenderMovieSurfaceTests: XCTestCase {
    func test_layerUIView_isChromeFreeAVPlayerLayer() {
        XCTAssertTrue(EmbeddedRenderMovieUIView.layerClass == AVPlayerLayer.self)
        let view = EmbeddedRenderMovieUIView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resizeAspect
        view.layoutIfNeeded()

        XCTAssertTrue(view.clipsToBounds)
        XCTAssertFalse(view.isUserInteractionEnabled)
        XCTAssertEqual(view.subviews.count, 0)
        XCTAssertEqual(view.playerLayer.frame, view.bounds)
    }

    func test_layerUIView_playerSwap_keepsBounds() {
        let view = EmbeddedRenderMovieUIView(frame: CGRect(x: 0, y: 0, width: 160, height: 240))
        let first = AVPlayer()
        let second = AVPlayer()
        view.playerLayer.player = first
        view.layoutIfNeeded()
        view.playerLayer.player = second
        view.setNeedsLayout()
        view.layoutIfNeeded()

        XCTAssertTrue(view.playerLayer.player === second)
        XCTAssertEqual(view.playerLayer.frame, view.bounds)
        XCTAssertEqual(view.subviews.count, 0)
    }

    @MainActor
    func test_controller_teardown_resetsStateAndIdentity() {
        let controller = EmbeddedRenderMovieController()
        controller.tearDown()
        XCTAssertFalse(controller.isReady)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.currentSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(controller.durationSeconds, 1, accuracy: 0.001)
        XCTAssertNil(controller.loadedFrameID)
    }

    @MainActor
    func test_controller_load_tracksFrameAndOwnsTemp() throws {
        let controller = EmbeddedRenderMovieController()
        let id = UUID()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(id.uuidString).mov")
        try Data().write(to: url)

        controller.load(url: url, frameID: id)
        XCTAssertTrue(controller.isReady)
        XCTAssertEqual(controller.loadedFrameID, id)
        XCTAssertNotNil(controller.player)

        controller.tearDown()
        XCTAssertNil(controller.loadedFrameID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
