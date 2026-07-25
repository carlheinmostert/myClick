import CoreVideo

/// The ENTANGLEMENT GATE for person removal (Obscure Styles design spec section 4.2): removal must REFUSE when
/// the stranger being removed is too entangled with a KEPT subject for a plausible fill (overlapping bodies,
/// held hands, an arm across a shoulder). Erasing then would either tear a hole through someone the user is
/// keeping or leave an obvious artefact. Fail-loud: the tap declines with a plain-English reason and the
/// stranger stays obscured in the current style — never a silently bad fill.
///
/// Pure over the two rasterised OneComponent8 masks (white = the pixels that region covers), so the policy is
/// unit-testable with no Vision, no model, no images. The measure is the fraction of the DILATED removal mask
/// that also falls inside a kept subject's mask — an overlap ratio, not raw pixel count, so it is invariant to
/// how large the stranger is in frame.
enum RemovalEntanglement {
    /// The default overlap ceiling. Above this fraction of the removal mask overlapping a kept subject, the
    /// removal is refused. Deliberately low: a stranger genuinely clear of the kept people scores ~0 (only the
    /// dilation margin can graze), while any real body overlap climbs well past it. A NAMED tuning constant.
    static let defaultOverlapThreshold = 0.08

    /// The STRICTER ceiling the brush-driven removal v2 uses (person-removal v2, spec section 4.2 — "make the
    /// entanglement guard stricter"). Half the default: a brush-traced target that even lightly overlaps a kept
    /// subject's body refuses rather than risk smearing a person the user is keeping. `PersonRemover` erases
    /// through this threshold, so every removal (detected or traced) is guarded harder than v1's 0.08.
    static let strictOverlapThreshold = 0.04

    /// Fraction of the removal mask's white pixels that are ALSO white in the kept mask (0 when the removal mask
    /// is empty). Both buffers must be OneComponent8 and the same size; a size mismatch or a lock failure yields
    /// 1.0 — the fail-closed reading (treat as fully entangled -> refuse), never a spurious "safe to remove".
    static func overlapFraction(removalMask: CVPixelBuffer, keptMask: CVPixelBuffer) -> Double {
        let w = CVPixelBufferGetWidth(removalMask)
        let h = CVPixelBufferGetHeight(removalMask)
        guard w > 0, h > 0,
              CVPixelBufferGetWidth(keptMask) == w, CVPixelBufferGetHeight(keptMask) == h else { return 1.0 }

        CVPixelBufferLockBaseAddress(removalMask, .readOnly)
        CVPixelBufferLockBaseAddress(keptMask, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(removalMask, .readOnly)
            CVPixelBufferUnlockBaseAddress(keptMask, .readOnly)
        }
        guard let rBase = CVPixelBufferGetBaseAddress(removalMask),
              let kBase = CVPixelBufferGetBaseAddress(keptMask) else { return 1.0 }
        let rStride = CVPixelBufferGetBytesPerRow(removalMask)
        let kStride = CVPixelBufferGetBytesPerRow(keptMask)
        let r = rBase.assumingMemoryBound(to: UInt8.self)
        let k = kBase.assumingMemoryBound(to: UInt8.self)

        var removalWhite = 0, both = 0
        for y in 0..<h {
            let rrow = r + y * rStride
            let krow = k + y * kStride
            for x in 0..<w where rrow[x] != 0 {
                removalWhite += 1
                if krow[x] != 0 { both += 1 }
            }
        }
        guard removalWhite > 0 else { return 0.0 }
        return Double(both) / Double(removalWhite)
    }

    /// Whether the removal is too entangled with a kept subject to fill plausibly — the refusal decision.
    static func isEntangled(removalMask: CVPixelBuffer, keptMask: CVPixelBuffer,
                            threshold: Double = defaultOverlapThreshold) -> Bool {
        overlapFraction(removalMask: removalMask, keptMask: keptMask) > threshold
    }
}
