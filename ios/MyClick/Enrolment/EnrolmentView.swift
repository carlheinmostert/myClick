import SwiftUI
import RecognitionKit

/// Continuous-harvest enrolment screen. The camera runs the whole time; six slots along the bottom
/// fill themselves with real cropped-face thumbnails as the subject moves naturally. When all six are
/// filled the view switches to a review screen (name + confirm, tap a thumbnail to redo just that one).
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
        Group {
            if model.phase == .review {
                reviewScreen
            } else {
                captureScreen
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.start() }
        .onDisappear {
            // Leaving the flow for any reason: never persist a half-finished or unconfirmed person, and
            // always zero the in-memory crops. Confirmation is an explicit action on the review screen.
            model.stop()
            model.zeroCrops()
        }
    }

    // MARK: - Capture (harvest + targeted recapture)

    private var captureScreen: some View {
        VStack(spacing: 14) {
            preview

            // A single, calm hint — or empty space to keep its height stable so the layout is quiet.
            Text(model.nudge ?? " ")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
                .frame(minHeight: 26)

            SlotStrip(thumbnails: model.thumbnails, activeRecapture: activeRecaptureSlot)

            Text(progressText)
                .font(.footnote).foregroundStyle(.secondary)

            Spacer()
        }
        .toolbar {
            ToolbarItem(placement: .principal) { nameField }
        }
    }

    private var activeRecaptureSlot: EnrolmentPose? {
        if case .recapturing(let pose) = model.phase { return pose }
        return nil
    }

    private var progressText: String {
        if case .recapturing(let pose) = model.phase {
            return "Re-taking \(pose.label.lowercased())"
        }
        return "\(model.thumbnails.count) of \(EnrolmentModel.allPoses.count) captured"
    }

    // MARK: - Review

    private var reviewScreen: some View {
        VStack(spacing: 18) {
            Text("Tap a look to re-take it")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.top, 8)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 14) {
                ForEach(EnrolmentModel.allPoses) { pose in
                    ReviewThumb(pose: pose, image: model.thumbnails[pose]) { model.recapture(pose) }
                }
            }
            .padding(.horizontal)

            if nameTaken {
                Text("Name already in use").font(.caption).foregroundStyle(.secondary)
            }

            Button("Confirm") {
                guard !nameTaken, let person = model.confirmEnrolment() else { return }
                onSave(person)
                model.reset()
            }
            .buttonStyle(.borderedProminent)
            .disabled(nameTaken || !EnrolmentModel.isComplete(filledCount: model.thumbnails.count))

            Spacer()
        }
        .toolbar {
            ToolbarItem(placement: .principal) { nameField }
        }
    }

    // MARK: - Shared pieces

    private var preview: some View {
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
    }

    private var nameField: some View {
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

// MARK: - Slot strip (capture screen)

/// The row of six slots along the bottom of the capture screen. An empty slot is a faint placeholder
/// outline labelling the look it wants; a filled slot is the actual cropped-face thumbnail, which
/// appears with a subtle scale/fade (NOT a colour change). The slot currently being re-taken gets a
/// quiet pulsing outline so the user knows which look the camera is hunting for.
private struct SlotStrip: View {
    let thumbnails: [EnrolmentPose: CGImage]
    let activeRecapture: EnrolmentPose?

    var body: some View {
        HStack(spacing: 10) {
            ForEach(EnrolmentModel.allPoses) { pose in
                Slot(pose: pose,
                     image: thumbnails[pose],
                     isActiveRecapture: activeRecapture == pose)
            }
        }
        .padding(.horizontal)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: thumbnails.count)
    }
}

private struct Slot: View {
    let pose: EnrolmentPose
    let image: CGImage?
    let isActiveRecapture: Bool

    private let side: CGFloat = 48

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(style: StrokeStyle(lineWidth: 1.5,
                                           dash: image == nil ? [4, 3] : []))
                .foregroundStyle(.secondary)

            if let image {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .transition(.scale.combined(with: .opacity))
            } else {
                VStack(spacing: 3) {
                    Image(systemName: pose.iconName).font(.subheadline)
                    Text(pose.label).font(.system(size: 9))
                }
                .foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        // A quiet pulsing outline marks the one look being re-taken. Motion (not colour) carries it.
        .scaleEffect(isActiveRecapture ? 1.08 : 1.0)
        .animation(isActiveRecapture
                   ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true)
                   : .default,
                   value: isActiveRecapture)
    }
}

// MARK: - Review thumbnail

/// One look on the review grid: the captured thumbnail with its label, tappable to re-take that look.
private struct ReviewThumb: View {
    let pose: EnrolmentPose
    let image: CGImage?
    let onRetake: () -> Void

    var body: some View {
        Button(action: onRetake) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(style: StrokeStyle(lineWidth: 1.5, dash: image == nil ? [4, 3] : []))
                        .foregroundStyle(.secondary)
                    if let image {
                        Image(decorative: image, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFill()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        Image(systemName: pose.iconName).font(.title3).foregroundStyle(.secondary)
                    }
                }
                .aspectRatio(1, contentMode: .fit)

                Text(pose.label).font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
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
