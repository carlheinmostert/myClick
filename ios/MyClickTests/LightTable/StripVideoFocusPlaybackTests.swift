import XCTest
@testable import MyClick

/// AN35 / AN-T9 — filmstrip plain-video focus: autoplay on focus, pause when scrolled past, tap toggles.
final class StripVideoFocusPlaybackTests: XCTestCase {

    func test_focusAction_autoplaysWhenReadyAndNotPlaying() {
        XCTAssertEqual(
            StripVideoFocusPlayback.focusAction(focusedIsPlayablePlainVideo: true,
                                                surfaceReadyForFocusedFrame: true,
                                                isPlaying: false),
            .autoplay)
    }

    func test_focusAction_noneWhenAlreadyPlaying() {
        XCTAssertEqual(
            StripVideoFocusPlayback.focusAction(focusedIsPlayablePlainVideo: true,
                                                surfaceReadyForFocusedFrame: true,
                                                isPlaying: true),
            .none)
    }

    func test_focusAction_pausesWhenScrolledPastWhilePlaying() {
        XCTAssertEqual(
            StripVideoFocusPlayback.focusAction(focusedIsPlayablePlainVideo: false,
                                                surfaceReadyForFocusedFrame: false,
                                                isPlaying: true),
            .pause)
    }

    func test_focusAction_noneWhenNotVideoAndIdle() {
        XCTAssertEqual(
            StripVideoFocusPlayback.focusAction(focusedIsPlayablePlainVideo: false,
                                                surfaceReadyForFocusedFrame: false,
                                                isPlaying: false),
            .none)
    }

    func test_focusAction_noneWhenVideoFocusedButSurfaceNotReady() {
        XCTAssertEqual(
            StripVideoFocusPlayback.focusAction(focusedIsPlayablePlainVideo: true,
                                                surfaceReadyForFocusedFrame: false,
                                                isPlaying: false),
            .none,
            "do not autoplay before the obscured render is ready")
    }

    func test_shouldToggleOnPlateTap_browseModeReadyVideo() {
        XCTAssertTrue(
            StripVideoFocusPlayback.shouldToggleOnPlateTap(focusedIsPlayablePlainVideo: true,
                                                           surfaceReadyForFocusedFrame: true,
                                                           manualObscureMode: false))
    }

    func test_shouldToggleOnPlateTap_neverInManualObscureMode() {
        XCTAssertFalse(
            StripVideoFocusPlayback.shouldToggleOnPlateTap(focusedIsPlayablePlainVideo: true,
                                                            surfaceReadyForFocusedFrame: true,
                                                            manualObscureMode: true),
            "Blur-mode plate tap places a mask — play/pause must not steal it")
    }

    func test_shouldToggleOnPlateTap_falseWhenNotReady() {
        XCTAssertFalse(
            StripVideoFocusPlayback.shouldToggleOnPlateTap(focusedIsPlayablePlainVideo: true,
                                                            surfaceReadyForFocusedFrame: false,
                                                            manualObscureMode: false))
    }
}
