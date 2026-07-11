import AVFoundation
import XCTest
@testable import MyClick

/// Regression gate for ORTU build 1542: Live Photo strip peek must never host
/// AVKit `VideoPlayer` / AVPlayerViewController chrome. That control's play button
/// and layout escape the plate aperture and garble the STREAMS band + film strip.
/// Peek is a clipped AVPlayerLayer only (`StripPeekPlayerUIView`).
/// X37 — idle auto-peek is gated off (`autoPeekEnabled == false`); this suite still
/// guards the chrome-free layer class if peek is ever re-enabled.
final class LivePhotoStripPeekTests: XCTestCase {

    func test_autoPeekPolicy_isOff() {
        XCTAssertFalse(LivePhotoApertureChrome.autoPeekEnabled)
    }

    func test_stripPeekPlayerUIView_layerClass_isAVPlayerLayer() {
        XCTAssertTrue(StripPeekPlayerUIView.layerClass == AVPlayerLayer.self)
    }

    func test_stripPeekPlayerUIView_clipsToBounds_andHasNoChromeSubviews() {
        let view = StripPeekPlayerUIView(frame: CGRect(x: 0, y: 0, width: 200, height: 300))
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resizeAspectFill
        view.layoutIfNeeded()
        XCTAssertTrue(view.clipsToBounds)
        XCTAssertFalse(view.isUserInteractionEnabled)
        // Chrome-free: only the backing AVPlayerLayer — no transport UI subviews.
        XCTAssertEqual(view.subviews.count, 0)
        XCTAssertEqual(view.playerLayer.frame, view.bounds)
        XCTAssertEqual(view.playerLayer.videoGravity, AVLayerVideoGravity.resizeAspectFill)
    }

    func test_stripPeekPlayerUIView_playerSwap_keepsLayerBounds() {
        let view = StripPeekPlayerUIView(frame: CGRect(x: 0, y: 0, width: 160, height: 240))
        view.clipsToBounds = true
        let first = AVPlayer()
        let second = AVPlayer()
        view.playerLayer.player = first
        view.playerLayer.videoGravity = .resizeAspect
        view.layoutIfNeeded()
        XCTAssertTrue(view.playerLayer.player === first)
        XCTAssertEqual(view.playerLayer.videoGravity, AVLayerVideoGravity.resizeAspect)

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
}
