#if DEBUG
import SwiftUI
import AVFoundation
import CoreGraphics
import Foundation
import QuartzCore

/// DEVICE-TRUTH PROBE for the rapid-fire shutter-jam fix (capture-queue split + `.speed` quality). A launch-arg-gated,
/// DEVICE-ONLY harness that exercises the REAL `CameraSession` — NOT the SimRig — so the fix can be verified on Carl's
/// iPhone 17 Pro, the only place the freeze ever reproduced. The bug: on the proven `.photo` + `AVCapturePhotoOutput`
/// path, rapid shutter presses FROZE the live preview and the photos fired LATE, capturing the scene AFTER the user
/// moved. Two causes — (1) ONE shared serial queue both delivered the preview frames AND dispatched `capturePhoto`,
/// so captures sat behind preview-frame work and vice versa, backing up and draining late; (2) `.balanced` quality
/// ran Apple's heavy multi-frame merge, which briefly commandeers the sensor/ISP and hitched the preview during each
/// capture. The fix put `capturePhoto` on its own `captureQueue` (preview frames keep flowing on the original queue),
/// guarded the `photoCompletions` map with an `NSLock` (the delegate lands on AVFoundation's own queue), and switched
/// the still to `.speed`. The simulator can't confirm any of this (it has no camera; the real path early-returns
/// under the rig), so this probe closes that gap on real hardware.
///
/// WHAT IT DOES, on a real device under `-CameraRapidFireProbe`:
///   1. builds a real `CameraSession(position: .back)`, `configure()` + `start()` (real `AVCaptureSession`),
///   2. waits up to ~3s for the FIRST live delegate frame,
///   3. fires N=8 `capturePhoto` calls about 120ms apart, while COUNTING how many live video-data-output delegate
///      frames arrive during the burst window (the probe IS the camera delegate, so it counts `cameraSession(_:didOutput:)`
///      calls between the first trigger and the last completion / drain),
///   4. records each capture's trigger->completion latency,
///   5. after the burst + a short drain, writes a SMALL JSON of NUMBERS ONLY (never pixels / image content — privacy
///      law) into the app's Documents.
///
/// A HEALTHY result proves the fix: `capturesCompleted == capturesRequested` (all 8 returned), a LOW `avgCaptureLatencyMs`
/// (the captures returned promptly, not backed up), and a HIGH `videoFramesDuringBurst` (the preview kept flowing during
/// the burst rather than freezing). See the constants below for the exact target band.
///
/// GATING. `#if DEBUG` + the `-CameraRapidFireProbe` launch argument, AND never under XCTest (the test host launches
/// the app and must not open the camera) — mirrors the `-CameraFlipProbe` / `-LoupeDiagnostic` precedent. Absent from
/// release; dormant on every normal launch. The probe deliberately does NOT set any `SimRig` flag, so `CameraSession`
/// takes the real hardware path; it does nothing useful on a simulator and is intended for the device only.
enum CameraRapidFireProbe {
    /// True when the device-truth rapid-fire probe is requested AND we are not inside an XCTest run. Launch-arg gated
    /// (NOT a sim check — this MUST run on the real device), so it stays off in every normal launch and the suite.
    static var enabled: Bool {
        guard NSClassFromString("XCTestCase") == nil else { return false }
        return ProcessInfo.processInfo.arguments.contains("-CameraRapidFireProbe")
    }

    /// The fixed filename written into Documents, so the pull side knows exactly what to copy.
    static let filename = "camera-rapidfire-probe.json"

    /// One captured result of the probe run — numbers and small flags only, no image content. `Codable` so it
    /// serialises to JSON in one shot.
    struct Result: Codable {
        /// How many `capturePhoto` calls the probe fired (the burst size, N).
        let capturesRequested: Int
        /// How many of those captures returned a completion before the drain window closed. Healthy == requested.
        let capturesCompleted: Int
        /// Mean trigger->completion latency across the completed captures, in milliseconds. Healthy is low.
        let avgCaptureLatencyMs: Int
        /// Worst trigger->completion latency across the completed captures, in milliseconds.
        let maxCaptureLatencyMs: Int
        /// How many live video-data-output delegate frames arrived during the burst window. Healthy is high — the
        /// preview kept flowing while the burst fired (NOT frozen).
        let videoFramesDuringBurst: Int
        /// Wall-clock duration of the burst window (first trigger -> drain close), in milliseconds.
        let burstDurationMs: Int
        /// The capture session is still running at the end of the probe.
        let sessionRunning: Bool
        let capturedAt: String
    }

    /// Write the result to Documents/camera-rapidfire-probe.json. Loud on failure (print) — a silent write failure
    /// would waste a whole device pull. Pretty-printed so the pulled file is human readable. Returns the URL (or nil).
    @discardableResult
    static func write(_ result: Result) -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            print("[CameraRapidFireProbe] no Documents directory — probe skipped")
            return nil
        }
        let url = docs.appendingPathComponent(filename)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(result)
            try FileProtection.writeProtected(data, to: url)
            print("[CameraRapidFireProbe] wrote probe result to \(url.path)")
            return url
        } catch {
            print("[CameraRapidFireProbe] failed to write probe result: \(error)")
            return nil
        }
    }
}

/// The SwiftUI host mounted at the app root under `-CameraRapidFireProbe` (see `MyClickApp`). It owns the real
/// `CameraSession`, drives the rapid-fire burst on appear, shows a one-line readout, and writes the JSON when done.
/// Device-only: on a simulator the real session never attaches an input, so the readout reports the failure rather
/// than a successful probe.
struct CameraRapidFireProbeHarness: View {
    @StateObject private var driver = CameraRapidFireProbeDriver()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Text("Camera Rapid-Fire Probe")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(driver.readout)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding()
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("cameraRapidFireProbe.readout")
            }
            .padding()
        }
        .onAppear { driver.run() }
    }
}

/// Drives the rapid-fire burst off the real `CameraSession`. An `ObservableObject` so the readout updates live.
/// Acts as the camera delegate to (a) learn when the first live frame arrives and (b) COUNT the live frames that keep
/// flowing during the burst — the device-truth signal that the preview is not frozen. The sequence is staged on the
/// main thread with fixed windows so the probe ALWAYS completes and ALWAYS writes a result, even if no frame ever
/// arrives (that itself is the device-truth signal a freeze would produce).
final class CameraRapidFireProbeDriver: NSObject, ObservableObject, CameraSessionDelegate {
    @Published var readout = "starting…"

    private let camera = CameraSession(position: .back)

    /// The burst size, N. Eight presses about `pressIntervalSeconds` apart approximate a real rapid-fire tap.
    private let burstCount = 8
    /// The gap between successive `capturePhoto` triggers — about 120ms, a brisk human rapid-fire cadence.
    private let pressIntervalSeconds: TimeInterval = 0.12
    /// How long to wait for the FIRST live frame before firing the burst regardless (a missing first frame is itself
    /// recorded). Mirrors the flip probe's wait.
    private let firstFrameWaitSeconds: TimeInterval = 3.0
    /// After the last trigger, how long to let in-flight captures DRAIN before writing the result. Generous so a
    /// healthy run records all completions; a backed-up run still closes and reports the shortfall.
    private let drainSeconds: TimeInterval = 2.0

    /// True once the first live frame has arrived (so the burst fires off a live session, not a cold one).
    private var sawFirstFrame = false
    /// True while the burst window is open (first trigger fired, drain not yet closed). Live frames are counted only
    /// while this is set, so the count reflects the preview DURING the burst specifically.
    private var burstWindowOpen = false
    /// Count of live video-data-output delegate frames that arrived while the burst window was open.
    private var videoFramesDuringBurst = 0
    /// One per-capture latency in milliseconds, appended as each capture's completion lands.
    private var captureLatenciesMs: [Int] = []
    /// Guards `videoFramesDuringBurst` + `captureLatenciesMs`: frames land on the camera background queue and capture
    /// completions on AVFoundation's queue, while the staging reads them on the main thread.
    private let countsLock = NSLock()
    /// Wall-clock of the first trigger and the drain close, so `burstDurationMs` is the real window length.
    private var burstStart: CFTimeInterval = 0
    private var firedCount = 0
    private var finished = false

    func run() {
        camera.delegate = self
        camera.configure()
        camera.start()
        readout = "configured (back); waiting up to \(Int(firstFrameWaitSeconds))s for the first frame…"
        // Stage 1: after the first-frame wait window, fire the burst regardless of whether a frame arrived (a missing
        // first frame is itself recorded). Stage 2 fires N triggers; Stage 3 drains and writes.
        DispatchQueue.main.asyncAfter(deadline: .now() + firstFrameWaitSeconds) { [weak self] in
            self?.startBurst()
        }
    }

    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // Frames are delivered on a background queue. Record the first-frame flag, and — crucially — count frames that
        // arrive while the burst window is open. A frozen preview produces FEW such frames; a healthy one produces
        // many (the whole point of the probe). Counting happens under the lock since the staging reads it on main.
        countsLock.lock()
        sawFirstFrame = true
        if burstWindowOpen { videoFramesDuringBurst += 1 }
        countsLock.unlock()
    }

    func cameraSessionDidFailInput(_ s: CameraSession) {
        DispatchQueue.main.async { [weak self] in
            self?.readout = "INPUT FAILED — no camera (expected on a simulator; run on device)"
        }
    }

    /// Stage 1 -> 2: open the burst window and fire the first trigger now, scheduling the rest at `pressIntervalSeconds`.
    private func startBurst() {
        guard !finished else { return }
        countsLock.lock(); let first = sawFirstFrame; countsLock.unlock()
        burstStart = CACurrentMediaTime()
        countsLock.lock(); burstWindowOpen = true; countsLock.unlock()
        readout = "first frame=\(first); firing \(burstCount) captures \(Int(pressIntervalSeconds * 1000))ms apart…"
        fireNext()
    }

    /// Fire one `capturePhoto`, timestamping its trigger so the completion can compute trigger->completion latency.
    /// Schedules the next trigger until `burstCount` have fired, then schedules the drain close.
    private func fireNext() {
        guard !finished else { return }
        guard firedCount < burstCount else {
            // All triggers fired — let in-flight captures drain, then write the result.
            DispatchQueue.main.asyncAfter(deadline: .now() + drainSeconds) { [weak self] in
                self?.finish()
            }
            return
        }
        firedCount += 1
        let triggerTime = CACurrentMediaTime()
        // Each capture's completion lands on the camera background queue; record its latency under the lock.
        camera.capturePhoto { [weak self] _ in
            guard let self else { return }
            let latencyMs = Int((CACurrentMediaTime() - triggerTime) * 1000)
            self.countsLock.lock()
            self.captureLatenciesMs.append(latencyMs)
            self.countsLock.unlock()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + pressIntervalSeconds) { [weak self] in
            self?.fireNext()
        }
    }

    /// Stage 3: close the burst window, compute the numbers-only result, write it, and stop the session.
    private func finish() {
        guard !finished else { return }
        finished = true
        countsLock.lock()
        burstWindowOpen = false
        let frames = videoFramesDuringBurst
        let latencies = captureLatenciesMs
        countsLock.unlock()

        let burstDurationMs = Int((CACurrentMediaTime() - burstStart) * 1000)
        let completed = latencies.count
        let avgMs = latencies.isEmpty ? 0 : latencies.reduce(0, +) / latencies.count
        let maxMs = latencies.max() ?? 0

        let result = CameraRapidFireProbe.Result(
            capturesRequested: burstCount,
            capturesCompleted: completed,
            avgCaptureLatencyMs: avgMs,
            maxCaptureLatencyMs: maxMs,
            videoFramesDuringBurst: frames,
            burstDurationMs: burstDurationMs,
            sessionRunning: camera.isSessionRunning,
            capturedAt: ISO8601DateFormatter().string(from: Date())
        )
        CameraRapidFireProbe.write(result)
        camera.stop()
        readout = "done — completed=\(result.capturesCompleted)/\(result.capturesRequested), "
            + "avgLatency=\(result.avgCaptureLatencyMs)ms, maxLatency=\(result.maxCaptureLatencyMs)ms\n"
            + "framesDuringBurst=\(result.videoFramesDuringBurst), running=\(result.sessionRunning)\n"
            + "wrote \(CameraRapidFireProbe.filename)"
    }
}
#endif
