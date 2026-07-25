import CoreImage
import CoreGraphics
import CoreVideo
import Vision
import os

/// Produces the UNION mask of the person INSTANCES that contain a photo's KEPT faces (white =
/// keep sharp), for the fake depth-of-field option (Obscure Styles spec section 4.1 / section 8).
/// Instance segmentation — not the whole-frame `PersonSegmenter` silhouette — because DoF must
/// keep ONLY the recognised people sharp: per-pixel instance masks resolve interleaved
/// stranger/subject bodies (a stranger's arm across your child's shoulder) correctly.
/// The protocol lets tests inject a fake; the real implementation runs Vision synchronously
/// (one-shot still path only — never per live frame).
protocol PersonInstanceMasking {
    /// A full-resolution mask (white = the union of every person instance containing a kept face)
    /// as a CIImage at the input image's size, or nil on ANY failure — a Vision error, zero
    /// instances, or no kept face matching any instance. `keptFaceRects` are full-res image
    /// pixels, TOP-LEFT origin (the `FaceRecord.rect` convention). The caller treats nil as
    /// "depth-of-field UNAVAILABLE for this photo" (fail-closed: the option refuses; nothing is
    /// rendered or persisted — never a leak).
    func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage?

    /// Segment the person instance(s) under a brushed region-of-interest, scoped to a crop around it —
    /// the shared "brush to indicate people" plumbing (DoF refine + person removal). nil on any failure
    /// (fail-closed). A default no-op is provided so fakes that only exercise the kept-union path need
    /// not implement it.
    func roiScopedMask(in image: CGImage, roi: CGRect) -> CIImage?
}

extension PersonInstanceMasking {
    func roiScopedMask(in image: CGImage, roi: CGRect) -> CIImage? { nil }
}

/// Real Vision implementation: `VNGeneratePersonInstanceMaskRequest` (iOS 17+), the production
/// successor of the Stage-0 bench spike (`InpaintStage.swift`, commit f1934244) — the same
/// label-map association and `generateScaledMaskForImage` union, adapted to top-left pixel face
/// rects, plus CROP RECOVERY for Apple's four-instance cap (spec section 8).
struct PersonInstanceMasker: PersonInstanceMasking {
    /// Apple's instance API returns at most the 4 most prominent people (spec section 8). When the
    /// cap is hit and a kept face matched no instance, `keptUnionMask` re-runs segmentation on a
    /// crop around that face and stitches the recovered mask in — so a recognised person outside
    /// the top four is still recovered.
    static let visionInstanceCap = 4

    /// Minimum fraction of a kept face's box that an instance's label pixels must cover before
    /// the association is accepted — the same 0.10 floor the Stage-0 bench used: the face box
    /// sits inside its person's mask, so genuine matches score high; the floor only rejects
    /// grazing overlaps from adjacent people.
    static let minFaceCoverage = 0.10

    /// The recovery crop's side around an unmatched kept face, as a multiple of the face box's
    /// longest side. 4x gives the instance model head + torso context to find the person.
    static let recoveryCropScale: CGFloat = 4.0

    private static let log = Logger(subsystem: "camera.myclick", category: "PersonInstanceMasker")

    func keptUnionMask(in image: CGImage, keptFaceRects: [CGRect]) -> CIImage? {
        guard !keptFaceRects.isEmpty, image.width > 0, image.height > 0 else { return nil }
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)

        let request = VNGeneratePersonInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            // Fail-closed: the DoF option is simply unavailable for this photo. Log loud so a
            // Vision failure is visible in Console.app, not a silent "DoF never works" report.
            Self.log.error("Person-instance segmentation failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let observation = request.results?.first else { return nil }
        let instances = observation.allInstances
        guard !instances.isEmpty else { return nil }

        // Associate each kept face with the instance whose label pixels best cover its box.
        var matched = IndexSet()
        var unmatchedRects: [CGRect] = []
        for rect in keptFaceRects {
            let (best, coverage) = Self.bestInstance(forFaceRect: rect, imageSize: extent.size,
                                                     labelMap: observation.instanceMask,
                                                     instances: instances)
            if let best, coverage >= Self.minFaceCoverage {
                matched.insert(best)
            } else {
                unmatchedRects.append(rect)
            }
        }

        // Union of every matched instance at full image resolution — ONE call does the union
        // (spec section 8: the union of ALL recognised instances' masks stays sharp, per-pixel).
        var union: CIImage?
        if !matched.isEmpty {
            do {
                let buffer = try observation.generateScaledMaskForImage(forInstances: matched,
                                                                        from: handler)
                union = CIImage(cvPixelBuffer: buffer)
            } catch {
                Self.log.error("Union mask generation failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }

        // THE FOUR-INSTANCE-CAP MITIGATION (spec section 8): Vision returns at most the 4 most
        // prominent people, so a recognised subject in a crowd can miss out. Re-run segmentation
        // on a crop centred on each unmatched kept face and stitch the recovered mask in. A crop
        // that still fails just leaves that subject in the bokeh (over-blur — safe, never a leak).
        if Self.capMitigationNeeded(instanceCount: instances.count,
                                    unmatchedKeptCount: unmatchedRects.count) {
            for rect in unmatchedRects {
                guard let recovered = recoveredMask(around: rect, in: image) else {
                    Self.log.info("Cap recovery found no instance for a kept face; it stays soft (over-blur only).")
                    continue
                }
                union = union.map {
                    recovered.applyingFilter("CIMaximumCompositing",
                                             parameters: [kCIInputBackgroundImageKey: $0])
                } ?? recovered
            }
        }

        guard let union else { return nil }   // no kept face resolved to ANY instance — unavailable
        // Normalise onto an opaque black full-extent canvas: a stitched crop mask has a PARTIAL
        // extent, and a downstream clamp/feather of a partial mask would smear its edge colour
        // outward. Max-compositing over black yields a well-defined full-extent grayscale mask.
        let black = CIImage(color: CIColor.black).cropped(to: extent)
        return union
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: black])
            .cropped(to: extent)
    }

    /// CAP RECOVERY for one unmatched kept face: crop a square `recoveryCropScale` x the face's
    /// longest side around it, re-run instance segmentation on the crop (the face is now dominant,
    /// so it survives the top-4 ranking), pick its instance, and translate the crop's mask back
    /// into full-image position. nil when the crop yields nothing — the caller degrades to
    /// over-blur for that face, never a leak.
    private func recoveredMask(around faceRect: CGRect, in image: CGImage) -> CIImage? {
        let imageRect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let side = max(faceRect.width, faceRect.height) * Self.recoveryCropScale
        let crop = CGRect(x: faceRect.midX - side / 2, y: faceRect.midY - side / 2,
                          width: side, height: side).intersection(imageRect).integral
        guard crop.width >= 32, crop.height >= 32, let cropped = image.cropping(to: crop) else {
            return nil
        }

        let request = VNGeneratePersonInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cropped, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let observation = request.results?.first else { return nil }
        let instances = observation.allInstances
        guard !instances.isEmpty else { return nil }

        // The face's rect translated into the crop's local (top-left) pixel space.
        let localFace = faceRect.offsetBy(dx: -crop.minX, dy: -crop.minY)
        let (best, coverage) = Self.bestInstance(forFaceRect: localFace, imageSize: crop.size,
                                                 labelMap: observation.instanceMask,
                                                 instances: instances)
        guard let best, coverage >= Self.minFaceCoverage else { return nil }
        let buffer: CVPixelBuffer
        do {
            buffer = try observation.generateScaledMaskForImage(forInstances: IndexSet(integer: best),
                                                                from: handler)
        } catch { return nil }
        // Place the crop-sized mask at the crop's position in FULL-IMAGE CoreImage space
        // (bottom-left origin): CI y of the crop's lower edge = imageHeight - crop.maxY(top-left).
        let mask = CIImage(cvPixelBuffer: buffer)
        return mask.transformed(by: CGAffineTransform(translationX: crop.minX,
                                                      y: CGFloat(image.height) - crop.maxY))
    }

    /// Whether the cap mitigation should run: Vision maxed out its instance budget AND at least
    /// one kept face found no instance. Below the cap an unmatched face means Vision genuinely
    /// saw no person there — a crop re-run has nothing more to find.
    static func capMitigationNeeded(instanceCount: Int, unmatchedKeptCount: Int) -> Bool {
        instanceCount >= visionInstanceCap && unmatchedKeptCount > 0
    }

    // MARK: - ROI-scoped segmentation (the reusable brush → person-instance plumbing)

    /// The crop a brushed-ROI segmentation runs on: the ROI padded outward by `paddingFraction` of its
    /// longest side (so the instance model gets head + shoulder context around a stroke), clamped to the
    /// image and made pixel-integral. nil when the padded ROI does not overlap the image or is too small
    /// to segment. PURE (no Vision) so the crop math is unit-tested off-device — the same fail-closed
    /// clamping the `recoveredMask` cap-recovery uses, hoisted for the brush path to share.
    static func scopedCrop(roi: CGRect, imageSize: CGSize, paddingFraction: CGFloat = 0.35,
                           minSide: CGFloat = 32) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0, roi.width > 0, roi.height > 0 else { return nil }
        let pad = max(roi.width, roi.height) * paddingFraction
        let imageRect = CGRect(x: 0, y: 0, width: imageSize.width, height: imageSize.height)
        let crop = roi.insetBy(dx: -pad, dy: -pad).intersection(imageRect).integral
        guard !crop.isNull, crop.width >= minSide, crop.height >= minSide else { return nil }
        return crop
    }

    /// Segment the person instance(s) under a brushed ROI, scoped to a crop around that ROI (Obscure
    /// Styles design spec section 4.1/4.2 — the shared "brush to indicate people" plumbing). Returns the
    /// UNION of every person instance the crop finds, translated back into FULL-image CoreImage space
    /// (bottom-left origin), normalised onto an opaque black full-extent canvas — the same shape
    /// `keptUnionMask` returns, so the DoF composite and the removal tracer can both consume it. nil on
    /// ANY failure (bad ROI, a Vision error, no instance): fail-closed — the caller keeps its safe
    /// default (DoF over-blurs / removal refuses), never a leak.
    ///
    /// DEVICE-TRUTH: positive person segmentation needs a real photo on device; the camera-less
    /// simulator can't segment synthetic images, so the LOGIC (crop math, fail-closed nil) is unit-tested
    /// and the actual mask is judged on the iPhone.
    func roiScopedMask(in image: CGImage, roi: CGRect) -> CIImage? {
        let imageSize = CGSize(width: image.width, height: image.height)
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let crop = Self.scopedCrop(roi: roi, imageSize: imageSize),
              let cropped = image.cropping(to: crop) else { return nil }

        let request = VNGeneratePersonInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cropped, options: [:])
        do { try handler.perform([request]) } catch {
            Self.log.error("ROI-scoped segmentation failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let observation = request.results?.first else { return nil }
        let instances = observation.allInstances
        guard !instances.isEmpty else { return nil }
        let buffer: CVPixelBuffer
        do {
            buffer = try observation.generateScaledMaskForImage(forInstances: instances, from: handler)
        } catch {
            Self.log.error("ROI-scoped mask generation failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        // Place the crop-sized mask at the crop's position in FULL-image CoreImage (bottom-left) space,
        // then normalise onto a black full-extent canvas so a downstream clamp/feather can't smear the
        // partial crop's edge colour across the whole image.
        let placed = CIImage(cvPixelBuffer: buffer)
            .transformed(by: CGAffineTransform(translationX: crop.minX,
                                               y: CGFloat(image.height) - crop.maxY))
        let black = CIImage(color: .black).cropped(to: extent)
        return placed
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: black])
            .cropped(to: extent)
    }

    /// Scans the LOW-RES instance label map (UInt8, pixel value = instance label, 0 = background)
    /// inside the face box and returns the instance with the highest fractional coverage.
    /// `faceRect` is TOP-LEFT-origin pixels of an image of `imageSize`; the label map's rows also
    /// run top-to-bottom, so the mapping is a plain proportional scale (no y-flip — unlike the
    /// Vision-normalised bottom-left boxes the Stage-0 bench converted).
    static func bestInstance(forFaceRect faceRect: CGRect, imageSize: CGSize,
                             labelMap: CVPixelBuffer,
                             instances: IndexSet) -> (instance: Int?, coverage: Double) {
        guard imageSize.width > 0, imageSize.height > 0, !instances.isEmpty else { return (nil, 0) }
        CVPixelBufferLockBaseAddress(labelMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labelMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(labelMap) else { return (nil, 0) }
        let mw = CVPixelBufferGetWidth(labelMap)
        let mh = CVPixelBufferGetHeight(labelMap)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(labelMap)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let x0 = max(0, Int(faceRect.minX / imageSize.width * CGFloat(mw)))
        let x1 = min(mw, Int(faceRect.maxX / imageSize.width * CGFloat(mw)) + 1)
        let y0 = max(0, Int(faceRect.minY / imageSize.height * CGFloat(mh)))
        let y1 = min(mh, Int(faceRect.maxY / imageSize.height * CGFloat(mh)) + 1)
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
}
