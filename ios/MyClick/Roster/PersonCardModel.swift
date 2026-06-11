import Foundation
import RecognitionKit

/// Pure display logic for the people list and person card (no views, no store) — extracted so the
/// contested-cell seat lookups and the breakdown copy are unit-testable without SwiftUI.
///
/// Vocabulary (PROTOCOL §4.7's two-seat budget, device-feedback item 8): a `(pose, variant)` cell can
/// hold TWO seats — the best SWEEP capture (enrolment-session provenance) and the best DELIBERATE
/// CORRECTION ("taught"). A cell holding both is CONTESTED and renders as a stacked peek; a cell holding
/// one seat (either provenance) renders solo.
enum PersonCardModel {

    /// The capture holding one SEAT of a constellation cell: the best capture (highest composite score;
    /// the `-1` unknown sentinel sorts lowest) among the person's captures of that `(pose, variant)` cell
    /// and provenance class, or nil when the seat is empty. After `EnrolledPerson.budgeted` there is at
    /// most one capture per seat anyway; the max is defensive for un-budgeted (e.g. legacy) sets.
    static func seatCapture(in captures: [QualityCapture], pose: String, variant: String?,
                            isCorrection: Bool) -> QualityCapture? {
        captures
            .filter { $0.variant == variant && $0.pose == pose && $0.isCorrection == isCorrection }
            .max { $0.score < $1.score }
    }

    /// Whether a cell is CONTESTED: both its sweep seat and its taught (correction) seat are held.
    static func isContested(in captures: [QualityCapture], pose: String, variant: String?) -> Bool {
        seatCapture(in: captures, pose: pose, variant: variant, isCorrection: false) != nil
            && seatCapture(in: captures, pose: pose, variant: variant, isCorrection: true) != nil
    }

    /// The variant-aware per-set breakdown line, e.g. "bare 10 · reading glasses 10 · taught 3". Each
    /// set's count is its SWEEP captures only; deliberate corrections are counted once, in the trailing
    /// "taught N" (present only when nonzero) — so a person with 10 bare sweeps and 3 taught looks reads
    /// "bare 10 · taught 3", never "bare 13". The base set reads "bare" (the user never named it); each
    /// eyewear variant uses its own name.
    static func captureBreakdown(_ person: EnrolledPerson) -> String {
        var parts = person.captureSets.map { "\($0.isBase ? "bare" : $0.variant!) \($0.sweepCount)" }
        if person.taughtCount > 0 { parts.append("taught \(person.taughtCount)") }
        return parts.joined(separator: " · ")
    }

    /// Whether the breakdown line is worth showing for this person: any eyewear variant OR any taught
    /// capture (a base-only, sweep-only person is already fully described by the flat total).
    static func showsBreakdown(_ person: EnrolledPerson) -> Bool {
        !person.eyewearVariants.isEmpty || person.taughtCount > 0
    }
}
