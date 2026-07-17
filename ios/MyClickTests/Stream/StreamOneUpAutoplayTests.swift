import XCTest
import AVFoundation
@testable import MyClick

/// AF62 — the one-up OPENS PLAYING the clip you double-tapped, and the peek wheel's four sidecars stay silent and
/// still while it does.
///
/// THE GATE IS A DEFAULT. `StreamPeekOverlay.photoLayer` is the only site that passes `autoplays: true`; every other
/// mount of `StreamProtectedMediaContent` leaves it false and is therefore inert BY CONSTRUCTION. That matters most
/// for `StreamPeekOverlay.adjacentCard`: a plain video has no stills entry, so a sidecar falls through to the SAME
/// `StreamProtectedVideoSurface` as the front card, over a URL `warmWheelNeighbours()` has already decrypted. A
/// mount-time `play()` that was not flag-gated would run five clips at once, four of them behind
/// `.allowsHitTesting(false)` with no way to stop them. These tests pin the default at each real call shape.
///
/// No SwiftUI host and no playback here — a `View` is a value, so its stored flags are readable directly, which is
/// exactly the level the gate lives at. The muted + looping invariants are pinned on `LoopingMoviePlayer` itself.
@MainActor
final class StreamOneUpAutoplayTests: XCTestCase {

    private func makeModel() -> StreamViewModel {
        StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
    }

    // MARK: - The autoplay gate: only the one-up opts in

    /// `adjacentCard`'s exact call shape — the four wheel sidecars. Must never autoplay.
    func testWheelSidecarCallShapeDoesNotAutoplay() {
        let content = StreamProtectedMediaContent(model: makeModel(), id: UUID(), big: true)
        XCTAssertFalse(content.autoplays,
                       "A peek-wheel sidecar must stay still — four autoplaying sidecars behind the front card " +
                       "cannot be stopped (allowsHitTesting is false).")
    }

    /// The grid's still path (`StreamGridView`) and the small in-strip mounts. Also inert.
    func testGridCallShapeDoesNotAutoplay() {
        let content = StreamProtectedMediaContent(model: makeModel(), id: UUID(), big: false)
        XCTAssertFalse(content.autoplays)
    }

    /// The two flags are INDEPENDENT: a Live Photo preferring its paired movie over its still says nothing about
    /// whether that movie starts itself. Only the one-up passes both.
    func testLivePrefersMotionDoesNotImplyAutoplay() {
        let content = StreamProtectedMediaContent(model: makeModel(), id: UUID(), big: true,
                                                  livePrefersMotion: true)
        XCTAssertFalse(content.autoplays)
    }

    /// `photoLayer`'s call shape — the ONE site that opts in.
    func testOneUpCallShapeAutoplays() {
        let content = StreamProtectedMediaContent(model: makeModel(), id: UUID(), big: true,
                                                  livePrefersMotion: true, autoplays: true)
        XCTAssertTrue(content.autoplays)
    }

    // MARK: - LoopingMoviePlayer: muted on open, and never parked at an item end

    private func makeLoop() -> LoopingMoviePlayer {
        // The asset never has to load: mute and the loop policy are set at init, and are what these pin.
        LoopingMoviePlayer(url: URL(fileURLWithPath: "/dev/null/af62.mov"))
    }

    /// The invariant autoplay leans on: opening a clip must never blast audio. Muted is the INIT state, so an
    /// autoplaying surface is silent before anyone can ask it to be.
    func testPlayerIsMutedAtInit() {
        let loop = makeLoop()
        defer { loop.teardown() }
        XCTAssertTrue(loop.isMuted)
        XCTAssertTrue(loop.player.isMuted)
    }

    /// The one-up's sound control works by flipping this. The grid never does.
    func testMuteRoundTrips() {
        let loop = makeLoop()
        defer { loop.teardown() }
        loop.isMuted = false
        XCTAssertFalse(loop.isMuted)
        XCTAssertFalse(loop.player.isMuted)
        loop.isMuted = true
        XCTAssertTrue(loop.isMuted)
    }

    /// Why the one-up adopted the looper and not a plain `AVPlayer`: a player parked AT its item end swallows the
    /// next `play()`, which left the transport glyph reading "pause" and doing nothing until the surface was
    /// dismissed and re-opened. Advancing (the looper re-enqueues) means an item end is never rested at, so the
    /// control cannot go dead.
    func testPlayerAdvancesAtItemEndSoTransportNeverDies() {
        let loop = makeLoop()
        defer { loop.teardown() }
        XCTAssertEqual(loop.player.actionAtItemEnd, .advance)
    }

    /// External playback stays off on every surface — a protected, recipient-masked movie is on-device only.
    func testPlayerRefusesExternalPlayback() {
        let loop = makeLoop()
        defer { loop.teardown() }
        XCTAssertFalse(loop.player.allowsExternalPlayback)
    }
}
