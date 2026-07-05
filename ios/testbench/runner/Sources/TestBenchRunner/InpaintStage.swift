import Foundation
import AppKit
import Vision
import CoreML
import CoreImage
import CoreGraphics
import CoreVideo

// MARK: - Inpaint stage (Stage 0 person-removal spike)
//
// Opt-in bench stage behind `--inpaint`. For every photo whose post-shutter
// pass found stranger faces, it:
//   1. segments person INSTANCES with VNGeneratePersonInstanceMaskRequest,
//   2. associates each stranger face with the instance whose mask best covers
//      the face box (unmatched strangers are recorded, never silently dropped),
//   3. unions the matched instances' masks, crops a squarish working region
//      (union bbox + 50% each side), scales crop + mask to 512x512, binarises
//      and dilates the mask (white = hole, the shared LaMa/MI-GAN convention),
//   4. runs BOTH LaMa512 and MIGAN512 (each skipped with a recorded reason if
//      its .mlpackage is absent) and composites ONLY the hole pixels (small
//      feather at the edge) back into the full-res image,
//   5. returns an InpaintRecord with wall-clock timings for every phase so two
//      runs with different --inpaint-compute values A/B ANE-vs-GPU.
//
// Everything runs in the UPRIGHT image space (EXIF orientation applied once,
// same as the annotated renderer), so face boxes, masks, and output images all
// line up with the rest of the bench.

private let inpaintModelSide = 512

final class InpaintStage {
    /// A photo's inpaint outcome: the sidecar record plus the run-dir-relative
    /// filenames of any images written (for the manifest entry).
    struct Outcome {
        let record: InpaintRecord
        let maskImagePath: String?
        let lamaImagePath: String?
        let miganImagePath: String?
    }

    private let modelsDir: URL
    private let options: InpaintOptions

    private enum ModelSlot { case notLoaded, loaded(LoadedModel), unavailable(reason: String) }
    private struct LoadedModel {
        let model: MLModel
        let compileMs: Double
        let loadMs: Double
        /// One-time costs are reported on the FIRST photo that used the model.
        var oneTimeCostsReported = false
    }
    private var lamaSlot: ModelSlot = .notLoaded
    private var miganSlot: ModelSlot = .notLoaded

    init(testbenchRoot: URL, options: InpaintOptions) {
        self.modelsDir = testbenchRoot.appendingPathComponent("models")
        self.options = options
    }

    // MARK: - Per-photo entry point

    /// Runs the full stage for one photo. Never throws: every failure mode is
    /// recorded in the returned record (fail loud in the sidecar, not silently).
    func process(photoURL: URL, faces: [FaceResult], runDir: URL, photoName: String) -> Outcome {
        let strangerIndices = faces.indices.filter { faces[$0].decision == "stranger" }
        guard !strangerIndices.isEmpty else {
            return Outcome(record: skippedRecord(strangerCount: 0,
                                                 reason: "no stranger faces in post-shutter results"),
                           maskImagePath: nil, lamaImagePath: nil, miganImagePath: nil)
        }

        // Upright full-res image (EXIF orientation applied once, like the renderer).
        guard let raw = loadRawCGImage(photoURL) else {
            return Outcome(record: skippedRecord(strangerCount: strangerIndices.count,
                                                 reason: "could not load image"),
                           maskImagePath: nil, lamaImagePath: nil, miganImagePath: nil)
        }
        let uprightCI = CIImage(cgImage: raw).oriented(exifOrientation(of: photoURL))
        let W = Int(uprightCI.extent.width), H = Int(uprightCI.extent.height)

        // ---- 1+2. Person instances + stranger association (timed as segmentation).
        let segmentation: SegmentationResult
        let segmentationMs: Double
        do {
            (segmentation, segmentationMs) = try timeMs {
                try segmentAndAssociate(uprightCI: uprightCI, faces: faces,
                                        strangerIndices: strangerIndices)
            }
        } catch {
            return Outcome(record: skippedRecord(strangerCount: strangerIndices.count,
                                                 reason: "person segmentation failed: \(error)"),
                           maskImagePath: nil, lamaImagePath: nil, miganImagePath: nil)
        }

        let matchedPairs = segmentation.matches.filter { $0.instance != nil }
        guard !matchedPairs.isEmpty else {
            let record = InpaintRecord(
                strangerCount: strangerIndices.count,
                matchedInstances: 0,
                instanceCount: segmentation.instanceCount,
                instanceLimitHit: segmentation.instanceLimitHit,
                matches: segmentation.matches,
                unmatchedStrangerIndices: segmentation.unmatchedStrangerIndices,
                maskAreaFraction: nil, cropRect: nil,
                dilatePx: options.dilatePx, computeUnits: options.computeUnitsLabel,
                timings: InpaintTimings(segmentationMs: segmentationMs, maskPrepMs: 0),
                results: nil, skipped: true,
                reason: segmentation.instanceCount == 0
                    ? "Vision returned no person instances"
                    : "no stranger face matched a person instance (noInstanceMatch)")
            return Outcome(record: record, maskImagePath: nil, lamaImagePath: nil, miganImagePath: nil)
        }

        // ---- 3. Union mask, crop, 512 scale, binarise + dilate (mask prep).
        let prep: MaskPrep
        let maskPrepMs: Double
        do {
            (prep, maskPrepMs) = try timeMs {
                try prepareMask(segmentation: segmentation, uprightCI: uprightCI,
                                imageWidth: W, imageHeight: H)
            }
        } catch {
            let record = InpaintRecord(
                strangerCount: strangerIndices.count,
                matchedInstances: matchedPairs.count,
                instanceCount: segmentation.instanceCount,
                instanceLimitHit: segmentation.instanceLimitHit,
                matches: segmentation.matches,
                unmatchedStrangerIndices: segmentation.unmatchedStrangerIndices,
                maskAreaFraction: nil, cropRect: nil,
                dilatePx: options.dilatePx, computeUnits: options.computeUnitsLabel,
                timings: InpaintTimings(segmentationMs: segmentationMs, maskPrepMs: 0),
                results: nil, skipped: true, reason: "mask preparation failed: \(error)")
            return Outcome(record: record, maskImagePath: nil, lamaImagePath: nil, miganImagePath: nil)
        }

        // ---- Mask overlay image (original + translucent red hole + stranger boxes).
        var maskImagePath: String? = nil
        do {
            let overlay = try renderMaskOverlay(uprightCI: uprightCI, prep: prep,
                                                faces: faces, matches: segmentation.matches)
            let name = "\(photoName)_inpaint_mask.jpg"
            try saveJPEG(overlay, to: runDir.appendingPathComponent(name))
            maskImagePath = name
        } catch {
            fputs("    [WARN] inpaint mask overlay render failed: \(error)\n", stderr)
        }

        // ---- 4. Both models.
        let lamaResult = runModel(slot: &lamaSlot, packageName: "LaMa512.mlpackage",
                                  suffix: "lama", prep: prep, uprightCI: uprightCI,
                                  runDir: runDir, photoName: photoName)
        let miganResult = runModel(slot: &miganSlot, packageName: "MIGAN512.mlpackage",
                                   suffix: "migan", prep: prep, uprightCI: uprightCI,
                                   runDir: runDir, photoName: photoName)

        // Normalised crop rect in Vision space (bottom-left origin), matching FaceResult.box.
        let cropRect: [Double] = [
            Double(prep.cropRectCI.minX) / Double(W),
            Double(prep.cropRectCI.minY) / Double(H),
            Double(prep.cropRectCI.width) / Double(W),
            Double(prep.cropRectCI.height) / Double(H)
        ]

        let record = InpaintRecord(
            strangerCount: strangerIndices.count,
            matchedInstances: Set(matchedPairs.compactMap { $0.instance }).count,
            instanceCount: segmentation.instanceCount,
            instanceLimitHit: segmentation.instanceLimitHit,
            matches: segmentation.matches,
            unmatchedStrangerIndices: segmentation.unmatchedStrangerIndices,
            maskAreaFraction: prep.maskAreaFraction,
            cropRect: cropRect,
            dilatePx: options.dilatePx,
            computeUnits: options.computeUnitsLabel,
            timings: InpaintTimings(segmentationMs: segmentationMs, maskPrepMs: maskPrepMs),
            results: InpaintResults(lama: lamaResult.result, migan: miganResult.result),
            skipped: nil, reason: nil)
        return Outcome(record: record,
                       maskImagePath: maskImagePath,
                       lamaImagePath: lamaResult.imagePath,
                       miganImagePath: miganResult.imagePath)
    }

    private func skippedRecord(strangerCount: Int, reason: String) -> InpaintRecord {
        InpaintRecord(strangerCount: strangerCount, matchedInstances: 0,
                      instanceCount: nil, instanceLimitHit: nil, matches: nil,
                      unmatchedStrangerIndices: nil, maskAreaFraction: nil, cropRect: nil,
                      dilatePx: options.dilatePx, computeUnits: options.computeUnitsLabel,
                      timings: nil, results: nil, skipped: true, reason: reason)
    }

    // MARK: - 1+2. Segmentation + association

    private struct SegmentationResult {
        let observation: VNInstanceMaskObservation?
        let handler: VNImageRequestHandler
        let instanceCount: Int
        let instanceLimitHit: Bool
        let matches: [InpaintStrangerMatch]
        let unmatchedStrangerIndices: [Int]
        /// Distinct matched instance labels, for the union mask.
        let matchedInstanceSet: IndexSet
    }

    /// Minimum fraction of a stranger's face box that an instance mask must
    /// cover before we accept the association. Low on purpose (Stage 0): the
    /// face box sits inside the person's mask, so genuine matches score high;
    /// this floor only rejects grazing overlaps from adjacent people.
    private static let minFaceCoverage = 0.10

    private func segmentAndAssociate(uprightCI: CIImage, faces: [FaceResult],
                                     strangerIndices: [Int]) throws -> SegmentationResult {
        // Vision needs a CGImage; render the upright CI once.
        guard let uprightCG = sharedCIContext.createCGImage(uprightCI, from: uprightCI.extent) else {
            throw InpaintError.cannotRasterise
        }
        let handler = VNImageRequestHandler(cgImage: uprightCG, options: [:])
        let request = VNGeneratePersonInstanceMaskRequest()
        try handler.perform([request])

        guard let observation = request.results?.first else {
            return SegmentationResult(observation: nil, handler: handler, instanceCount: 0,
                                      instanceLimitHit: false,
                                      matches: strangerIndices.map {
                                          InpaintStrangerMatch(faceIndex: $0, instance: nil, coverage: 0)
                                      },
                                      unmatchedStrangerIndices: strangerIndices,
                                      matchedInstanceSet: IndexSet())
        }
        if (request.results?.count ?? 0) > 1 {
            // Vision documents one observation carrying all instances; note it if that changes.
            fputs("    [WARN] inpaint: \(request.results!.count) instance-mask observations — using the first\n", stderr)
        }

        let instances = observation.allInstances
        // Honest cap detection: Vision stops at 4 instances. If it maxed out and
        // the frame has more faces than instances, some person had no instance.
        let instanceLimitHit = instances.count >= 4 && faces.count > instances.count

        // Associate each stranger with the instance whose LOW-RES label map best
        // covers the face box (fractional coverage inside the box).
        var matches: [InpaintStrangerMatch] = []
        var unmatched: [Int] = []
        var matchedSet = IndexSet()
        for faceIndex in strangerIndices {
            let (best, coverage) = bestInstance(forBox: faces[faceIndex].box,
                                                labelMap: observation.instanceMask,
                                                instances: instances)
            if let best, coverage >= Self.minFaceCoverage {
                matches.append(InpaintStrangerMatch(faceIndex: faceIndex, instance: best,
                                                    coverage: coverage))
                matchedSet.insert(best)
            } else {
                matches.append(InpaintStrangerMatch(faceIndex: faceIndex, instance: nil,
                                                    coverage: coverage))
                unmatched.append(faceIndex)
            }
        }

        return SegmentationResult(observation: observation, handler: handler,
                                  instanceCount: instances.count,
                                  instanceLimitHit: instanceLimitHit,
                                  matches: matches, unmatchedStrangerIndices: unmatched,
                                  matchedInstanceSet: matchedSet)
    }

    /// Scans the low-res instance label map (UInt8, pixel value = instance label,
    /// 0 = background) inside the face box and returns the instance with the
    /// highest fractional coverage. Face box is Vision-normalised (bottom-left
    /// origin); the label map's rows run top-to-bottom.
    private func bestInstance(forBox box: [Double], labelMap: CVPixelBuffer,
                              instances: IndexSet) -> (instance: Int?, coverage: Double) {
        guard box.count == 4, !instances.isEmpty else { return (nil, 0) }
        CVPixelBufferLockBaseAddress(labelMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labelMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(labelMap) else { return (nil, 0) }
        let mw = CVPixelBufferGetWidth(labelMap)
        let mh = CVPixelBufferGetHeight(labelMap)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(labelMap)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let x0 = max(0, Int(box[0] * Double(mw)))
        let x1 = min(mw, Int((box[0] + box[2]) * Double(mw)).advanced(by: 1))
        let yTopNorm = 1.0 - box[1] - box[3]
        let y0 = max(0, Int(yTopNorm * Double(mh)))
        let y1 = min(mh, Int((yTopNorm + box[3]) * Double(mh)).advanced(by: 1))
        guard x1 > x0, y1 > y0 else { return (nil, 0) }

        var counts: [Int: Int] = [:]
        var total = 0
        for y in y0..<y1 {
            let row = ptr + y * bytesPerRow
            for x in x0..<x1 {
                let label = Int(row[x])
                if label != 0 { counts[label, default: 0] += 1 }
                total += 1
            }
        }
        guard total > 0,
              let (bestLabel, bestCount) = counts.filter({ instances.contains($0.key) })
                  .max(by: { $0.value < $1.value })
        else { return (nil, 0) }
        return (bestLabel, Double(bestCount) / Double(total))
    }

    // MARK: - 3. Mask preparation

    private struct MaskPrep {
        /// Working crop in CI (bottom-left origin) pixel coordinates.
        let cropRectCI: CGRect
        /// Full-res union mask (soft, un-dilated) as a CIImage in image space.
        let unionMaskCI: CIImage
        /// 512x512 binarised + dilated hole mask (white = hole) — the model input.
        let modelMask512: CIImage
        /// 512x512 crop of the image — the model's `image` input buffer.
        let imageBuffer: CVPixelBuffer
        /// The model mask rendered to a OneComponent8 buffer.
        let maskBuffer: CVPixelBuffer
        let maskAreaFraction: Double
    }

    private func prepareMask(segmentation: SegmentationResult, uprightCI: CIImage,
                             imageWidth W: Int, imageHeight H: Int) throws -> MaskPrep {
        guard let observation = segmentation.observation else { throw InpaintError.noObservation }

        // Full-res union mask for all matched instances (OneComponent32Float).
        let unionBuffer = try observation.generateScaledMaskForImage(
            forInstances: segmentation.matchedInstanceSet, from: segmentation.handler)

        // Union bbox in top-left buffer coordinates.
        guard let bboxTop = maskBoundingBox(unionBuffer, threshold: 0.5) else {
            throw InpaintError.emptyUnionMask
        }

        // Expand by 50% each side, make squarish, clamp to the image.
        let cropTop = squarishExpandedRect(bboxTop, imageWidth: W, imageHeight: H)
        // Convert to CI coordinates (bottom-left origin).
        let cropCI = CGRect(x: cropTop.minX, y: CGFloat(H) - cropTop.maxY,
                            width: cropTop.width, height: cropTop.height)

        let side = CGFloat(inpaintModelSide)
        let toModelSpace = { (image: CIImage) -> CIImage in
            image.cropped(to: cropCI)
                .transformed(by: CGAffineTransform(translationX: -cropCI.minX, y: -cropCI.minY))
                .transformed(by: CGAffineTransform(scaleX: side / cropCI.width,
                                                   y: side / cropCI.height))
                .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        }

        let unionMaskCI = CIImage(cvPixelBuffer: unionBuffer)
        // Binarise then dilate at the 512 scale (the --inpaint-dilate radius is
        // defined at 512). White = hole, the shared LaMa/MI-GAN convention.
        var mask512 = toModelSpace(unionMaskCI)
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.5])
        if options.dilatePx > 0 {
            mask512 = mask512
                .applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": options.dilatePx])
                .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        }

        let image512 = toModelSpace(uprightCI)

        guard let imageBuffer = makePixelBuffer(width: inpaintModelSide, height: inpaintModelSide,
                                                format: kCVPixelFormatType_32BGRA),
              let maskBuffer = makePixelBuffer(width: inpaintModelSide, height: inpaintModelSide,
                                               format: kCVPixelFormatType_OneComponent8)
        else { throw InpaintError.cannotAllocateBuffer }

        sharedCIContext.render(image512, to: imageBuffer,
                               bounds: CGRect(x: 0, y: 0, width: side, height: side),
                               colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        sharedCIContext.render(mask512, to: maskBuffer,
                               bounds: CGRect(x: 0, y: 0, width: side, height: side),
                               colorSpace: CGColorSpaceCreateDeviceGray())

        return MaskPrep(cropRectCI: cropCI,
                        unionMaskCI: unionMaskCI,
                        modelMask512: mask512,
                        imageBuffer: imageBuffer,
                        maskBuffer: maskBuffer,
                        maskAreaFraction: nonzeroFraction(maskBuffer))
    }

    /// Bounding box (top-left origin pixel coords) of mask values > threshold in
    /// a OneComponent32Float buffer; nil when the mask is empty.
    private func maskBoundingBox(_ buffer: CVPixelBuffer, threshold: Float) -> CGRect? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer) / MemoryLayout<Float>.size
        let ptr = base.assumingMemoryBound(to: Float.self)

        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            let row = ptr + y * stride
            for x in 0..<w where row[x] > threshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// Union bbox -> working crop: +50% each side, then expand the shorter axis
    /// toward square (centered), everything clamped to the image bounds.
    private func squarishExpandedRect(_ bbox: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect {
        var rect = bbox.insetBy(dx: -bbox.width * 0.5, dy: -bbox.height * 0.5)
        let side = max(rect.width, rect.height)
        rect = rect.insetBy(dx: -(side - rect.width) / 2, dy: -(side - rect.height) / 2)
        rect = rect.intersection(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
        return rect.integral.intersection(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
    }

    private func nonzeroFraction(_ buffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var count = 0
        for y in 0..<h {
            let row = ptr + y * bytesPerRow
            for x in 0..<w where row[x] > 0 { count += 1 }
        }
        return Double(count) / Double(w * h)
    }

    // MARK: - 4. Model execution + composite

    private func runModel(slot: inout ModelSlot, packageName: String, suffix: String,
                          prep: MaskPrep, uprightCI: CIImage,
                          runDir: URL, photoName: String)
        -> (result: InpaintModelResult, imagePath: String?) {
        // Lazy compile + load, once per run.
        if case .notLoaded = slot {
            slot = loadModel(packageName: packageName)
        }
        switch slot {
        case .notLoaded:
            fatalError("unreachable")
        case .unavailable(let reason):
            return (InpaintModelResult(ok: false, imagePath: nil, predictMs: nil,
                                       compositeMs: nil, compileMs: nil, loadMs: nil,
                                       reason: reason), nil)
        case .loaded(var loaded):
            // One-time costs reported on the first photo that used this model.
            let compileMs = loaded.oneTimeCostsReported ? nil : loaded.compileMs
            let loadMs = loaded.oneTimeCostsReported ? nil : loaded.loadMs
            loaded.oneTimeCostsReported = true
            slot = .loaded(loaded)

            do {
                let provider = try MLDictionaryFeatureProvider(dictionary: [
                    "image": MLFeatureValue(pixelBuffer: prep.imageBuffer),
                    "mask": MLFeatureValue(pixelBuffer: prep.maskBuffer)
                ])
                let (prediction, predictMs) = try timeMs {
                    try loaded.model.prediction(from: provider)
                }
                guard let outputBuffer = prediction.featureValue(for: "output")?.imageBufferValue else {
                    throw InpaintError.noOutputImage
                }
                let name = "\(photoName)_inpaint_\(suffix).jpg"
                let (_, compositeMs) = try timeMs {
                    let composited = try compositeFill(outputBuffer: outputBuffer, prep: prep,
                                                       uprightCI: uprightCI)
                    try saveJPEG(composited, to: runDir.appendingPathComponent(name))
                }
                return (InpaintModelResult(ok: true, imagePath: name, predictMs: predictMs,
                                           compositeMs: compositeMs, compileMs: compileMs,
                                           loadMs: loadMs, reason: nil), name)
            } catch {
                return (InpaintModelResult(ok: false, imagePath: nil, predictMs: nil,
                                           compositeMs: nil, compileMs: compileMs, loadMs: loadMs,
                                           reason: "predict/composite failed: \(error)"), nil)
            }
        }
    }

    /// Compiles (with an .mlmodelc cache under models/.compiled/) and loads one
    /// package. A missing package is a RECORDED reason, not a crash — the other
    /// model still runs.
    private func loadModel(packageName: String) -> ModelSlot {
        let packageURL = modelsDir.appendingPathComponent(packageName)
        guard FileManager.default.fileExists(atPath: packageURL.path) else {
            return .unavailable(reason: "model package missing: models/\(packageName) — regenerate with scripts/convert-*.sh")
        }
        do {
            let compiledDir = modelsDir.appendingPathComponent(".compiled")
            let compiledURL = compiledDir
                .appendingPathComponent((packageName as NSString).deletingPathExtension)
                .appendingPathExtension("mlmodelc")

            var compileMs: Double = 0
            let packageMtime = newestModificationDate(under: packageURL)
            let compiledMtime = modificationDate(atPath: compiledURL.path)
            if compiledMtime == nil || compiledMtime! < packageMtime {
                let (tempURL, ms) = try timeMs { try MLModel.compileModel(at: packageURL) }
                compileMs = ms
                try FileManager.default.createDirectory(at: compiledDir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: compiledURL.path) {
                    try FileManager.default.removeItem(at: compiledURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: compiledURL)
            }

            let config = MLModelConfiguration()
            config.computeUnits = options.computeUnits
            let (model, loadMs) = try timeMs { try MLModel(contentsOf: compiledURL, configuration: config) }
            print("    [inpaint] \(packageName) ready (compile \(fmt(compileMs)) ms, load \(fmt(loadMs)) ms, compute \(options.computeUnitsLabel))")
            return .loaded(LoadedModel(model: model, compileMs: compileMs, loadMs: loadMs))
        } catch {
            return .unavailable(reason: "compile/load failed for models/\(packageName): \(error)")
        }
    }

    private func modificationDate(atPath path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// Newest modification date of any file under a directory (the .mlpackage is
    /// a bundle; its top-level mtime does not change when contents do).
    private func newestModificationDate(under url: URL) -> Date {
        var newest = modificationDate(atPath: url.path) ?? .distantPast
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for case let file as URL in enumerator {
                if let d = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   d > newest {
                    newest = d
                }
            }
        }
        return newest
    }

    /// Pastes ONLY the hole pixels (mask region, small feather at the edge) from
    /// the model's 512 output back into the full-res upright image.
    private func compositeFill(outputBuffer: CVPixelBuffer, prep: MaskPrep,
                               uprightCI: CIImage) throws -> NSImage {
        let side = CGFloat(inpaintModelSide)
        let crop = prep.cropRectCI
        let toImageSpace = { (image: CIImage) -> CIImage in
            image.transformed(by: CGAffineTransform(scaleX: crop.width / side,
                                                    y: crop.height / side))
                .transformed(by: CGAffineTransform(translationX: crop.minX, y: crop.minY))
                .cropped(to: crop)
        }

        let fillFull = toImageSpace(CIImage(cvPixelBuffer: outputBuffer))
        // Feather the binary hole edge slightly (2-3 px at 512 scale) so the
        // paste has no hard seam; outside the crop the mask samples as black.
        let featheredMask512 = prep.modelMask512
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 2.5])
            .cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        let maskFull = toImageSpace(featheredMask512)

        let blended = fillFull.composited(over: uprightCI)
            .applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: uprightCI,
                kCIInputMaskImageKey: maskFull
            ])

        guard let cg = sharedCIContext.createCGImage(blended, from: uprightCI.extent) else {
            throw InpaintError.cannotRasterise
        }
        let size = NSSize(width: uprightCI.extent.width, height: uprightCI.extent.height)
        return NSImage(cgImage: cg, size: size)
    }

    // MARK: - Mask overlay render

    /// Original image with the (dilated) hole tinted translucent red plus a box
    /// per stranger face labelled with its matched instance + coverage.
    private func renderMaskOverlay(uprightCI: CIImage, prep: MaskPrep,
                                   faces: [FaceResult],
                                   matches: [InpaintStrangerMatch]) throws -> NSImage {
        let side = CGFloat(inpaintModelSide)
        let crop = prep.cropRectCI
        let maskFull = prep.modelMask512
            .transformed(by: CGAffineTransform(scaleX: crop.width / side,
                                               y: crop.height / side))
            .transformed(by: CGAffineTransform(translationX: crop.minX, y: crop.minY))
            .cropped(to: crop)

        let red = CIImage(color: CIColor(red: 1, green: 0.1, blue: 0.1, alpha: 0.45))
            .cropped(to: uprightCI.extent)
        let tinted = red.composited(over: uprightCI)
        let overlaid = tinted.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: uprightCI,
            kCIInputMaskImageKey: maskFull
        ])

        guard let cg = sharedCIContext.createCGImage(overlaid, from: uprightCI.extent) else {
            throw InpaintError.cannotRasterise
        }

        let w = uprightCI.extent.width, h = uprightCI.extent.height
        let size = NSSize(width: w, height: h)
        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }
        NSImage(cgImage: cg, size: size).draw(in: NSRect(origin: .zero, size: size))

        let ctx = NSGraphicsContext.current!.cgContext
        for match in matches {
            let face = faces[match.faceIndex]
            guard face.box.count == 4 else { continue }
            let rect = CGRect(x: CGFloat(face.box[0]) * w, y: CGFloat(face.box[1]) * h,
                              width: CGFloat(face.box[2]) * w, height: CGFloat(face.box[3]) * h)
            ctx.setStrokeColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1))
            ctx.setLineWidth(3)
            ctx.stroke(rect)

            let text = match.instance.map {
                "s\(match.faceIndex) inst \($0) cov \(String(format: "%.2f", match.coverage))"
            } ?? "s\(match.faceIndex) NO INSTANCE MATCH"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold),
                .foregroundColor: NSColor.white,
                .backgroundColor: match.instance == nil ? NSColor.systemOrange : NSColor.systemRed
            ]
            NSAttributedString(string: text, attributes: attrs)
                .draw(at: CGPoint(x: rect.minX + 4, y: rect.maxY + 2))
        }

        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.white,
            .backgroundColor: NSColor(calibratedWhite: 0, alpha: 0.6)
        ]
        NSAttributedString(string: "inpaint mask (dilate \(options.dilatePx)px @512)", attributes: headerAttrs)
            .draw(at: CGPoint(x: 8, y: h - 20))

        return image
    }

    // MARK: - Small helpers

    private func makePixelBuffer(width: Int, height: Int, format: OSType) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attrs as CFDictionary, &pb)
        return pb
    }

    private func fmt(_ ms: Double) -> String { String(format: "%.0f", ms) }
}

/// Wall-clock timer for stage phases; returns (result, elapsed ms).
func timeMs<T>(_ body: () throws -> T) rethrows -> (T, Double) {
    let t0 = DispatchTime.now()
    let result = try body()
    let ms = Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000
    return (result, ms)
}

enum InpaintError: Error {
    case cannotRasterise
    case noObservation
    case emptyUnionMask
    case cannotAllocateBuffer
    case noOutputImage
}
