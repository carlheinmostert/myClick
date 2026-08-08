import XCTest
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import Vision
@testable import MyClick
import RecognitionKit

/// DIAGNOSTIC (not a behavioural gate): measure where a Mode B import loses the picture on the SIMULATOR.
///
/// Symptom this exists to explain: the A-B rig imports a bench fixture through the real Mode B path
/// (`ABFixtureImporter` -> `ViewfinderModel.importImages` -> `ModeBImporter`) and the developed photo renders
/// pure BLANK WHITE in the Light Table, with provenance reporting a single (spurious) face — while the same
/// fixture on the Mac bench finds two faces and recognises the person.
///
/// The test REPORTS rather than asserts: for each fixture it prints the raw `CGImageSource` decode, the app's
/// real `ImageDecoding.decode`, a luminance mean/stddev fingerprint of BOTH (a blank frame has stddev ~ 0 and
/// mean ~ 255), and the face counts from both detectors. The only hard assertion is that the decode is non-nil —
/// everything else is evidence for a human to read in the test log.
///
/// Fixtures live in the bench input directory on the HOST. A simulator test process runs natively on macOS and
/// can read host absolute paths; an unreadable path is an `XCTSkip` (the bench checkout may not be present),
/// never a failure.
final class ModeBImportDiagnosticTests: XCTestCase {

    /// The bench fixtures the A-B rig stages. `IMG_1764.JPG` is a 12MP upright JPEG, `IMG_1844.HEIC` a 24MP
    /// HEIC carrying a rotation tag — the blank render reproduces with BOTH, which is why the diagnostic
    /// covers the orientation-baking path and the straight-through path side by side.
    private static let fixtures = [
        "/Users/chm/dev/myClick/ios/testbench/input/IMG_1764.JPG",
        "/Users/chm/dev/myClick/ios/testbench/input/IMG_1844.HEIC"
    ]

    // MARK: - Measurement

    /// Luminance fingerprint of a `CGImage`: mean and population standard deviation over a small resampled
    /// RGBA bitmap. THE key measurement — a real photograph has meaningful spread (stddev well above zero),
    /// a blank/white frame collapses to mean ~ 255, stddev ~ 0, and an all-black one to mean ~ 0, stddev ~ 0.
    /// Drawing through a fresh CPU bitmap context is deliberate: it reads the image's ACTUAL pixels rather
    /// than trusting its header.
    private struct Luminance {
        let mean: Double
        let stddev: Double
        var description: String { String(format: "mean %.2f stddev %.2f", mean, stddev) }
    }

    private func luminance(of image: CGImage, side: Int = 64) -> Luminance? {
        let bytesPerRow = side * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * side)
        guard let ctx = CGContext(data: &buffer,
                                  width: side, height: side,
                                  bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        var sum = 0.0, sumSq = 0.0
        let n = Double(side * side)
        for i in stride(from: 0, to: buffer.count, by: 4) {
            // Rec. 601 luma — good enough to tell "photograph" from "flat fill".
            let y = 0.299 * Double(buffer[i]) + 0.587 * Double(buffer[i + 1]) + 0.114 * Double(buffer[i + 2])
            sum += y
            sumSq += y * y
        }
        let mean = sum / n
        return Luminance(mean: mean, stddev: max(0, (sumSq / n) - mean * mean).squareRoot())
    }

    private func describe(_ image: CGImage) -> String {
        let space = image.colorSpace?.name.map(String.init(describing:)) ?? "nil"
        return "\(image.width)x\(image.height) bpp=\(image.bitsPerPixel) bpc=\(image.bitsPerComponent) "
            + "alpha=\(image.alphaInfo.rawValue) space=\(space)"
    }

    // MARK: - The diagnostic

    func test_diagnose_modeBImportDecodeAndDetection() throws {
        var reachable = 0
        for path in Self.fixtures {
            guard FileManager.default.isReadableFile(atPath: path),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                print("[MODEB-DIAG] SKIP \(path) — not readable from the test process")
                continue
            }
            reachable += 1
            print("\n[MODEB-DIAG] ===== \(URL(fileURLWithPath: path).lastPathComponent) (\(data.count) bytes) =====")

            // 1. Raw decode — sensor-native pixels, orientation tag NOT applied.
            let src = CGImageSourceCreateWithData(data as CFData, nil)
            XCTAssertNotNil(src, "CGImageSourceCreateWithData returned nil for \(path)")
            let props = src.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
            let orientation = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
            let type = src.flatMap { CGImageSourceGetType($0) as String? } ?? "unknown"
            print("[MODEB-DIAG] uti=\(type) exifOrientation=\(orientation)")

            let raw = src.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            XCTAssertNotNil(raw, "CGImageSourceCreateImageAtIndex returned nil for \(path)")
            guard let raw else { continue }
            print("[MODEB-DIAG] raw decode: \(describe(raw))")
            if let lum = luminance(of: raw) {
                print("[MODEB-DIAG] raw luminance: \(lum.description)")
            } else {
                print("[MODEB-DIAG] raw luminance: COULD NOT SAMPLE (bitmap context creation failed)")
            }

            // 2. The app's real Mode B decoder (orientation baked in).
            let decoded = ImageDecoding.decode(data)
            XCTAssertNotNil(decoded, "ImageDecoding.decode returned nil for \(path)")
            guard let decoded else { continue }
            print("[MODEB-DIAG] ImageDecoding.decode: \(describe(decoded))")
            if let lum = luminance(of: decoded) {
                print("[MODEB-DIAG] decoded luminance: \(lum.description)   <== KEY: stddev ~ 0 means BLANK")
            } else {
                print("[MODEB-DIAG] decoded luminance: COULD NOT SAMPLE (bitmap context creation failed)")
            }

            // 3. Face detection on the decoded frame, both detectors, exactly as the still path uses them.
            // A THROW here is not the same as "no faces": `RecognitionEngine.recognizeStill` fails the whole
            // still closed (returns nil) when the tiled pass throws, which is what turns into a whole-frame
            // obscure. So report the error, never swallow it with `try?`.
            do {
                let plain = try FaceDetector().detectFaces(in: decoded)
                print("[MODEB-DIAG] FaceDetector: \(plain.count) faces")
            } catch {
                print("[MODEB-DIAG] FaceDetector: THREW \(error)")
            }
            do {
                let tiled = try TiledFaceDetector(minFaceRatioInTile: TiledFaceDetector.defaultMinFaceRatioInTile)
                    .detectFaces(in: decoded)
                print("[MODEB-DIAG] TiledFaceDetector: \(tiled.count) faces")
                for (i, box) in tiled.enumerated() { print("[MODEB-DIAG]   tiled[\(i)] = \(box.rect)") }
                // REGRESSION GUARD: both bench fixtures carry two faces, and the Mac bench finds both. A
                // count of 0 here means the detector is losing them again.
                XCTAssertEqual(tiled.count, 2, "expected 2 faces in \(path)")
            } catch {
                // REGRESSION GUARD: this is the original defect. The tiled pass throwing fails the whole
                // still closed, which obscures the ENTIRE photo — the blank develop.
                XCTFail("TiledFaceDetector threw for \(path): \(error) — the still fails closed and the whole frame is obscured")
            }

            // 4. What each Vision revision finds on THIS frame, run directly. `FaceDetector` picks
            // Rev3-vs-Rev2 from a once-per-process capability probe; if that probe answers wrongly here,
            // every detection silently runs on the weaker Rev2 path. Comparing the two directly says
            // whether the revision choice is what costs us the faces.
            for (label, revision) in [("rev2", VNDetectFaceRectanglesRequestRevision2),
                                      ("rev3", VNDetectFaceRectanglesRequestRevision3)] {
                let req = VNDetectFaceRectanglesRequest()
                req.revision = revision
                let handler = VNImageRequestHandler(cgImage: decoded, orientation: .up, options: [:])
                do {
                    try handler.perform([req])
                    let results = req.results ?? []
                    print("[MODEB-DIAG] direct \(label): \(results.count) observations "
                          + "confidences=\(results.map { String(format: "%.3f", $0.confidence) })")
                } catch {
                    print("[MODEB-DIAG] direct \(label): THREW \(error)")
                }
            }

            // `FaceDetector` runs a SECOND Vision pass — landmarks over the rectangles' observations — and a
            // throw there fails the whole detector, not just the landmarks. Run the two stages apart so the
            // log says which one is failing.
            let rects = VNDetectFaceRectanglesRequest()
            rects.revision = VNDetectFaceRectanglesRequestRevision2
            let stageHandler = VNImageRequestHandler(cgImage: decoded, orientation: .up, options: [:])
            do {
                try stageHandler.perform([rects])
                let lm = VNDetectFaceLandmarksRequest()
                lm.revision = VNDetectFaceLandmarksRequestRevision2
                lm.inputFaceObservations = rects.results ?? []
                try stageHandler.perform([lm])
                print("[MODEB-DIAG] rev2 landmarks stage: OK, \((lm.results ?? []).count) results")
            } catch {
                print("[MODEB-DIAG] rev2 landmarks stage: THREW \(error)")
            }

            // 5. The rest of the real Mode B seal recipe: the production recogniser + obscurer, then the
            // luminance of the render that would be written to the pocket and shown on the Light Table.
            // This is where a "blank white" develop would first become visible in the numbers.
            let recognizer = CaptureProcessor(
                detector: TiledFaceDetector(minFaceRatioInTile: TiledFaceDetector.defaultMinFaceRatioInTile),
                pipeline: DefaultRecognitionPipeline(threshold: 0.4))
            let item = recognizer.process(decoded, roster: [])
            if let item {
                print("[MODEB-DIAG] CaptureProcessor: \(item.faces.count) review faces, \(item.blurRects.count) blur rects")
                for r in item.blurRects { print("[MODEB-DIAG]   blurRect = \(r)") }
            } else {
                print("[MODEB-DIAG] CaptureProcessor returned NIL (detection failed) — whole-frame fail-closed")
            }
            // REGRESSION GUARD: nil is the whole-frame fail-closed branch that produced "Kept 0 Obscured 1".
            XCTAssertNotNil(item, "CaptureProcessor returned nil for \(path) — the whole frame gets obscured")
            let blurRects = item?.blurRects
                ?? [CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height)]
            if let render = SegmentationObscurer().obscure(decoded, blurring: blurRects,
                                                          style: .mosaic(.square), quality: .develop) {
                print("[MODEB-DIAG] obscured render: \(describe(render))")
                if let lum = luminance(of: render) {
                    print("[MODEB-DIAG] obscured render luminance: \(lum.description)   <== KEY: the Light Table pixels")
                    // REGRESSION GUARD: a blank develop (all-white or all-black) collapses to stddev ~ 0.
                    // A real photograph with two faces obscured stays well above this floor.
                    XCTAssertGreaterThan(lum.stddev, 5,
                                         "the obscured render for \(path) is effectively BLANK (\(lum.description))")
                }
            } else {
                print("[MODEB-DIAG] obscure returned NIL")
            }
        }
        try XCTSkipIf(reachable == 0, "No bench fixture was readable from the test process — nothing measured")
    }

    /// Replica of `FaceDetector.supportsRevision3`'s capability probe, plus the same probe at larger sizes.
    /// The production probe runs a Rev3 `VNDetectFaceRectanglesRequest` over a 1x1 grayscale image and reads
    /// ANY throw as "no Neural Engine here, fall back to Rev2". If Rev3 works on a real-sized frame but
    /// throws on the 1x1 probe, the probe is measuring image size rather than engine availability and the
    /// whole process is demoted to Rev2 for the wrong reason.
    func test_diagnose_revision3CapabilityProbe() {
        for side in [1, 32, 256] {
            let bytesPerRow = side
            var pixels = [UInt8](repeating: 0, count: bytesPerRow * side)
            guard let ctx = CGContext(data: &pixels,
                                      width: side, height: side,
                                      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let probeImage = ctx.makeImage() else {
                print("[MODEB-DIAG] probe \(side)x\(side): could not build the probe image")
                continue
            }
            let probe = VNDetectFaceRectanglesRequest()
            probe.revision = VNDetectFaceRectanglesRequestRevision3
            let handler = VNImageRequestHandler(cgImage: probeImage, orientation: .up, options: [:])
            do {
                try handler.perform([probe])
                print("[MODEB-DIAG] probe \(side)x\(side): rev3 SUCCEEDED")
            } catch {
                print("[MODEB-DIAG] probe \(side)x\(side): rev3 THREW \(error)")
            }
        }
    }
}
