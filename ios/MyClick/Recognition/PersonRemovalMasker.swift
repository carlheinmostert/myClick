import CoreImage
import CoreGraphics
import Vision
import os

/// The masks the removal pipeline needs from one instance segmentation (Obscure Styles design spec section 4.2):
///   - `target`     — white over the TAPPED stranger's person instance (the pixels to erase).
///   - `keptUnion`  — white over the union of every KEPT subject's person instance (the pixels to protect); nil
///                    when no kept face resolves to an instance.
///   - `targetMatched` — whether the tapped stranger's face box resolved to a person instance at all.
/// Both masks are full-resolution CIImages on a black full-extent canvas (bottom-left origin, CoreImage space).
struct RemovalMasks {
    let target: CIImage
    let keptUnion: CIImage?
    let targetMatched: Bool
}

/// Produces the target + kept masks for a single removal, reusing the DoF option's shipped instance-segmentation
/// seam (`PersonInstanceMasker.bestInstance` + `generateScaledMaskForImage`). The protocol lets `PersonRemover`
/// tests inject a fake; the real implementation runs Vision synchronously (one-shot still path only).
protocol PersonRemovalMasking {
    /// - `image`: the full-res upright CGImage.
    /// - `targetFaceRect`: the tapped stranger's face box, full-res pixels, TOP-LEFT origin (`FaceRecord.rect`).
    /// - `keptFaceRects`: the recognised subjects' face boxes to protect, same convention.
    /// Returns nil on a segmentation failure or zero instances (fail-closed — the caller refuses the removal).
    func masks(in image: CGImage, targetFaceRect: CGRect, keptFaceRects: [CGRect]) -> RemovalMasks?
}

struct PersonRemovalMasker: PersonRemovalMasking {
    private static let log = Logger(subsystem: "camera.myclick", category: "PersonRemovalMasker")

    func masks(in image: CGImage, targetFaceRect: CGRect, keptFaceRects: [CGRect]) -> RemovalMasks? {
        guard image.width > 0, image.height > 0 else { return nil }
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)

        let request = VNGeneratePersonInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            Self.log.error("Removal segmentation failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let observation = request.results?.first else { return nil }
        let instances = observation.allInstances
        guard !instances.isEmpty else { return nil }

        // The tapped stranger's instance (best label coverage over its face box).
        let (targetInstance, targetCoverage) = PersonInstanceMasker.bestInstance(
            forFaceRect: targetFaceRect, imageSize: extent.size,
            labelMap: observation.instanceMask, instances: instances)
        let targetMatched = targetInstance != nil && targetCoverage >= PersonInstanceMasker.minFaceCoverage
        guard targetMatched, let targetInstance else {
            // Honest: the stranger's face matched no person instance — the caller refuses ("can't find them").
            return RemovalMasks(target: CIImage(color: .black).cropped(to: extent),
                                keptUnion: nil, targetMatched: false)
        }

        let target: CIImage
        do {
            let buffer = try observation.generateScaledMaskForImage(
                forInstances: IndexSet(integer: targetInstance), from: handler)
            target = Self.normalised(CIImage(cvPixelBuffer: buffer), extent: extent)
        } catch {
            Self.log.error("Target mask generation failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }

        // The kept subjects' union — every instance a kept face resolves to, EXCLUDING the target instance (a
        // kept face that mis-resolves onto the target instance must not veto its own removal-adjacent overlap).
        var keptSet = IndexSet()
        for rect in keptFaceRects {
            let (best, coverage) = PersonInstanceMasker.bestInstance(
                forFaceRect: rect, imageSize: extent.size,
                labelMap: observation.instanceMask, instances: instances)
            if let best, best != targetInstance, coverage >= PersonInstanceMasker.minFaceCoverage {
                keptSet.insert(best)
            }
        }
        var keptUnion: CIImage? = nil
        if !keptSet.isEmpty {
            do {
                let buffer = try observation.generateScaledMaskForImage(forInstances: keptSet, from: handler)
                keptUnion = Self.normalised(CIImage(cvPixelBuffer: buffer), extent: extent)
            } catch {
                Self.log.error("Kept-union mask generation failed: \(error.localizedDescription, privacy: .public)")
                return nil   // fail-closed: we could not measure entanglement, so refuse rather than risk a bad fill
            }
        }

        return RemovalMasks(target: target, keptUnion: keptUnion, targetMatched: true)
    }

    /// Composite a (possibly partial-extent) mask onto an opaque black full-extent canvas so downstream
    /// clamp/feather cannot smear its edge colour outward — the same defensive idiom `PersonInstanceMasker` uses.
    private static func normalised(_ mask: CIImage, extent: CGRect) -> CIImage {
        let black = CIImage(color: .black).cropped(to: extent)
        return mask
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: black])
            .cropped(to: extent)
    }
}
