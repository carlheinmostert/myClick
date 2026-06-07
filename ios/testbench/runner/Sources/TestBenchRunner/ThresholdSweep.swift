import Foundation
import RecognitionKit

// MARK: - Threshold sweep (precision / recall / F1 vs ground truth)
//
// The match threshold is the ONE number that decides recognised-vs-stranger. Calibrating it well is
// the difference between blurring a parent's own child (recall miss) and exposing a stranger's child
// (precision miss). This sweep tells Carl, for the labelled ground-truth set, exactly what precision
// and recall each candidate threshold buys.
//
// KEY INSIGHT: embeddings are threshold-INDEPENDENT. We detect + embed + match ONCE per photo (the
// normal batch run already does this and now records, per face, the best-matching roster person and
// their max cosine score REGARDLESS of threshold — RecognitionKit emits these unconditionally). To
// evaluate threshold t we simply re-apply the rule `score >= t AND bestPerson == expected` to those
// pre-computed per-face scores. No re-embedding, no second engine pass.
//
// CLASSIFICATION (per ground-truth-labelled face, mirroring CIReporter's GT-matching):
//   TP = GT recognised AND score >= t AND bestPerson == expected_person
//   FP = score >= t AND (GT stranger OR bestPerson != expected_person)
//   FN = GT recognised AND (score < t OR bestPerson != expected_person)
//   TN = GT stranger AND score < t
// (When a GT-recognised face carries no expected_person — older records — the person check is
//  skipped and only score >= t is required, matching CIReporter's `let want = ...` guard.)
//
// precision = TP / (TP + FP)   — of the faces we called "yours", how many really were
// recall    = TP / (TP + FN)   — of the faces that really were "yours", how many we caught
// F1        = 2PR / (P + R)

/// One face's threshold-independent inputs to the sweep, paired with its ground-truth label.
struct SweepFace {
    let testCase: Int
    let index: Int
    /// Best cosine over the roster, regardless of threshold (RecognizedFace.bestScore).
    let bestScore: Double
    /// Best-matching roster person, regardless of threshold (RecognizedFace.bestPersonName).
    let bestPerson: String?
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
            var tp = 0, fp = 0, fn = 0, tn = 0
            for f in faces {
                let atOrAbove = f.bestScore >= t
                // Person check: only enforced when GT actually names a person (mirror CIReporter).
                let personOK: Bool = {
                    guard let want = f.expectedPerson else { return true }
                    return f.bestPerson == want
                }()

                if f.expectedDecision == "recognised" {
                    if atOrAbove && personOK { tp += 1 } else { fn += 1 }
                } else {
                    // GT stranger: a positive call here (score over threshold) is a false positive,
                    // whatever the person field says.
                    if atOrAbove { fp += 1 } else { tn += 1 }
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

        return SweepReport(path: path,
                           labelledFaceCount: faces.count,
                           rows: rows,
                           f1OptimalThreshold: optimal?.threshold ?? thresholds.first ?? Matcher.defaultThreshold)
    }

    // MARK: - Rendering

    /// A clean markdown table: threshold | recognised | precision | recall | F1, F1-optimal row marked,
    /// plus a one-line takeaway. `path` names which pipeline produced it.
    static func markdownTable(_ report: SweepReport) -> String {
        var out = ""
        out += "### Threshold sweep — \(report.path) path\n\n"
        out += "Labelled ground-truth faces: \(report.labelledFaceCount). "
        out += "App's current threshold: \(fmt(Matcher.defaultThreshold)).\n\n"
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
