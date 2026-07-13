// TEMP scroll-perf probe (#608 measurement — REMOVE after the diagnosis lands).
//
// Answers one question: when the Stream grid stutters under a slow finger, WHAT is stalling each frame?
// It runs a CADisplayLink for the life of a scroll gesture to catch dropped frames (hitches), and times the two
// main-thread callbacks that could plausibly block: the scroll handler (`scrollViewDidScroll`) and the
// representable's `updateUIView` WHILE scrolling (which move #1 should have quieted). On the gesture's end it
// appends ONE summary line to <AppSupport>/scroll-perf-diag.txt (pull via devicectl copy).
//
// Reading it:
//   - hitches high  + updateUIView n high        -> the representable still churns during scroll (our fault).
//   - hitches high  + updateUIView n≈0 + handler fast -> the stall is in SwiftUI cell hosting / CA render, not
//                                                        our callbacks (the cell chrome / backdrop suspect).
//   - handler max high                            -> the scroll handler itself (publishAutoTrack) is the cost.
//
// Dev-only (compiled out of release). Low overhead: timestamp math + one file append per gesture.

#if DEBUG || MYCLICK_DEVELOPER
import UIKit
import QuartzCore

final class StreamScrollPerfProbe {
    static let shared = StreamScrollPerfProbe()

    private(set) var isScrolling = false
    private var link: CADisplayLink?
    private var lastTS: CFTimeInterval = 0

    // Per-gesture accumulators (reset on beginScroll).
    private var frames = 0
    private var hitches = 0            // frame gaps > 20 ms (a clear stutter below ~50 fps)
    private var maxGapMs = 0.0
    private var handlerN = 0, handlerMaxMs = 0.0, handlerSumMs = 0.0
    private var updateN = 0, updateMaxMs = 0.0, updateSumMs = 0.0

    func beginScroll() {
        reset()
        isScrolling = true
        lastTS = 0
        let l = CADisplayLink(target: self, selector: #selector(onFrame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    func endScroll() {
        guard isScrolling else { return }
        isScrolling = false
        link?.invalidate(); link = nil
        flush()
    }

    /// Time spent in `scrollViewDidScroll` this frame (call via a `defer`, only while scrolling).
    func recordHandler(ms: Double) {
        handlerN += 1; handlerSumMs += ms; handlerMaxMs = max(handlerMaxMs, ms)
    }

    /// Time spent in the representable's `updateUIView` — recorded ONLY when it fired during a scroll.
    func recordUpdate(ms: Double) {
        updateN += 1; updateSumMs += ms; updateMaxMs = max(updateMaxMs, ms)
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        if lastTS > 0 {
            let gapMs = (now - lastTS) * 1000
            frames += 1
            maxGapMs = max(maxGapMs, gapMs)
            if gapMs > 20 { hitches += 1 }
        }
        lastTS = now
    }

    private func reset() {
        frames = 0; hitches = 0; maxGapMs = 0
        handlerN = 0; handlerMaxMs = 0; handlerSumMs = 0
        updateN = 0; updateMaxMs = 0; updateSumMs = 0
    }

    private func flush() {
        guard frames > 3 else { return }   // ignore a trivial tap / micro-drag
        let pct = frames > 0 ? Double(hitches) / Double(frames) * 100 : 0
        let hAvg = handlerN > 0 ? handlerSumMs / Double(handlerN) : 0
        let uAvg = updateN > 0 ? updateSumMs / Double(updateN) : 0
        let line = String(
            format: "%@\tframes=%d hitches=%d(%.0f%%) maxGap=%.1fms | handler n=%d max=%.2f avg=%.2f | updateUIView-during-scroll n=%d max=%.2f avg=%.2f",
            ISO8601DateFormatter().string(from: Date()),
            frames, hitches, pct, maxGapMs,
            handlerN, handlerMaxMs, hAvg,
            updateN, updateMaxMs, uAvg)
        append(line)
    }

    private func append(_ line: String) {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("scroll-perf-diag.txt")
        let stamped = line + "\n"
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            if let d = stamped.data(using: .utf8) { try? h.write(contentsOf: d) }
        } else {
            try? stamped.data(using: .utf8)?.write(to: url)
        }
    }
}
#endif
