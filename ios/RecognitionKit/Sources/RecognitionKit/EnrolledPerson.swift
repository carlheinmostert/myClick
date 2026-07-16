import Foundation

/// A person enrolled locally, with their multi-angle, quality-labelled captures.
public struct EnrolledPerson: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    /// The person's FIRST NAME — the name they are known by, and what the enrolment field captures.
    /// (#813 / migration 0079: what used to be simply "the name" is now the first half of the structured
    /// pair. It keeps the `name` spelling so every existing display site, the spoken prompts, and the
    /// name-clash machinery are untouched.)
    public var name: String
    public var captures: [QualityCapture]

    /// #813 — the person's SURNAME (migration 0079), captured at the FAMILY alongside the first name and
    /// inherited by every Click the person later joins. It is what lets a school admin tell five Sallys
    /// apart in a 300-child roster.
    ///
    /// OPTIONAL by design: `nil` is a legitimate, complete capture. A surname is required only where it is
    /// earned — when a person enters a verification-required school Click (a later slice) — so nothing here
    /// may treat its absence as an error or block on it.
    ///
    /// Optional-with-default so `Codable` decodes every roster written before 0079 (the synthesized decoder
    /// uses `decodeIfPresent` for optionals) and so the memberwise init keeps its existing 3-argument shape
    /// for every current construction site.
    public var surname: String?

    public init(id: UUID = UUID(), name: String, captures: [QualityCapture], surname: String? = nil) {
        self.id = id
        self.name = name
        self.captures = captures
        self.surname = surname
    }

    /// #813 — the full human name, for display and for the legacy single-blob `display_name` the backend
    /// still keeps for back-compat: "first surname", or just the first name when no surname was captured.
    /// The structured pair stays the source of truth; this is only how the two read as one line.
    public var fullName: String {
        guard let surname = surname?.trimmingCharacters(in: .whitespacesAndNewlines), !surname.isEmpty else {
            return name
        }
        return "\(name) \(surname)"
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
        /// How many captures this set carries IN TOTAL — sweep captures and deliberate corrections alike
        /// (a contested cell counts both its seats).
        public let count: Int
        /// How many of this set's captures are SWEEP captures (enrolment-session provenance,
        /// `isCorrection == false`). The breakdown copy reads this so a person's taught corrections are
        /// counted once under "taught", never folded into a set's count.
        public let sweepCount: Int
        /// Stable id for SwiftUI `ForEach`: the variant name, or a fixed token for the base set.
        public var id: String { variant ?? "\u{0000}base" }
        /// Whether this is the mandatory no-glasses base set.
        public var isBase: Bool { variant == nil }
        public init(variant: String?, count: Int, sweepCount: Int) {
            self.variant = variant
            self.count = count
            self.sweepCount = sweepCount
        }
    }

    /// The person's captures grouped into labelled sets — the base set first (always, even if it is the only
    /// one), then each named eyewear variant in first-seen order — with a per-set count. The single source of
    /// truth for the variant-aware "20 captures — bare 10, reading glasses 10" copy. The base entry is always
    /// present so the breakdown reads consistently for a base-only person ("bare N") and a base + variants one.
    public var captureSets: [CaptureSet] {
        var counts: [String?: Int] = [:]
        var sweepCounts: [String?: Int] = [:]
        var order: [String?] = [nil]   // base always leads, even when it has zero captures (defensive)
        for capture in captures {
            if counts[capture.variant] == nil && capture.variant != nil { order.append(capture.variant) }
            counts[capture.variant, default: 0] += 1
            if !capture.isCorrection { sweepCounts[capture.variant, default: 0] += 1 }
        }
        return order.map {
            CaptureSet(variant: $0, count: counts[$0] ?? 0, sweepCount: sweepCounts[$0] ?? 0)
        }
    }

    /// How many of this person's captures are DELIBERATE CORRECTIONS (`isCorrection == true`), across
    /// every set. Drives the "taught N" tail of the capture-breakdown copy (device-feedback item 8) —
    /// shown only when nonzero. A display/UI aggregate — recognition reads `embeddings`, never this.
    public var taughtCount: Int { captures.lazy.filter(\.isCorrection).count }

    // MARK: - Correction budget (PROTOCOL §4.7, spec §16)

    /// The sentinel `pose` carried by captures migrated from the pre-instrumentation unlabelled
    /// `templates` bag (and by bench fixtures that carry only the math). A legacy capture has no measured
    /// pose or score (`score == -1`), so it is EXEMPT from per-cell collapse in `budgeted` — N migrated
    /// templates are N distinct looks we merely failed to label, not N shots of one look — until a real
    /// sweep replaces them wholesale (`replaceTemplates`). Normative in PROTOCOL §4.7.
    public static let legacyPoseSentinel = "legacy"

    /// The default bound on SURPLUS captures per person. A correction grows the template set, and §4.4 is
    /// explicit that more templates raise the aggregate false-accept rate, so the set is bounded — but the
    /// cap binds ONLY on surplus beyond the per-seat bests (`budgeted` never evicts any SEAT-HOLDER of an
    /// occupied `(pose, variant)` cell — neither its best sweep capture nor its best correction; seat
    /// representation is protected, PROTOCOL §4.7). 30 is a TUNABLE FIRST GUESS for that surplus bound.
    /// Note it is NOT "comfortably above" a full multi-variant grid — 10 grid cells × 3 eyewear variants
    /// is 30 seated sweep captures already, before any correction seats — which is exactly why the cap is
    /// a surplus bound and not a ceiling on seat representation: a fully-swept multi-variant person is
    /// never trimmed by it, only uncollapsed extras (legacy-migrated captures) are.
    // TODO(tune-on-bench): max captures per person — calibrate the cap on the labelled bench set (spec §16).
    public static let defaultMaxCapturesPerPerson = 30

    /// Apply the §4.7 correction budget to a capture set and return the bounded result. Pure and
    /// side-effect free so it is unit-testable without a roster store, keychain, or disk. Two bounds, in
    /// order (both normative in PROTOCOL §4.7):
    ///
    ///   1. **Two seats per (pose, variant) cell.** A cell is a `(pose, variant)` pair: the same look
    ///      under the same eyewear context. Each cell holds at most TWO captures, one per provenance
    ///      class: the best SWEEP capture (enrolment-session provenance, `isCorrection == false`) and the
    ///      best DELIBERATE CORRECTION (correction provenance, `isCorrection == true`). Within each
    ///      provenance class the best composite `score` wins its seat, so a new correction replaces the
    ///      previous correction for that cell rather than piling onto it, and the set stays bounded at
    ///      <= 2 captures per cell. A correction NEVER evicts a sweep capture, and a sweep capture NEVER
    ///      evicts a correction — the seats are separate. The separation is the point: at teach time,
    ///      every stored capture has just FAILED to clear the matching bar against the corrected face, so
    ///      a deliberate correction is direct recognisability evidence that the photo-quality score — a
    ///      proxy — must not silently discard. The second seat changes only the budget, not the matching
    ///      composition: a seated correction still carries the stricter corrected contribution bar
    ///      (PROTOCOL §7.1's tier mechanism, unchanged). Ties (equal score) keep the first occurrence,
    ///      so a later equal-score capture does not needlessly churn its seat.
    ///      **Legacy exemption:** captures carrying the `legacyPoseSentinel` pose are exempt from this
    ///      collapse — each keeps its own identity. They all share one sentinel cell only because their
    ///      real poses were never measured; collapsing them by a pose they never measured would discard
    ///      coverage blindly. They stay until a real sweep replaces them.
    ///   2. **Seat-protected hard cap.** If still over `maxCaptures`, evict the lowest-`score` captures —
    ///      but NEVER any seat-holder of an occupied `(pose, variant)` cell, neither its best sweep
    ///      capture nor its best correction. Seat representation is protected: the cap binds only on
    ///      SURPLUS beyond the seated captures (with the legacy exemption, surplus means extra legacy
    ///      captures beyond the sentinel cell's seats), so capacity pressure can never silently erase an
    ///      angle or variant the set had covered. If the seated captures alone exceed `maxCaptures`,
    ///      nothing is evicted — coverage wins over the cap.
    ///
    /// The `-1` unknown-score sentinel (legacy / unscored captures) sorts LOWEST, so among the surplus an
    /// unscored capture is evicted before any scored one — correct, since we cannot vouch for its quality.
    /// Capture ORDER among the survivors is preserved (stable), so the on-disk shape stays predictable.
    public static func budgeted(_ captures: [QualityCapture],
                                maxCaptures: Int = defaultMaxCapturesPerPerson) -> [QualityCapture] {
        /// One seat: a `(pose, variant)` cell split by provenance class, so a cell's sweep seat and its
        /// correction seat are tracked (and protected) independently (PROTOCOL §4.7's two-seat budget).
        struct Seat: Hashable { let pose: String; let variant: String?; let isCorrection: Bool }

        // 1. Per-seat collapse. Track the best capture of EVERY occupied seat (legacy seats included —
        //    their best is the cap-protected representative below), but only non-legacy captures collapse:
        //    every legacy capture survives this step on its own.
        var bestIndexForSeat: [Seat: Int] = [:]
        for (i, c) in captures.enumerated() {
            let seat = Seat(pose: c.pose, variant: c.variant, isCorrection: c.isCorrection)
            if let j = bestIndexForSeat[seat] {
                // Strictly-greater replaces, so equal scores keep the earlier capture (no needless churn).
                if c.score > captures[j].score { bestIndexForSeat[seat] = i }
            } else {
                bestIndexForSeat[seat] = i
            }
        }
        // Re-emit step-1 survivors in original (stable) order: every legacy capture survives (exempt from
        // collapse); a non-legacy capture survives only as the holder of its seat.
        let seatHolders = Set(bestIndexForSeat.values)
        let pruned = captures.indices.filter { i in
            captures[i].pose == legacyPoseSentinel || seatHolders.contains(i)
        }

        // 2. Seat-protected hard cap: evict lowest-score SURPLUS only. Every seat-holder of every occupied
        //    cell is protected; if the protected set alone exceeds the cap, nothing is evicted.
        guard pruned.count > maxCaptures, maxCaptures >= 0 else { return pruned.map { captures[$0] } }
        let surplus = pruned.filter { !seatHolders.contains($0) }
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
