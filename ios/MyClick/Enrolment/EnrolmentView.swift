import SwiftUI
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
                Color.black
                if model.hasStarted {
                    if let img = model.previewImage {
                        Image(decorative: img, scale: 1, orientation: .up).resizable().scaledToFill()
                    } else {
                        ProgressView().tint(.white)
                    }
                } else {
                    beginPrompt
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 420)
            .clipped()
            .overlay(alignment: .topTrailing) {
                if model.hasStarted {
                    Button { model.flipCamera() } label: {
                        Image(systemName: "arrow.triangle.2.circlepath.camera")
                            .font(.title3).foregroundStyle(.white).padding(10)
                            .background(.black.opacity(0.35), in: Circle())
                    }
                    .padding(8)
                }
            }

            if model.hasStarted {
                captureControls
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
        // Capture is begun deliberately by the user (see beginPrompt), never on appear.
        .onDisappear { model.stop() }
    }

    /// The deliberate "begin" gate shown before capture starts. Opening this screen no longer fires the
    /// camera; the user chooses to start, so beginning biometric capture is an explicit action.
    private var beginPrompt: some View {
        VStack(spacing: 16) {
            Image(systemName: "face.dashed")
                .font(.system(size: 44))
                .foregroundStyle(.white.opacity(0.85))
            Text(model.isRecapture
                 ? "We'll take \(model.name)'s face photos again and replace the old ones."
                 : "We'll guide \(model.name) through six quick head poses to learn their face.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 28)
            Button(model.isRecapture ? "Start recapture" : "Start capture") {
                model.start()
            }
            .buttonStyle(.borderedProminent)
        }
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
