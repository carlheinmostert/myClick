import XCTest
@testable import MyClick

/// AN35 / AN-T9 — filmstrip plain-video focus: autoplay on focus, pause when scrolled past, tap toggles.
///
/// C5 (2026-07-26) made the plate tap the LAST strip transport standing: the control band's play/pause +
/// scrubber row is gone, so `shouldToggleOnPlateTap` is the only way to pause a strip video without opening the
/// loupe. It survives because it is a gesture on the photo, not chrome around it. If those tests start failing,
/// the strip has lost pause entirely — not just a convenience.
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
                                                           manualObscureMode: false,
                                                           manualBlurAvailable: false))
    }

    func test_shouldToggleOnPlateTap_neverInManualObscureMode_whereBlurCanActuallyPlaceAMask() {
        XCTAssertFalse(
            StripVideoFocusPlayback.shouldToggleOnPlateTap(focusedIsPlayablePlainVideo: true,
                                                            surfaceReadyForFocusedFrame: true,
                                                            manualObscureMode: true,
                                                            manualBlurAvailable: true),
            "Blur-mode plate tap places a mask — play/pause must not steal it")
    }

    func test_shouldToggleOnPlateTap_blurModeDoesNotReserveTheTapOnAVideo() {
        // Manual blur is stills-only (founder decision 2026-07-27), so on a plain video Blur mode has NO claim
        // on this tap. Reserving it anyway would leave the only strip pause control dead for any user who left
        // Blur mode switched on — the mask it was being held for can never be placed there.
        XCTAssertTrue(
            StripVideoFocusPlayback.shouldToggleOnPlateTap(focusedIsPlayablePlainVideo: true,
                                                            surfaceReadyForFocusedFrame: true,
                                                            manualObscureMode: true,
                                                            manualBlurAvailable: false),
            "Blur mode reserved a video plate tap for a mask that can never be placed there")
    }

    func test_shouldToggleOnPlateTap_falseWhenNotReady() {
        XCTAssertFalse(
            StripVideoFocusPlayback.shouldToggleOnPlateTap(focusedIsPlayablePlainVideo: true,
                                                            surfaceReadyForFocusedFrame: false,
                                                            manualObscureMode: false,
                                                            manualBlurAvailable: false))
    }
}
