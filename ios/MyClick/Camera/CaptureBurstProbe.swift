#if DEBUG
import SwiftUI
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import QuartzCore
import RecognitionKit
import UniformTypeIdentifiers

/// DEVICE-TRUTH BURST-MEMORY PROBE for the rapid-fire capture crash (the MEMORY one, not a concurrency
/// pile-up). The proven repro: rapid-fire shutter WITH a face in frame climbs the process footprint to a
/// Jetsam-killing peak (build-417 cpu_resource report: footprint 369MB -> 481MB, peak 693MB, CoreImage /
/// Vision / Metal heaviest). The obscure pipeline is ALREADY serial (the `CapturePipeline` actor — one
/// shared instance, passes run one at a time), so this is NOT contention. It is MEMORY: each capture holds
/// a full 12MP `original` CGImage the instant it is grabbed (the saved photo must be full-res), and the
/// heavy step — person-segmentation on the FULL 12MP image — has a large GPU / memory working set that
/// drains the queued originals slowly; during a burst WITH faces the queued full-res originals (~36-48MB
/// each) STACK UP plus the full-res segmentation working set on top, peaking ~700MB. A faceless burst skips
/// segmentation and never spikes, which is why an earlier faceless rapid-fire probe came back falsely green.
///
/// WHAT IT DOES, on a real device under `-CaptureBurstProbe`:
///   1. seeds a single FULL-RES (~12MP, 4032x3024) face still (`BurstFaceFixture`) — a drawn skin-tone head
///      with eyes / nose / mouth over a torso on a contrasting ground, big enough that Vision's detector
///      finds a face AND its person-segmentation request returns a silhouette, so the EXACT memory-heavy
///      segmentation path the crash blames runs for real — and ENCODES it ONCE to compressed JPEG `Data`
///      (mirroring `AVCapturePhotoOutput.fileDataRepresentation()`, ~3-5MB),
///   2. builds the REAL still pipeline — the same `CapturePipeline` + `CaptureProcessor` (tiled detector +
///      `DefaultRecognitionPipeline`) the viewfinder builds — against the REAL enrolled roster,
///   3. fires N=10 captures in a RAPID BURST (~120ms apart, like real rapid fire). Each capture HOLDS only the
///      COMPRESSED bytes through the backpressure wait and DECODES the full-res `CGImage` on demand AFTER a
///      permit is acquired — exactly as production now does (compressed-hold fix) — then runs the real
///      `CapturePipeline.run` (detect -> ReviewItem) AND the real `SegmentationObscurer.obscure` render (the
///      person-segmentation + full-res blur composite — the heavy step), the work the shutter path defers per
///      shot. The COMPRESSED frames are HELD in flight until each capture's obscured render lands (mirroring
///      the waiting line holding compressed blobs), so `peakResidentMB` reflects the compressed-hold reality —
///      decodes exist only for the permit-holding (in-pipeline) captures, not the whole burst,
///   4. samples the process's physical footprint (`MemoryProbe` phys_footprint — the metric Jetsam scores)
///      throughout, and tracks `maxInFlight` (peak count of in-flight captures),
///   5. writes a SMALL JSON of NUMBERS ONLY (never pixels / image content — privacy law) into Documents.
///
/// The BASELINE run (on d3105c2, before the fix) should show a high `peakResidentMB` and a `maxInFlight`
/// that grows with the burst; the AFTER run (post-fix) should show a markedly lower `peakResidentMB` and a
/// bounded `maxInFlight` (the in-flight cap), with `capturesCompleted == capturesRequested` (no shot dropped).
///
/// GATING. `#if DEBUG` + the `-CaptureBurstProbe` launch argument, AND never under XCTest (the test host
/// launches the app and must not run this) — mirrors the `-CameraLoadProbe` / `-CameraRapidFireProbe` /
/// `-CameraFlipProbe` precedent. Absent from release; dormant on every normal launch. Unlike the camera
/// probes it does NOT need real hardware (it seeds its own still), so it runs on a device OR a simulator —
/// but the footprint numbers are only TRUTH on the device, where the segmentation working set is real.
enum CaptureBurstProbe {
    /// True when the burst-memory probe is requested AND we are not inside an XCTest run. Launch-arg gated so
    /// it stays off in every normal launch and the suite.
    static var enabled: Bool {
        guard NSClassFromString("XCTestCase") == nil else { return false }
        return ProcessInfo.processInfo.arguments.contains("-CaptureBurstProbe")
    }

    /// The fixed filename written into Documents, so the pull side knows exactly what to copy.
    static let filename = "capture-burst-probe.json"

    /// One captured result of the probe run — numbers only, no image content. `Codable` so it serialises to
    /// JSON in one shot.
    struct Result: Codable {
        /// How many captures the burst fired (N).
        let capturesRequested: Int
        /// How many of those completed the full detect -> segment -> composite pass. Equals `capturesRequested`
        /// on a healthy run (no shot dropped).
        let capturesCompleted: Int
        /// Peak physical footprint observed across the whole burst, in binary MB (`task_vm_info.phys_footprint`,
        /// the exact metric Jetsam scores). The crash repro peaked at 693MB.
        let peakResidentMB: Double
        /// The maximum number of un-obscured full-res originals held at once during the burst. On the baseline
        /// this grows with the burst (originals stack up faster than the heavy segmentation drains them); after
        /// the in-flight cap it is bounded by `maxInFlightCaptures`.
        let maxInFlight: Int
        /// Mean wall time of one obscure pass (detect -> ReviewItem -> segmentation render), in milliseconds.
        let avgObscureMs: Int
        /// Always false here — this probe seeds its own still and never opens a camera session. Kept in the
        /// shape so the JSON matches the brief's documented schema and a future variant can populate it.
        let sessionRunning: Bool
        /// The GPU-vs-heap split at the peak (the burst-memory diagnostic). The render's IOSurface lives in the
        /// CoreImage + IOSurface VM categories, NOT malloc — so a leak shows as these two climbing with malloc
        /// flat. The decisive proof is the A→B delta on `coreImageMB`+`ioSurfaceMB`, not just `peakResidentMB`.
        let coreImageMB: Double
        let ioSurfaceMB: Double
        let mallocHeapMB: Double
        /// Top VM categories at the peak, "Name: NN MB", numbers only — so re-categorisation (e.g. to purgeable)
        /// is visible, not hidden behind the aggregate footprint.
        let peakBreakdown: [String]
        let capturedAt: String
    }

    /// Write the result to Documents/capture-burst-probe.json. Loud on failure (print) — a silent write
    /// failure would waste a whole device pull. Pretty-printed so the pulled file is human readable.
    @discardableResult
    static func write(_ result: Result) -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            print("[CaptureBurstProbe] no Documents directory — probe skipped")
            return nil
        }
        let url = docs.appendingPathComponent(filename)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(result)
            // ADR-0005 scratch posture in ONE atomic write: numbers-only, but a Documents-dir file is backed up —
            // exclude from iCloud + complete-protection so no diagnostic file ever rides out, with no
            // create-then-protect window. P3.
            try FileProtection.writeProtected(data, to: url)
            print("[CaptureBurstProbe] wrote probe result to \(url.path)")
            return url
        } catch {
            print("[CaptureBurstProbe] failed to write probe result: \(error)")
            return nil
        }
    }
}

/// Draws ONE full-resolution (~12MP) seeded face still for the burst probe. NUMBERS-ONLY privacy is preserved
/// downstream because nothing about the synthesized image is written out — only memory measurements are. The
/// face is schematic but deliberately person-shaped (skin-tone head, eyes, nose, mouth, torso, contrasting
/// ground) so BOTH Vision's `VNDetectFaceRectangles` (so a face enters the review item) AND
/// `VNGeneratePersonSegmentationRequest` (so the heavy silhouette path runs) have something real to lock —
/// the whole point is that the segmentation working set the crash blames actually materialises.
enum BurstFaceFixture {
    /// A 12-megapixel canvas matching a typical rear-camera 4:3 still, so the segmentation working set and the
    /// per-capture original size are device-true (~36-48MB decoded).
    static let pixelWidth = 4032
    static let pixelHeight = 3024

    /// Build the seeded still once. Returns nil only if the bitmap context can't be created (never expected at
    /// this size on a real device); the harness records that as a failed run rather than fabricating a result.
    static func make(variant: Int = 0) -> CGImage? {
        let w = pixelWidth, h = pixelHeight
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // CoreGraphics origin is bottom-left; we draw in that space and the downstream pipeline treats the
        // produced CGImage as upright (orientation `.up`), exactly like a captured still.
        // Cool grey ground so the warm skin tone stands out (helps the detector + segmenter separate person).
        // PER-VARIANT TINT (`-ProbeDistinctFrames`): shift the ground a few percent per variant so every frame's
        // pixels differ — forcing CoreImage to upload a DISTINCT 12 MP texture per capture (the leak repro).
        // variant 0 is the canonical fixture; the face/torso geometry is identical across variants so detection
        // and segmentation behave the same.
        let t = Double(variant) * 0.004
        ctx.setFillColor(CGColor(red: min(1, 0.36 + t), green: 0.42, blue: max(0, 0.50 - t), alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let cx = Double(w) * 0.5
        // Head centred horizontally, sitting in the upper third (room for a torso below).
        let headW = Double(w) * 0.26
        let headH = headW * 1.3
        let headCenterY = Double(h) * 0.66
        let headRect = CGRect(x: cx - headW / 2, y: headCenterY - headH / 2, width: headW, height: headH)

        // Torso: a wide rounded shoulder block below the head, so the person silhouette is unambiguous.
        let torsoW = headW * 2.1
        let torsoH = Double(h) * 0.40
        let torsoRect = CGRect(x: cx - torsoW / 2, y: headRect.minY - torsoH * 0.85, width: torsoW, height: torsoH)
        ctx.setFillColor(CGColor(red: 0.20, green: 0.28, blue: 0.40, alpha: 1))   // clothing
        ctx.addPath(CGPath(roundedRect: torsoRect, cornerWidth: torsoW * 0.25, cornerHeight: torsoW * 0.25,
                           transform: nil))
        ctx.fillPath()

        // Skin-tone head (ellipse).
        let skin = CGColor(red: 0.85, green: 0.68, blue: 0.56, alpha: 1)
        ctx.setFillColor(skin)
        ctx.fillEllipse(in: headRect)

        // Hair cap across the crown for top contrast (a flat skin oval is harder for the detector).
        ctx.setFillColor(CGColor(red: 0.18, green: 0.13, blue: 0.10, alpha: 1))
        let hair = CGRect(x: headRect.minX, y: headRect.midY + headH * 0.18,
                          width: headW, height: headH * 0.32)
        ctx.fillEllipse(in: hair)
        // Re-lay the forehead so the hair sits as a cap, not a band over the eyes.
        ctx.setFillColor(skin)
        ctx.fillEllipse(in: CGRect(x: headRect.minX + headW * 0.08, y: headRect.midY - headH * 0.02,
                                   width: headW * 0.84, height: headH * 0.40))

        // Eyes (two dark ovals), nose (short vertical), mouth (horizontal). Schematic but enough geometry for
        // VNDetectFaceRectangles' frontal model.
        let eyeW = headW * 0.16, eyeH = eyeW * 0.6
        let eyeY = headRect.midY + headH * 0.06
        let eyeDX = headW * 0.20
        ctx.setFillColor(CGColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: cx - eyeDX - eyeW / 2, y: eyeY - eyeH / 2, width: eyeW, height: eyeH))
        ctx.fillEllipse(in: CGRect(x: cx + eyeDX - eyeW / 2, y: eyeY - eyeH / 2, width: eyeW, height: eyeH))

        // Brows above the eyes.
        ctx.setLineWidth(headW * 0.03)
        ctx.setStrokeColor(CGColor(red: 0.18, green: 0.13, blue: 0.10, alpha: 1))
        ctx.move(to: CGPoint(x: cx - eyeDX - eyeW * 0.6, y: eyeY + eyeH * 1.1))
        ctx.addLine(to: CGPoint(x: cx - eyeDX + eyeW * 0.6, y: eyeY + eyeH * 1.2))
        ctx.move(to: CGPoint(x: cx + eyeDX - eyeW * 0.6, y: eyeY + eyeH * 1.2))
        ctx.addLine(to: CGPoint(x: cx + eyeDX + eyeW * 0.6, y: eyeY + eyeH * 1.1))
        ctx.strokePath()

        // Nose: a short vertical shadow line down the centre.
        ctx.setStrokeColor(CGColor(red: 0.62, green: 0.46, blue: 0.38, alpha: 1))
        ctx.setLineWidth(headW * 0.025)
        ctx.move(to: CGPoint(x: cx, y: eyeY - eyeH * 0.4))
        ctx.addLine(to: CGPoint(x: cx, y: eyeY - headH * 0.14))
        ctx.strokePath()

        // Mouth: a horizontal darker line below the nose.
        ctx.setStrokeColor(CGColor(red: 0.60, green: 0.30, blue: 0.30, alpha: 1))
        ctx.setLineWidth(headW * 0.035)
        ctx.move(to: CGPoint(x: cx - headW * 0.16, y: headRect.midY - headH * 0.20))
        ctx.addLine(to: CGPoint(x: cx + headW * 0.16, y: headRect.midY - headH * 0.20))
        ctx.strokePath()

        return ctx.makeImage()
    }

    /// Build the seeded still and ENCODE it once to compressed JPEG `Data` (~3-5MB, mirroring the capture
    /// output's `fileDataRepresentation()`), so the burst can hold it compressed exactly as production does.
    /// JPEG (not HEIC) for a deterministic, dependency-free encode that decodes identically on any device.
    /// Returns nil if the fixture or the encode fails (the harness records that as a failed run).
    static func makeCompressed(variant: Int = 0) -> Data? {
        guard let image = make(variant: variant) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        // Quality 0.9: visually lossless for the detector + segmenter, and a realistic capture-JPEG size.
        let options = [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// The face rect (top-left origin pixel coords) used as a FALLBACK blur region when the detector returns
    /// no faces on this synthetic still, so the heavy segmentation render still runs every iteration. Mirrors
    /// the head ellipse above, converted from bottom-left CoreGraphics space to top-left image space.
    static func fallbackFaceRect() -> CGRect {
        let w = Double(pixelWidth), h = Double(pixelHeight)
        let headW = w * 0.26
        let headH = headW * 1.3
        let headCenterY = h * 0.66
        // Bottom-left -> top-left: y_topLeft = h - (centerY + height/2).
        let topLeftY = h - (headCenterY + headH / 2)
        return CGRect(x: w * 0.5 - headW / 2, y: topLeftY, width: headW, height: headH)
    }
}

/// The SwiftUI host mounted at the app root under `-CaptureBurstProbe` (see `MyClickApp`). It owns the real
/// still pipeline + the seeded fixture, drives the timed burst on appear, shows a one-line readout, and
/// writes the JSON when done.
struct CaptureBurstProbeHarness: View {
    @StateObject private var driver = CaptureBurstProbeDriver()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Text("Capture Burst Probe")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(driver.readout)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding()
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("captureBurstProbe.readout")
            }
            .padding()
        }
        .onAppear { driver.run() }
    }
}

/// Drives the timed burst off the REAL still pipeline + the REAL segmentation obscurer against the REAL
/// roster. An `ObservableObject` so the readout updates live. Mirrors the shutter path's per-capture work:
/// hold the COMPRESSED capture bytes, DECODE on demand after a permit is acquired, then `CapturePipeline.run`
/// (detect -> ReviewItem) then `SegmentationObscurer.obscure` (the heavy person-segmentation + full-res
/// composite). Each capture's COMPRESSED frame is HELD in an in-flight set until its obscured render lands —
/// so the probe measures the compressed-hold footprint, with full-res decodes existing only for the
/// permit-holding captures (bounded by the cap), exactly as production now behaves.
final class CaptureBurstProbeDriver: NSObject, ObservableObject {
    @Published var readout = "starting…"

    /// The number of captures the burst fires, ~120ms apart — real rapid-fire cadence. `-ProbeCaptureCount N`
    /// overrides the default so a probe run can match a real burst length (e.g. 33).
    private let capturesToFire: Int
    private let interCaptureMs = 120

    /// The REAL still pipeline: the same tiled detector + `DefaultRecognitionPipeline` the viewfinder builds
    /// at the calibrated threshold, wrapped in the same serial `CapturePipeline` actor. Built once.
    private let pipeline = CapturePipeline(
        processor: CaptureProcessor(
            detector: TiledFaceDetector(minFaceRatioInTile: RecognitionConfig.default.minFaceRatioInTile),
            pipeline: DefaultRecognitionPipeline(threshold: Matcher.defaultThreshold)))
    /// The REAL saved/review-path obscurer (person-segmentation head cutout + full-res blur composite) — the
    /// exact heavy render the shutter path runs per shot. This is where the segmentation working set lives.
    private let obscurer: ImageObscuring = SegmentationObscurer()
    /// The REAL enrolled roster, snapshotted once, so the embed -> match step runs against real templates.
    private let roster: [EnrolledPerson]

    /// The seeded captures the burst processes, each held COMPRESSED (a `CapturedFrame.compressed`, encoded from
    /// a full-res fixture — mirroring the output's `fileDataRepresentation()`). DEFAULT: ONE shared frame reused
    /// for every capture, so CoreImage uploads its 12 MP source ONCE and reuses that texture (the faithful
    /// same-source baseline — why this probe stayed flat while the real camera climbed). `-ProbeDistinctFrames`
    /// instead seeds ONE DISTINCT fixture PER capture (each perturbed so its pixels differ), so the burst
    /// decodes + obscures N DISTINCT 12 MP sources exactly like a real camera burst. This is the minimisation
    /// for the device leak: a real 33-shot burst climbs to ~2 GB of stuck CoreImage/IOSurface while the
    /// same-source probe stays flat — the difference being whether CoreImage holds N distinct input textures.
    /// Empty = the fixture build/encode failed (run() records a failed run).
    private let seededFrames: [CapturedFrame]

    /// The SAME backpressure gate the real shutter path uses, at the SAME cap, so the probe measures the
    /// production cap's effect on `maxInFlight` — not a private accounting that would be blind to the fix.
    /// On the BASELINE build (no `CaptureBackpressure` yet) this probe ran without a gate and `maxInFlight`
    /// climbed with the burst; this build paces through the real gate so `maxInFlight` is bounded by the cap.
    private let backpressure = CaptureBackpressure(maxInFlight: CaptureBurstProbeDriver.resolvedMaxInFlight)

    /// The in-flight cap the burst runs at. Defaults to the PRODUCTION cap (`maxInFlightCaptures`, currently 1)
    /// so the faithful default A/B is unchanged — one obscured render alive at a time, exactly as the live
    /// shutter path (the Light Table strip holds only a 512 px thumbnail per frame, NEVER the full render, so
    /// renders never accumulate in normal use). `-ProbeMaxInFlight N` (DEBUG, probe-only) LIFTS the cap so
    /// several obscured renders are alive AT ONCE — the concurrent-render scenario the `cpuBackedCopy` GPU→heap
    /// fix was designed for and that the production cap of 1 otherwise masks. With the cap lifted the A/B can
    /// settle whether the fix is load-bearing: under `-ObscurerGPUBacked` the N live renders pin N IOSurfaces
    /// (peak climbs); under the default heap copy they sit in compressible malloc and the peak stays lower.
    static var resolvedMaxInFlight: Int {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-ProbeMaxInFlight"), i + 1 < args.count,
           let n = Int(args[i + 1]), n > 0 {
            return n
        }
        return ViewfinderModel.maxInFlightCaptures
    }

    /// True when `-ProbeDistinctFrames` is set: seed a DISTINCT fixture per capture (the real-camera leak repro)
    /// instead of reusing one shared frame. DEBUG, probe-only.
    static var distinctFrames: Bool { ProcessInfo.processInfo.arguments.contains("-ProbeDistinctFrames") }

    /// The burst length, overridable with `-ProbeCaptureCount N` so a run can match a real burst (e.g. 33).
    /// Falls back to `def` when the arg is absent or unparseable. DEBUG, probe-only.
    static func resolvedCaptureCount(default def: Int) -> Int {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-ProbeCaptureCount"), i + 1 < args.count,
           let n = Int(args[i + 1]), n > 0 {
            return n
        }
        return def
    }

    // In-flight accounting + timing, touched ONLY under `lock`: captures run on a concurrency-bounded task
    // group off the main actor while the sampler reads the snapshots on the main thread.
    private let lock = NSLock()
    private var inFlight = 0
    private var maxInFlight = 0
    private var completed = 0
    private var obscureMsTotal = 0.0
    private var peakFootprintMB = 0.0
    /// VM-category breakdown captured at the moment of the peak footprint — so the result shows the GPU-vs-heap
    /// split (CoreImage/IOSurface vs malloc) that distinguishes the IOSurface leak from a heap working set.
    private var peakBreakdownSnap: MemoryBreakdown.Snapshot?
    private var finished = false

    /// How often the driver samples the footprint during the burst.
    private let sampleIntervalSeconds: TimeInterval = 0.1
    /// A hard ceiling on the run so a stuck pipeline can't hang the probe forever (still writes a result).
    private let maxRunSeconds: TimeInterval = 90.0

    override init() {
        self.roster = RosterStore.production().all()
        let count = CaptureBurstProbeDriver.resolvedCaptureCount(default: 20)
        self.capturesToFire = count
        // Build the compressed seeded fixture(s), each held as a `.compressed` `CapturedFrame` so the burst
        // drives the production compressed-hold path (hold ~3-5MB bytes through the wait, decode the full-res
        // `CGImage` only after a permit). Orientation `.up`: the fixtures are drawn upright, as the app treats a
        // captured still. DEFAULT: ONE shared frame reused for every capture (CoreImage uploads its source once).
        // `-ProbeDistinctFrames`: ONE DISTINCT fixture per capture, each perturbed so CoreImage must upload N
        // distinct 12 MP textures — the minimisation for the distinct-frame leak. Encode failures drop out, so an
        // empty array is recorded as a failed run by `run()` rather than fabricating a result.
        if CaptureBurstProbeDriver.distinctFrames {
            self.seededFrames = (0..<count).compactMap { v in
                BurstFaceFixture.makeCompressed(variant: v).map { CapturedFrame.compressed(data: $0, orientation: .up, depthPayload: nil) }
            }
        } else {
            self.seededFrames = BurstFaceFixture.makeCompressed().map {
                [CapturedFrame.compressed(data: $0, orientation: .up, depthPayload: nil)]
            } ?? []
        }
        super.init()
    }

    func run() {
        guard !seededFrames.isEmpty else {
            readout = "FIXTURE FAILED — could not build/encode the seeded still(s); nothing measured"
            return
        }
        peakFootprintMB = MemoryProbe.physFootprintMB() ?? 0
        let mode = seededFrames.count > 1 ? "\(seededFrames.count) DISTINCT" : "shared"
        readout = "firing \(capturesToFire) captures (\(mode) frames) ~\(interCaptureMs)ms apart with a face…"
        scheduleSample()
        DispatchQueue.main.asyncAfter(deadline: .now() + maxRunSeconds) { [weak self] in self?.finish() }

        // Fire the burst on a background task. Each capture is launched ~`interCaptureMs` apart (real
        // rapid-fire cadence) as its own child task, so multiple captures' originals are in flight at once —
        // exactly the stack-up the crash is about. The serial `CapturePipeline` actor still drains the heavy
        // work one at a time; that serialisation is the system under test, not something the probe defeats.
        // With `-ProbeDistinctFrames` each capture takes a DISTINCT seeded frame (wrapping if fewer encoded),
        // so the burst decodes + obscures N distinct 12 MP sources like a real camera burst.
        Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                for i in 0..<self.capturesToFire {
                    if i > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(self.interCaptureMs) * 1_000_000)
                    }
                    let frame = self.seededFrames[i % self.seededFrames.count]
                    group.addTask { await self.processOneCapture(captured: frame) }
                }
                await group.waitForAll()
            }
            await MainActor.run { self.finish() }
        }
    }

    /// One capture's worth of work, mirroring `ViewfinderModel.processCapture` AFTER the compressed-hold fix:
    /// hold the COMPRESSED frame through the backpressure wait, DECODE the full-res `CGImage` on demand only
    /// after a permit is acquired, run the serial pipeline + the heavy segmentation render, then release the
    /// decode (it goes out of scope) the instant the obscured render is in hand. So the full-res decode exists
    /// only for permit-holding captures (bounded by the cap), and the waiting line holds compressed blobs —
    /// exactly the production footprint the probe must measure.
    private func processOneCapture(captured: CapturedFrame) async {
        // Acquire a permit through the REAL backpressure gate before the heavy work — exactly as the shutter
        // path does — so `maxInFlight` reflects the production cap. The "in-flight" count tracks captures
        // holding a permit (in the active heavy pipeline), the same span the real path bounds.
        await backpressure.acquire()
        lock.lock()
        inFlight += 1
        if inFlight > maxInFlight { maxInFlight = inFlight }
        lock.unlock()

        // DECODE-ON-DEMAND (compressed-hold fix): the full-res `CGImage` materialises only NOW, after the
        // permit — exactly as production decodes just before the obscure pass. It is a local: it frees as this
        // function returns, so at most `maxInFlight` decodes exist at once, not one per queued shot.
        let t0 = CACurrentMediaTime()
        if let original = captured.decode() {
            do {
                // (1) The real serial pipeline: detect -> ReviewItem. The actor enforces one-at-a-time.
                let (item, _) = try await pipeline.run(original: original, roster: roster)
                // (2) The heavy render: person-segmentation + full-res blur composite. If the detector found no
                // face on this synthetic still, fall back to the fixture's face rect so the segmentation path
                // STILL runs (the whole point — the memory-heavy step must execute every iteration).
                let rects = item.blurRects.isEmpty ? [BurstFaceFixture.fallbackFaceRect()] : item.blurRects
                // MIRROR THE LIVE SAVE'S CONSUME PATH (burst-memory repro). The flat discard-only probe stopped
                // at `obscure` and threw the render away; the LIVE save (EncryptedPocketStore.putUndecided) instead
                // READS the render and the original several times — encode the render to JPEG, re-encode the 12 MP
                // original to PNG, and draw+encode a thumbnail. Those reads of the (GPU/IOSurface-backed) render +
                // original are exactly what the discard-only probe never exercised, and what makes the live path
                // climb while the probe stayed flat. Reproducing them here lets the A/B split (`-ObscurerGPUBacked`
                // forces the old GPU render; default = the CPU-backed fix) prove the fix camera-off. Numbers only —
                // every encoded Data is discarded; nothing is shown, saved to Photos, or written to a pocket.
                if let render = obscurer.obscure(original, blurring: rects) {
                    _ = try? ImageCodec.encodePNG(original)
                    _ = try? ImageCodec.encodeJPEG(render)
                    _ = try? ImageCodec.encodeJPEG(EncryptedPocketStore.thumbnail(of: render))
                }
            } catch {
                print("[CaptureBurstProbe] capture pipeline failed: \(error)")
            }
        } else {
            print("[CaptureBurstProbe] decode produced no image — capture skipped")
        }
        let ms = (CACurrentMediaTime() - t0) * 1000

        lock.lock()
        inFlight -= 1        // the decode is released the instant the obscured render lands
        completed += 1
        obscureMsTotal += ms
        lock.unlock()
        await backpressure.release()
    }

    /// Periodic footprint sampler. Re-arms itself until the run closes.
    private func scheduleSample() {
        DispatchQueue.main.asyncAfter(deadline: .now() + sampleIntervalSeconds) { [weak self] in
            guard let self, !self.finished else { return }
            if let mb = MemoryProbe.physFootprintMB(), mb > self.peakFootprintMB {
                self.peakFootprintMB = mb
                self.peakBreakdownSnap = MemoryBreakdown.snapshot()   // capture the GPU/heap split AT the peak
                // INCREMENTAL WRITE (concurrent-render stress test): with the cap lifted, the GPU-forced run can
                // climb toward a Jetsam kill that would otherwise leave NO result. Persist the peak-so-far on
                // every new high so even a killed run yields the climb. finish() still writes the final copy.
                self.writeResult(partial: true)
            }
            self.scheduleSample()
        }
    }

    /// Close the run, compute the numbers-only result, and write it. Idempotent — the burst completion and
    /// the safety timeout both call it, whichever lands first.
    private func finish() {
        guard !finished else { return }
        finished = true
        if let mb = MemoryProbe.physFootprintMB(), mb > peakFootprintMB {
            peakFootprintMB = mb
            peakBreakdownSnap = MemoryBreakdown.snapshot()
        }

        let result = writeResult(partial: false)
        readout = "done — peakMem=\(result.peakResidentMB)MB, maxInFlight=\(result.maxInFlight)\n"
            + "captures=\(result.capturesCompleted)/\(result.capturesRequested), "
            + "avgObscure=\(result.avgObscureMs)ms\n"
            + "wrote \(CaptureBurstProbe.filename)"
    }

    /// Build the numbers-only `Result` from the current sampled state and write it. Called both incrementally
    /// (on every new footprint peak, so a Jetsam-killed GPU run still leaves the climb-so-far) and once
    /// authoritatively from `finish()`. Reads the in-flight counters under `lock`; the breakdown snapshot is
    /// main-thread-only, matching the sampler and `finish()` that call this. `partial` is informational only —
    /// the written shape is identical so the pull side never has to special-case a mid-run file.
    @discardableResult
    private func writeResult(partial: Bool) -> CaptureBurstProbe.Result {
        lock.lock()
        let done = completed
        let maxIn = maxInFlight
        let msTotal = obscureMsTotal
        lock.unlock()

        let avgMs = done > 0 ? Int(msTotal / Double(done)) : 0
        func categoryMB(_ name: String) -> Double {
            ((peakBreakdownSnap?.categories.first { $0.name == name }?.mb ?? 0) * 10).rounded() / 10
        }
        let result = CaptureBurstProbe.Result(
            capturesRequested: capturesToFire,
            capturesCompleted: done,
            peakResidentMB: (peakFootprintMB * 10).rounded() / 10,
            maxInFlight: maxIn,
            avgObscureMs: avgMs,
            sessionRunning: false,
            coreImageMB: categoryMB("CoreImage"),
            ioSurfaceMB: categoryMB("IOSurface"),
            mallocHeapMB: categoryMB("malloc heap"),
            peakBreakdown: peakBreakdownSnap?.top(8).map { "\($0.name): \(Int($0.mb.rounded())) MB" } ?? [],
            capturedAt: ISO8601DateFormatter().string(from: Date())
        )
        CaptureBurstProbe.write(result)
        return result
    }
}
#endif
