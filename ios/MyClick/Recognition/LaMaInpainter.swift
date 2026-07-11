import CoreML
import CoreVideo
import Foundation
import os

/// The REAL on-device inpainter: a Core ML wrapper around Big-LaMa (Suvorov et al., WACV 2022), the
/// production successor of the Stage-0 bench spike (`InpaintStage.swift` on `feature/remove_people`).
///
/// DEVICE-LOCAL MODEL. The `LaMa512.mlmodelc` / `.mlpackage` (~196 MB, **fp32 only** — fp16 conversion is
/// BROKEN by the known Big-LaMa half-precision FFC/Fourier-convolution overflow) is a large binary that is
/// **gitignored and never committed**. Restore it with `ios/scripts/ensure-lama-model.sh` (see
/// `ios/MyClick/Models/README.md`); rebuild from TorchScript via `ios/testbench/scripts/convert-lama.sh`
/// when no sibling copy exists. This wrapper loads it as an OPTIONAL bundle resource. When absent,
/// `init?` returns nil and `PersonRemover` falls to `NoInpainter` (refuse — never a gray stub fill).
/// XcodeGen whole-folder sources + a post-build embed copy the model into the app when present on disk.
///
/// I/O schema (from the model card): `image` ImageType RGB 512x512 fed 0-255 (a baked-in 1/255 scale means the
/// network sees [0,1]); `mask` ImageType grayscale 512x512, white (any nonzero) = hole; `output` ImageType RGB
/// 512x512 0-255, the full inpainted image.
final class LaMaInpainter: Inpainting {
    /// The model's fixed input side (from the model card). The net ONLY ever sees a 512x512 image + mask — the
    /// caller crops the erase region down to this before predicting (see `PersonRemover.erase`), so full-res
    /// frames NEVER go through the net. A hard guard in `inpaint` refuses any buffer that isn't this size, so a
    /// mis-sized buffer can never reach Core ML and blow up.
    static let modelSide = 512

    /// The model URL is validated at construction (cheap file check), but the ~196 MB fp32 weights are loaded
    /// LAZILY on the first `inpaint` — so a session that never removes anyone never pays the resident-set cost,
    /// and app launch doesn't carry 196 MB it may not need. Loaded once, under a lock, then reused.
    private let modelURL: URL
    private var loadedModel: MLModel?
    private var loadFailed = false
    private let loadLock = NSLock()
    private static let log = Logger(subsystem: "camera.myclick", category: "LaMaInpainter")

    /// The bundled model URL, or nil when it is not on disk / not copied into the app. Looks for a compiled
    /// `.mlmodelc` first (what a shipped app carries), then a raw `.mlpackage` (a dev drop). Drop the file
    /// under `MyClick/Models/`, run `xcodegen generate` (and/or rely on the post-build embed script).
    static var bundledModelURL: URL? {
        Bundle.main.url(forResource: "LaMa512", withExtension: "mlmodelc")
            ?? Bundle.main.url(forResource: "LaMa512", withExtension: "mlpackage")
    }

    /// Fail-closed construction: nil when no model FILE is available (the app then treats removal as
    /// unavailable). Only a cheap existence check runs here — the heavy load is deferred to first use so a
    /// mere `LaMaInpainter()` (evaluated at session construction, app-launch) never maps 196 MB of weights.
    /// `modelURL` is injectable so a device/manual check can point at a regenerated package via
    /// `LaMaInpainter(modelURL: URL(fileURLWithPath: env["MYCLICK_LAMA_MODEL"]))`.
    init?(modelURL: URL? = LaMaInpainter.bundledModelURL) {
        guard let modelURL, FileManager.default.fileExists(atPath: modelURL.path) else { return nil }
        self.modelURL = modelURL
    }

    /// Lazily load (once) the Core ML model. Returns nil after a prior failure (so a broken model refuses every
    /// removal cleanly rather than retrying a doomed 196 MB compile each time). The compile of a raw `.mlpackage`
    /// and the map of a `.mlmodelc` both happen inside `autoreleasepool` so their transient buffers are freed
    /// promptly, and behind a lock so two concurrent first-removals can't double-load.
    private func model() -> MLModel? {
        loadLock.lock()
        defer { loadLock.unlock() }
        if let loadedModel { return loadedModel }
        if loadFailed { return nil }
        return autoreleasepool { () -> MLModel? in
            do {
                let compiledURL: URL
                if modelURL.pathExtension == "mlmodelc" {
                    compiledURL = modelURL
                } else {
                    compiledURL = try MLModel.compileModel(at: modelURL)
                }
                let config = MLModelConfiguration()
                config.computeUnits = .all
                let m = try MLModel(contentsOf: compiledURL, configuration: config)
                loadedModel = m
                InpaintDiag.log("lama.load ok freeMB=\(InpaintDiag.availableMB())")
                return m
            } catch {
                loadFailed = true
                Self.log.error("LaMa load failed: \(error.localizedDescription, privacy: .public)")
                InpaintDiag.log("lama.load fail freeMB=\(InpaintDiag.availableMB()) reason=\(error.localizedDescription)")
                return nil
            }
        }
    }

    func inpaint(image: CVPixelBuffer, mask: CVPixelBuffer) -> CVPixelBuffer? {
        let side = Self.modelSide
        // FAIL-CLOSED INPUT GUARD — refuse anything that isn't the model's expected 512x512 for BOTH buffers,
        // so a mis-sized (e.g. accidental full-res) buffer can never reach Core ML and exhaust memory / crash.
        guard CVPixelBufferGetWidth(image) == side, CVPixelBufferGetHeight(image) == side,
              CVPixelBufferGetWidth(mask) == side, CVPixelBufferGetHeight(mask) == side else {
            InpaintDiag.log("inpaint.guard reason=bad-size img=\(CVPixelBufferGetWidth(image))x\(CVPixelBufferGetHeight(image)) mask=\(CVPixelBufferGetWidth(mask))x\(CVPixelBufferGetHeight(mask))")
            Self.log.error("LaMa refused: input buffers are not \(side)x\(side)")
            return nil
        }
        // A last jetsam guard: if the OS says we're dangerously low on allocatable memory, refuse rather than
        // run the net and risk the kill Carl saw. Removal is fail-closed — a refusal keeps the current obscure.
        if InpaintDiag.isMemoryDangerouslyLow() {
            InpaintDiag.log("inpaint.guard reason=low-memory freeMB=\(InpaintDiag.availableMB())")
            Self.log.error("LaMa refused: memory dangerously low")
            return nil
        }
        guard let model = model() else {
            InpaintDiag.log("inpaint.guard reason=no-model")
            return nil
        }
        InpaintDiag.log("inpaint.begin side=\(side) freeMB=\(InpaintDiag.availableMB())")
        // The whole predict runs inside an autoreleasepool so the feature provider + transient Core ML buffers
        // are released the instant the pass returns — critical under the memory pressure the fp32 model creates.
        return autoreleasepool { () -> CVPixelBuffer? in
            do {
                let provider = try MLDictionaryFeatureProvider(dictionary: [
                    "image": MLFeatureValue(pixelBuffer: image),
                    "mask": MLFeatureValue(pixelBuffer: mask),
                ])
                let prediction = try model.prediction(from: provider)
                guard let out = prediction.featureValue(for: "output")?.imageBufferValue else {
                    Self.log.error("LaMa prediction had no output image")
                    InpaintDiag.log("inpaint.fail reason=no-output freeMB=\(InpaintDiag.availableMB())")
                    return nil
                }
                InpaintDiag.log("inpaint.ok freeMB=\(InpaintDiag.availableMB())")
                return out
            } catch {
                Self.log.error("LaMa predict failed: \(error.localizedDescription, privacy: .public)")
                InpaintDiag.log("inpaint.fail reason=\(error.localizedDescription) freeMB=\(InpaintDiag.availableMB())")
                return nil
            }
        }
    }
}
