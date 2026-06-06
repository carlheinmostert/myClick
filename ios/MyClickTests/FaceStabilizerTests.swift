import XCTest
import CoreGraphics
@testable import MyClick

/// Pure-filter tests for the live recognised-face temporal stabilizer (One-Euro). No time/Date — each
/// test drives `step` frame by frame with an explicit fixed `dt` and asserts on the returned state, so
/// every run is deterministic.
final class FaceStabilizerTests: XCTestCase {
    // A fresh stabilizer per test case — the One-Euro filter carries mutable state across frames, so a
    // shared instance would let one test's filter state leak into the next (order-dependent, flaky).
    private var s: FaceStabilizer!
    private let params = OneEuroParams.default

    override func setUp() {
        super.setUp()
        s = FaceStabilizer()
    }

    override func tearDown() {
        s = nil
        super.tearDown()
    }

    private let dt: CGFloat = 1.0 / 15.0   // a representative fixed frame delta
    private let maxMisses = 2

    private func face(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 40, _ h: CGFloat = 40,
                      name: String = "Ada") -> RecognisedFace {
        RecognisedFace(rect: CGRect(x: x, y: y, width: w, height: h), name: name)
    }

    private func step(_ prev: [StabilizedFace], _ dets: [RecognisedFace]) -> [StabilizedFace] {
        s.step(previous: prev, detections: dets, dt: dt, params: params, maxMisses: maxMisses)
    }

    private func run(_ frames: [[RecognisedFace]], from start: [StabilizedFace] = []) -> [StabilizedFace] {
        var state = start
        for f in frames { state = step(state, f) }
        return state
    }

    // MARK: new appearance — first sample passes through verbatim (snap-in, no first-frame lag)

    func test_newDetection_snapsInAtDetectionRect() {
        let out = step([], [face(100, 100)])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].rect, CGRect(x: 100, y: 100, width: 40, height: 40)) // no first-frame lag
        XCTAssertEqual(out[0].name, "Ada")
        XCTAssertEqual(out[0].misses, 0)
    }

    func test_newName_appearsImmediately() {
        var state = run([[face(0, 0, name: "Ada")]])
        state = step(state, [face(0, 0, name: "Ada"), face(200, 200, name: "Grace")])
        let grace = state.first { $0.name == "Grace" }
        XCTAssertNotNil(grace)
        XCTAssertEqual(grace?.rect, CGRect(x: 200, y: 200, width: 40, height: 40)) // snapped in, no lag
    }

    // MARK: steady convergence — a still face holds ROCK-STEADY (heavy smoothing at low speed)

    func test_steadyDetection_convergesAndStaysPut() {
        // The same rect every frame. First frame primes the filter AT the rect; subsequent identical
        // samples leave the smoothed value exactly there (x - xHat == 0), so the box never buzzes.
        let out = run(Array(repeating: [face(100, 100)], count: 30))
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].rect, CGRect(x: 100, y: 100, width: 40, height: 40))
        XCTAssertEqual(out[0].misses, 0)
    }

    func test_stillFaceWithTinyJitter_isHeavilyDamped() {
        // A still face that jitters +/-1px around 100 each frame. With the heavy low-speed cutoff the
        // smoothed box must stay within a fraction of a pixel of the centre — the jitter is killed.
        var state = run([[face(100, 100)]])
        let jitter: [CGFloat] = [101, 99, 100.5, 99.5, 100, 101, 99]
        for j in jitter { state = step(state, [face(j, 100)]) }
        XCTAssertEqual(state[0].rect.origin.x, 100, accuracy: 1.0) // damped to within ~1px of centre
    }

    // MARK: easing — a single jump eases toward the target (doesn't snap, doesn't freeze)

    func test_movingDetection_easesTowardItDoesNotSnap() {
        // Prime at x=0, then a single jump to x=100. After one filtered step the box should sit STRICTLY
        // between 0 and 100 (eased, not snapped to 100, not frozen at 0).
        var state = step([], [face(0, 0)])
        state = step(state, [face(100, 0)])
        XCTAssertGreaterThan(state[0].rect.origin.x, 0)
        XCTAssertLessThan(state[0].rect.origin.x, 100)
    }

    func test_repeatedMovement_convergesMonotonically() {
        // Detection held at x=100 over many frames: the box marches toward it from 0, never overshoots.
        var state = step([], [face(0, 0)])
        var last = state[0].rect.origin.x
        for _ in 0..<60 {
            state = step(state, [face(100, 0)])
            let x = state[0].rect.origin.x
            XCTAssertGreaterThanOrEqual(x, last - 0.0001) // monotonic toward target
            XCTAssertLessThanOrEqual(x, 100.0001)         // never overshoots
            last = x
        }
        XCTAssertEqual(last, 100, accuracy: 1.0) // effectively arrived
    }

    // MARK: speed adaptivity — fast motion is tracked without excessive lag (the cutoff opens up)

    func test_fastMotion_tracksWithoutExcessiveLag() {
        // A face moving FAST (+30px/frame) should be tracked closely: after a few frames the smoothed
        // box trails the true position by only a small fraction of one frame's travel, not many frames.
        var state = step([], [face(0, 0)])
        var truth: CGFloat = 0
        for _ in 0..<8 {
            truth += 30
            state = step(state, [face(truth, 0)])
        }
        let lag = truth - state[0].rect.origin.x
        XCTAssertGreaterThan(lag, 0)        // it does trail (it's a filter, not a passthrough)
        XCTAssertLessThan(lag, 30)          // ...but by LESS than a single frame's travel — no big lag
    }

    func test_fastMotionOpensCutoffMoreThanSlowMotion() {
        // Same start; one face jumps far (fast), another drifts a little (slow). The fast face must take
        // a LARGER fraction of its jump in one step than the slow face takes of its smaller jump —
        // i.e. the adaptive cutoff opened up for speed. Compare fractional progress so the absolute jump
        // size doesn't bias the test.
        var fast = step([], [face(0, 0)])
        fast = step(fast, [face(200, 0)])
        let fastFraction = fast[0].rect.origin.x / 200

        var slow = step([], [face(0, 0)])
        slow = step(slow, [face(10, 0)])
        let slowFraction = slow[0].rect.origin.x / 10

        XCTAssertGreaterThan(fastFraction, slowFraction) // fast motion advanced a bigger share of its jump
    }

    // MARK: flicker tolerance (unchanged behaviour, only the smoothing math changed)

    func test_vanishedDetection_persistsForMaxMissesThenDrops() {
        var state = run([[face(50, 50)]])               // present (misses 0)
        XCTAssertEqual(state.count, 1)
        state = step(state, [])
        XCTAssertEqual(state.count, 1); XCTAssertEqual(state[0].misses, 1) // kept, aging
        state = step(state, [])
        XCTAssertEqual(state.count, 1); XCTAssertEqual(state[0].misses, 2) // still kept (== maxMisses)
        state = step(state, [])
        XCTAssertEqual(state.count, 0)                  // misses > maxMisses -> dropped
    }

    func test_reMatch_resetsMisses() {
        var state = run([[face(50, 50)]])
        state = step(state, [])
        XCTAssertEqual(state[0].misses, 1)
        state = step(state, [face(50, 50)])
        XCTAssertEqual(state.count, 1)
        XCTAssertEqual(state[0].misses, 0) // re-detection clears the miss count
    }

    func test_keptFace_holdsItsRectWhileMissing() {
        // While a face is missing it stays frozen at its last smoothed rect (no drift).
        var state = run([[face(70, 80)]])
        let held = state[0].rect
        state = step(state, [])
        XCTAssertEqual(state[0].rect, held)
    }

    // MARK: identity stability

    func test_twoFaces_doNotSwapIdentities() {
        // Two named faces; next frame each moves slightly TOWARD the other but names are stable.
        // Each detection must follow its OWN name, not the nearer box.
        var state = step([], [face(0, 0, name: "Ada"), face(300, 0, name: "Grace")])
        state = step(state, [face(40, 0, name: "Ada"), face(260, 0, name: "Grace")])
        let ada = state.first { $0.name == "Ada" }
        let grace = state.first { $0.name == "Grace" }
        XCTAssertNotNil(ada); XCTAssertNotNil(grace)
        // They stay on their own tracks (Ada near the left, Grace near the right) — no swap.
        XCTAssertLessThan(ada!.rect.origin.x, grace!.rect.origin.x)
        XCTAssertLessThan(ada!.rect.origin.x, 100)        // Ada still well left of centre
        XCTAssertGreaterThan(grace!.rect.origin.x, 200)   // Grace still well right of centre
    }

    func test_sameName_tieBrokenByNearestCentre() {
        // Two unnamed (same empty name) faces; matching falls to nearest centre so each detection
        // tracks the box it's closest to, not an arbitrary one — they never collapse together.
        var state = step([], [face(0, 0, name: ""), face(300, 0, name: "")])
        state = step(state, [face(20, 0, name: ""), face(280, 0, name: "")])
        let xs = state.map(\.rect.origin.x).sorted()
        XCTAssertEqual(xs.count, 2)
        XCTAssertLessThan(xs[0], 150)    // the left track stayed left
        XCTAssertGreaterThan(xs[1], 150) // the right track stayed right
    }

    // MARK: rect components — all four are smoothed (none passes raw after priming)

    func test_allFourComponentsEase() {
        var state = step([], [face(0, 0, 40, 40)])
        state = step(state, [face(100, 200, 80, 120)])
        let r = state[0].rect
        XCTAssertGreaterThan(r.origin.x, 0);     XCTAssertLessThan(r.origin.x, 100)
        XCTAssertGreaterThan(r.origin.y, 0);     XCTAssertLessThan(r.origin.y, 200)
        XCTAssertGreaterThan(r.size.width, 40);  XCTAssertLessThan(r.size.width, 80)
        XCTAssertGreaterThan(r.size.height, 40); XCTAssertLessThan(r.size.height, 120)
    }

    // MARK: determinism — same inputs + same dt -> identical output

    func test_deterministicGivenFixedDt() {
        let frames = [[face(0, 0)], [face(50, 10)], [face(80, 40)], [face(80, 40)], [face(120, 90)]]
        let a = run(frames)
        let b = run(frames)
        XCTAssertEqual(a.count, b.count)
        XCTAssertEqual(a[0].rect, b[0].rect)   // bit-for-bit identical given the same dt sequence
        XCTAssertEqual(a[0], b[0])             // full state (incl. filter) is Equatable and matches
    }
}
