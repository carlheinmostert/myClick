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
        VStack(spacing: 14) {
            ZStack {
                // The live preview is ALWAYS the backdrop, full-bleed. It runs from screen appear (preview
                // only) so the viewport is live before — and regardless of — arming capture.
                viewport
            }
            .frame(maxWidth: .infinity)
            .frame(height: 420)
            .clipped()
            .overlay {
                // Pre-Start: camera choice + gated Start, overlaid on the live feed.
                // Armed: the existing six-pose guidance, overlaid on the live feed.
                if model.isCapturing {
                    captureControls
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .background(.black.opacity(0.35))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                } else if model.cameraState != .denied && model.cameraState != .noInput {
                    chooseCameraOverlay
                }
            }
            .overlay(alignment: .topTrailing) {
                if model.isCapturing {
                    Button { model.flipCamera() } label: {
                        Image(systemName: "arrow.triangle.2.circlepath.camera")
                            .font(.title3).foregroundStyle(.white).padding(10)
                            .background(.black.opacity(0.35), in: Circle())
                    }
                    .padding(8)
                }
            }
            // Live headline quality score while holding a pose (hidden during the review gate).
            .overlay(alignment: .top) {
                if model.isCapturing && model.pendingSnapshot == nil {
                    liveScoreBadge.padding(.top, 12)
                }
            }
            // Gated developer readout: per-frame sub-signals + set summary. Double-gated — compiled out of
            // release (MYCLICK_DEVELOPER) AND runtime-toggled (Settings > Developer).
            #if MYCLICK_DEVELOPER
            .overlay(alignment: .topLeading) {
                if model.isCapturing && settings.showCaptureDebug {
                    debugReadout.padding(8)
                }
            }
            #endif
            // Snapshot Accept/Retake gate: the frozen captured frame held in memory, over the live feed.
            .overlay {
                if let snapshot = model.pendingSnapshot {
                    reviewOverlay(snapshot: snapshot)
                }
            }

            Spacer()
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
        .onDisappear { model.stop() }
    }

    /// The always-on viewport: the live preview when frames are flowing, a minimal "starting camera"
    /// placeholder before the first frame, and a LOUD denied / no-input state — never a forever-spinner.
    @ViewBuilder
    private var viewport: some View {
        Color.black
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

    /// Pre-Start gate, overlaid on the live feed: pick which camera, then Start. Start is disabled until
    /// a camera is chosen. No colour-coding for selected/unselected — selection reads via fill/weight.
    private var chooseCameraOverlay: some View {
        VStack(spacing: 14) {
            Spacer()
            HStack(spacing: 12) {
                cameraSelector(.myself, title: "Myself", subtitle: "selfie")
                cameraSelector(.inFront, title: "In front of me", subtitle: "rear")
            }
            .padding(.horizontal, 16)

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
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 28)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            // A soft bottom scrim so the controls stay legible over a bright live feed (no colour cue).
            LinearGradient(colors: [.clear, .black.opacity(0.45)],
                           startPoint: .center, endPoint: .bottom)
        )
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
            .foregroundStyle(.white)
            .padding(.vertical, 10).padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .background(.white.opacity(selected ? 0.30 : 0.12), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(.white.opacity(selected ? 0.9 : 0.3), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    /// The live guided-capture controls, shown once capture has begun.
    private var captureControls: some View {
        VStack(spacing: 14) {
            Text(model.currentPose.instruction).font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.orange)

            HStack(spacing: 14) {
                ForEach(EnrolmentModel.allPoses) { pose in
                    let done = model.captured.contains(pose)
                    Image(systemName: done ? "checkmark.circle.fill" : pose.iconName)
                        .font(.title2)
                        .foregroundStyle(done ? .green : (pose == model.currentPose ? .orange : .secondary))
                        .symbolEffect(.pulse, options: .repeating, isActive: pose == model.currentPose && !done)
                        .onTapGesture { if done { model.redo(pose) } }   // tap a done pose to redo it
                }
            }
            .padding(.vertical, 4)

            Text("\(model.captured.count)/\(EnrolmentModel.allPoses.count) captured  -  tap a tick to redo it")
                .font(.footnote).foregroundStyle(.secondary)

            // The manual shutter — the ONLY way a template is captured now (auto-capture removed, Refs #42).
            // A tap runs the capture pipeline on the latest live frame and opens the Accept/Retake gate.
            // Hidden once every pose is captured (nothing left to shoot).
            if !EnrolmentModel.isComplete(capturedCount: model.captured.count) {
                Button { model.captureNow() } label: {
                    Image(systemName: "camera.circle.fill")
                        .font(.system(size: 56))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Capture")
            }

            if nameTaken {
                Text("Name already in use").font(.caption).foregroundStyle(.red)
            }

            // Finishing is a deliberate confirm, never a silent side effect of leaving the screen.
            Button(finishButtonTitle) {
                guard let person = model.finishedPerson(), !nameTaken else { return }
                onSave(person)
                if model.isRecapture {
                    dismiss()
                } else {
                    model.reset()   // chain into the next person
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!EnrolmentModel.isComplete(capturedCount: model.captured.count) || nameTaken)
        }
    }

    private var finishButtonTitle: String {
        model.isRecapture ? "Save new photos" : "Save and add next"
    }

    // MARK: Capture-quality instrumentation UI (Refs #42)

    /// The live headline quality as "N / 100", shown plainly near the pose guidance while the operator lines
    /// up a shot, with the real-time guidance line beneath it. No colour-coding — higher is better, the
    /// number simply climbs. Shows "-- / 100" when there is no signal yet (e.g. the Simulator, or before the
    /// first throttled score).
    private var liveScoreBadge: some View {
        VStack(spacing: 3) {
            Text(Self.score100Slash(model.liveScore))
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
            if let hint = model.liveHint {
                Text(hint)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
    }

    /// The Accept/Retake review gate: the frozen captured frame full-bleed, its score prominently, and two
    /// clear actions. Meaning is carried by label and position (Retake left, Accept right), not colour. The
    /// snapshot lives only in memory and is zeroed by the model the instant either button is tapped (ADR-0004).
    private func reviewOverlay(snapshot: CGImage) -> some View {
        ZStack {
            Image(decorative: snapshot, scale: 1, orientation: .up)
                .resizable().scaledToFill()
            LinearGradient(colors: [.black.opacity(0.5), .clear, .black.opacity(0.55)],
                           startPoint: .top, endPoint: .bottom)

            VStack {
                VStack(spacing: 2) {
                    Text(Self.score100Slash(model.pendingScore))
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text("quality of this shot")
                        .font(.footnote).foregroundStyle(.white.opacity(0.85))
                }
                .padding(.top, 16)

                Spacer()

                HStack(spacing: 14) {
                    Button { model.retakePending() } label: {
                        Label("Retake", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)

                    Button { model.acceptPending() } label: {
                        Label("Accept", systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .clipped()
    }

    #if MYCLICK_DEVELOPER
    /// Compact, non-interactive engineer readout: per-frame sub-signals and the set-level summary. Behind
    /// both the MYCLICK_DEVELOPER compile flag and the runtime toggle, so it never ships to end users.
    private var debugReadout: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("live  \(Self.dbg(model.liveScore))")
            Text("yaw   \(Self.dbg(model.debugYaw))")
            Text("pitch \(Self.dbg(model.debugPitch))")
            Text("sharp \(Self.dbg(model.debugSharpness))")
            Text("facePx \(model.debugFacePx.map(String.init) ?? "--")")
            Divider().background(.white.opacity(0.4))
            Text("consist \(Self.dbg(model.setConsistency))")
            Text("spread  \(Self.dbg(model.setSpread))")
            Text("covYaw  \(Self.dbg(model.setCoverageYaw))")
            Text("covPit  \(Self.dbg(model.setCoveragePitch))")
        }
        .font(.system(size: 11, weight: .regular, design: .monospaced))
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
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
