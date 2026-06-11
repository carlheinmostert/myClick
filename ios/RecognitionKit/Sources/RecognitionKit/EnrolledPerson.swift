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

    /// The sentinel `pose` carried by captures migrated from the pre-instrumentation unlabelled
    /// `templates` bag (and by bench fixtures that carry only the math). A legacy capture has no measured
    /// pose or score (`score == -1`), so it is EXEMPT from per-cell collapse in `budgeted` — N migrated
    /// templates are N distinct looks we merely failed to label, not N shots of one look — until a real
    /// sweep replaces them wholesale (`replaceTemplates`). Normative in PROTOCOL §4.7.
    public static let legacyPoseSentinel = "legacy"

    /// The default bound on SURPLUS captures per person. A correction grows the template set, and §4.4 is
    /// explicit that more templates raise the aggregate false-accept rate, so the set is bounded — but the
    /// cap binds ONLY on surplus beyond the per-cell bests (`budgeted` never evicts the sole best capture
    /// of an occupied `(pose, variant)` cell; cell representation is protected, PROTOCOL §4.7). 30 is a
    /// TUNABLE FIRST GUESS for that surplus bound. Note it is NOT "comfortably above" a full multi-variant
    /// grid — 10 grid cells × 3 eyewear variants is 30 per-cell bests already — which is exactly why the
    /// cap is a surplus bound and not a ceiling on cell representation: a fully-swept multi-variant person
    /// is never trimmed by it, only uncollapsed extras (legacy-migrated captures) are.
    // TODO(tune-on-bench): max captures per person — calibrate the cap on the labelled bench set (spec §16).
    public static let defaultMaxCapturesPerPerson = 30

    /// Apply the §4.7 correction budget to a capture set and return the bounded result. Pure and
    /// side-effect free so it is unit-testable without a roster store, keychain, or disk. Two bounds, in
    /// order (both normative in PROTOCOL §4.7):
    ///
    ///   1. **Prune to the best capture per angle cell.** A cell is a `(pose, variant)` pair: the same look
    ///      under the same eyewear context. For each cell, only the highest-`score` capture is kept, so a
    ///      correction REPLACES rather than piles onto the existing capture for that angle, and the set does
    ///      not grow without bound as the same look is corrected repeatedly. Base sweep captures and
    ///      corrections live in the same set and prune together (a stronger correction can evict a weaker
    ///      sweep capture of the same cell, and vice versa). Ties (equal score) keep the first occurrence,
    ///      so a later equal-score correction does not needlessly churn the set.
    ///      **Legacy exemption:** captures carrying the `legacyPoseSentinel` pose are exempt from this
    ///      collapse — each keeps its own identity. They all share one sentinel cell only because their real
    ///      poses were never measured; collapsing them to one would throw away N-1 genuinely distinct looks
    ///      the first time a migrated person is corrected. They stay until a real sweep replaces them.
    ///   2. **Cell-protected hard cap.** If still over `maxCaptures`, evict the lowest-`score` captures —
    ///      but NEVER the sole best capture of an occupied `(pose, variant)` cell. Cell representation is
    ///      protected: the cap binds only on SURPLUS beyond the per-cell bests (with the legacy exemption,
    ///      surplus means extra legacy captures beyond the sentinel cell's best). If the per-cell bests
    ///      alone exceed `maxCaptures`, nothing is evicted — coverage wins over the cap.
    ///
    /// The `-1` unknown-score sentinel (legacy / unscored captures) sorts LOWEST, so among the surplus an
    /// unscored capture is evicted before any scored one — correct, since we cannot vouch for its quality.
    /// Capture ORDER among the survivors is preserved (stable), so the on-disk shape stays predictable.
    public static func budgeted(_ captures: [QualityCapture],
                                maxCaptures: Int = defaultMaxCapturesPerPerson) -> [QualityCapture] {
        struct Cell: Hashable { let pose: String; let variant: String? }

        // 1. Per-cell collapse. Track the best capture of EVERY occupied cell (legacy cells included —
        //    their best is the cap-protected representative below), but only non-legacy captures collapse:
        //    every legacy capture survives this step on its own.
        var bestIndexForCell: [Cell: Int] = [:]
        for (i, c) in captures.enumerated() {
            let cell = Cell(pose: c.pose, variant: c.variant)
            if let j = bestIndexForCell[cell] {
                // Strictly-greater replaces, so equal scores keep the earlier capture (no needless churn).
                if c.score > captures[j].score { bestIndexForCell[cell] = i }
            } else {
                bestIndexForCell[cell] = i
            }
        }
        // Re-emit step-1 survivors in original (stable) order: every legacy capture survives (exempt from
        // collapse); a non-legacy capture survives only as the best of its cell.
        let cellBests = Set(bestIndexForCell.values)
        let pruned = captures.indices.filter { i in
            captures[i].pose == legacyPoseSentinel || cellBests.contains(i)
        }

        // 2. Cell-protected hard cap: evict lowest-score SURPLUS only. The best capture of every occupied
        //    cell is protected; if the protected set alone exceeds the cap, nothing is evicted.
        guard pruned.count > maxCaptures, maxCaptures >= 0 else { return pruned.map { captures[$0] } }
        let surplus = pruned.filter { !cellBests.contains($0) }
        let overflow = pruned.count - maxCaptures
        let evicted = Set(
            surplus
                .sorted { a, b in
                    // Lower score is evicted first; break ties by evicting the LATER index, so the earlier
                    // capture survives (deterministic, matches the prune step's keep-first tie rule).
                    captures[a].score != captures[b].score ? captures[a].score < captures[b].score : a > b
                }
                .prefix(min(overflow, surplus.count))
        )
        return pruned.filter { !evicted.contains($0) }.map { captures[$0] }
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
