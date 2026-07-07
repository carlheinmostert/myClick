import SwiftUI
import RecognitionKit

/// The review-grid surface of the enrolment screen: the set-selector chips, the compass review grid, the
/// tap-to-expand look sheet, the add-eyewear affordance, and the dev-only window/cohesion readouts. Lifted
/// out of `EnrolmentView` as a self-contained subview (issue #344, phase 2).
///
/// STATE OWNERSHIP (the careful bit): `selectedSetToken` and `expandedPose` are RESET by the parent's
/// `.onChange(of: model.phase)` — a reset that fires on EVERY phase change, not only on entering review, and
/// which this panel (mounted only during `.review`) could not observe if it owned that state. So the parent
/// keeps both as `@State` and passes them in as `@Binding`, and the reset stays verbatim in the parent —
/// preserving the exact reset timing (the guardrail's named fallback). Everything else that was review-only —
/// the `baseSetToken` sentinel, `smileCompanionWidth`, `setDisplayName`, and the selector / snapshot / dev
/// readouts — moves here wholesale. The `commit()` chokepoint stays owned by the parent and is passed as a
/// closure (only forwarded on to `EyewearVariantPicker`). Behaviour and layout are byte-identical.
struct ReviewPanel: View {
    @ObservedObject var model: EnrolmentModel
    @EnvironmentObject private var settings: AppSettings

    /// Which set the REVIEW grid is showing (the set selector, feedback item 4), as a set token:
    /// nil = follow the ACTIVE pass (the default whenever review is entered), otherwise the token of an
    /// explicitly chosen set (`Self.baseSetToken` for the bare base set, the variant name for an eyewear
    /// set). Owned by the parent (its `.onChange(of: model.phase)` resets it to nil on every phase change);
    /// bound in here so the selector row / grid / expanded sheet can read and switch it.
    @Binding var selectedSetToken: String?
    /// The slot expanded to a larger look on the review screen (tap-to-expand), or nil when none is. Owned by
    /// the parent (reset alongside `selectedSetToken`); bound in here. The Retake action lives on this
    /// expanded view and applies to the SELECTED set.
    @Binding var expandedPose: EnrolmentPose?

    /// The parent's single commit chokepoint, forwarded on to `EyewearVariantPicker` (which fires it to bank
    /// the just-finished pass before starting a new variant). The panel itself never commits.
    let commit: () -> Void
    /// Whether a name clashes with a DIFFERENT person already on the roster — the same closure the parent
    /// holds. Used only for the "Name already in use" note; the panel computes `nameTaken` from it and the
    /// model exactly as the parent does (excluding the session's own person id).
    let isNameTaken: (String, UUID) -> Bool

    /// The selector token for the bare base set (its variant is `nil`, which the token must not be).
    private static let baseSetToken = "\u{0000}base"

    /// The width of the frontal smile's dedicated row-4-centre tile under the compass grid — roughly one
    /// grid column so the tenth, frontal, look reads at the same scale as the nine compass cells above it.
    private static let smileCompanionWidth: CGFloat = 104

    /// Whether `name` clashes with a DIFFERENT person already on the roster, excluding the session's own
    /// person id (identical to the parent's `nameTaken` — the review "Name already in use" note reads it).
    private var nameTaken: Bool {
        isNameTaken(model.name.trimmingCharacters(in: .whitespacesAndNewlines), model.personID)
    }

    // MARK: - Review

    /// The review grid: each filled slot's WIDER context snapshot, with a dashed marker for the matcher
    /// crop and the capture score. Tap a slot to redo just that one. No bottom buttons — the person is
    /// already saved (auto-save on reaching review), and leaving or "Next" (app bar) re-commit idempotently.
    /// Just the grid, so the review screen fits without scrolling.
    var body: some View {
        VStack(spacing: 18) {
            Text(reviewHeading)
                .font(.footnote).foregroundStyle(.secondary)

            // The set selector (feedback item 4): one chip per set recorded this session — "Bare" plus
            // each eyewear variant — switching which set's grid is shown below. Hidden while the session
            // has only one set (nothing to switch). Selection reads via fill/weight, never colour.
            if model.reviewSets.count > 1 {
                setSelectorRow
            }

            // The review grid adopts the SHARED compass ordering (Carl item 54): Front dead-centre, every
            // other look in its geometric 3x3 cell (`CompassGrid.orderedCellPoses`), no shuffle — the
            // IDENTICAL law the person card's pose-grid uses, so a look sits in the same place on both
            // surfaces. (Before this, the grid iterated raw pose order, which put Front top-left and
            // scattered the rest.) The frontal `smile` gets its own dedicated row-4-centre tile below the
            // compass, since a 3x3 holds only the nine angular cells and the smile is the tenth, frontal, look.
            // The review grid renders STORED true-orientation snapshots, so it adopts the L/R-MIRRORED ordering
            // (#287): each crop lands in the cell matching its real gaze (an up-right look sits top-LEFT), the
            // same flip the person card uses, so the two stored-crop surfaces agree. The crop, its stored pose
            // label, and the tap-to-expand/retake binding are unchanged — only the cell position is flipped, and
            // only on this stored-crop surface; the live capture overlay keeps its un-flipped mirror-matched ring.
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 14) {
                ForEach(CompassGrid.orderedCellPosesMirrored) { pose in
                    ReviewThumb(pose: pose,
                                review: reviewSnapshot(for: pose),
                                devStat: selectedSetIsActive ? devWindowStat(for: pose) : nil) {
                        expandedPose = pose   // tap-to-expand; Retake lives on the expanded look
                    }
                }
            }
            // The frontal smile's DEDICATED tile, row 4 centre — directly beneath the 3x3 (the tenth look,
            // its own tile per CompassGrid, never co-resident with the centre — see above).
            HStack {
                Spacer()
                ReviewThumb(pose: CompassGrid.smilePose,
                            review: reviewSnapshot(for: CompassGrid.smilePose),
                            devStat: selectedSetIsActive ? devWindowStat(for: CompassGrid.smilePose) : nil) {
                    expandedPose = CompassGrid.smilePose
                }
                .frame(width: Self.smileCompanionWidth)
                Spacer()
            }
            // The expanded look: the chosen slot's wider snapshot, larger, with its score and the
            // per-pose Retake for the SELECTED set (a non-active set's redo swaps that set active and
            // re-enters capture scoped to it).
            .sheet(item: $expandedPose) { pose in
                expandedLookSheet(pose)
            }

            // Glasses-aware enrolment (Refs #92): after the base set, offer to ADD named eyewear variants —
            // each one re-runs the same six looks wearing that eyewear and APPENDS its templates (recall for
            // free, since the matcher takes the max cosine over the whole set). Not offered for recapture
            // (which overwrites an existing person's full set in place).
            if !model.isRecapture {
                EyewearVariantPicker(model: model, commit: commit)
            }

            // DEV-ONLY per-person window summary, behind the SAME gate as the live score readout
            // (MYCLICK_DEVELOPER + the "Capture quality readout" toggle). Off by default and absent from
            // release builds; when off the review screen is unchanged. Neutral caption, no colour.
            #if MYCLICK_DEVELOPER
            if settings.showCaptureDebug, let summary = windowSummary {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            // PER-LOOK set-cohesion readout (#282, Signal A) — behind the SAME gate as the capture-quality
            // readout (MYCLICK_DEVELOPER + the "Capture quality readout" toggle). One line per look ("Cohesion
            // — base 0.612"), plus a pooled cross-look number as a secondary "how different are the looks"
            // diagnostic. No gate, no threshold, no blocking — a display-only number off the model's already-
            // computed per-look readout. Off by default and absent from release; the review screen is unchanged
            // when off.
            if settings.showCaptureDebug, let cohesion = cohesionReadout {
                Text(cohesion)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            #endif

            if nameTaken {
                Text("Name already in use").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The review-grid heading, naming the SELECTED set when it isn't the plain bare one so the operator
    /// always knows which set's looks the grid is showing.
    private var reviewHeading: String {
        if let variant = selectedSetVariant {
            return "\(variant.capitalized) — tap a look to see it up close"
        }
        return "Tap a look to see it up close"
    }

    // MARK: - Review set selector (feedback item 4)

    /// The variant of the set the review grid is showing: the explicit chip choice when one was made,
    /// otherwise the ACTIVE pass (the default whenever review is entered). `nil` = the bare base set.
    private var selectedSetVariant: String? {
        guard let token = selectedSetToken else { return model.activeVariant }
        return token == Self.baseSetToken ? nil : token
    }

    /// Whether the selected set IS the active pass (whose snapshots live in the model's live stores; a
    /// banked set's snapshots come from the banked mirrors instead).
    private var selectedSetIsActive: Bool { selectedSetVariant == model.activeVariant }

    /// The selected set's review snapshot for one slot: the live store for the active pass, the banked
    /// mirror for any other recorded set.
    private func reviewSnapshot(for pose: EnrolmentPose) -> SlotReview? {
        selectedSetIsActive ? model.review(for: pose)
                            : model.bankedReview(for: pose, variant: selectedSetVariant)
    }

    /// The display name of a set: "Bare" for the base set, the user-given variant name (first letter
    /// uppercased, the rest as typed) otherwise. Delegates to the SHARED chip component so the wording
    /// can never drift between the review selector and the person card (item 8's unification).
    private static func setDisplayName(_ variant: String?) -> String {
        SetChipRow.displayName(variant)
    }

    /// One chip per set recorded this session — the SHARED `SetChipRow` (also the person card's set
    /// switcher). Selection reads via fill/weight (house rule: no colour-coding); tapping switches the
    /// grid to that set.
    private var setSelectorRow: some View {
        SetChipRow(variants: model.reviewSets, selected: selectedSetVariant) { variant in
            selectedSetToken = variant ?? Self.baseSetToken
        }
    }

    /// The expanded look (tap-to-expand on the review grid): the slot's wider context snapshot drawn
    /// large, its score, and the per-pose Retake applying to the SELECTED set. Retaking a non-active
    /// set's pose swaps that set back in as the active pass and re-enters capture scoped to it (the
    /// model's existing recapture machinery); the selector then follows the active set again.
    private func expandedLookSheet(_ pose: EnrolmentPose) -> some View {
        let snapshot = reviewSnapshot(for: pose)
        return VStack(spacing: 16) {
            Text("\(Self.setDisplayName(selectedSetVariant)) — \(pose.label.lowercased())")
                .font(.headline)
                .padding(.top, 20)

            if let snapshot {
                Image(decorative: snapshot.image, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 24)
                if snapshot.score >= 0 {
                    Text("Quality \(Int((snapshot.score * 100).rounded()))")
                        .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
            } else {
                Text("No snapshot for this look.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Button {
                let variant = selectedSetVariant
                expandedPose = nil
                selectedSetToken = nil   // follow the active set into (and back out of) the redo
                model.retake(pose, inSet: variant)
            } label: {
                Label("Re-take this look", systemImage: "arrow.triangle.2.circlepath.camera")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 24)

            Button("Close") { expandedPose = nil }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .presentationDetents([.medium])
    }

    /// The DEV per-slot window stat to hand a `ReviewThumb`, or nil when the readout is off / not a dev build.
    /// Returning nil keeps the thumbnail's existing committed-score badge unchanged for end users.
    private func devWindowStat(for pose: EnrolmentPose) -> WindowStat? {
        #if MYCLICK_DEVELOPER
        return settings.showCaptureDebug ? model.windowStat(for: pose) : nil
        #else
        return nil
        #endif
    }

    #if MYCLICK_DEVELOPER
    /// A one-line per-person summary across the filled slots' window stats, e.g.
    /// "4 of 6 better than first frame - avg +12, best +23" (avg/best of the uplifts as 0-100 points; count
    /// of slots whose window beat its seed). nil when no slot has a stat yet. Dev display only — neutral
    /// caption, no colour. Uplifts are the in-memory seed-vs-best deltas; nothing here is persisted.
    private var windowSummary: String? {
        let stats = EnrolmentModel.allPoses.compactMap { model.windowStat(for: $0) }
        guard !stats.isEmpty else { return nil }
        let improvedCount = stats.filter(\.improved).count
        let uplifts = stats.map { Int(($0.uplift * 100).rounded()) }
        let avgUplift = uplifts.reduce(0, +) / uplifts.count   // integer-point average
        let bestUplift = uplifts.max() ?? 0
        return "\(improvedCount) of \(stats.count) better than first frame - avg +\(avgUplift), best +\(bestUplift)"
    }

    /// The DEV per-look set-cohesion readout (#282, Signal A): the model's per-look numbers as a headline
    /// ("Cohesion — base 0.612 · reading glasses 0.588"), with the POOLED cross-look number appended as a
    /// secondary "how different are the looks" diagnostic when more than one look is on file. nil before review
    /// is entered (no numbers yet). A look with fewer than two captures reads "n/a". Display-only; the value is
    /// computed once by the model at review entry and only ever shown behind the dev gate.
    private var cohesionReadout: String? {
        let perLook = model.setCohesionPerLook
        guard !perLook.isEmpty else { return nil }
        let headline = "Cohesion — " + perLook.map(\.line).joined(separator: " · ")
        guard perLook.count > 1 else { return headline }
        let pooled = SetCohesionReadout.fmt(model.pooledCohesion)
        return headline + "\nAcross looks \(pooled)"
    }
    #endif
}
