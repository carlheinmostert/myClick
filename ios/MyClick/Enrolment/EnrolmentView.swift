import SwiftUI
import RecognitionKit

struct EnrolmentView: View {
    @StateObject private var model: EnrolmentModel
    private let onSave: (EnrolledPerson) -> Void
    private let isNameTaken: (String) -> Bool
    @Environment(\.dismiss) private var dismiss

    init(pipeline: RecognitionPipeline,
         isNameTaken: @escaping (String) -> Bool = { _ in false },
         onSave: @escaping (EnrolledPerson) -> Void) {
        _model = StateObject(wrappedValue: EnrolmentModel(pipeline: pipeline))
        self.isNameTaken = isNameTaken
        self.onSave = onSave
    }

    private var nameTaken: Bool {
        isNameTaken(model.name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Color.black
                if let img = model.previewImage {
                    Image(decorative: img, scale: 1, orientation: .up).resizable().scaledToFill()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 420)
            .clipped()
            .overlay(alignment: .topTrailing) {
                Button { model.flipCamera() } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.title3).foregroundStyle(.white).padding(10)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .padding(8)
            }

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
            Button("Next Person") {
                if let person = model.finishedPerson() { onSave(person); model.reset() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!EnrolmentModel.isComplete(capturedCount: model.captured.count) || nameTaken)

            Spacer()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    TextField("", text: $model.name)
                        .multilineTextAlignment(.center)
                        .font(.headline)
                        .textFieldStyle(.plain)
                        .fixedSize()
                    DashedUnderline().frame(width: 150)
                }
            }
        }
        .onAppear { model.start() }
        .onDisappear {
            if let person = model.finishedPerson(), !nameTaken { onSave(person) }
            model.stop()
        }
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
