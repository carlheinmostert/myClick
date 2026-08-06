import XCTest
@testable import MyClick

/// The render progress tick is COALESCED, and these pin the rate limit that makes a long render survivable.
///
/// WHY THIS EXISTS. `emitProgress` fires per frame, per pass. Every tick lands on `LightTableSession`'s
/// `@Published` render progress, and `ViewfinderModel`'s session observer relays that onto the shell — so an
/// un-coalesced emit republished the entire model once per frame per pass. Carl hit it on device with a
/// 3758-frame clip: roughly 7,500 republishes, and the Light Table stopped answering him for the whole render.
/// Nothing was locked; the interface was too busy repainting to respond.
///
/// The decision is a pure function precisely so it can be tested here. The emit itself lives inside
/// `renderMovie` and needs a real asset and a live recognition engine, which is exactly the shape of thing that
/// lets a rate limit rot unnoticed — the A22 frame-budget accumulators have the same weakness and are called
/// out for it in their own not-verified notes.
final class RenderProgressCoalescingTests: XCTestCase {

    private let interval = VideoRenderWorker.progressPublishInterval

    /// The rate itself. Four times a second is indistinguishable to a human reading "Processing N / M" and
    /// costs two orders of magnitude less than per-frame.
    func test_progressPublishInterval_isFourTimesASecond() {
        XCTAssertEqual(interval, 0.25, accuracy: 0.0001,
                       "the coalescing rate is load-bearing: it is what keeps ~7500 shell republishes off a "
                       + "2-minute render. Changing it is a deliberate act, not a tuning tweak.")
    }

    /// Inside the window, an ordinary tick is dropped. This is the whole point.
    func test_withinTheInterval_anOrdinaryTickIsNotPublished() {
        let last: CFTimeInterval = 100
        XCTAssertFalse(VideoRenderWorker.shouldPublishProgress(now: last + interval / 2,
                                                               lastPublish: last, force: false))
        XCTAssertFalse(VideoRenderWorker.shouldPublishProgress(now: last + 0.001,
                                                               lastPublish: last, force: false))
    }

    /// At or past the window, it publishes. The boundary is inclusive so a metronomic caller is not starved by
    /// floating-point equality.
    func test_atOrAfterTheInterval_anOrdinaryTickIsPublished() {
        let last: CFTimeInterval = 100
        XCTAssertTrue(VideoRenderWorker.shouldPublishProgress(now: last + interval,
                                                              lastPublish: last, force: false))
        XCTAssertTrue(VideoRenderWorker.shouldPublishProgress(now: last + interval * 4,
                                                              lastPublish: last, force: false))
    }

    /// A PASS BOUNDARY IS NEVER COALESCED. Without this a clip whose Pass 1 ends mid-interval keeps showing a
    /// stale sub-50% figure for however long Pass 2's opening frames take — which reads as a stall at exactly
    /// the moment it is not one, and "is it stuck?" is the question the counter exists to answer.
    func test_aForcedTick_alwaysPublishes_evenInsideTheInterval() {
        let last: CFTimeInterval = 100
        XCTAssertTrue(VideoRenderWorker.shouldPublishProgress(now: last, lastPublish: last, force: true),
                      "a pass boundary is a state change, not a sample, and must never wait for the clock")
        XCTAssertTrue(VideoRenderWorker.shouldPublishProgress(now: last + 0.001,
                                                              lastPublish: last, force: true))
    }

    /// The FIRST tick of a render publishes immediately. `lastProgressEmit` starts at zero, so the very first
    /// frame must clear the gate — otherwise a clip shows nothing at all for its first quarter second, which is
    /// the opposite of the reassurance this counter is for.
    func test_theFirstTickOfARender_publishesImmediately() {
        XCTAssertTrue(VideoRenderWorker.shouldPublishProgress(now: CFAbsoluteTimeGetCurrent(),
                                                              lastPublish: 0, force: false))
    }
}
