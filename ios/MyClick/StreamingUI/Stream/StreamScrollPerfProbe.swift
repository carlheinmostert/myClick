// TEMP grid-gesture perf probe (#608 / X59 measurement — REMOVE after the diagnosis lands).
//
// Answers one question: when the Stream grid stutters (dragging OR pinch-zooming), WHAT stalls each frame?
// For the life of a gesture it runs a CADisplayLink to catch dropped frames (hitches), and times the
// main-thread work that could block:
//   - handler : the per-tick gesture handler — `scrollViewDidScroll` for a scroll, `applyZoom` for a pinch.
//   - updateUIView : the representable's update WHILE the gesture is live (should be cheap during pinch —
//     it early-returns behind `gridPinchActive`; if it is NOT cheap, that guard isn't holding).
//   - prepare : `StreamGridLayout.prepare()` — the O(feed) frame recompute a pinch tick triggers via
//     `rungPosition.didSet -> invalidateLayout()`. The prime pinch suspect.
// On the gesture's end it appends ONE summary line (tagged [scroll] or [pinch]) to
// <AppSupport>/scroll-perf-diag.txt (pull via devicectl copy).
//
// Reading it (pinch line):
//   - hitches high + prepare max high  -> the O(feed) layout recompute per tick is the stall (bound/skip it).
//   - hitches high + prepare fast + updateUIView fast + handler fast -> the stall is SwiftUI cell RESIZE/
//     re-host as frames change (the cell chrome), not our callbacks.
//
// Dev-only. Gated on `#if DEBUG || MYCLICK_DEVELOPER`; MYCLICK_DEVELOPER ships in Release (ADR-0047), so this
// is present in the public build but only reachable via the runtime-hidden Developer surface — not compiled out.
// Low overhead: timestamp math + one file append per gesture.

#if DEBUG || MYCLICK_DEVELOPER
import UIKit
import QuartzCore

final class StreamScrollPerfProbe {
    static let shared = StreamScrollPerfProbe()

    private(set) var isActive = false
    private var kind = ""
    private var link: CADisplayLink?
    private var lastTS: CFTimeInterval = 0

    // Per-gesture accumulators (reset on begin).
    private var frames = 0
    private var hitches = 0            // frame gaps > 20 ms (a clear stutter below ~50 fps)
    private var maxGapMs = 0.0
    private var handlerN = 0, handlerMaxMs = 0.0, handlerSumMs = 0.0
    private var updateN = 0, updateMaxMs = 0.0, updateSumMs = 0.0
    private var prepareN = 0, prepareMaxMs = 0.0, prepareSumMs = 0.0

    /// Arm the probe for one gesture. AF99b — the Settings > Developer > Ticks "Stream gesture perf probe"
    /// switch is consulted HERE, at the only place a link is created, so OFF means no `CADisplayLink` is ever
    /// added to the main runloop rather than a per-frame callback that returns early. Live by construction: the
    /// switch is re-read at every gesture start, so a flip lands on the very next drag with no relaunch.
    /// `isActive` stays false while disarmed, which also collapses every `record*` call site to its existing
    /// `isActive ? … : nil` no-op and skips the end-of-gesture file append.
    func begin(_ kind: String) {
        guard AppSettings.storedTickStreamPerfProbe() else { return }
        reset()
        self.kind = kind
        isActive = true
        lastTS = 0
        let l = CADisplayLink(target: self, selector: #selector(onFrame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    func end() {
        guard isActive else { return }
        isActive = false
        link?.invalidate(); link = nil
        flush()
    }

    func recordHandler(ms: Double) { handlerN += 1; handlerSumMs += ms; handlerMaxMs = max(handlerMaxMs, ms) }
    func recordUpdate(ms: Double)  { updateN += 1;  updateSumMs += ms;  updateMaxMs = max(updateMaxMs, ms) }
    func recordPrepare(ms: Double) { prepareN += 1; prepareSumMs += ms; prepareMaxMs = max(prepareMaxMs, ms) }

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
        prepareN = 0; prepareMaxMs = 0; prepareSumMs = 0
    }

    private func flush() {
        guard frames > 3 else { return }   // ignore a trivial tap / micro-gesture
        let pct = frames > 0 ? Double(hitches) / Double(frames) * 100 : 0
        let hAvg = handlerN > 0 ? handlerSumMs / Double(handlerN) : 0
        let uAvg = updateN > 0 ? updateSumMs / Double(updateN) : 0
        let pAvg = prepareN > 0 ? prepareSumMs / Double(prepareN) : 0
        let line = String(
            format: "%@\t[%@] frames=%d hitches=%d(%.0f%%) maxGap=%.1fms | handler n=%d max=%.2f avg=%.2f | updateUIView n=%d max=%.2f avg=%.2f | prepare n=%d max=%.2f avg=%.2f",
            ISO8601DateFormatter().string(from: Date()), kind,
            frames, hitches, pct, maxGapMs,
            handlerN, handlerMaxMs, hAvg,
            updateN, updateMaxMs, uAvg,
            prepareN, prepareMaxMs, pAvg)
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
        // ADR-0005 scratch posture: NSFileProtectionComplete + backup exclusion, so this on-device perf
        // diagnostic never rides out to iCloud. Best-effort.
        try? FileProtection.protectExisting(url)
    }
}
#endif
