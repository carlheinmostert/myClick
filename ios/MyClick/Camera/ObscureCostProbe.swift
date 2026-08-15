// PERMANENT dev instrument: the live viewfinder's per-frame obscure cost, kept readable.
//
// This is not a diagnosis-and-remove probe (contrast the header on `StreamScrollPerfProbe`): its job
// is to keep the camera sample-buffer queue's obscure cost READABLE for the life of the app — the
// before-measurement for any candidate optimisation of the live obscure path (e.g. G7, the undecided
// MaskCanvas memoisation) and the AFTER-measurement that proves such a change did what it claimed.
// Carl's ruling 2026-08-15: permanent, heapCopy in scope, default OFF.
//
// WHAT IT MEASURES. `ViewfinderModel.cameraSession(_:didOutput:)` runs synchronously on the camera's
// serial sample-buffer queue; everything timed here happens on that queue, inside one delegate call:
//   - frame       : the whole delegate body (defer-scoped at the top, so early returns are covered).
//   - obscureOnly : `processor.obscureOnly` — the pure CoreImage composite (the suspend arm and the
//                   preview-only arm; no ML).
//   - full        : `processor.process` — the ~4 Hz detect -> embed -> match -> obscure pass.
//   - canvas      : `MaskCanvas.black(extent:)` — the full-frame CPU bitmap the live `EllipseObscurer`
//                   builds once per nonempty-box frame (an empty box set early-returns and no canvas runs).
//   - heapCopy    : `cpuBackedCopy` — the SECOND full-frame CPU bitmap on the same frame (the
//                   burst-memory fix's GPU->heap copy).
//
// THREAD-IDENTITY ARMING — the correctness core. `MaskCanvas.black` and `cpuBackedCopy` are shared
// with the capture / render / Mode B paths on OTHER queues. `beginFrame` records the thread of the
// currently-open frame scope; the canvas/heapCopy recorders are no-ops unless called on that same
// thread while the scope is open, so a concurrent video render can never pollute the live window.
// The armed check happens BEFORE any clock reading, so a foreign-path call costs one lock + compare.
// All accumulator mutation happens on the camera queue (the only place a frame scope opens).
//
// ARMING. Settings > Developer > Ticks > "Viewfinder obscure cost probe" is re-read at every frame
// begin (the `StreamScrollPerfProbe` idiom: consult the switch at the only place work is scheduled),
// so OFF means no clock reads, no accumulation and no file I/O — and a flip lands on the next frame
// with no relaunch. DEFAULT OFF: a deliberate deviation from the ticks convention (see the
// `tickObscureCostProbeDefault` definition site) — armed, this writes a diag line for every ~5 s of
// open camera, which is not an acceptable resident cost on TestFlight phones.
//
// OUTPUT. One summary line per window — 5 s or 128 frames, whichever comes first — appended to
// <ApplicationSupport>/viewfinder-obscure-diag.txt (single producer; its own file, never shared with
// another diag), plus a final flush when the camera stops. Hard cap: 40 lines per app run. The line
// is formatted OFF the measured queue (a snapshot is handed to a utility-QoS queue; the camera queue
// never does I/O). Ratios are sum-over-sum within the window, never mean-over-mean (the
// `queueBusyPct` lesson: divide milliseconds by milliseconds measured over the same span).
// `firstFrameMs` is held out of the maxima (the `CaptureFrameTimings.previewFirstMs` precedent: a
// one-off that is always the largest sample would mask every real stall).
//
// Gated on `#if DEBUG || MYCLICK_DEVELOPER`; MYCLICK_DEVELOPER ships in Release (ADR-0047), so the
// probe is present in the public build but disarmed unless the runtime-hidden Ticks switch is on.

#if DEBUG || MYCLICK_DEVELOPER
import CoreGraphics
import Foundation
import QuartzCore

final class ObscureCostProbe: @unchecked Sendable {
    static let shared = ObscureCostProbe()

    // MARK: - Window model (pure value type — unit-testable without a camera)

    /// One bucket's n / sum / max in milliseconds.
    struct Stat: Equatable {
        var n = 0
        var sumMs = 0.0
        var maxMs = 0.0

        /// Record one sample. `excludedFromMax` implements the firstFrame rule: the sample still
        /// counts toward n/sum (it is real elapsed work) but can never own the window's maximum.
        mutating func record(_ ms: Double, excludedFromMax: Bool = false) {
            n += 1
            sumMs += ms
            if !excludedFromMax { maxMs = max(maxMs, ms) }
        }
    }

    /// One flush window's accumulators — snapshotted under the lock, formatted off the camera queue.
    struct Window: Equatable {
        var frame = Stat()
        var obscureOnly = Stat()
        var full = Stat()
        var canvas = Stat()
        var heapCopy = Stat()
        var boxedFrames = 0
        var maxBoxWidth = 0.0
        var srcWidth = 0
        var srcHeight = 0
        var styleToken = ""
        var firstFrameMs: Double?
        /// Filled at snapshot time (elapsed since the window opened). Zero until then.
        var windowSeconds = 0.0
    }

    // MARK: - State (all guarded by `lock` — the `ObscureStageTimings` reasoning: the recorders are
    // called across the CoreImage helpers' many callers, and three uncontended lock acquisitions per
    // frame are unmeasurable against a full-frame obscure)

    private let lock = NSLock()
    private var window = Window()
    private var windowStart: CFTimeInterval = 0        // 0 = no window open
    private var frameOpen = false
    private var frameThread: Thread?
    private var frameStart: CFTimeInterval = 0
    /// Per camera-open: has the first frame been consumed into `firstFrameMs` yet? Reset only on
    /// camera stop / disarm, NOT per window — "first" means first after the camera came up.
    private var firstFrameSeen = false
    /// Hard cap on appended lines per app run (never resets while the process lives).
    private var linesWritten = 0

    private static let maxLinesPerRun = 40
    private static let windowSpanSeconds: CFTimeInterval = 5
    private static let windowSpanFrames = 128

    // MARK: - Frame scope (camera queue only)

    /// Open the per-frame scope at the top of the camera delegate. Re-reads the Ticks switch every
    /// call (OFF = no clock reading, no accumulation — the only cost is this check). `style` is an
    /// escaping-free closure evaluated at most once per window, and only while armed.
    func beginFrame(width: Int, height: Int, boxes: [CGRect], style: () -> String) {
        guard AppSettings.storedTickObscureCostProbe() else {
            // Disarmed mid-session: drop any partial window rather than writing a torn one, and clear
            // the first-frame mark so a later re-arm measures its own warm-up.
            lock.lock()
            if frameOpen || windowStart != 0 || firstFrameSeen { resetLocked() }
            lock.unlock()
            return
        }
        // Style is captured once per window; find out whether this window still needs it WITHOUT
        // holding the lock across the (caller-supplied) closure.
        lock.lock()
        let needsStyle = window.styleToken.isEmpty
        lock.unlock()
        let token: String? = needsStyle ? style() : nil

        let now = CACurrentMediaTime()
        lock.lock()
        if windowStart == 0 { windowStart = now }
        if window.styleToken.isEmpty, let token { window.styleToken = token }
        window.srcWidth = width
        window.srcHeight = height
        if !boxes.isEmpty {
            window.boxedFrames += 1
            if let widest = boxes.lazy.map({ Double($0.width) }).max() {
                window.maxBoxWidth = max(window.maxBoxWidth, widest)
            }
        }
        frameOpen = true
        frameThread = Thread.current
        frameStart = now
        lock.unlock()
    }

    /// Close the per-frame scope (called from a `defer`, so it also runs on the disarmed path where
    /// no scope was opened — that case is a locked no-op). Flushes when the window boundary is hit.
    func endFrame() {
        lock.lock()
        guard frameOpen, frameThread === Thread.current else {
            frameOpen = false
            frameThread = nil
            lock.unlock()
            return
        }
        let now = CACurrentMediaTime()
        let ms = (now - frameStart) * 1000
        if firstFrameSeen {
            window.frame.record(ms)
        } else {
            firstFrameSeen = true
            window.firstFrameMs = ms
            window.frame.record(ms, excludedFromMax: true)
        }
        frameOpen = false
        frameThread = nil

        var flushed: Window?
        if window.frame.n >= Self.windowSpanFrames || (now - windowStart) >= Self.windowSpanSeconds {
            flushed = snapshotAndResetWindowLocked(now: now)
        }
        lock.unlock()
        if let flushed { appendOffQueue(flushed) }
    }

    // MARK: - Sub-buckets

    /// Start a timing bracket for any sub-stage, or nil when no frame scope is open ON THIS THREAD.
    /// The armed check comes BEFORE any clock reading: a call from the capture / render / Mode B
    /// paths (other queues), or with the probe off, costs one lock + compare and reads no clock.
    func stageStartIfArmed() -> CFTimeInterval? {
        lock.lock()
        let armed = frameOpen && frameThread === Thread.current
        lock.unlock()
        return armed ? CACurrentMediaTime() : nil
    }

    func recordObscureOnly(startedAt start: CFTimeInterval?) { record(\.obscureOnly, start) }
    func recordFull(startedAt start: CFTimeInterval?)        { record(\.full, start) }
    func recordCanvas(startedAt start: CFTimeInterval?)      { record(\.canvas, start) }
    func recordHeapCopy(startedAt start: CFTimeInterval?)    { record(\.heapCopy, start) }

    private func record(_ bucket: WritableKeyPath<Window, Stat>, _ start: CFTimeInterval?) {
        guard let start else { return }   // never armed — no clock reading either
        let ms = (CACurrentMediaTime() - start) * 1000
        lock.lock()
        // Re-verify the scope: the bracket is synchronous inside the frame body, so this holds by
        // construction — the check is defensive, so a misuse can only drop a sample, never mix windows.
        if frameOpen, frameThread === Thread.current {
            window[keyPath: bucket].record(ms)
        }
        lock.unlock()
    }

    // MARK: - Session close

    /// Final flush on camera stop: write whatever partial window exists and reset the per-open
    /// first-frame mark, so the next camera open measures its own first frame.
    func noteCameraStopped() {
        lock.lock()
        var flushed: Window?
        if window.frame.n > 0 {
            flushed = snapshotAndResetWindowLocked(now: CACurrentMediaTime())
        }
        resetLocked()
        lock.unlock()
        if let flushed { appendOffQueue(flushed) }
    }

    // MARK: - Locked helpers

    /// Must hold `lock`. Returns the finished window (with its span filled in) if the line cap
    /// allows another append, and opens a fresh window either way.
    private func snapshotAndResetWindowLocked(now: CFTimeInterval) -> Window? {
        var out: Window?
        if linesWritten < Self.maxLinesPerRun {
            linesWritten += 1
            var snap = window
            snap.windowSeconds = windowStart > 0 ? max(0, now - windowStart) : 0
            out = snap
        }
        window = Window()
        windowStart = 0
        return out
    }

    /// Must hold `lock`. Full reset (disarm / camera stop) — drops any open scope and partial window.
    private func resetLocked() {
        window = Window()
        windowStart = 0
        frameOpen = false
        frameThread = nil
        firstFrameSeen = false
    }

    // MARK: - Line format (PURE STATIC — unit-testable without a camera)

    /// One summary line, fixed field order. Derived figures print `n/a` rather than NaN/Inf when the
    /// window cannot support them: a zero-span window has no fps, an n=0 bucket has no mean/max, and
    /// `boxedFrames=0` means the canvas NEVER RAN — its ratios read `n/a` (no measurement), never a
    /// `0.0` that would claim the canvas is free. All decimals via `String(format:)`'s C locale, so
    /// the separator is a dot on every device (the `VideoRenderWorker` diag-locale lesson).
    static func diagLine(for w: Window) -> String {
        let fps = w.windowSeconds > 0
            ? String(format: "%.1f", Double(w.frame.n) / w.windowSeconds) : "n/a"
        let style = w.styleToken.isEmpty ? "n/a" : w.styleToken
        let maxBoxW = w.boxedFrames > 0 ? String(format: "%.0f", w.maxBoxWidth) : "n/a"
        // Sum-over-sum ratios, and only when the canvas actually ran (n > 0) over a nonzero base.
        let obscureSumMs = w.obscureOnly.sumMs + w.full.sumMs
        let pctOfFrame = (w.canvas.n > 0 && w.frame.sumMs > 0)
            ? String(format: "%.1f", w.canvas.sumMs / w.frame.sumMs * 100) : "n/a"
        let pctOfObscure = (w.canvas.n > 0 && obscureSumMs > 0)
            ? String(format: "%.1f", w.canvas.sumMs / obscureSumMs * 100) : "n/a"
        let firstFrame = w.firstFrameMs.map { String(format: "%.2f", $0) } ?? "n/a"
        return "viewfinder-obscure:"
            + String(format: " win=%.1f", w.windowSeconds)
            + " frames=\(w.frame.n)"
            + " fps=\(fps)"
            + " src=\(w.srcWidth)x\(w.srcHeight)"
            + " style=\(style)"
            + " boxedFrames=\(w.boxedFrames)"
            + " maxBoxW=\(maxBoxW)"
            + " " + statField("frame", w.frame)
            + " | " + statField("obscureOnly", w.obscureOnly)
            + " | " + statField("full", w.full)
            + " | " + statField("canvas", w.canvas)
            + " | " + statField("heapCopy", w.heapCopy)
            + " canvasPctOfFrame=\(pctOfFrame)"
            + " canvasPctOfObscure=\(pctOfObscure)"
            + " firstFrameMs=\(firstFrame)"
    }

    /// `<name> n/sum/mean/max` — an n=0 bucket prints `0/0.0/n/a/n/a` (no measurement, not zero cost).
    private static func statField(_ name: String, _ s: Stat) -> String {
        guard s.n > 0 else { return "\(name) 0/0.0/n/a/n/a" }
        return String(format: "%@ %d/%.1f/%.2f/%.2f", name, s.n, s.sumMs, s.sumMs / Double(s.n), s.maxMs)
    }

    // MARK: - File append (utility queue — never I/O on the measured queue)

    /// ISO-8601 UTC with an explicit POSIX locale and fixed format, so two phones in two regions
    /// produce lines that sort and diff against each other (the `VideoRenderWorker` stamp form).
    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f
    }()

    private func appendOffQueue(_ snapshot: Window) {
        DispatchQueue.global(qos: .utility).async {
            let line = Self.timestampFormatter.string(from: Date()) + "\t" + Self.diagLine(for: snapshot) + "\n"
            guard let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                                     in: .userDomainMask).first else { return }
            let url = dir.appendingPathComponent("viewfinder-obscure-diag.txt")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                if let d = line.data(using: .utf8) { try? h.write(contentsOf: d) }
            } else {
                try? line.data(using: .utf8)?.write(to: url)
            }
            // ADR-0005 scratch posture (the `StreamScrollPerfProbe` form): NSFileProtectionComplete +
            // backup exclusion, so this on-device diagnostic never rides out to iCloud. Best-effort.
            try? FileProtection.protectExisting(url)
        }
    }

    // MARK: - Test hooks

    /// Locked copy of the in-flight window, so tests can assert on accumulation without a flush.
    func windowForTesting() -> Window {
        lock.lock(); defer { lock.unlock() }
        return window
    }
}
#endif
