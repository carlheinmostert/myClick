import Foundation

/// Set-level representativeness metrics over a person's `[QualityCapture]`. Instruments only
/// (Phase 1 acts on none of them — see the capture-quality instrumentation design, Refs #42).
///
/// All similarity numbers reuse the SAME cosine similarity the `Matcher` uses on `Embedding`
/// (`Embedding.cosineSimilarity(to:)`), so the bench and the app compute identical values.
public enum SetQuality {

    /// Consistency — the MINIMUM pairwise embedding similarity across the set (the weakest link).
    /// A low value means one capture is an outlier that does not match its siblings — a subtly bad
    /// frame the per-image score may have missed (e.g. a half-occluded but still-sharp face).
    ///
    /// Defaults: an empty set has no pairs, and a singleton trivially matches itself perfectly, so
    /// both return `1` (no outlier detectable).
    public static func consistency(_ captures: [QualityCapture]) -> Double {
        let sims = pairwiseSimilarities(captures)
        guard let min = sims.min() else { return 1 }
        return min
    }

    /// Spread — `1 - mean pairwise similarity`. `0` means the captures are identical (the
    /// all-frontal-in-one-blink failure mode); higher means genuinely varied angles.
    ///
    /// Defaults: fewer than two captures have no pairs and so zero spread, returning `0`.
    public static func spread(_ captures: [QualityCapture]) -> Double {
        let sims = pairwiseSimilarities(captures)
        guard !sims.isEmpty else { return 0 }
        let mean = sims.reduce(0, +) / Double(sims.count)
        return 1 - mean
    }

    /// Coverage — the span (max - min) of yaw and of pitch across the set. A small span for a pose
    /// pair that should be far apart (Left vs Right) means the operator under-rotated.
    ///
    /// Defaults: an empty set spans nothing, returning `(0, 0)`.
    public static func coverage(_ captures: [QualityCapture]) -> (yawRange: Double, pitchRange: Double) {
        guard !captures.isEmpty else { return (0, 0) }
        let yaws = captures.map(\.yaw)
        let pitches = captures.map(\.pitch)
        let yawRange = (yaws.max() ?? 0) - (yaws.min() ?? 0)
        let pitchRange = (pitches.max() ?? 0) - (pitches.min() ?? 0)
        return (yawRange, pitchRange)
    }

    /// Every unordered pair's cosine similarity. Empty for sets of size < 2.
    private static func pairwiseSimilarities(_ captures: [QualityCapture]) -> [Double] {
        guard captures.count > 1 else { return [] }
        var sims: [Double] = []
        sims.reserveCapacity(captures.count * (captures.count - 1) / 2)
        for i in 0..<captures.count {
            for j in (i + 1)..<captures.count {
                sims.append(captures[i].embedding.cosineSimilarity(to: captures[j].embedding))
            }
        }
        return sims
    }
}
