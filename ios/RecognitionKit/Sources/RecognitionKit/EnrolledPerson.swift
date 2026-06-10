import Foundation

/// A person enrolled locally, with their multi-angle, quality-labelled captures.
public struct EnrolledPerson: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var captures: [QualityCapture]

    public init(id: UUID = UUID(), name: String, captures: [QualityCapture]) {
        self.id = id
        self.name = name
        self.captures = captures
    }

    /// Recognition accessor: the bare embedding vectors, in capture order. Consumers that only
    /// need the math (the matcher, the bench, the clipboard export) read this instead of unpacking
    /// each `QualityCapture`. Includes BOTH the no-glasses base set and any eyewear-variant captures
    /// (Refs #92) — the matcher takes the max cosine over every embedding here, so eyewear variants
    /// directly add recall for a sometimes-glasses wearer with no threshold change.
    public var embeddings: [Embedding] { captures.map(\.embedding) }

    /// The distinct named eyewear variants this person recorded, in first-seen order (e.g.
    /// "reading glasses", "sunglasses"). The mandatory no-glasses base set carries no variant tag and
    /// is excluded here. A diagnostic / UI aggregate — recognition reads `embeddings`, never this.
    public var eyewearVariants: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for capture in captures {
            guard let v = capture.variant, !seen.contains(v) else { continue }
            seen.insert(v)
            ordered.append(v)
        }
        return ordered
    }

    /// One labelled set of captures the person carries: the mandatory no-glasses BASE set (`variant == nil`)
    /// or a named eyewear variant. Drives the variant-aware count copy on the people list and person card
    /// (a flat "N poses" understates a base + glasses person), and the review screen's set selector. A
    /// display/UI aggregate — recognition reads `embeddings`, never this.
    public struct CaptureSet: Equatable, Sendable, Identifiable {
        /// `nil` for the base no-glasses set; the user-given name for an eyewear variant.
        public let variant: String?
        /// How many captures (one per filled grid cell) this set carries.
        public let count: Int
        /// Stable id for SwiftUI `ForEach`: the variant name, or a fixed token for the base set.
        public var id: String { variant ?? "\u{0000}base" }
        /// Whether this is the mandatory no-glasses base set.
        public var isBase: Bool { variant == nil }
        public init(variant: String?, count: Int) {
            self.variant = variant
            self.count = count
        }
    }

    /// The person's captures grouped into labelled sets — the base set first (always, even if it is the only
    /// one), then each named eyewear variant in first-seen order — with a per-set count. The single source of
    /// truth for the variant-aware "20 captures — bare 10, reading glasses 10" copy. The base entry is always
    /// present so the breakdown reads consistently for a base-only person ("bare N") and a base + variants one.
    public var captureSets: [CaptureSet] {
        var counts: [String?: Int] = [:]
        var order: [String?] = [nil]   // base always leads, even when it has zero captures (defensive)
        for capture in captures {
            if counts[capture.variant] == nil && capture.variant != nil { order.append(capture.variant) }
            counts[capture.variant, default: 0] += 1
        }
        return order.map { CaptureSet(variant: $0, count: counts[$0] ?? 0) }
    }

    // MARK: - Correction budget (PROTOCOL §4.7, spec §16)

    /// The default hard cap on total captures per person. A correction grows the template set, and §4.4 is
    /// explicit that more templates raise the aggregate false-accept rate, so the set is bounded: once the
    /// cap is reached, a new correction evicts the WEAKEST capture (lowest `score`) rather than piling on.
    /// 30 is a TUNABLE FIRST GUESS — comfortably above the sweep's 10 grid cells (× a few eyewear variants)
    /// so corrections have headroom, but bounded so the per-frame match cost and the false-accept budget stay
    /// in hand. The exact cap is calibrated on the bench against real faces (PROTOCOL §4.7).
    // TODO(tune-on-bench): max captures per person — calibrate the cap on the labelled bench set (spec §16).
    public static let defaultMaxCapturesPerPerson = 30

    /// Apply the §4.7 correction budget to a capture set and return the bounded result. Pure and
    /// side-effect free so it is unit-testable without a roster store, keychain, or disk. Two bounds, in
    /// order:
    ///
    ///   1. **Prune to the best capture per angle cell.** A cell is a `(pose, variant)` pair: the same look
    ///      under the same eyewear context. For each cell, only the highest-`score` capture is kept, so a
    ///      correction REPLACES rather than piles onto the existing capture for that angle, and the set does
    ///      not grow without bound as the same look is corrected repeatedly. Base sweep captures and
    ///      corrections live in the same set and prune together (a stronger correction can evict a weaker
    ///      sweep capture of the same cell, and vice versa). Ties (equal score) keep the first occurrence,
    ///      so a later equal-score correction does not needlessly churn the set.
    ///   2. **Hard cap.** If still over `maxCaptures`, evict the lowest-`score` captures until at the cap.
    ///
    /// The `-1` unknown-score sentinel (legacy / unscored captures) sorts LOWEST, so an unscored capture is
    /// pruned before any scored one — correct, since we cannot vouch for its quality. Capture ORDER among the
    /// survivors is otherwise preserved (stable), so the on-disk shape stays predictable.
    public static func budgeted(_ captures: [QualityCapture],
                                maxCaptures: Int = defaultMaxCapturesPerPerson) -> [QualityCapture] {
        // 1. Prune to best-per-(pose,variant) cell, preserving first-seen order of the surviving cells.
        struct Cell: Hashable { let pose: String; let variant: String? }
        var bestIndexForCell: [Cell: Int] = [:]
        var order: [Cell] = []
        for (i, c) in captures.enumerated() {
            let cell = Cell(pose: c.pose, variant: c.variant)
            if let j = bestIndexForCell[cell] {
                // Strictly-greater replaces, so equal scores keep the earlier capture (no needless churn).
                if c.score > captures[j].score { bestIndexForCell[cell] = i }
            } else {
                bestIndexForCell[cell] = i
                order.append(cell)
            }
        }
        var pruned = order.map { captures[bestIndexForCell[$0]!] }

        // 2. Hard cap: if still over, evict the lowest-score captures. Sort a copy by score to find the
        //    survivors, then re-emit them in their original (stable) order so the on-disk shape is stable.
        guard pruned.count > maxCaptures, maxCaptures >= 0 else { return pruned }
        let survivorIndices = Set(
            pruned.enumerated()
                .sorted { a, b in
                    // Higher score survives; break ties by original index so the choice is deterministic.
                    a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
                }
                .prefix(maxCaptures)
                .map(\.offset)
        )
        pruned = pruned.enumerated().filter { survivorIndices.contains($0.offset) }.map(\.element)
        return pruned
    }

    /// The mean composite capture score (0...1) across this person's *scored* captures, or `nil` when
    /// none are scored. Captures carrying the `-1` unknown/legacy sentinel (a template migrated from the
    /// old unlabelled bag, or a frame Vision could not score) are excluded — they are not zeros, they are
    /// "no measurement", so folding them in would understate quality. `nil` (rather than 0) means "no
    /// score on file", which the UI renders as "--". Pure and side-effect free; a display/diagnostic
    /// aggregate, not part of recognition.
    public var averageCaptureScore: Double? {
        let scored = captures.map(\.score).filter { $0 >= 0 }
        guard !scored.isEmpty else { return nil }
        return scored.reduce(0, +) / Double(scored.count)
    }
}
