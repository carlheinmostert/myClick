import SwiftUI
import RecognitionKit

/// The bottom white panel of the enrolment screen: the phase router plus every non-review panel — the
/// get-ready beat, the pre-arm camera choice, and the live capture panel. Lifted out of `EnrolmentView` as a
/// self-contained subview (issue #344, phase 2).
///
/// This is a PURE structural extraction: the panel holds NO view state. It routes on the `EnrolmentModel`
/// (read as an `@ObservedObject`; the parent keeps ownership), reads `AppSettings` for the two gated
/// developer readouts, and reads the parent's `addingNewLook` flag for its pre-arm copy. Its `.review` branch
/// composes the already-extracted `ReviewPanel`; the review-only state that panel needs (`selectedSetToken`,
/// `expandedPose`) and the parent's `commit()` / `isNameTaken` chokepoints are threaded straight through from
/// the parent — this panel never owns or mutates them. Layout and behaviour are byte-identical to the inline
/// `controlPanel` it replaces.
struct ControlPanel: View {
    @ObservedObject var model: EnrolmentModel
    @EnvironmentObject private var settings: AppSettings
    /// The ADD-A-LOOK journey flag (item 53), read only by `startGuidance` for its "new set" pre-arm copy.
    /// Passed straight from the parent (which sets it at init); this panel never changes it.
    let addingNewLook: Bool

    // Pass-through to the composed `ReviewPanel` (parent-owned; see `ReviewPanel` / `EnrolmentView` docs):
    /// Which set the review grid shows — parent `@State`, bound through so the review branch can drive it.
    @Binding var selectedSetToken: String?
    /// The expanded review look — parent `@State`, bound through to the review branch.
    @Binding var expandedPose: EnrolmentPose?
    /// The parent's single commit chokepoint, forwarded on to `ReviewPanel` (which forwards it again to the
    /// eyewear picker). This panel never commits.
    let commit: () -> Void
    /// The roster name-clash check, forwarded on to `ReviewPanel` for its "Name already in use" note.
    let isNameTaken: (String, UUID) -> Bool

    // MARK: - Control panel routing

    @ViewBuilder
    var body: some View {
        if model.phase == .review {
            ReviewPanel(model: model,
                        selectedSetToken: $selectedSetToken,
                        expandedPose: $expandedPose,
                        commit: commit,
                        isNameTaken: isNameTaken)
        } else if model.isCapturing {
            capturePanel
        } else if model.countdown != nil {
            // Get-ready beat: a count is running but biometric processing has NOT started. Show a minimal
            // "Get ready" panel rather than falling back to the camera-choice panel (the camera is already
            // chosen) or the live nudge (no harvest is running yet).
            getReadyPanel
        } else if model.cameraState != .denied && model.cameraState != .noInput {
            chooseCameraPanel
        } else {
            EmptyView()   // the loud message already fills the viewport above
        }
    }

    /// The minimal control-panel state shown WHILE the get-ready countdown runs (after Start, before the
    /// harvest arms). The big number itself is drawn over the preview; this keeps the panel quiet and stops
    /// it flashing the camera-choice panel mid-count. Neutral, no colour.
    private var getReadyPanel: some View {
        VStack(spacing: 14) {
            Text("Get ready...")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(minHeight: 26)
            // The empty capture grid is already overlaid on the preview above, so the panel stays quiet
            // here — no duplicate strip. Just the progress line for the cells still to fill.
            Text(progressText)
                .font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Pre-arm camera choice

    /// Pre-Start gate: pick which camera, then Start. Start is disabled until a camera is chosen. No
    /// colour-coding for selected/unselected — selection reads via fill/weight.
    private var chooseCameraPanel: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                cameraSelector(.myself, title: "Myself", subtitle: "selfie")
                cameraSelector(.inFront, title: "In front of me", subtitle: "rear")
            }

            Button(model.isRecapture ? "Start recapture" : "Start capture") {
                Haptics.shutter()   // firmer "you took the shot" tap as the harvest begins (issue #100);
                                    // #129's continuous harvest replaced the old per-frame shutter button,
                                    // so this Start press is the capture-initiating action the shutter feel
                                    // belongs to now.
                model.start()
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.selectedCamera == nil)
            .opacity(model.selectedCamera == nil ? 0.5 : 1)

            Text(startGuidance)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)

            // Glasses-aware enrolment (Refs #92): make the no-glasses instruction LOUD and UP FRONT for the
            // base set. There is no glasses detector, so this is the only guard against someone defaulting
            // into glasses for their whole base set and silently mislabelling it. For a named eyewear pass
            // we instead tell them to put that eyewear ON and add glare guidance.
            if !model.isRecapture {
                eyewearStartGuidance
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The pre-arm one-liner about what the pass will do. Base set, named variant, and recapture each read
    /// differently so the operator knows exactly what this pass records.
    private var startGuidance: String {
        if addingNewLook {
            // The add-a-look journey RECORDS a new set; it doesn't replace anything (item 53). Honest copy.
            return "We'll catch a few quick looks for this new set — just move naturally."
        }
        if model.isRecapture {
            return "We'll catch a few quick looks and replace the old ones — just move naturally."
        }
        if let variant = model.activeVariant {
            return "We'll catch a few quick looks with \(variant) on — just move naturally."
        }
        return "We'll catch a few quick looks from every angle to learn this face — just move naturally."
    }

    /// The loud, up-front eyewear instruction shown on the pre-arm screen for a NEW enrolment. For the base
    /// set it insists on NO glasses (the canonical recall path); for a named variant it says to put that
    /// eyewear on and tilt to kill lens glare. Neutral, no colour — emphasis carries by weight + an icon.
    @ViewBuilder
    private var eyewearStartGuidance: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "eyeglasses")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if model.isRecordingBaseSet {
                Text("Take this first set with **no glasses on**. You can add glasses or sunglasses as extra looks afterwards.")
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.secondary)
            } else if let variant = model.activeVariant {
                Text("Put your **\(variant)** on for this set. Tilt your head slightly to keep glare off the lenses.")
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
    }

    /// One camera-choice chip. Selection is shown by a heavier fill + weight, not by colour.
    private func cameraSelector(_ facing: Facing, title: String, subtitle: String) -> some View {
        let selected = (model.selectedCamera == facing)
        return Button {
            model.selectCamera(facing)
        } label: {
            VStack(spacing: 2) {
                Text(title).font(.subheadline.weight(selected ? .bold : .regular))
                Text("(\(subtitle))").font(.caption2)
            }
            .foregroundStyle(.primary)
            .padding(.vertical, 10).padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemBackground)
                .opacity(selected ? 1.0 : 0.5), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.primary.opacity(selected ? 0.7 : 0.2), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Capture (harvest + targeted recapture)

    private var capturePanel: some View {
        VStack(spacing: 14) {
            // A single, calm hint — or a blank line to keep the layout height stable so the screen is quiet.
            // While the subject lock is lost past its grace (the trigger is silent until the sustained
            // re-acquisition streak), the line asks for the subject back by name — text only, no colour
            // (house rule: motion/shape/text carry state), taking precedence over any pose nudge.
            Text(model.subjectLockLost ? "Find \(model.name) again…" : (model.nudge ?? " "))
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
                .frame(minHeight: 26)

            // The captured/empty cells live in the capture grid over the preview above (off the panel),
            // so the panel keeps only the running count + the dev readout.
            Text(progressText)
                .font(.footnote).foregroundStyle(.secondary)

            // Developer-only live score readout. Gated behind the EXISTING "Capture quality readout" toggle
            // (settings.showCaptureDebug) AND the MYCLICK_DEVELOPER compile flag, so it is off by default
            // and absent from release builds. Shows the per-frame composite score the harvest loop just
            // computed against the matching slot, beside the live threshold, so Carl can see frames
            // approaching the bar while aiming. Small, neutral, no colour scale; lives in the control panel
            // (off the face). "score --" when no needed slot matches the current pose this frame.
            #if MYCLICK_DEVELOPER
            if settings.showCaptureDebug {
                Text(liveScoreReadout)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            #endif
        }
        .frame(maxWidth: .infinity)
    }

    #if MYCLICK_DEVELOPER
    /// The dev live-score line, e.g. "score 62 / cutoff 50 / blur 3.4ms". The score is the harvest
    /// loop's per-frame composite for the slot the current pose matches (nil -> "--"); the cutoff is
    /// the live capture threshold the slider sets; the blur figure is the last armed frame's
    /// subject-only blur composite cost (absent until the first armed frame). 0...1 values rendered as
    /// 0-100 integers. Neutral, no colour.
    private var liveScoreReadout: String {
        let scoreText = model.liveScore.map { String(Int(($0 * 100).rounded())) } ?? "--"
        let cutoffText = String(Int((settings.captureThreshold * 100).rounded()))
        let blurText = model.blurMillis.map { String(format: " / blur %.1fms", $0) } ?? ""
        return "score \(scoreText) / cutoff \(cutoffText)\(blurText)"
    }
    #endif

    private var progressText: String {
        if case .recapturing(let pose) = model.phase {
            return "Re-taking \(pose.label.lowercased())"
        }
        let count = "\(model.thumbnails.count) of \(EnrolmentModel.allPoses.count) looks"
        // During an eyewear-variant pass, name the variant so the operator knows these looks are the
        // eyewear set (Refs #92). The base set reads plainly.
        if let variant = model.activeVariant {
            return "\(variant.capitalized) — \(count)"
        }
        return count
    }
}
