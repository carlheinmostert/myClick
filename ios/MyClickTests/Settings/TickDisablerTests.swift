import XCTest
@testable import MyClick

/// AF99b — the Settings > Developer > Ticks disablers.
///
/// The property under test is the ONE these switches exist to guarantee and the one the retired `showPeakMemory`
/// broke: OFF must STOP THE WORK, not hide the output. A tick body that early-returns has already paid for the
/// wakeup that called it, so a switch that only silenced a readout would measure nothing — and the whole rig is a
/// measurement. These tests therefore assert on OBSERVABLE WORK (accrual actually stopping, a probe never arming),
/// never on a stored boolean, which would only restate the setter.
///
/// TEST ISOLATION. Every case here writes real `UserDefaults.standard` keys, because that is the exact seam the
/// shipping instruments read (they hold no `AppSettings` — they are a sampler, a UIView and two gesture handlers).
/// `tearDown` removes every key this class can touch, so a leaked ON/OFF cannot follow the process into an
/// unrelated test — the failure mode that broke a neighbouring test yesterday. Removal (not "set back to true") is
/// the correct restore: absent IS the shipped state, and the readers seed absent keys from the `tick*Default`
/// constants.
@MainActor
final class TickDisablerTests: XCTestCase {

    /// Every key this class may write. Listed once so `tearDown` cannot drift from the cases below.
    private static let touchedKeys = [
        "ticks.viewTimeSampler",
        "ticks.lightTableModalLink",
        "ticks.streamPerfProbe",
        "ticks.streamAutoScroll",
    ]

    override func tearDown() {
        for key in Self.touchedKeys { UserDefaults.standard.removeObject(forKey: key) }
        super.tearDown()
    }

    // MARK: Defaults — an untouched install behaves exactly as before

    /// A fresh install must read every ticker as ARMED. This is the "changes nothing by default" guarantee, and
    /// it is not free: `UserDefaults.bool(forKey:)` reads a MISSING key as `false`, so a reader that forgot the
    /// `object(forKey:) == nil` probe would silently disarm every ticker in the app on first launch — the exact
    /// inverse of the intent, and invisible without this test.
    func test_absentKeys_readAsOn_soAFreshInstallIsUnchanged() {
        for key in Self.touchedKeys { UserDefaults.standard.removeObject(forKey: key) }

        XCTAssertTrue(AppSettings.storedTickViewTimeSampler(), "absent key must read as ON, not UserDefaults' false")
        XCTAssertTrue(AppSettings.storedTickLightTableModalLink())
        XCTAssertTrue(AppSettings.storedTickStreamPerfProbe())
        XCTAssertTrue(AppSettings.storedTickStreamAutoScroll())
    }

    /// The menu's displayed default and the scheduling gate's absent-key fallback must be the SAME constant, or
    /// the row can say "Default: On" while a fresh install runs with it off (the T1 drift the `FeelToggle`
    /// contract exists to prevent).
    func test_displayedDefaults_matchTheReadersFallback() {
        for key in Self.touchedKeys { UserDefaults.standard.removeObject(forKey: key) }

        XCTAssertEqual(AppSettings.storedTickViewTimeSampler(), AppSettings.tickViewTimeSamplerDefault)
        XCTAssertEqual(AppSettings.storedTickLightTableModalLink(), AppSettings.tickLightTableModalLinkDefault)
        XCTAssertEqual(AppSettings.storedTickStreamPerfProbe(), AppSettings.tickStreamPerfProbeDefault)
        XCTAssertEqual(AppSettings.storedTickStreamAutoScroll(), AppSettings.tickStreamAutoScrollDefault)
    }

    // MARK: The ViewTime sampler — the prime suspect, and the only one with a long-lived timer

    /// OFF must stop the WORK. All four gates are opened, which on the shipped path schedules a ~1 Hz main-queue
    /// source and accrues seconds; with the switch off the source is never built, so nothing accrues no matter
    /// how long the gates stay open. Asserting on accrual (rather than on a private `timer` handle) is what makes
    /// this a test of the work rather than of the flag.
    func test_samplerOff_scheduledNothing_soNoSecondsAccrue() async throws {
        UserDefaults.standard.set(false, forKey: "ticks.viewTimeSampler")

        let blob = BlobID()
        let sampler = ViewTimeSampler(tickInterval: 0.02, flushEvery: 10_000,
                                      areaShares: { [ViewTimeAreaShare(blobID: blob, share: 1.0)] },
                                      flush: { _ in })
        sampler.setStreamOnScreen(true)
        sampler.setAppActive(true)
        sampler.setDeviceUnlocked(true)

        try await Task.sleep(nanoseconds: 150_000_000)   // ~7 ticks' worth of eligible wall-clock

        XCTAssertEqual(sampler.accumulator[blob] ?? 0, 0,
                       "with the disabler off the timer must never be scheduled — an armed-but-silent tick still costs the wakeup")
    }

    /// The control for the test above: with the switch ON (the shipped default) the very same gates DO accrue.
    /// Without this pair, a sampler broken for some unrelated reason would let the "off" assertion pass while
    /// proving nothing.
    func test_samplerOn_stillAccrues_soTheDisablerIsWhatStoppedIt() async throws {
        UserDefaults.standard.set(true, forKey: "ticks.viewTimeSampler")

        let blob = BlobID()
        let sampler = ViewTimeSampler(tickInterval: 0.02, flushEvery: 10_000,
                                      areaShares: { [ViewTimeAreaShare(blobID: blob, share: 1.0)] },
                                      flush: { _ in })
        sampler.setStreamOnScreen(true)
        sampler.setAppActive(true)
        sampler.setDeviceUnlocked(true)

        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertGreaterThan(sampler.accumulator[blob] ?? 0, 0,
                             "the armed sampler must still accrue — otherwise the off-case proves nothing")
    }

    /// LIVE, WITHOUT A RELAUNCH — the property the whole rig depends on. Carl flips a switch mid-drag and feels
    /// the difference immediately; a disabler that needed a relaunch could not answer the question being asked.
    /// The sampler observes `UserDefaults.didChangeNotification`, so writing the key must cancel a RUNNING source.
    func test_samplerFlippedOffMidSession_stopsWithoutARelaunch() async throws {
        UserDefaults.standard.set(true, forKey: "ticks.viewTimeSampler")

        let blob = BlobID()
        let sampler = ViewTimeSampler(tickInterval: 0.02, flushEvery: 10_000,
                                      areaShares: { [ViewTimeAreaShare(blobID: blob, share: 1.0)] },
                                      flush: { _ in })
        sampler.setStreamOnScreen(true)
        sampler.setAppActive(true)
        sampler.setDeviceUnlocked(true)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertGreaterThan(sampler.accumulator[blob] ?? 0, 0, "precondition: the armed sampler is accruing")

        // The flip. `didChangeNotification` is delivered on the main queue, so give it a turn to land.
        UserDefaults.standard.set(false, forKey: "ticks.viewTimeSampler")
        try await Task.sleep(nanoseconds: 60_000_000)

        // Read the mark AFTER the observer has run: the disarm flushes pending seconds through the sink, and
        // this test's sink discards them, so the accumulator settles before the dead window is measured.
        let atFlip = sampler.accumulator[blob] ?? 0
        try await Task.sleep(nanoseconds: 150_000_000)   // ~7 ticks of dead time

        XCTAssertEqual(sampler.accumulator[blob] ?? 0, atFlip, accuracy: 1e-9,
                       "flipping the switch off mid-session must cancel the running timer, not wait for a relaunch")
    }

    /// The reverse flip, so the A/B is repeatable in ONE session: Carl turns a ticker back on and drags again
    /// without leaving the app. A disarm that could not re-arm would give him exactly one comparison per launch.
    func test_samplerFlippedBackOnMidSession_resumesWithoutARelaunch() async throws {
        UserDefaults.standard.set(false, forKey: "ticks.viewTimeSampler")

        let blob = BlobID()
        let sampler = ViewTimeSampler(tickInterval: 0.02, flushEvery: 10_000,
                                      areaShares: { [ViewTimeAreaShare(blobID: blob, share: 1.0)] },
                                      flush: { _ in })
        sampler.setStreamOnScreen(true)
        sampler.setAppActive(true)
        sampler.setDeviceUnlocked(true)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(sampler.accumulator[blob] ?? 0, 0, "precondition: the disarmed sampler accrues nothing")

        UserDefaults.standard.set(true, forKey: "ticks.viewTimeSampler")
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertGreaterThan(sampler.accumulator[blob] ?? 0, 0,
                             "re-arming must resume the timer in-session, so the A/B can be repeated without a relaunch")
    }

    // MARK: The Stream gesture perf probe — armed per gesture, so its liveness is by construction

    /// OFF must mean no `CADisplayLink` is ever created. `isActive` is the probe's own record of whether it
    /// armed, and it also gates every `record*` call site, so a false reading here proves both that the link was
    /// skipped and that the per-tick timing work collapses to nothing.
    func test_perfProbeOff_neverArms() {
        UserDefaults.standard.set(false, forKey: "ticks.streamPerfProbe")

        StreamScrollPerfProbe.shared.begin("scroll")
        defer { StreamScrollPerfProbe.shared.end() }

        XCTAssertFalse(StreamScrollPerfProbe.shared.isActive,
                       "with the disabler off the probe must not arm — no display link, no per-gesture file append")
    }

    /// The control: ON still arms, so the assertion above is attributable to the switch. `end()` is called
    /// through `defer` so the shared singleton never leaks an armed link into a later test.
    func test_perfProbeOn_stillArms() {
        UserDefaults.standard.set(true, forKey: "ticks.streamPerfProbe")

        StreamScrollPerfProbe.shared.begin("scroll")
        defer { StreamScrollPerfProbe.shared.end() }

        XCTAssertTrue(StreamScrollPerfProbe.shared.isActive,
                      "the armed probe must still start — otherwise the off-case proves nothing")
    }
}
