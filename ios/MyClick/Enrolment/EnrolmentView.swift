import SwiftUI
import UIKit
import RecognitionKit

struct EnrolmentView: View {
    @StateObject private var model: EnrolmentModel
    private let onSave: (EnrolledPerson) -> Void
    private let isNameTaken: (String) -> Bool
    @Environment(\.dismiss) private var dismiss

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
            // TEMP (build 72): on-screen capture diagnostic. A thin bar pinned to the very top edge so the
            // pose guidance (a bottom overlay) stays fully visible. Non-interactive. Remove once the
            // no-first-pose bug is localised (Refs #42).
            .overlay(alignment: .top) {
                if model.isCapturing {
                    captureDebugPanel
                        .allowsHitTesting(false)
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

    /// TEMP (build 72): compact monospaced readout of the capture loop's internal gates, so the
    /// device-only no-first-pose bug can be localised by reading values off the screen. Observability
    /// only — it reflects state, never changes it. No colour-coding. Remove with the model-side diag.
    private var captureDebugPanel: some View {
        let yawStr   = model.dbgYaw.map { String(format: "%.2f", $0) } ?? "nil"
        let pitchStr = model.dbgPitch.map { String(format: "%.2f", $0) } ?? "nil"
        return VStack(alignment: .leading, spacing: 1) {
            Text("DEBUG b\(BuildInfo.number)  frames:\(model.dbgFrames)  front:\(model.dbgFront ? "Y" : "N")")
            Text("detect:\(model.dbgDetect)  yaw:\(yawStr)  pitch:\(pitchStr)")
            Text("target:\(model.dbgTarget)  \(model.dbgTarget)?:\(model.dbgMatched ? "YES" : "NO")")
            Text("hold:\(model.dbgHold)/\(model.dbgHoldReq)  crop:\(model.dbgCrop)  embed:\(model.dbgEmbed)")
            Text("last:\(model.dbgLastCapture)")
        }
        .font(.system(size: 11, weight: .regular, design: .monospaced))
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.6))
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
