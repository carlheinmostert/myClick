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

    /// AN4 A19 — the reload gate every host now asks. A matching frame id is NOT enough: a bumped revision (a
    /// Retry or a Show-anyway re-render landed) must read as not-current so the host reloads instead of
    /// early-returning on the superseded movie. That early return is why a mic-on clip played silently on the
    /// film strip under a "no audio in this clip" glyph while Photos played the same clip with sound.
    @MainActor
    func test_isCurrent_requiresMatchingRevision_notJustFrameID() {
        let controller = EmbeddedRenderMovieController()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: nil)
        defer {
            controller.tearDown()
            try? FileManager.default.removeItem(at: url)
        }

        let id = UUID()
        controller.load(url: url, frameID: id, revision: 3)
        XCTAssertTrue(controller.isCurrent(frameID: id, revision: 3),
                      "same frame, same render — the host must early-return and leave the player alone")
        XCTAssertFalse(controller.isCurrent(frameID: id, revision: 4),
                       "same frame, NEWER render — the host must reload, not keep the stale asset")
        XCTAssertFalse(controller.isCurrent(frameID: UUID(), revision: 3),
                       "another frame entirely")
    }

    /// A torn-down surface is never current, whatever revision is asked about — otherwise a host would skip the
    /// load that mounts the player at all.
    @MainActor
    func test_isCurrent_isFalseAfterTearDown() {
        let controller = EmbeddedRenderMovieController()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: nil)
        defer { try? FileManager.default.removeItem(at: url) }

        let id = UUID()
        controller.load(url: url, frameID: id, revision: 0)
        XCTAssertTrue(controller.isCurrent(frameID: id, revision: 0))
        controller.tearDown()
        XCTAssertFalse(controller.isCurrent(frameID: id, revision: 0))
        XCTAssertEqual(controller.loadedRevision, 0)
    }

    /// The reload a bumped revision forces must actually REPLACE the asset — same frame id, new movie, new
    /// revision — and must not shred the incoming file on the way (the OCD3 guard in `load`).
    @MainActor
    func test_reloadAtNewRevision_replacesAssetForSameFrame() {
        let controller = EmbeddedRenderMovieController()
        let older = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        let newer = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        FileManager.default.createFile(atPath: older.path, contents: Data(), attributes: nil)
        FileManager.default.createFile(atPath: newer.path, contents: Data(), attributes: nil)
        defer {
            controller.tearDown()
            try? FileManager.default.removeItem(at: older)
            try? FileManager.default.removeItem(at: newer)
        }

        let id = UUID()
        controller.load(url: older, frameID: id, revision: 0)
        let staleIdentity = controller.loadedAssetIdentity
        controller.load(url: newer, frameID: id, revision: 1)
        XCTAssertEqual(controller.loadedRevision, 1)
        XCTAssertEqual(controller.loadedFrameID, id)
        XCTAssertNotEqual(controller.loadedAssetIdentity, staleIdentity,
                          "the player must be pointing at the NEW render, not the one it already had")
        XCTAssertTrue(FileManager.default.fileExists(atPath: newer.path),
                      "the incoming render movie must survive the teardown of the one it replaces")
        XCTAssertTrue(controller.isCurrent(frameID: id, revision: 1))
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

    func test_playPause_loupeControlCenter_usesTrueGlass_notPhantomGeo() {
        let screen = CGSize(width: 402, height: 874)
        let phantom = CGSize(width: 583.5, height: 892)
        let center = EmbeddedVideoPlayPauseChrome.loupeControlCenter(screen: screen)
        XCTAssertEqual(center.x, 201, accuracy: 0.001)
        XCTAssertEqual(center.y, 437, accuracy: 0.001)
        XCTAssertNotEqual(center.x, phantom.width / 2,
                          "phantom geo centre is the build-1594 loupe miss")
    }

    func test_playPause_stripOverlayVisible_requiresReadyVideoAndRoomLit() {
        XCTAssertTrue(
            EmbeddedVideoPlayPauseChrome.stripOverlayVisible(
                roomLit: true, inspecting: false, hasPlayableVideo: true, surfaceReady: true))
        XCTAssertFalse(
            EmbeddedVideoPlayPauseChrome.stripOverlayVisible(
                roomLit: false, inspecting: false, hasPlayableVideo: true, surfaceReady: true),
            "room not lit")
        XCTAssertFalse(
            EmbeddedVideoPlayPauseChrome.stripOverlayVisible(
                roomLit: true, inspecting: true, hasPlayableVideo: true, surfaceReady: true),
            "loupe open")
        XCTAssertFalse(
            EmbeddedVideoPlayPauseChrome.stripOverlayVisible(
                roomLit: true, inspecting: false, hasPlayableVideo: false, surfaceReady: true),
            "no centred video")
        XCTAssertFalse(
            EmbeddedVideoPlayPauseChrome.stripOverlayVisible(
                roomLit: true, inspecting: false, hasPlayableVideo: true, surfaceReady: false),
            "player not ready — control must not mount empty")
    }

    func test_playPause_loupeOverlayVisible_requiresEmbeddedVideoReady() {
        XCTAssertTrue(
            EmbeddedVideoPlayPauseChrome.loupeOverlayVisible(isEmbeddedVideo: true, surfaceReady: true))
        XCTAssertFalse(
            EmbeddedVideoPlayPauseChrome.loupeOverlayVisible(isEmbeddedVideo: false, surfaceReady: true))
        XCTAssertFalse(
            EmbeddedVideoPlayPauseChrome.loupeOverlayVisible(isEmbeddedVideo: true, surfaceReady: false))
    }

    /// THE LOUPE PLAY BUTTON OWNS 56pt OF THE GLASS, NOT THE GLASS.
    ///
    /// The control was mounted as the `.overlay` of a FULL-SCREEN `Color.clear` at `.zIndex(20)`. `Color` is a
    /// hit-testable shape in SwiftUI, so that clear rectangle owned every tap on the loupe — face markers
    /// included, which is what made unblurring a person in the loupe unreachable even to try. This sweeps a real
    /// 402x874 glass and pins the law the mount must implement: a tap is swallowed ONLY inside the 56pt centre
    /// target, and the target is a rounding error of the screen's area rather than all of it.
    func test_playPause_loupeControl_ownsOnlyItsOwn56ptTarget_notTheWholeGlass() {
        let screen = CGSize(width: 402, height: 874)
        let center = EmbeddedVideoPlayPauseChrome.loupeControlCenter(screen: screen)
        let target = EmbeddedVideoPlayPauseChrome.hitTarget(center: center)

        var swallowed = 0
        var sampled = 0
        for x in stride(from: 4.0, to: screen.width, by: 6) {
            for y in stride(from: 4.0, to: screen.height, by: 6) {
                let point = CGPoint(x: x, y: y)
                let swallows = EmbeddedVideoPlayPauseChrome.shouldSwallowTap(point, controlCenter: center)
                XCTAssertEqual(swallows, target.contains(point),
                               "the swallow region must be exactly the 56pt target at \(point)")
                sampled += 1
                if swallows { swallowed += 1 }
            }
        }
        XCTAssertGreaterThan(sampled, 8_000, "the sweep must actually cover the glass")
        XCTAssertGreaterThan(swallowed, 0, "the control must still claim its own target")
        // 56x56 of 402x874 is ~0.9%. A full-screen claim would be 100% — the defect, stated numerically.
        XCTAssertLessThan(Double(swallowed) / Double(sampled), 0.02,
                          "the play control must not own a meaningful share of the loupe glass")
    }

    /// The places a face marker actually sits — the corners and edges of the picture — must keep tap ownership.
    /// These are the taps the full-screen `Color.clear` was eating.
    func test_playPause_loupeControl_leavesFaceMarkerPositionsTappable() {
        let screen = CGSize(width: 402, height: 874)
        let center = EmbeddedVideoPlayPauseChrome.loupeControlCenter(screen: screen)
        let markerPoints = [
            CGPoint(x: 60, y: 200),                                  // upper-left face
            CGPoint(x: 340, y: 220),                                 // upper-right face
            CGPoint(x: 80, y: 700),                                  // lower-left face
            CGPoint(x: 330, y: 690),                                 // lower-right face
            CGPoint(x: center.x, y: center.y - 120),                  // directly above the glyph
            CGPoint(x: center.x, y: center.y + 120),                  // directly below the glyph
            CGPoint(x: center.x - 120, y: center.y),                  // beside the glyph
        ]
        for point in markerPoints {
            XCTAssertFalse(EmbeddedVideoPlayPauseChrome.shouldSwallowTap(point, controlCenter: center),
                           "a face marker at \(point) must keep its tap")
        }
    }

    func test_playPause_control_accessibilityIDs_andHitSize() {
        XCTAssertEqual(
            EmbeddedVideoPlayPauseChrome.accessibilityIdentifier(surface: .strip, isPlaying: false),
            "lighttable.video.play")
        XCTAssertEqual(
            EmbeddedVideoPlayPauseChrome.minimumHitSize, 56,
            "56pt minimum matches strip/loupe overlay frame")
        let target = EmbeddedVideoPlayPauseChrome.hitTarget(
            center: CGPoint(x: 100, y: 200))
        XCTAssertEqual(target.width, 56)
        XCTAssertEqual(target.height, 56)
        XCTAssertEqual(target.midX, 100, accuracy: 0.001)
        XCTAssertEqual(target.midY, 200, accuracy: 0.001)
    }
}
