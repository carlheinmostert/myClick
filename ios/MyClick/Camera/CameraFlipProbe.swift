#if DEBUG
import SwiftUI
import AVFoundation
import CoreGraphics
import Foundation

/// DEVICE-TRUTH PROBE for the item-55 camera-topology REVERT (issue #153 item 55). A launch-arg-gated, DEVICE-ONLY
/// harness that exercises the REAL `CameraSession` — NOT the SimRig — so the front/back FLIP fix can be verified on
/// Carl's iPhone 17 Pro, which is the only place the wedge ever reproduced. Item 55 + its hotfix reworked the camera
/// pipeline (`.inputPriority` preset + a hand-pinned highest-resolution video format, re-pinned on every flip); on a
/// real 17 Pro that flip-time re-pin WEDGED the camera (a flip to front needed a reboot). The revert restored the
/// proven `.photo` preset + `AVCapturePhotoOutput.capturePhoto` + the 481976a swap path with NO per-flip format
/// re-pin. The simulator can't confirm a flip works (it has no camera; the real path early-returns under the rig),
/// so this probe closes that gap on real hardware.
///
/// WHAT IT DOES, on a real device under `-CameraFlipProbe`:
///   1. builds a real `CameraSession(position: .back)`, `configure()` + `start()` (real `AVCaptureSession`),
///   2. waits up to ~3s for the FIRST REAR live delegate frame,
///   3. `switchCamera()` to the FRONT camera,
///   4. waits up to ~3s for a FRONT live delegate frame,
///   5. writes a SMALL JSON of NUMBERS ONLY (never pixels / image content — privacy law) into the app's Documents:
///      whether a rear frame arrived, whether the front camera actually attached (`resolvedPosition == .front`),
///      whether a front frame arrived, whether the session is still running, the last swap-reason string, and an
///      ISO-8601 timestamp.
///
/// The pulled JSON proves the flip is healthy: `backGotFrame == true`, `frontAttached == true`,
/// `frontGotFrame == true`, `sessionRunning == true`, and `swapReason` is `flip->front: OK` (never a
/// `canAddInput=FALSE` rejection or an input-less recovery, and never a wedge that stops frames entirely).
///
/// GATING. `#if DEBUG` + the `-CameraFlipProbe` launch argument, AND never under XCTest (the test host launches the
/// app and must not open the camera) — mirrors the prior `-LoupeDiagnostic` / `-CameraFormatProbe` precedent. Absent
/// from release; dormant on every normal launch. The probe deliberately does NOT set any `SimRig` flag, so
/// `CameraSession` takes the real hardware path; that means it does nothing useful on a simulator and is intended
/// for the device only.
enum CameraFlipProbe {
    /// True when the device-truth flip probe is requested AND we are not inside an XCTest run. Launch-arg gated (NOT
    /// a sim check — this MUST run on the real device), so it stays off in every normal launch and during the suite.
    static var enabled: Bool {
        guard NSClassFromString("XCTestCase") == nil else { return false }
        return ProcessInfo.processInfo.arguments.contains("-CameraFlipProbe")
    }

    /// The fixed filename written into Documents, so the pull side knows exactly what to copy.
    static let filename = "camera-flip-probe.json"

    /// One captured result of the probe run — numbers and small strings only, no image content. `Codable` so it
    /// serialises to JSON in one shot.
    struct Result: Codable {
        /// A live frame arrived from the REAR camera before the flip.
        let backGotFrame: Bool
        /// After `switchCamera()`, the camera actually producing pixels became the FRONT camera
        /// (`CameraSession.resolvedPosition == .front`) — i.e. the flip attached the front input, not a silent
        /// stay-on-back.
        let frontAttached: Bool
        /// A live frame arrived from the FRONT camera after the flip — the flip didn't wedge the stream.
        let frontGotFrame: Bool
        /// The capture session is still running at the end of the probe (the flip didn't kill it).
        let sessionRunning: Bool
        /// `CameraSession.lastSwapReason` — the exact swap outcome (`flip->front: OK` on success).
        let swapReason: String
        let capturedAt: String
    }

    /// Write the result to Documents/camera-flip-probe.json. Loud on failure (print) — a silent write failure would
    /// waste a whole device pull. Pretty-printed so the pulled file is human readable. Returns the URL (or nil).
    @discardableResult
    static func write(_ result: Result) -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            print("[CameraFlipProbe] no Documents directory — probe skipped")
            return nil
        }
        let url = docs.appendingPathComponent(filename)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(result)
            try FileProtection.writeProtected(data, to: url)
            print("[CameraFlipProbe] wrote probe result to \(url.path)")
            return url
        } catch {
            print("[CameraFlipProbe] failed to write probe result: \(error)")
            return nil
        }
    }
}

/// The SwiftUI host mounted at the app root under `-CameraFlipProbe` (see `MyClickApp`). It owns the real
/// `CameraSession`, drives the flip sequence on appear, shows a one-line readout, and writes the JSON when done.
/// Device-only: on a simulator the real session never attaches an input, so the readout reports the failure rather
/// than a successful probe.
struct CameraFlipProbeHarness: View {
    @StateObject private var driver = CameraFlipProbeDriver()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Text("Camera Flip Probe")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(driver.readout)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding()
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("cameraFlipProbe.readout")
            }
            .padding()
        }
        .onAppear { driver.run() }
    }
}

/// Drives the flip sequence off the real `CameraSession`. An `ObservableObject` so the readout updates live.
/// Acts as the camera delegate to learn when the first REAR and FRONT frames arrive. The sequence is staged on the
/// main thread with fixed wait windows so the probe ALWAYS completes and ALWAYS writes a result, even if a frame
/// never arrives (that itself is the device-truth signal a flip wedge would produce).
final class CameraFlipProbeDriver: NSObject, ObservableObject, CameraSessionDelegate {
    @Published var readout = "starting…"

    private let camera = CameraSession(position: .back)
    /// A rear frame arrived (set on the main thread from the delegate while the resolved position is still `.back`).
    private var backGotFrame = false
    /// A front frame arrived (set on the main thread from the delegate once the resolved position is `.front`).
    private var frontGotFrame = false
    /// True once we have issued `switchCamera()`, so the delegate routes incoming frames to the front-frame flag.
    private var didFlip = false
    private var finished = false

    /// The maximum time to wait for a frame at each stage before moving on (so the probe always completes and always
    /// writes a result, even if no frame ever arrives — that itself is a useful device-truth signal).
    private let frameWaitSeconds: TimeInterval = 3.0

    func run() {
        camera.delegate = self
        camera.configure()
        camera.start()
        readout = "configured (back); waiting up to \(Int(frameWaitSeconds))s for a rear frame…"
        // Stage 1: after the rear-frame wait window, flip to the front camera regardless of whether a rear frame
        // arrived (a missing rear frame is itself recorded). Stage 2 then waits for a front frame and finishes.
        DispatchQueue.main.asyncAfter(deadline: .now() + frameWaitSeconds) { [weak self] in
            self?.flipToFront()
        }
    }

    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // Frames are delivered on a background queue; record on the main thread. Before the flip every frame is a
        // rear frame; after the flip we count a frame as "front" only once the session's resolved position is
        // actually `.front` (so a stray late rear frame after the flip request doesn't false-positive the front).
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.didFlip {
                self.backGotFrame = true
            } else if s.resolvedPosition == .front {
                self.frontGotFrame = true
            }
        }
    }

    func cameraSessionDidFailInput(_ s: CameraSession) {
        DispatchQueue.main.async { [weak self] in
            self?.readout = "INPUT FAILED — no camera (expected on a simulator; run on device)"
        }
    }

    /// Stage 1 -> 2: issue the flip to the front camera, then wait the front-frame window before writing the result.
    private func flipToFront() {
        guard !finished else { return }
        didFlip = true
        readout = "rear frame=\(backGotFrame); flipping to front; waiting up to \(Int(frameWaitSeconds))s…"
        camera.switchCamera()
        DispatchQueue.main.asyncAfter(deadline: .now() + frameWaitSeconds) { [weak self] in
            self?.finish()
        }
    }

    /// Stage 2: record the numbers-only result and stop the session. `frontAttached` reads the camera's resolved
    /// position (the device actually producing pixels) so a silent stay-on-back is distinguishable from a real flip.
    private func finish() {
        guard !finished else { return }
        finished = true
        let frontAttached = (camera.resolvedPosition == .front)
        let result = CameraFlipProbe.Result(
            backGotFrame: backGotFrame,
            frontAttached: frontAttached,
            frontGotFrame: frontGotFrame,
            sessionRunning: camera.isSessionRunning,
            swapReason: camera.lastSwapReason,
            capturedAt: ISO8601DateFormatter().string(from: Date())
        )
        CameraFlipProbe.write(result)
        camera.stop()
        readout = "done — backFrame=\(result.backGotFrame), frontAttached=\(result.frontAttached), "
            + "frontFrame=\(result.frontGotFrame), running=\(result.sessionRunning)\n"
            + "swap=\(result.swapReason)\nwrote \(CameraFlipProbe.filename)"
    }
}
#endif
