import PhotosUI
import XCTest
@testable import MyClick

/// X5 regression gates: native Live Photo playback is hold-driven, never automatic,
/// and the playback view remains clipped to the strip/loupe aperture.
final class LivePhotoStripPeekTests: XCTestCase {

    func test_longPressPreview_pressStartsAndReleaseStopsWithCleanup() {
        var lifecycle = LivePhotoPreviewLifecycle()

        XCTAssertEqual(lifecycle.activate(), [.prepare])
        XCTAssertEqual(lifecycle.prepared(), [])
        XCTAssertEqual(lifecycle.pressChanged(true), [.startPlayback])
        XCTAssertEqual(lifecycle.pressChanged(false), [.stopPlayback, .cleanup])
    }

    func test_longPressPreview_pressWhilePreparing_startsWhenReady() {
        var lifecycle = LivePhotoPreviewLifecycle()

        XCTAssertEqual(lifecycle.activate(), [.prepare])
        XCTAssertEqual(lifecycle.pressChanged(true), [.prepare])
        XCTAssertEqual(lifecycle.prepared(), [.startPlayback])
    }

    func test_longPressPreview_centreChangeAndTeardown_stopAndCleanWithoutAutoplay() {
        var lifecycle = LivePhotoPreviewLifecycle()

        XCTAssertEqual(lifecycle.activate(), [.prepare])
        XCTAssertEqual(lifecycle.prepared(), [])
        XCTAssertEqual(lifecycle.pressChanged(true), [.startPlayback])
        XCTAssertEqual(lifecycle.deactivate(), [.stopPlayback, .cleanup])

        XCTAssertEqual(lifecycle.activate(), [.prepare])
        XCTAssertEqual(lifecycle.prepared(), [])
        XCTAssertEqual(lifecycle.tearDown(), [.cleanup])
    }

    func test_nativePreview_isClippedPHLivePhotoView_withBuiltInGestureDisabled() {
        let view = LongPressLivePhotoUIView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))

        XCTAssertTrue(view is PHLivePhotoView)
        XCTAssertTrue(view.clipsToBounds)
        XCTAssertFalse(view.playbackGestureRecognizer.isEnabled)
    }

    func test_longPressPreview_naturalPlaybackEnd_cleansWithoutLooping() {
        var lifecycle = LivePhotoPreviewLifecycle()

        XCTAssertEqual(lifecycle.activate(), [.prepare])
        XCTAssertEqual(lifecycle.prepared(), [])
        XCTAssertEqual(lifecycle.pressChanged(true), [.startPlayback])
        XCTAssertEqual(lifecycle.playbackEnded(), [.cleanup])
        XCTAssertEqual(lifecycle.playbackEnded(), [])
    }
}
