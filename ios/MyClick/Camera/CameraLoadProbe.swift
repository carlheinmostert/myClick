#if DEBUG
import SwiftUI
import AVFoundation
import CoreGraphics
import Foundation
import QuartzCore
import Darwin
import RecognitionKit

/// DEVICE-TRUTH LOAD PROBE for the live-viewfinder GPU/CPU/memory cost (the build-417 `cpu_resource` crash:
/// sustained 60% CPU over 150s with CoreImage -> IOGPU -> Metal stacks from BOTH the AVFCapture per-frame path
/// AND Vision face detection, while the footprint climbed 369MB -> 481MB, peak 693MB). A launch-arg-gated,
/// DEVICE-ONLY harness that exercises the REAL `CameraSession` AND the REAL live-detection pipeline — NOT the
/// SimRig, NOT a synthetic image — so the load can be measured on Carl's iPhone, the only place the saturation
/// reproduces. The simulator can't measure any of this (it has no camera; the real `AVCaptureSession` path
/// early-returns under the rig), so this probe is the only honest before/after on the continuous live cost.
///
/// WHAT IT DOES, on a real device under `-CameraLoadProbe`:
///   1. builds a real `CameraSession(position: .back)`, `configure()` + `start()` (real `AVCaptureSession`),
///   2. builds the REAL live-detection `FrameProcessor` (the SAME `DefaultRecognitionPipeline` + obscurer the
///      viewfinder runs) against the REAL enrolled roster, so detect -> embed -> match -> obscure costs are
///      production-true,
///   3. for ~`runSeconds` it runs the live viewfinder pipeline on the delegated frames — preview + detection,
///      NO captures (the crash reproduced during plain live use, so the probe deliberately fires no shutter),
///      driving the detector at WHATEVER cadence the app uses at this commit via the shared `LiveDetectionCadence`,
///   4. samples the process's cumulative CPU time (`task_info` TASK + live `thread_info` for unflushed threads)
///      and physical footprint (`MemoryProbe` phys_footprint) throughout,
///   5. writes a SMALL JSON of NUMBERS ONLY (never pixels / image content — privacy law) into Documents.
///
/// A HEALTHY result after the cuts: a much lower `avgCpuPercent` and `cpuSecondsUsed`, a lower `peakResidentMB`,
/// with `previewFramesProcessed` still high (the preview kept flowing) but `detectionsRun` far below the frame
/// count (detection is throttled, not the preview).
///
/// GATING. `#if DEBUG` + the `-CameraLoadProbe` launch argument, AND never under XCTest (the test host launches
/// the app and must not open the camera) — mirrors the `-CameraRapidFireProbe` / `-CameraFlipProbe` precedent.
/// Absent from release; dormant on every normal launch. The probe deliberately does NOT set any `SimRig` flag,
/// so `CameraSession` takes the real hardware path; it does nothing useful on a simulator and is device-only.
enum CameraLoadProbe {
    /// True when the device-truth load probe is requested AND we are not inside an XCTest run. Launch-arg gated
    /// (NOT a sim check — this MUST run on the real device), so it stays off in every normal launch and the suite.
    static var enabled: Bool {
        guard NSClassFromString("XCTestCase") == nil else { return false }
        return ProcessInfo.processInfo.arguments.contains("-CameraLoadProbe")
    }

    /// The fixed filename written into Documents, so the pull side knows exactly what to copy.
    static let filename = "camera-load-probe.json"

    /// One captured result of the probe run — numbers only, no image content. `Codable` so it serialises to JSON
    /// in one shot.
    struct Result: Codable {
        /// Wall-clock duration of the measured run window, in seconds.
        let wallSeconds: Double
        /// Cumulative process CPU time consumed across the run window, in seconds (user + system, all threads).
        /// This is the headline cost the `cpu_resource` warning scores against.
        let cpuSecondsUsed: Double
        /// `cpuSecondsUsed / wallSeconds * 100`, i.e. average percent of one core. >100 means multi-core load
        /// (the concurrent CoreImage / Vision / Neural-Engine work). The crash repro sat near 60.
        let avgCpuPercent: Double
        /// Peak physical footprint observed during the run, in binary MB (`task_vm_info.phys_footprint`, the exact
        /// metric Jetsam scores). The crash repro peaked at 693MB.
        let peakResidentMB: Double
        /// How many live preview frames the probe processed (delegate `didOutput` calls in the window). High is
        /// healthy — the preview kept flowing.
        let previewFramesProcessed: Int
        /// How many of those frames actually ran a detection pass. Equal to `previewFramesProcessed` before the
        /// throttle (every frame detected); far below it after (detection runs at the throttled cadence only).
        let detectionsRun: Int
        /// Mean wall time of one detection pass (detect -> embed -> match -> obscure), in milliseconds.
        let avgDetectionMs: Int
        let capturedAt: String
    }

    /// Write the result to Documents/camera-load-probe.json. Loud on failure (print) — a silent write failure
    /// would waste a whole device pull. Pretty-printed so the pulled file is human readable. Returns the URL (or nil).
    @discardableResult
    static func write(_ result: Result) -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            print("[CameraLoadProbe] no Documents directory — probe skipped")
            return nil
        }
        let url = docs.appendingPathComponent(filename)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(result)
            try FileProtection.writeProtected(data, to: url)
            print("[CameraLoadProbe] wrote probe result to \(url.path)")
            return url
        } catch {
            print("[CameraLoadProbe] failed to write probe result: \(error)")
            return nil
        }
    }
}

/// Cumulative process CPU time (user + system, ALL threads) in seconds. Sums the task-level counters (CPU time
/// already attributed to terminated threads) with the LIVE per-thread counters (CPU not yet flushed back to the
/// task), so a long-lived worker thread's time is never under-counted. Numbers only; passive reader — it allocates
/// a small fixed thread-list buffer it immediately deallocates and never mutates app state. DEBUG-only.
enum ProcessCPUProbe {
    /// Seconds of cumulative process CPU time, or `nil` if the Mach calls fail (stays honest — no fabricated zero).
    static func cpuSeconds() -> Double? {
        // Task-level basic info carries the CPU time of threads that have already terminated.
        var taskInfo = task_basic_info_data_t()
        var taskCount = mach_msg_type_number_t(MemoryLayout<task_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let taskResult = withUnsafeMutablePointer(to: &taskInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(taskCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO), $0, &taskCount)
            }
        }
        guard taskResult == KERN_SUCCESS else { return nil }
        var seconds = timeValueSeconds(taskInfo.user_time) + timeValueSeconds(taskInfo.system_time)

        // Live threads: their CPU time has NOT yet been folded into the task counters, so add each running
        // thread's user+system time. Without this, the busy camera / CoreImage worker threads would be
        // undercounted for the whole run (they never terminate during the window).
        var threadList: thread_act_array_t?
        var threadCount = mach_msg_type_number_t(0)
        guard task_threads(mach_task_self_, &threadList, &threadCount) == KERN_SUCCESS,
              let threads = threadList else { return seconds }
        defer {
            // Release the kernel-allocated thread-port array (drop each send right, then free the array) — never
            // leak it; the probe must not itself perturb the footprint it measures.
            for i in 0..<Int(threadCount) { mach_port_deallocate(mach_task_self_, threads[i]) }
            vm_deallocate(mach_task_self_,
                          vm_address_t(UInt(bitPattern: threads)),
                          vm_size_t(Int(threadCount) * MemoryLayout<thread_t>.size))
        }
        // THREAD_BASIC_INFO_COUNT is a C macro not surfaced to Swift; derive the element count from the struct
        // size exactly as the task_info call above does.
        let threadInfoCount = mach_msg_type_number_t(
            MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        for i in 0..<Int(threadCount) {
            var info = thread_basic_info_data_t()
            var count = threadInfoCount
            let r = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
                }
            }
            guard r == KERN_SUCCESS else { continue }
            // basic info's user/system time IS the thread's own consumed CPU; a flagged-idle thread simply has
            // little. Add unconditionally.
            seconds += timeValueSeconds(info.user_time) + timeValueSeconds(info.system_time)
        }
        return seconds
    }

    /// Convert a Mach `time_value_t` (seconds + microseconds) to fractional seconds.
    private static func timeValueSeconds(_ t: time_value_t) -> Double {
        Double(t.seconds) + Double(t.microseconds) / 1_000_000.0
    }
}

/// The SwiftUI host mounted at the app root under `-CameraLoadProbe` (see `MyClickApp`). It owns the real
/// `CameraSession` AND the real live `FrameProcessor`, drives the timed live run on appear, shows a one-line
/// readout, and writes the JSON when done. Device-only: on a simulator the real session never attaches an input,
/// so the readout reports the failure rather than a successful probe.
struct CameraLoadProbeHarness: View {
    @StateObject private var driver = CameraLoadProbeDriver()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Text("Camera Load Probe")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(driver.readout)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding()
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("cameraLoadProbe.readout")
            }
            .padding()
        }
        .onAppear { driver.run() }
    }
}

/// Drives the timed live-pipeline run off the real `CameraSession` + the real `FrameProcessor`. An
/// `ObservableObject` so the readout updates live. Acts as the camera delegate so each delivered frame runs the
/// SAME detect -> embed -> match -> obscure work the viewfinder runs (via `FrameProcessor.process`), at the
/// cadence the app uses at this commit. The probe fires NO captures — the crash reproduced under plain live use.
final class CameraLoadProbeDriver: NSObject, ObservableObject, CameraSessionDelegate {
    @Published var readout = "starting…"

    private let camera = CameraSession(position: .back)
    /// The REAL live-detection pipeline: the same `DefaultRecognitionPipeline` (Vision detect + MobileFaceNet
    /// embed + matcher) and the same fast ellipse obscurer the viewfinder composes, at the calibrated threshold.
    /// Built once so the per-frame cost is production-true.
    private let processor = FrameProcessor(
        pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold),
        obscurer: EllipseObscurer())
    /// The REAL enrolled roster, snapshotted once, so the embed -> match step runs against real templates exactly
    /// as production would (an empty roster would under-count the match cost and over-blur). Numbers only flow out.
    private let roster: [EnrolledPerson]

    /// How long the measured window runs. ~20s is long enough for the CPU average and the footprint peak to settle
    /// into the sustained-load regime the `cpu_resource` warning scores, without an excessive device pull wait.
    private let runSeconds: TimeInterval = 20.0
    /// How long to wait for the FIRST live frame before starting the window regardless (a missing first frame is
    /// itself recorded as a failed run). Mirrors the other probes' wait.
    private let firstFrameWaitSeconds: TimeInterval = 3.0
    /// How often the driver samples the footprint during the window (CPU is a cumulative delta read at close).
    private let sampleIntervalSeconds: TimeInterval = 0.5

    // Counts + timings, touched ONLY under `countsLock`: frames land on the camera background queue while the
    // staging timers read the snapshots on the main thread.
    private let countsLock = NSLock()
    private var previewFramesProcessed = 0
    private var detectionsRun = 0
    private var detectionMsTotal = 0.0
    /// The shared cadence gate — drives detection at the SAME ~4fps (250ms) rate the SHIPPED viewfinder runs (kept in
    /// lock-step with `ViewfinderModel.liveDetectionInterval`, the same `1.0 / 4.0` literal), so the probe
    /// measures the SAME throttled cost the viewfinder now pays. On the c5a0ea7 BASELINE build (throttle not
    /// yet wired) the probe constructed `LiveDetectionCadence()` (every frame) to measure the pre-throttle
    /// cost; this build matches the post-throttle viewfinder. Confined to the camera queue.
    private var cadence = LiveDetectionCadence(minInterval: 1.0 / 4.0)

    private var windowOpen = false
    private var windowStart: CFTimeInterval = 0
    private var cpuStart: Double = 0
    private var peakFootprintMB: Double = 0
    private var finished = false

    override init() {
        // Snapshot the real roster once on the main thread before the camera queue starts reading it.
        // This DEBUG-probe construction is a pure warm READ — safe post-DP3, where the destructive §4.8
        // reconcile is launch-scoped on the shared store, never a construction side effect.
        self.roster = RosterStore.production().all()
        super.init()
    }

    func run() {
        camera.delegate = self
        camera.configure()
        camera.start()
        readout = "configured (back); waiting up to \(Int(firstFrameWaitSeconds))s for the first frame…"
        // Start the measured window after the first-frame wait, whether or not a frame arrived (a missing first
        // frame is itself the device-truth signal of a failed input).
        DispatchQueue.main.asyncAfter(deadline: .now() + firstFrameWaitSeconds) { [weak self] in
            self?.startWindow()
        }
    }

    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // On the camera background (serial) queue. Run the live pipeline at the app's cadence and record the cost.
        countsLock.lock()
        let measuring = windowOpen
        countsLock.unlock()
        guard measuring else { return }

        // Decide whether this frame detects (cadence gate) — the SAME decision the viewfinder makes.
        let shouldDetect = cadence.shouldDetect(at: CACurrentMediaTime())
        if shouldDetect {
            let t0 = CACurrentMediaTime()
            _ = processor.process(frame, roster: roster)   // the real detect -> embed -> match -> obscure pass
            let ms = (CACurrentMediaTime() - t0) * 1000
            countsLock.lock()
            previewFramesProcessed += 1
            detectionsRun += 1
            detectionMsTotal += ms
            countsLock.unlock()
        } else {
            // Preview-only frame (post-throttle): no detection. The viewfinder still pays a decode for the display,
            // but that decode already happened in `CameraSession` before this delegate call, so the probe counts
            // the frame as processed without re-running detection.
            countsLock.lock()
            previewFramesProcessed += 1
            countsLock.unlock()
        }
    }

    func cameraSessionDidFailInput(_ s: CameraSession) {
        DispatchQueue.main.async { [weak self] in
            self?.readout = "INPUT FAILED — no camera (expected on a simulator; run on device)"
        }
    }

    /// Open the measured window: snapshot the CPU baseline + footprint, then schedule periodic samples and the close.
    private func startWindow() {
        guard !finished else { return }
        cpuStart = ProcessCPUProbe.cpuSeconds() ?? 0
        windowStart = CACurrentMediaTime()
        peakFootprintMB = MemoryProbe.physFootprintMB() ?? 0
        countsLock.lock(); windowOpen = true; countsLock.unlock()
        readout = "measuring \(Int(runSeconds))s of live preview + detection…"
        scheduleSample()
        DispatchQueue.main.asyncAfter(deadline: .now() + runSeconds) { [weak self] in self?.finish() }
    }

    /// Periodic footprint sampler (CPU is read as a cumulative delta at close, so only the peak footprint needs
    /// active sampling). Re-arms itself until the window closes.
    private func scheduleSample() {
        DispatchQueue.main.asyncAfter(deadline: .now() + sampleIntervalSeconds) { [weak self] in
            guard let self, !self.finished else { return }
            if let mb = MemoryProbe.physFootprintMB(), mb > self.peakFootprintMB { self.peakFootprintMB = mb }
            self.scheduleSample()
        }
    }

    /// Close the window, compute the numbers-only result, write it, and stop the session.
    private func finish() {
        guard !finished else { return }
        finished = true
        countsLock.lock()
        windowOpen = false
        let frames = previewFramesProcessed
        let detections = detectionsRun
        let detMsTotal = detectionMsTotal
        countsLock.unlock()

        if let mb = MemoryProbe.physFootprintMB(), mb > peakFootprintMB { peakFootprintMB = mb }
        let wall = CACurrentMediaTime() - windowStart
        let cpuNow = ProcessCPUProbe.cpuSeconds() ?? cpuStart
        let cpuUsed = max(0, cpuNow - cpuStart)
        let avgPercent = wall > 0 ? (cpuUsed / wall) * 100 : 0
        let avgDetMs = detections > 0 ? Int(detMsTotal / Double(detections)) : 0

        let result = CameraLoadProbe.Result(
            wallSeconds: (wall * 1000).rounded() / 1000,
            cpuSecondsUsed: (cpuUsed * 1000).rounded() / 1000,
            avgCpuPercent: (avgPercent * 10).rounded() / 10,
            peakResidentMB: (peakFootprintMB * 10).rounded() / 10,
            previewFramesProcessed: frames,
            detectionsRun: detections,
            avgDetectionMs: avgDetMs,
            capturedAt: ISO8601DateFormatter().string(from: Date())
        )
        CameraLoadProbe.write(result)
        camera.stop()
        readout = "done — cpu=\(result.avgCpuPercent)% over \(result.wallSeconds)s "
            + "(\(result.cpuSecondsUsed)s CPU)\n"
            + "peakMem=\(result.peakResidentMB)MB, frames=\(result.previewFramesProcessed), "
            + "detections=\(result.detectionsRun), avgDetect=\(result.avgDetectionMs)ms\n"
            + "wrote \(CameraLoadProbe.filename)"
    }
}
#endif
