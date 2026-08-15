import XCTest
@testable import MyClick

/// `ObscureCostProbe` — the permanent viewfinder obscure-cost instrument (G8).
///
/// Two seams under test, and only these two, because they are the two that can silently lie:
///
///   1. THE LINE FORMAT (`diagLine(for:)` — a pure static, so no camera is needed): fixed field
///      order, `n/a` in place of NaN/Inf on zero-span windows, `boxedFrames=0` reading as
///      NO-MEASUREMENT rather than zero-cost, ratios computed sum-over-sum (never mean-over-mean —
///      the `queueBusyPct` lesson), and the first frame held out of the maxima (the
///      `CaptureFrameTimings.previewFirstMs` precedent).
///   2. THREAD-IDENTITY ARMING: `MaskCanvas.black` and `cpuBackedCopy` are shared with the capture /
///      render / Mode B paths on other queues, so a recorder called with no open frame scope — or
///      from a different thread than the scope's — must be a no-op, or a concurrent video render
///      would pollute the live window and the whole measurement would be of nothing in particular.
///
/// TEST ISOLATION: the arming tests write the real `UserDefaults.standard` key the probe reads
/// (the `TickDisablerTests` convention — that is the exact seam the shipping instrument consults),
/// and `tearDown` removes it so a leaked ON cannot follow the process into an unrelated test. Each
/// arming test builds its OWN `ObscureCostProbe` instance, never `.shared`, so no state leaks between
/// cases either.
final class ObscureCostProbeTests: XCTestCase {

    private static let tickKey = "ticks.obscureCostProbe"

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: Self.tickKey)
        super.tearDown()
    }

    // MARK: - Line format (pure static)

    /// The field order is FIXED — downstream diffs and greps of the diag file depend on it, so the
    /// whole populated line is asserted verbatim, not field-by-field.
    func test_lineFieldOrder_isFixedAndVerbatim() {
        var w = ObscureCostProbe.Window()
        w.windowSeconds = 5.0
        w.frame = .init(n: 100, sumMs: 1200.0, maxMs: 25.5)
        w.obscureOnly = .init(n: 96, sumMs: 480.0, maxMs: 8.25)
        w.full = .init(n: 4, sumMs: 400.0, maxMs: 150.5)
        w.canvas = .init(n: 96, sumMs: 240.0, maxMs: 4.5)
        w.heapCopy = .init(n: 100, sumMs: 300.0, maxMs: 6.0)
        w.boxedFrames = 96
        w.maxBoxWidth = 412
        w.srcWidth = 1920
        w.srcHeight = 1080
        w.styleToken = "mosaic.square"
        w.firstFrameMs = 42.5

        XCTAssertEqual(
            ObscureCostProbe.diagLine(for: w),
            "viewfinder-obscure: win=5.0 frames=100 fps=20.0 src=1920x1080 style=mosaic.square "
                + "boxedFrames=96 maxBoxW=412 "
                + "frame 100/1200.0/12.00/25.50 | obscureOnly 96/480.0/5.00/8.25 | "
                + "full 4/400.0/100.00/150.50 | canvas 96/240.0/2.50/4.50 | heapCopy 100/300.0/3.00/6.00 "
                + "canvasPctOfFrame=20.0 canvasPctOfObscure=27.3 firstFrameMs=42.50")
    }

    /// A zero-span window (flushed before any frame completed, or a degenerate clock) must print
    /// `n/a` for every derived figure — never NaN or Inf, which would break every downstream parse.
    func test_zeroSpanWindow_printsNA_neverNaNOrInf() {
        let line = ObscureCostProbe.diagLine(for: ObscureCostProbe.Window())

        XCTAssertTrue(line.contains("fps=n/a"))
        XCTAssertTrue(line.contains("canvasPctOfFrame=n/a"))
        XCTAssertTrue(line.contains("canvasPctOfObscure=n/a"))
        XCTAssertTrue(line.contains("firstFrameMs=n/a"))
        XCTAssertFalse(line.lowercased().contains("nan"), "a zero-span window must degrade to n/a, not NaN")
        XCTAssertFalse(line.lowercased().contains("inf"), "a zero-span window must degrade to n/a, not Inf")
    }

    /// `boxedFrames=0` means the canvas NEVER RAN (an empty box set early-returns before
    /// `MaskCanvas.black`). That is the ABSENCE of a measurement, not a measurement of zero cost —
    /// so the canvas bucket and both ratios must read `n/a`, never a `0.0` that would claim the
    /// canvas is free, and `maxBoxW` has no width to report.
    func test_boxedFramesZero_readsAsNoMeasurement_notZeroCost() {
        var w = ObscureCostProbe.Window()
        w.windowSeconds = 5.0
        w.frame = .init(n: 10, sumMs: 100.0, maxMs: 15.0)
        w.obscureOnly = .init(n: 10, sumMs: 50.0, maxMs: 8.0)
        w.srcWidth = 1920
        w.srcHeight = 1080
        w.styleToken = "painterly.watercolor"

        let line = ObscureCostProbe.diagLine(for: w)
        XCTAssertTrue(line.contains("boxedFrames=0"))
        XCTAssertTrue(line.contains("maxBoxW=n/a"))
        XCTAssertTrue(line.contains("canvas 0/0.0/n/a/n/a"), "an n=0 bucket is no-measurement, not zero cost")
        XCTAssertTrue(line.contains("canvasPctOfFrame=n/a"),
                      "a ratio over a bucket that never ran must be n/a — 0.0 would claim the canvas is free")
        XCTAssertTrue(line.contains("canvasPctOfObscure=n/a"))
    }

    /// Ratios are SUM-over-SUM within the window. The buckets here are chosen so the two recipes
    /// disagree: canvas 3 samples summing 30 ms over frame 2 samples summing 120 ms is 25.0%
    /// sum-over-sum but 16.7% mean-over-mean — printing the latter would repeat the exact
    /// dimensional mistake `queueBusyPct` was rebuilt to fix.
    func test_ratios_areSumOverSum_notMeanOverMean() {
        var w = ObscureCostProbe.Window()
        w.windowSeconds = 1.0
        w.frame = .init(n: 2, sumMs: 120.0, maxMs: 100.0)
        w.obscureOnly = .init(n: 1, sumMs: 60.0, maxMs: 60.0)
        w.full = .init(n: 1, sumMs: 60.0, maxMs: 60.0)
        w.canvas = .init(n: 3, sumMs: 30.0, maxMs: 15.0)
        w.boxedFrames = 2
        w.maxBoxWidth = 100

        let line = ObscureCostProbe.diagLine(for: w)
        XCTAssertTrue(line.contains("canvasPctOfFrame=25.0"), "30/120 sum-over-sum, in: \(line)")
        XCTAssertTrue(line.contains("canvasPctOfObscure=25.0"), "30/(60+60) sum-over-sum, in: \(line)")
        XCTAssertFalse(line.contains("16.7"), "mean-over-mean (10/60) must never appear")
    }

    /// The firstFrame rule at the accumulator level: the sample is real work, so it counts toward
    /// n/sum — but it can never own the window's maximum, or every window's max would be the warm-up.
    func test_firstFrameSample_countsTowardSum_butNeverOwnsTheMax() {
        var s = ObscureCostProbe.Stat()
        s.record(100.0, excludedFromMax: true)   // the (always-largest) first frame
        s.record(10.0)

        XCTAssertEqual(s.n, 2)
        XCTAssertEqual(s.sumMs, 110.0)
        XCTAssertEqual(s.maxMs, 10.0, "the first frame must be held out of the maxima (previewFirstMs precedent)")
    }

    // MARK: - Arming (instance level)

    /// With the tick OFF (the shipped default), `beginFrame` must open no scope and accumulate
    /// nothing — the OFF cost is one switch read, with no clock reads behind it.
    func test_tickOff_beginFrameOpensNoScope_andAccumulatesNothing() {
        AppSettings.setDiagnosticSwitch(false, forKey: Self.tickKey)
        let probe = ObscureCostProbe()

        probe.beginFrame(width: 100, height: 100, boxes: [CGRect(x: 0, y: 0, width: 40, height: 40)],
                         style: { XCTFail("the style closure must never be evaluated while disarmed"); return "x" })
        XCTAssertNil(probe.stageStartIfArmed(), "no frame scope may open while the tick is off")
        probe.endFrame()

        XCTAssertEqual(probe.windowForTesting(), ObscureCostProbe.Window(),
                       "a disarmed frame must leave the window untouched")
    }

    /// A recorder call with NO open frame scope is a no-op: `stageStartIfArmed` hands back nil
    /// (before any clock reading), and feeding that nil onward records nothing.
    func test_recordWithNoOpenScope_isANoOp() {
        AppSettings.setDiagnosticSwitch(true, forKey: Self.tickKey)
        let probe = ObscureCostProbe()

        let start = probe.stageStartIfArmed()
        XCTAssertNil(start, "no frame scope is open, so the bracket must not arm")
        probe.recordCanvas(startedAt: start)
        probe.recordHeapCopy(startedAt: start)

        XCTAssertEqual(probe.windowForTesting().canvas.n, 0)
        XCTAssertEqual(probe.windowForTesting().heapCopy.n, 0)
    }

    /// THE CORRECTNESS CORE: the shared helpers run on the capture / render / Mode B queues too, so a
    /// bracket opened from any thread other than the open frame scope's must be disarmed — otherwise a
    /// concurrent video render would write its canvas cost into the live viewfinder's window.
    func test_stageStart_fromADifferentThread_isDisarmed() {
        AppSettings.setDiagnosticSwitch(true, forKey: Self.tickKey)
        let probe = ObscureCostProbe()

        probe.beginFrame(width: 64, height: 64, boxes: [CGRect(x: 0, y: 0, width: 8, height: 8)],
                         style: { "mosaic.square" })
        defer { probe.endFrame() }
        XCTAssertNotNil(probe.stageStartIfArmed(), "precondition: the scope-owning thread is armed")

        let box = ForeignResult()
        let done = expectation(description: "foreign-thread check ran")
        DispatchQueue.global(qos: .userInitiated).async {
            box.value = probe.stageStartIfArmed()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertNil(box.value, "another thread must read the scope as disarmed — its cost belongs to a different path")
        XCTAssertEqual(probe.windowForTesting().canvas.n, 0)
    }

    /// The per-open first-frame mark at the instance level: exactly one frame per camera open lands in
    /// `firstFrameMs`, it is excluded from the frame maxima, and the second frame is a normal sample.
    func test_firstFrame_isMarkedOncePerOpen_andExcludedFromFrameMax() {
        AppSettings.setDiagnosticSwitch(true, forKey: Self.tickKey)
        let probe = ObscureCostProbe()

        probe.beginFrame(width: 32, height: 32, boxes: [], style: { "mosaic.square" })
        probe.endFrame()
        let afterFirst = probe.windowForTesting()
        XCTAssertNotNil(afterFirst.firstFrameMs, "the first completed frame must land in firstFrameMs")
        XCTAssertEqual(afterFirst.frame.n, 1, "…while still counting toward n/sum")
        XCTAssertEqual(afterFirst.frame.maxMs, 0, "…and never owning the maximum")

        probe.beginFrame(width: 32, height: 32, boxes: [], style: { "mosaic.square" })
        probe.endFrame()
        let afterSecond = probe.windowForTesting()
        XCTAssertEqual(afterSecond.frame.n, 2)
        XCTAssertEqual(afterSecond.firstFrameMs, afterFirst.firstFrameMs, "the mark is consumed exactly once per open")
        XCTAssertGreaterThan(afterSecond.frame.maxMs, 0, "the second frame is an ordinary sample and may own the max")
    }
}

/// A reference box for handing one optional across the foreign-thread expectation without a captured
/// `var` (the wait() provides the happens-before edge).
private final class ForeignResult: @unchecked Sendable {
    var value: CFTimeInterval?
}
