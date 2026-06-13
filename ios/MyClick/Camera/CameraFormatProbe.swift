#if DEBUG
import SwiftUI
import AVFoundation
import CoreGraphics
import Foundation

/// DEVICE-TRUTH PROBE for the item-55 camera-format WEDGE fix (issue #153). A launch-arg-gated, DEVICE-ONLY harness
/// that exercises the REAL `CameraSession` — NOT the SimRig — so the fix can be verified on Carl's iPhone 17 Pro,
/// which is the only place the wedge ever reproduced. The simulator has no camera (the real path early-returns under
/// the rig), and `AVCaptureDevice.Format` cannot be constructed in a unit test, so neither the sim nor XCTest can
/// confirm that a STREAMABLE format is actually pinned and the session actually runs on real hardware. This probe
/// closes that gap.
///
/// WHAT IT DOES, on a real device under `-CameraFormatProbe`:
///   1. builds a real `CameraSession`, `configure()` + `start()` (real `AVCaptureSession`, real format choice),
///   2. waits up to ~3s for the FIRST live delegate frame,
///   3. `capturePhoto` ONCE,
///   4. writes a SMALL JSON of NUMBERS ONLY (never pixels / image content — privacy law) into the app's Documents:
///      the pinned format dimensions, whether the session ran, whether a frame arrived, the captured image's pixel
///      dimensions, any session runtime-error string, and an ISO-8601 timestamp.
///
/// The pulled JSON proves the wedge is gone: a streamable pinned size (e.g. <= the 12MP ceiling, never 48MP),
/// `sessionRunning == true`, `gotFrame == true`, a non-zero capture size, and `runtimeError == nil`.
///
/// GATING. `#if DEBUG` + the `-CameraFormatProbe` launch argument, AND never under XCTest (the test host launches
/// the app and must not open the camera) — mirrors the `-LoupeDiagnostic` precedent. Absent from release; dormant on
/// every normal launch. The probe deliberately does NOT set any `SimRig` flag, so `CameraSession` takes the real
/// hardware path; that means it does nothing useful on a simulator and is intended for the device only.
enum CameraFormatProbe {
    /// True when the device-truth probe is requested AND we are not inside an XCTest run. Launch-arg gated (NOT a sim
    /// check — this MUST run on the real device), so it stays off in every normal launch and during the suite.
    static var enabled: Bool {
        guard NSClassFromString("XCTestCase") == nil else { return false }
        return ProcessInfo.processInfo.arguments.contains("-CameraFormatProbe")
    }

    /// The fixed filename written into Documents, so the pull side knows exactly what to copy.
    static let filename = "camera-format-probe.json"

    /// One captured result of the probe run — numbers and small strings only, no image content. `Codable` so it
    /// serialises to JSON in one shot.
    struct Result: Codable {
        let pinnedWidth: Int
        let pinnedHeight: Int
        let sessionRunning: Bool
        let gotFrame: Bool
        let captureWidth: Int
        let captureHeight: Int
        let runtimeError: String?
        let capturedAt: String
    }

    /// Write the result to Documents/camera-format-probe.json. Loud on failure (print) — a silent write failure would
    /// waste a whole device pull. Pretty-printed so the pulled file is human readable. Returns the URL (or nil).
    @discardableResult
    static func write(_ result: Result) -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            print("[CameraFormatProbe] no Documents directory — probe skipped")
            return nil
        }
        let url = docs.appendingPathComponent(filename)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(result)
            try data.write(to: url, options: .atomic)
            print("[CameraFormatProbe] wrote probe result to \(url.path)")
            return url
        } catch {
            print("[CameraFormatProbe] failed to write probe result: \(error)")
            return nil
        }
    }
}

/// The SwiftUI host mounted at the app root under `-CameraFormatProbe` (see `MyClickApp`). It owns the real
/// `CameraSession`, drives the probe sequence on appear, shows a one-line readout, and writes the JSON when done.
/// Device-only: on a simulator the real session never attaches an input, so the readout reports the failure rather
/// than a successful probe.
struct CameraFormatProbeHarness: View {
    @StateObject private var driver = CameraFormatProbeDriver()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Text("Camera Format Probe")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(driver.readout)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding()
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("cameraFormatProbe.readout")
            }
            .padding()
        }
        .onAppear { driver.run() }
    }
}

/// Drives the probe sequence off the real `CameraSession`. An `ObservableObject` so the readout updates live.
/// Acts as the camera delegate to learn when the first frame arrives.
final class CameraFormatProbeDriver: NSObject, ObservableObject, CameraSessionDelegate {
    @Published var readout = "starting…"

    private let camera = CameraSession(position: .back)
    private var gotFrame = false
    private var finished = false

    /// The maximum time to wait for the first live frame before capturing anyway (so the probe always completes and
    /// always writes a result, even if no frame ever arrives — that itself is a useful device-truth signal).
    private let frameWaitSeconds: TimeInterval = 3.0

    func run() {
        camera.delegate = self
        camera.configure()
        camera.start()
        readout = "configured; waiting up to \(Int(frameWaitSeconds))s for first frame…"
        // After the wait window, capture once and write the result regardless of whether a frame arrived.
        DispatchQueue.main.asyncAfter(deadline: .now() + frameWaitSeconds) { [weak self] in
            self?.captureAndFinish()
        }
    }

    func cameraSession(_ s: CameraSession, didOutput frame: CGImage) {
        // First frame arrived — record it on the main thread (delegate is delivered on a background queue).
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.gotFrame else { return }
            self.gotFrame = true
            self.readout = "first frame received; capturing once…"
        }
    }

    func cameraSessionDidFailInput(_ s: CameraSession) {
        DispatchQueue.main.async { [weak self] in
            self?.readout = "INPUT FAILED — no camera (expected on a simulator; run on device)"
        }
    }

    private func captureAndFinish() {
        guard !finished else { return }
        finished = true
        camera.capturePhoto { [weak self] image in
            DispatchQueue.main.async {
                guard let self else { return }
                let pinned = self.camera.pinnedFormatDimensions
                let result = CameraFormatProbe.Result(
                    pinnedWidth: pinned.width,
                    pinnedHeight: pinned.height,
                    sessionRunning: self.camera.isSessionRunning,
                    gotFrame: self.gotFrame,
                    captureWidth: image?.width ?? 0,
                    captureHeight: image?.height ?? 0,
                    runtimeError: self.camera.lastRuntimeErrorDescription,
                    capturedAt: ISO8601DateFormatter().string(from: Date())
                )
                CameraFormatProbe.write(result)
                self.camera.stop()
                self.readout = "done — pinned \(pinned.width)x\(pinned.height), running=\(result.sessionRunning), "
                    + "frame=\(result.gotFrame), capture=\(result.captureWidth)x\(result.captureHeight), "
                    + "err=\(result.runtimeError ?? "none")\nwrote \(CameraFormatProbe.filename)"
            }
        }
    }
}
#endif
