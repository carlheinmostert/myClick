import Photos
import XCTest
@testable import MyClick

/// X5 — in-aperture Live Photo long-press chrome + press/playback state machine.
final class LivePhotoAperturePlaybackTests: XCTestCase {

    func test_stripPressEnabled_requiresLitCentredLiveNotDeveloping() {
        XCTAssertTrue(LivePhotoApertureChrome.stripPressEnabled(
            roomLit: true, inspecting: false, isLivePhoto: true, isDeveloping: false))
        XCTAssertFalse(LivePhotoApertureChrome.stripPressEnabled(
            roomLit: false, inspecting: false, isLivePhoto: true, isDeveloping: false))
        XCTAssertFalse(LivePhotoApertureChrome.stripPressEnabled(
            roomLit: true, inspecting: true, isLivePhoto: true, isDeveloping: false))
        XCTAssertFalse(LivePhotoApertureChrome.stripPressEnabled(
            roomLit: true, inspecting: false, isLivePhoto: false, isDeveloping: false))
        // A91 — `isDeveloping` is the widened treatment predicate: a first render AND a re-development both
        // close the gate, because either way the paired movie on disk is not the one being made.
        XCTAssertFalse(LivePhotoApertureChrome.stripPressEnabled(
            roomLit: true, inspecting: false, isLivePhoto: true, isDeveloping: true))
    }

    func test_loupePressEnabled_liveOnlyNotDeveloping() {
        XCTAssertTrue(LivePhotoApertureChrome.loupePressEnabled(isLivePhoto: true, isDeveloping: false))
        XCTAssertFalse(LivePhotoApertureChrome.loupePressEnabled(isLivePhoto: false, isDeveloping: false))
        XCTAssertFalse(LivePhotoApertureChrome.loupePressEnabled(isLivePhoto: true, isDeveloping: true))
    }

    func test_accessibilityIdentifiers_stripAndLoupe() {
        XCTAssertEqual(
            LivePhotoApertureChrome.accessibilityIdentifier(surface: .strip, isPlaying: false),
            "lighttable.live.ready")
        XCTAssertEqual(
            LivePhotoApertureChrome.accessibilityIdentifier(surface: .strip, isPlaying: true),
            "lighttable.live.playing")
        XCTAssertEqual(
            LivePhotoApertureChrome.accessibilityIdentifier(surface: .loupe, isPlaying: true),
            "loupe.live.playing")
    }

    @MainActor
    func test_controller_setPressing_requiresReadyLivePhoto() {
        let controller = LivePhotoApertureController()
        controller.setPressing(true)
        XCTAssertTrue(controller.isPressing)
        XCTAssertFalse(controller.isPlaying)   // not ready yet — no play

        controller.setPressing(false)
        XCTAssertFalse(controller.isPressing)
        XCTAssertFalse(controller.isPlaying)
    }

    @MainActor
    func test_controller_tearDown_clearsPressAndReady() {
        let controller = LivePhotoApertureController()
        controller.setPressing(true)
        controller.tearDown()
        XCTAssertFalse(controller.isPressing)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(controller.isReady)
        XCTAssertNil(controller.livePhoto)
        XCTAssertNil(controller.loadedFrameID)
    }

    func test_minimumPressDuration_matchesAppleStyleHold() {
        XCTAssertEqual(LivePhotoApertureChrome.minimumPressDuration, 0.35, accuracy: 0.001)
        XCTAssertEqual(LivePhotoApertureChrome.maximumMovement, 14, accuracy: 0.1)
    }

    func test_autoPeekDisabled_longPressIsOnlyPlayAffordance() {
        // X37 — idle muted strip loop must stay OFF; long-press (X5) is intentional play.
        XCTAssertFalse(LivePhotoApertureChrome.autoPeekEnabled)
    }

    /// X38 — prepare must use the off-main URL builder (semaphore pairing must not run on MainActor).
    @MainActor
    func test_controller_prepare_doesNotBlockMainActorWhenFrameMissing() async {
        // Empty session / unknown id: prepare fails loud without hanging the MainActor.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-prep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try! EncryptedPocketStore(directory: dir, keyProvider: InMemoryStoreKeyProvider())
        let session = LightTableSession(store: store)
        let controller = LivePhotoApertureController()
        let missing = UUID()
        controller.prepare(frameID: missing, session: session, placeholderImage: nil)
        // Yield so the prepare Task can finish (fail-closed — no Live resources).
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(controller.loadedFrameID, missing)
        XCTAssertFalse(controller.isReady)
        XCTAssertNotNil(controller.loadFailure)
        controller.tearDown()
    }
}
