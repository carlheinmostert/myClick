import SwiftUI
import UIKit
import RecognitionKit

struct EnrolmentView: View {
    @StateObject private var model: EnrolmentModel
    private let onSave: (EnrolledPerson) -> Void
    private let isNameTaken: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    /// App settings, injected at the app root. Read only by the gated developer readout (which is itself
    /// compiled out of release via MYCLICK_DEVELOPER), so the dependency is inert in a public build.
    @EnvironmentObject private var settings: AppSettings

    /// New-enrolment initialiser. The name starts as a "Member XXXX" default the user can rename inline,
    /// and finishing a person chains into enrolling the next one (a batch flow) without leaving the screen.
    init(pipeline: RecognitionPipeline,
         isNameTaken: @escaping (String) -> Bool = { _ in false },
         onSave: @escaping (EnrolledPerson) -> Void) {
        _model = StateObject(wrappedValue: EnrolmentModel(pipeline: pipeline))
        self.isNameTaken = isNameTaken
        self.onSave = onSave
    }

    /// Recapture initialiser: re-run guided enrolment for an existing person and overwrite their
    /// templates. The id and name are fixed (no rename here — rename lives on the person screen), and
    /// finishing saves once and dismisses rather than chaining into another person.
    init(pipeline: RecognitionPipeline,
         recapturing person: EnrolledPerson,
         onSave: @escaping (EnrolledPerson) -> Void) {
        _model = StateObject(wrappedValue: EnrolmentModel(pipeline: pipeline,
                                                          existingID: person.id,
                                                          name: person.name))
        self.isNameTaken = { _ in false }   // same person; their own name is not a clash
        self.onSave = onSave
    }

    private var nameTaken: Bool {
        isNameTaken(model.name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(spacing: 0) {
            // TOP: the clean viewport — JUST the camera feed (or, during review, the frozen captured
            // snapshot). Nothing is drawn over the face here; every prompt, score, and control lives in
            // the panel below. A fixed 3:4 area keeps the framing stable across states.
            viewportArea
                .frame(maxWidth: .infinity)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(Color.black)
                .clipped()

            // BELOW: the white panel. Everything the operator reads or taps is here, off the face.
            ScrollView {
                controlPanel
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
            }
            .background(Color(.systemBackground))
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    if model.isRecapture {
                        // The name is fixed in recapture mode — show it, don't offer inline editing here.
                        Text(model.name).font(.headline)
                    } else {
                        TextField("", text: $model.name)
                            .multilineTextAlignment(.center)
                            .font(.headline)
                            .textFieldStyle(.plain)
                            .fixedSize()
                        DashedUnderline().frame(width: 150)
                    }
                }
            }
        }
        // Camera powers on for PREVIEW ONLY when the screen appears, with an explicit permission check.
        // Biometric processing stays gated behind the Start button (model.start -> isCapturing).
        .task { await model.powerOnCamera() }
        .onDisappear { autoSaveThenStop() }
    }

    /// Item 4: leaving enrolment without tapping the explicit save must NOT lose the captured person. If at
    /// least one pose is captured and the explicit-save path hasn't already persisted them (`wasSaved`), build
    /// a PARTIAL person (>= 1 pose; completeness not required) and persist via the same `onSave` callback the
    /// button uses — for a new enrolment it routes to `RosterStore.add`, for a recapture to `replaceTemplates`.
    /// The double-save guard is `model.wasSaved` + `markSaved()`. Teardown (`model.stop`) then zeros every
    /// in-memory snapshot, so the save MUST happen before stop. A name clash is tolerated on this safety path
    /// (we never silently drop the work); the roster keys on UUID, not name.
    private func autoSaveThenStop() {
        if !model.wasSaved, model.hasAnyCapture, let person = model.partialPerson() {
            onSave(person)
            model.markSaved()
        }
        model.stop()
    }

    /// The top viewport area, kept deliberately CLEAN — no prompts, scores, or buttons over the face.
    /// During the Accept/Retake review it shows the frozen `pendingSnapshot` (the captured photo, held in
    /// memory only); otherwise it shows the live feed / loud error states via `viewport`.
    @ViewBuilder
    private var viewportArea: some View {
        ZStack {
            Color.black
            if let snapshot = model.pendingSnapshot {
                // Accept/Retake review: the just-captured frame, clean. Keep/Retake + its score live below.
                Image(decorative: snapshot, scale: 1, orientation: .up)
                    .resizable().scaledToFill()
            } else if let pose = model.reviewingPose, let kept = model.snapshot(for: pose) {
                // Per-pose review (icon tap): the kept snapshot for that pose, clean. Score + Retake/Done below.
                // Reading snapshotsRevision keeps this in sync if the kept frame is zeroed underneath.
                let _ = model.snapshotsRevision
                Image(decorative: kept, scale: 1, orientation: .up)
                    .resizable().scaledToFill()
            } else {
                viewport
            }
        }
    }

    /// The always-on live viewport: the live preview when frames are flowing, a minimal "starting camera"
    /// placeholder before the first frame, and a LOUD denied / no-input state — never a forever-spinner.
    @ViewBuilder
    private var viewport: some View {
        switch model.cameraState {
        case .denied:
            cameraDeniedState
        case .noInput:
            cameraUnavailableState
        case .starting, .running:
            if let img = model.previewImage {
                Image(decorative: img, scale: 1, orientation: .up).resizable().scaledToFill()
            } else {
                startingPlaceholder
            }
        }
    }

    /// The white panel below the viewport. Routes between the three states, all rendered as plain
    /// system-background content (no overlays on the face): the Accept/Retake review, the armed six-pose
    /// capture controls, and the pre-Start camera-choice gate.
    @ViewBuilder
    private var controlPanel: some View {
        if model.pendingSnapshot != nil {
            reviewPanel
        } else if model.reviewingPose != nil {
            poseReviewPanel
        } else if model.isCapturing {
            captureControls
        } else if model.cameraState != .denied && model.cameraState != .noInput {
            chooseCameraPanel
        } else {
            // Denied / no-input: the loud message already fills the viewport above; nothing to act on here.
            EmptyView()
        }
    }

    /// Shown briefly before the first frame lands — a quiet "starting", not an endless spinner (we flip
    /// to a loud error state if access is denied or no input attaches).
    private var startingPlaceholder: some View {
        VStack(spacing: 12) {
            ProgressView().tint(.white)
            Text("Starting camera...")
                .font(.subheadline).foregroundStyle(.white.opacity(0.85))
        }
    }

    /// Loud "camera access needed" state: a clear message and a button to open Settings. Fail loud —
    /// the project forbids silent fallbacks, and an enrolment that can't see the camera must say so.
    private var cameraDeniedState: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill")
                .font(.system(size: 40)).foregroundStyle(.white.opacity(0.85))
            Text("Camera access needed")
                .font(.headline).foregroundStyle(.white)
            Text("myClick needs the camera to learn a face. Turn it on in Settings to enrol.")
                .font(.subheadline).multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.85)).padding(.horizontal, 28)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    /// Loud "no camera" state: the session came up with no usable video input. Same fail-loud posture as
    /// the denied state, just a different cause.
    private var cameraUnavailableState: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40)).foregroundStyle(.white.opacity(0.85))
            Text("Camera unavailable")
                .font(.headline).foregroundStyle(.white)
            Text("myClick couldn't start the camera on this device, so enrolment can't run here.")
                .font(.subheadline).multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.85)).padding(.horizontal, 28)
        }
    }

    /// Pre-Start gate, now in the white panel below the clean live viewport: pick which camera, then Start.
    /// Start is disabled until a camera is chosen. No colour-coding for selected/unselected — selection
    /// reads via fill/weight.
    private var chooseCameraPanel: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                cameraSelector(.myself, title: "Myself", subtitle: "selfie")
                cameraSelector(.inFront, title: "In front of me", subtitle: "rear")
            }

            Button(model.isRecapture ? "Start recapture" : "Start capture") {
                model.start()
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.selectedCamera == nil)
            .opacity(model.selectedCamera == nil ? 0.5 : 1)

            Text(model.isRecapture
                 ? "We'll take six quick poses and replace the old ones."
                 : "We'll take six quick poses to learn this face.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
    }

    /// One camera-choice chip. Selection is shown by a heavier fill + weight, not by colour, per the
    /// project's no-colour-coding rule. Tapping points the running preview at that camera and arms Start.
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

    /// The live guided-capture controls, now in the white panel below the clean viewport. Pose prompt +
    /// guidance hint, the headline score, the shutter, the captured-progress ticks, the camera flip, the
    /// finish action, and the gated debug readout — none of it drawn over the face.
    private var captureControls: some View {
        VStack(spacing: 14) {
            // DIAGNOSTIC (camera-flip/mirror, issue #4): always-visible camera line in developer builds,
            // independent of the Settings > Developer runtime toggle (Carl could not find the gated
            // readout). A thin mono line pinned to the top of the controls panel that updates live as the
            // camera flips. Reads "cachedPosition/devicePosition orientation", e.g. "cam   back/back right".
            // After the fix, flipping to the back camera shows a non-mirrored orientation (never "...Mirrored").
            // The FULL debug readout stays behind the runtime toggle below.
            #if MYCLICK_DEVELOPER
            Text("cam   \(model.debugCamera.isEmpty ? "--" : model.debugCamera)")
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(false)
            #endif

            // Pose prompt + the real-time guidance hint, read off the face.
            VStack(spacing: 4) {
                Text(model.currentPose.instruction).font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                if let hint = model.liveHint {
                    Text(hint)
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
            }

            // The headline score, plainly. No colour cue — higher just climbs.
            liveScoreBadge

            HStack(spacing: 14) {
                ForEach(EnrolmentModel.allPoses) { pose in
                    let done = model.captured.contains(pose)
                    let isCurrent = (pose == model.currentPose)
                    // Each pose always shows its OWN icon (Item 1). Captured status is carried by a single
                    // status colour — green when captured — never by swapping the glyph for a checkmark, so a
                    // reviewer can still tell the poses apart. The current working pose is emphasised by weight
                    // and a slight enlargement; it keeps its own icon too. (Deliberate single capture-STATUS
                    // colour — one green, not action colour-coding — per Carl.)
                    Image(systemName: pose.iconName)
                        .font(isCurrent ? .title.weight(.bold) : .title2)
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(done ? Color.green : Color.secondary)
                        .scaleEffect(isCurrent ? 1.18 : 1.0)
                        .symbolEffect(.pulse, options: .repeating, isActive: isCurrent && !done)
                        // Tap a captured pose to REVIEW it (kept snapshot + score + Retake); tap an un-captured
                        // pose to make it the working pose to shoot next.
                        .onTapGesture { model.reviewOrSelect(pose) }
                }
            }
            .padding(.vertical, 2)

            Text("\(model.captured.count)/\(EnrolmentModel.allPoses.count) captured  -  tap a pose to review or redo it")
                .font(.footnote).foregroundStyle(.secondary)

            // SHUTTER ROW (Item 3): a large shutter (~2x) that is easy to hit one-handed with the head turned,
            // with camera-flip as a plain icon to its RIGHT (no label, not over the feed). Everything stays in
            // the white panel. No colour-coding. Hidden once every pose is captured (nothing left to shoot).
            if !EnrolmentModel.isComplete(capturedCount: model.captured.count) {
                ZStack {
                    // The shutter is centred in the row; the flip sits to its right without shifting the shutter.
                    Button {
                        Haptics.shutter()   // firmer "captured" tap, matching the viewfinder shutter (issue #100)
                        model.captureNow()
                    } label: {
                        Image(systemName: "camera.circle.fill")
                            .font(.system(size: 104))   // ~2x the previous 56pt
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Capture")

                    HStack {
                        Spacer()
                        Button {
                            Haptics.tap()   // light tap on the camera flip (issue #100)
                            model.flipCamera()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath.camera")
                                .font(.title2)
                                .foregroundStyle(.primary)
                                .padding(10)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Flip camera")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            } else {
                // All poses captured: no shutter, but keep flip reachable on its own.
                HStack {
                    Spacer()
                    Button {
                        Haptics.tap()   // light tap on the camera flip (issue #100)
                        model.flipCamera()
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath.camera")
                            .font(.title2).foregroundStyle(.primary).padding(10)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Flip camera")
                }
            }

            if nameTaken {
                Text("Name already in use").font(.caption).foregroundStyle(.secondary)
            }

            // Promoted primary action (Item 3): a full-width prominent button with room above the debug
            // readout. Finishing is a deliberate confirm; the auto-save-on-leave path (Item 4) is the safety
            // net when the operator backs out without tapping this.
            Button {
                guard let person = model.finishedPerson(), !nameTaken else { return }
                onSave(person)
                model.markSaved()   // so .onDisappear's auto-save does not double-save this person
                if model.isRecapture {
                    dismiss()
                } else {
                    model.reset()   // chain into the next person (clears wasSaved + zeros snapshots)
                }
            } label: {
                Text(finishButtonTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!EnrolmentModel.isComplete(capturedCount: model.captured.count) || nameTaken)

            // Gated developer readout: per-frame sub-signals + set summary. Double-gated — compiled out of
            // release (MYCLICK_DEVELOPER) AND runtime-toggled (Settings > Developer).
            #if MYCLICK_DEVELOPER
            if settings.showCaptureDebug {
                debugReadout
            }
            #endif
        }
        .frame(maxWidth: .infinity)
    }

    private var finishButtonTitle: String {
        model.isRecapture ? "Save new photos" : "Save and add next"
    }

    // MARK: Capture-quality instrumentation UI (Refs #42)

    /// The live headline quality as "N / 100", shown plainly in the white panel while the operator lines up a
    /// shot. No colour-coding — higher is better, the number simply climbs. Shows "-- / 100" when there is no
    /// signal yet (e.g. before the first throttled score, or no single clear face).
    private var liveScoreBadge: some View {
        Text(Self.score100Slash(model.liveScore))
            .font(.system(size: 34, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.primary)
    }

    /// The Accept/Retake review gate, now in the white panel below the frozen snapshot (which the viewport
    /// above shows). Its score prominently, then two clear actions. Meaning is carried by label and position
    /// (Retake left, Keep right), not colour. The snapshot lives only in memory and is zeroed by the model the
    /// instant either button is tapped (ADR-0004).
    private var reviewPanel: some View {
        VStack(spacing: 16) {
            VStack(spacing: 2) {
                Text(Self.score100Slash(model.pendingScore))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                Text("quality of this shot")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                Button { model.retakePending() } label: {
                    Label("Retake", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button { model.acceptPending() } label: {
                    Label("Keep", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Per-pose review (Item 1): opened by tapping a captured pose's icon. The viewport above shows that
    /// pose's kept snapshot; here we show its stored score and offer Retake (re-shoot this pose) or Done
    /// (back to capture, snapshot kept). Meaning is carried by label + position (Retake left, Done right),
    /// not colour. The kept snapshot lives only in memory and is zeroed on Retake / save / reset / leave.
    private var poseReviewPanel: some View {
        VStack(spacing: 16) {
            if let pose = model.reviewingPose {
                VStack(spacing: 2) {
                    Text(pose.instruction).font(.headline)
                    Text(Self.score100Slash(model.captureScore(for: pose)))
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text("quality of this shot")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                HStack(spacing: 14) {
                    Button { model.redo(pose) } label: {     // re-shoot: drops the capture + zeros this snapshot
                        Label("Retake", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button { model.endReview() } label: {    // back to capture; snapshot kept
                        Label("Done", systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    #if MYCLICK_DEVELOPER
    /// Compact, non-interactive engineer readout: per-frame sub-signals and the set-level summary. Behind
    /// both the MYCLICK_DEVELOPER compile flag and the runtime toggle, so it never ships to end users.
    private var debugReadout: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("live   \(Self.dbg(model.liveScore))   (pose x image)")
            Text("pose   \(Self.dbg(model.debugPoseQuality))")
            Text("image  \(Self.dbg(model.debugImageQuality))")
            Text("apple  \(Self.dbg(model.debugFaceQuality))")
            Divider().background(.secondary)
            Text("yaw   \(Self.dbg(model.debugYaw))")
            Text("pitch \(Self.dbg(model.debugPitch))")
            Text("sharp \(Self.dbg(model.debugSharpness))")
            Text("facePx \(model.debugFacePx.map(String.init) ?? "--")")
            Text("smile \(Self.dbg(model.debugSmile))")
            Divider().background(.secondary)
            Text("consist \(Self.dbg(model.setConsistency))")
            Text("spread  \(Self.dbg(model.setSpread))")
            Text("covYaw  \(Self.dbg(model.setCoverageYaw))")
            Text("covPit  \(Self.dbg(model.setCoveragePitch))")
            Divider().background(.secondary)
            // DIAGNOSTIC (camera-flip/mirror, issue #4): cachedPos/devicePos orientation, e.g. "back/back right".
            Text("cam   \(model.debugCamera.isEmpty ? "--" : model.debugCamera)")
        }
        .font(.system(size: 11, weight: .regular, design: .monospaced))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
    }
    #endif

    /// A 0..1 score rendered as a 0..100 headline integer; "--" for nil or the -1 unknown sentinel.
    private static func score100(_ s: Double?) -> String {
        guard let s, s >= 0 else { return "--" }
        return String(Int((s * 100).rounded()))
    }

    /// The same 0..100 score rendered as "N / 100" (or "-- / 100" with no signal), the explicit out-of-100
    /// form shown on the live badge and the review gate.
    private static func score100Slash(_ s: Double?) -> String {
        "\(score100(s)) / 100"
    }

    /// A compact debug formatter: three decimals, or "--" for nil.
    private static func dbg(_ v: Double?) -> String {
        guard let v else { return "--" }
        return String(format: "%.3f", v)
    }
}

/// A thin dashed horizontal line — the inline-edit affordance under the name.
struct DashedUnderline: View {
    var body: some View {
        GeometryReader { geo in
            Path { p in
                p.move(to: CGPoint(x: 0, y: geo.size.height / 2))
                p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2))
            }
            .stroke(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            .foregroundStyle(.secondary)
        }
        .frame(height: 1)
    }
}
