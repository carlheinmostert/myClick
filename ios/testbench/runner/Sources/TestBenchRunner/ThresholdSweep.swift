import Foundation
import RecognitionKit

// MARK: - Threshold sweep (precision / recall / F1 vs ground truth)
//
// The match threshold is the ONE number that decides recognised-vs-stranger. Calibrating it well is
// the difference between blurring a parent's own child (recall miss) and exposing a stranger's child
// (precision miss). This sweep tells Carl, for the labelled ground-truth set, exactly what precision
// and recall each candidate threshold buys.
//
// KEY INSIGHT: embeddings are threshold-INDEPENDENT. We detect + embed + match ONCE per photo, and
// the batch run records, per face, the matcher's SUFFICIENT STATISTICS — each roster person's best
// cosine per capture flag-class (`Matcher.ClassBests`, via `TierRecordingPipeline`). To evaluate a
// candidate base threshold t we re-run the PRODUCTION decision (`Matcher.decide`, the same function
// `Matcher.match` calls) over those statistics: a capture counts only when its cosine clears its OWN
// effective bar at base t — i.e. max(t, occluded 0.55 for an eyes-occluded capture, corrected 0.50
// for a corrected one) — and the person with the best QUALIFYING score wins. No re-embedding, no
// second engine pass, and no second rule implementation that could drift from the app.
//
// Faces WITHOUT tier statistics (embed-failed, or sidecars recorded before the telemetry existed)
// fall back to the flat legacy rule `bestScore >= t` — for an all-bare roster the two rules are
// identical (every capture sits at the base bar), which is also why the flat rule was ever right.
//
// CLASSIFICATION (per ground-truth-labelled face, mirroring CIReporter's GT-matching), where
// "matched at t" / "matched person" come from `Matcher.decide` at base threshold t:
//   TP = GT recognised AND matched at t AND matched person == expected_person
//   FP = matched at t AND (GT stranger OR matched person != expected_person)
//   FN = GT recognised AND (not matched at t OR matched person != expected_person)
//   TN = GT stranger AND not matched at t
// (When a GT-recognised face carries no expected_person — older records — the person check is
//  skipped and only "matched at t" is required, matching CIReporter's `let want = ...` guard.)
// (The person comparison is CASE-INSENSITIVE — `rosterNamesMatch` — because the recorded name is a
//  snapshot of a renameable display name, not a stable identifier.)
//
// precision = TP / (TP + FP)   — of the faces we called "yours", how many really were
// recall    = TP / (TP + FN)   — of the faces that really were "yours", how many we caught
// F1        = 2PR / (P + R)

/// One face's threshold-independent inputs to the sweep, paired with its ground-truth label.
struct SweepFace {
    let testCase: Int
    let index: Int
    /// Best cosine over the roster IGNORING per-capture bars (RecognizedFace.bestScore). Telemetry +
    /// the legacy fallback rule when `tierScores` is absent; never the primary decision input.
    let bestScore: Double
    /// Best-matching roster person by RAW score (RecognizedFace.bestPersonName). Telemetry + legacy
    /// fallback only.
    let bestPerson: String?
    /// Per-person tier sufficient statistics (roster order) — the primary decision input. The sweep
    /// replays `Matcher.decide` over these at every threshold. `nil` for embed-failed faces and
    /// pre-telemetry records.
    let tierScores: [PersonTierScores]?
    /// "recognised" | "stranger"
    let expectedDecision: String
    /// Expected roster name for a recognised face; nil for a stranger (or an unlabelled-person record).
    let expectedPerson: String?
}

/// Per-threshold confusion counts + derived metrics.
struct SweepRow: Codable {
    let threshold: Double
    let tp: Int
    let fp: Int
    let fn: Int
    let tn: Int
    /// Count classified "recognised" at this threshold (TP + FP) — handy sanity column.
    let recognisedCount: Int
    let precision: Double
    let recall: Double
    let f1: Double
}

/// The whole sweep output (one per pipeline path).
struct SweepReport: Codable {
    /// "postshutter" (primary) or "viewfinder".
    let path: String
    let labelledFaceCount: Int
    let rows: [SweepRow]
    /// Threshold of the F1-optimal row (ties broken by the LOWER threshold — wider recall margin).
    let f1OptimalThreshold: Double
    /// How many labelled faces carried tier sufficient statistics and were re-DECIDED with the
    /// production rule (`Matcher.decide`); the remainder used the flat legacy fallback.
    let tierDecidedFaceCount: Int
    /// True when at least one face saw a TIER-FLAGGED roster capture class (eyes-occluded and/or
    /// corrected) — i.e. the per-capture stricter bars were actually in play, and a flat
    /// `bestScore >= t` sweep would have misdescribed the shipped matcher.
    let tierFlaggedCapturesPresent: Bool
}

enum ThresholdSweep {
    /// The thresholds to evaluate: coarse 0.30–0.70 step 0.05, plus a finer 0.02 grid across the
    /// 0.40–0.55 band where genuine and stranger scores are expected to separate. Deduplicated + sorted.
    static func sweepThresholds() -> [Double] {
        var set = Set<Double>()
        // Coarse 0.30 → 0.70 step 0.05.
        var t = 0.30
        while t <= 0.70 + 1e-9 { set.insert((t * 100).rounded() / 100); t += 0.05 }
        // Finer 0.40 → 0.55 step 0.02.
        t = 0.40
        while t <= 0.55 + 1e-9 { set.insert((t * 100).rounded() / 100); t += 0.02 }
        return set.sorted()
    }

    /// Classify every labelled face at every threshold and aggregate metrics.
    static func run(faces: [SweepFace], path: String) -> SweepReport {
        let thresholds = sweepThresholds()
        var rows: [SweepRow] = []

        for t in thresholds {
            // The PRODUCTION matcher at base threshold t: the occluded/corrected bars ride along at
            // their shipped defaults, exactly as the app would run them if `defaultThreshold` were t.
            let matcher = Matcher(threshold: t)
            var tp = 0, fp = 0, fn = 0, tn = 0
            for f in faces {
                let matchedPerson: String?   // nil = not matched at t
                if let tiers = f.tierScores {
                    // Tier-aware replay: `Matcher.decide` — the same decision fold `Matcher.match`
                    // runs — over the recorded per-person class bests. A capture class only counts
                    // when its best clears its OWN effective bar at base t.
                    if let winner = matcher.decide(tiers.map(\.bests)) {
                        matchedPerson = tiers[winner.index].name
                    } else {
                        matchedPerson = nil
                    }
                } else {
                    // Legacy fallback (embed-failed faces / pre-telemetry sidecars): the flat
                    // bar-ignoring rule. Identical to the production rule for an all-bare roster.
                    matchedPerson = f.bestScore >= t ? (f.bestPerson ?? "") : nil
                }
                let matched = matchedPerson != nil
                // Person check: only enforced when GT actually names a person (mirror CIReporter).
                let personOK: Bool = {
                    guard let want = f.expectedPerson else { return true }
                    // Case-insensitive for the same reason CIReporter is: a device rename must not
                    // silently move faces from TP to FN and re-shape the precision/recall curve the
                    // threshold is chosen from (see rosterNamesMatch).
                    return rosterNamesMatch(matchedPerson, want)
                }()

                if f.expectedDecision == "recognised" {
                    if matched && personOK { tp += 1 } else { fn += 1 }
                } else {
                    // GT stranger: a positive call here (matched at t) is a false positive,
                    // whatever the person field says.
                    if matched { fp += 1 } else { tn += 1 }
                }
            }
            let precision = (tp + fp) == 0 ? 0 : Double(tp) / Double(tp + fp)
            let recall = (tp + fn) == 0 ? 0 : Double(tp) / Double(tp + fn)
            let f1 = (precision + recall) == 0 ? 0 : 2 * precision * recall / (precision + recall)
            rows.append(SweepRow(threshold: t, tp: tp, fp: fp, fn: fn, tn: tn,
                                 recognisedCount: tp + fp,
                                 precision: precision, recall: recall, f1: f1))
        }

        // F1-optimal: highest F1; ties → LOWER threshold (more recall headroom for multi-template
        // enrolment, which only lifts genuine scores). rows are already threshold-ascending.
        let optimal = rows.max(by: { lhs, rhs in
            if lhs.f1 != rhs.f1 { return lhs.f1 < rhs.f1 }
            return lhs.threshold > rhs.threshold   // prefer lower threshold on a tie
        })

        let tierDecided = faces.filter { $0.tierScores != nil }.count
        let tierFlagged = faces.contains { f in
            f.tierScores?.contains { p in
                p.bests.occluded != nil || p.bests.corrected != nil || p.bests.occludedCorrected != nil
            } ?? false
        }

        return SweepReport(path: path,
                           labelledFaceCount: faces.count,
                           rows: rows,
                           f1OptimalThreshold: optimal?.threshold ?? thresholds.first ?? Matcher.defaultThreshold,
                           tierDecidedFaceCount: tierDecided,
                           tierFlaggedCapturesPresent: tierFlagged)
    }

    // MARK: - Rendering

    /// A clean markdown table: threshold | recognised | precision | recall | F1, F1-optimal row marked,
    /// plus a one-line takeaway. `path` names which pipeline produced it.
    static func markdownTable(_ report: SweepReport) -> String {
        var out = ""
        out += "### Threshold sweep — \(report.path) path\n\n"
        out += "Labelled ground-truth faces: \(report.labelledFaceCount). "
        out += "App's current threshold: \(fmt(Matcher.defaultThreshold)).\n\n"
        out += tierNote(report) + "\n\n"
        out += "| threshold | recognised | precision | recall | F1 |\n"
        out += "| --- | --- | --- | --- | --- |\n"
        for r in report.rows {
            let star = abs(r.threshold - report.f1OptimalThreshold) < 1e-9 ? " <- F1-optimal" : ""
            let mark = abs(r.threshold - report.f1OptimalThreshold) < 1e-9 ? "**" : ""
            out += "| \(mark)\(fmt(r.threshold))\(mark) | \(r.recognisedCount) | "
            out += "\(fmt(r.precision)) | \(fmt(r.recall)) | \(fmt(r.f1))\(star) |\n"
        }
        out += "\n" + takeaway(report) + "\n"
        return out
    }

    /// One line saying HOW each face was classified — with the production tier bars (and whether any
    /// tier-flagged captures were actually in play) or the flat legacy rule. Keeps the sweep honest
    /// about what it measured: a roster with occluded/corrected captures swept flat would NOT
    /// describe the shipped matcher.
    static func tierNote(_ report: SweepReport) -> String {
        if report.tierFlaggedCapturesPresent {
            return "Tier-flagged captures present (eyes-occluded and/or corrected): each face is "
                + "re-decided at every threshold with the production per-capture bars "
                + "(occluded max(t, \(fmt(Matcher.defaultOccludedThreshold))), corrected "
                + "max(t, \(fmt(Matcher.defaultCorrectedThreshold)))) via the same `Matcher.decide` "
                + "the app runs — \(report.tierDecidedFaceCount)/\(report.labelledFaceCount) faces "
                + "carry tier statistics."
        }
        if report.tierDecidedFaceCount > 0 {
            return "No tier-flagged captures in play: every capture sits at the base bar, so the "
                + "production rule degenerates to best score >= t "
                + "(\(report.tierDecidedFaceCount)/\(report.labelledFaceCount) faces re-decided with "
                + "`Matcher.decide`)."
        }
        return "No tier statistics recorded (pre-telemetry data): classified with the flat "
            + "best score >= t rule, which matches the shipped matcher only for an all-bare roster."
    }

    /// One-line plain-English takeaway naming the F1-optimal threshold and what it costs vs the
    /// app's current 0.30.
    static func takeaway(_ report: SweepReport) -> String {
        guard let opt = report.rows.first(where: { abs($0.threshold - report.f1OptimalThreshold) < 1e-9 }),
              let current = report.rows.min(by: { abs($0.threshold - Matcher.defaultThreshold) < abs($1.threshold - Matcher.defaultThreshold) })
        else { return "Takeaway: no labelled faces to sweep." }
        return "Takeaway: F1 peaks at threshold **\(fmt(opt.threshold))** "
            + "(precision \(fmt(opt.precision)), recall \(fmt(opt.recall)), F1 \(fmt(opt.f1))). "
            + "The app currently ships \(fmt(current.threshold)) "
            + "(precision \(fmt(current.precision)), recall \(fmt(current.recall)), F1 \(fmt(current.f1)))."
    }

    /// Plain ASCII table for stdout (no markdown bold/arrows — terminal-friendly).
    static func consoleTable(_ report: SweepReport) -> String {
        func pad(_ s: String, _ w: Int) -> String {
            s.count >= w ? s : s + String(repeating: " ", count: w - s.count)
        }
        var out = ""
        out += "Threshold sweep — \(report.path) path  (\(report.labelledFaceCount) labelled faces)\n"
        out += "  " + tierNote(report) + "\n"
        out += "  " + pad("threshold", 11) + pad("recognised", 12) + pad("precision", 11)
             + pad("recall", 9) + pad("F1", 7) + "\n"
        for r in report.rows {
            let opt = abs(r.threshold - report.f1OptimalThreshold) < 1e-9 ? "<- F1-optimal" : ""
            out += "  " + pad(fmt(r.threshold), 11) + pad("\(r.recognisedCount)", 12)
                 + pad(fmt(r.precision), 11) + pad(fmt(r.recall), 9) + pad(fmt(r.f1), 7) + opt + "\n"
        }
        out += takeaway(report).replacingOccurrences(of: "**", with: "")
        return out
    }

    private static func fmt(_ x: Double) -> String { String(format: "%.2f", x) }
}
