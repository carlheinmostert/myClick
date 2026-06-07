import SwiftUI
import UIKit
import RecognitionKit

/// Continuous-harvest enrolment screen. After a deliberate camera choice + Start, the camera runs the
/// whole time; six slots fill themselves with real cropped-face thumbnails as the subject moves naturally
/// (the model gates each on RecognitionKit's `CaptureQualityScorer`). When all six are filled the view
/// switches to a review screen: each slot shows a WIDER context snapshot with a dashed marker for the
/// matcher crop and the capture's score, tap a slot to redo just that one, then Confirm or Confirm & Next.
struct EnrolmentView: View {
    @StateObject private var model: EnrolmentModel
    private let onSave: (EnrolledPerson) -> Void
    private let isNameTaken: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    /// App settings, injected at the app root. Read only by the gated developer readout (compiled out of
    /// release via MYCLICK_DEVELOPER), so the dependency is inert in a public build.
    @EnvironmentObject private var settings: AppSettings

    /// New-enrolment initialiser. The name starts as a "Member XXXX" default the user can rename inline.
    /// Confirm returns to the People list; Confirm & Next starts a fresh round without leaving the screen.
    init(pipeline: RecognitionPipeline,
         isNameTaken: @escaping (String) -> Bool = { _ in false },
         onSave: @escaping (EnrolledPerson) -> Void) {
        _model = StateObject(wrappedValue: EnrolmentModel(pipeline: pipeline))
        self.isNameTaken = isNameTaken
        self.onSave = onSave
    }

    /// Recapture initialiser: re-run guided enrolment for an existing person and overwrite their captures.
    /// The id and name are fixed (no rename here — rename lives on the person screen); confirming saves once.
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
            // TOP: the clean viewport — JUST the camera feed (or loud denied / no-input states). A fixed
            // 3:4 area keeps the framing stable across states. Nothing is drawn over the face here.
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
            ToolbarItem(placement: .principal) { nameField }
        }
        // Camera powers on for PREVIEW ONLY when the screen appears, with an explicit permission check.
        // Biometric processing stays gated behind the Start button (model.start -> isCapturing).
        .task { await model.powerOnCamera() }
        // Seed the harvest loop's live capture threshold from the persisted setting on appear, then mirror
        // every change so dragging the Settings > Developer slider takes effect immediately — the camera
        // queue reads the model's lock-guarded value each frame, so there is no re-arm.
        .onAppear { model.setCaptureThreshold(settings.captureThreshold) }
        .onChange(of: settings.captureThreshold) { _, newValue in
            model.setCaptureThreshold(newValue)
        }
        .onDisappear { model.stop() }   // leaving drops any un-confirmed work + zeroes all snapshots
    }

    // MARK: - Viewport

    /// The top viewport area, kept deliberately CLEAN. Shows the live feed (or, in review, the picked
    /// slot's wider snapshot would belong on the grid below — the viewport stays the live feed). Loud
    /// denied / no-input states render here too; never a forever-spinner.
    @ViewBuilder
    private var viewportArea: some View {
        ZStack {
            Color.black
            viewport
            // Flip-camera affordance during capture (not in review / pre-arm).
            if model.isCapturing && model.phase != .review {
                VStack {
                    HStack {
                        Spacer()
                        Button { model.flipCamera() } label: {
                            Image(systemName: "arrow.triangle.2.circlepath.camera")
                                .font(.title3).foregroundStyle(.white).padding(10)
                                .background(.black.opacity(0.35), in: Circle())
                        }
                        .accessibilityLabel("Flip camera")
                        .padding(8)
                    }
                    Spacer()
                }
            }
        }
    }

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

    // MARK: - Control panel routing

    @ViewBuilder
    private var controlPanel: some View {
        if model.phase == .review {
            reviewPanel
        } else if model.isCapturing {
            capturePanel
        } else if model.cameraState != .denied && model.cameraState != .noInput {
            chooseCameraPanel
        } else {
            EmptyView()   // the loud message already fills the viewport above
        }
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
                model.start()
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.selectedCamera == nil)
            .opacity(model.selectedCamera == nil ? 0.5 : 1)

            Text(model.isRecapture
                 ? "We'll catch six quick looks and replace the old ones — just move naturally."
                 : "We'll catch six quick looks to learn this face — just move naturally.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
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
            Text(model.nudge ?? " ")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
                .frame(minHeight: 26)

            slotStrip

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
    /// The dev live-score line, e.g. "score 62 / cutoff 50". The score is the harvest loop's per-frame
    /// composite for the slot the current pose matches (nil -> "--"); the cutoff is the live capture
    /// threshold the slider sets. 0...1 values rendered as 0-100 integers. Neutral, no colour.
    private var liveScoreReadout: String {
        let scoreText = model.liveScore.map { String(Int(($0 * 100).rounded())) } ?? "--"
        let cutoffText = String(Int((settings.captureThreshold * 100).rounded()))
        return "score \(scoreText) / cutoff \(cutoffText)"
    }
    #endif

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

    /// The row of six slots. An empty slot is a faint DASHED placeholder labelling the look it wants; a
    /// filled slot is the actual cropped-face thumbnail, appearing with a subtle scale/fade (NOT a colour
    /// change). The slot being re-taken gets a quiet pulsing outline so the user knows which look the
    /// camera is hunting for. Filled/empty + active are carried by thumbnail presence, dash, and motion.
    private var slotStrip: some View {
        HStack(spacing: 10) {
            ForEach(EnrolmentModel.allPoses) { pose in
                CaptureSlot(pose: pose,
                            image: model.thumbnails[pose],
                            isActiveRecapture: activeRecaptureSlot == pose)
            }
        }
        .padding(.horizontal)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: model.thumbnails.count)
    }

    // MARK: - Review

    /// The review grid: each filled slot's WIDER context snapshot, with a dashed marker for the matcher
    /// crop and the capture score. Tap a slot to redo just that one. Two confirm actions at the bottom.
    private var reviewPanel: some View {
        VStack(spacing: 18) {
            Text("Tap a look to re-take it")
                .font(.footnote).foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 14) {
                ForEach(EnrolmentModel.allPoses) { pose in
                    ReviewThumb(pose: pose, review: model.review(for: pose)) { model.recapture(pose) }
                }
            }

            if nameTaken {
                Text("Name already in use").font(.caption).foregroundStyle(.secondary)
            }

            // Two-button confirm. Both save; one returns to the People list, the other starts a fresh round.
            // Recapture has a single applicable action (overwrite + leave); "& Next" is hidden there.
            VStack(spacing: 10) {
                Button {
                    saveCurrent()
                    dismiss()   // back to the People list
                } label: {
                    Text(model.isRecapture ? "Save new looks" : "Confirm")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canConfirm)

                if !model.isRecapture {
                    Button {
                        saveCurrent()
                        model.reset()   // fresh round, fresh default name, re-armed by a new Start
                    } label: {
                        Text("Confirm & Next")
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(!canConfirm)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var canConfirm: Bool {
        !nameTaken && EnrolmentModel.isComplete(filledCount: model.thumbnails.count)
    }

    /// Persist the finished person via `onSave` (RosterStore.add for new, replaceTemplates for recapture),
    /// mark saved, and zero the in-memory snapshots. Guarded by `canConfirm` at the call sites.
    private func saveCurrent() {
        guard let person = model.finishedPerson(), !nameTaken else { return }
        onSave(person)
        model.markSaved()
        model.zeroAllSnapshots()   // both confirm paths zero the in-memory snapshots after saving
    }

    // MARK: - Shared pieces

    private var nameField: some View {
        VStack(spacing: 1) {
            if model.isRecapture {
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

    private var startingPlaceholder: some View {
        VStack(spacing: 12) {
            ProgressView().tint(.white)
            Text("Starting camera...")
                .font(.subheadline).foregroundStyle(.white.opacity(0.85))
        }
    }

    /// Loud "camera access needed" state with an open-Settings button. Fail loud — no silent fallbacks.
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

    /// Loud "no camera" state — same fail-loud posture as denied, different cause.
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
}

// MARK: - Capture-screen slot

/// One slot in the capture strip. Empty = a faint dashed outline labelling the look it wants; filled =
/// the actual cropped-face thumbnail (appears with a subtle scale/fade, not a colour change). The slot
/// being re-taken pulses quietly. Filled/empty/active are carried by thumbnail presence, dash, and motion.
private struct CaptureSlot: View {
    let pose: EnrolmentPose
    let image: CGImage?
    let isActiveRecapture: Bool

    private let side: CGFloat = 48

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(style: StrokeStyle(lineWidth: 1.5, dash: image == nil ? [4, 3] : []))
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

/// One look on the review grid. Shows the WIDER context snapshot with a DASHED rectangle marking where
/// the matcher crop sits, and a small neutral score badge (the stored capture score, 0-100). Tappable to
/// re-take that look. Score is a live tuning readout — small, no colour scale.
private struct ReviewThumb: View {
    let pose: EnrolmentPose
    let review: SlotReview?
    let onRetake: () -> Void

    var body: some View {
        Button(action: onRetake) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(style: StrokeStyle(lineWidth: 1.5, dash: review == nil ? [4, 3] : []))
                        .foregroundStyle(.secondary)

                    if let review {
                        GeometryReader { geo in
                            ZStack(alignment: .topLeading) {
                                Image(decorative: review.image, scale: 1, orientation: .up)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .clipped()

                                // Dashed marker for the matcher crop, mapped from snapshot pixel space into
                                // the displayed (scaledToFill) frame. A faithful approximation of the
                                // aligned-crop extent (eye-alignment may rotate/scale it slightly).
                                matcherMarker(in: geo.size, review: review)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        Image(systemName: pose.iconName).font(.title3).foregroundStyle(.secondary)
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    if let review {
                        Text("\(Self.score100(review.score))")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(5)
                    }
                }

                Text(pose.label).font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    /// Draw the matcher-crop rectangle. `review.matcherRect` is in the snapshot's pixel coordinates;
    /// `scaledToFill` maps the snapshot into `displaySize` with a uniform scale and centre crop, so we
    /// apply the same transform to the marker. Dashed, single neutral stroke — no fill, no colour.
    @ViewBuilder
    private func matcherMarker(in displaySize: CGSize, review: SlotReview) -> some View {
        let imgW = CGFloat(review.image.width)
        let imgH = CGFloat(review.image.height)
        if imgW > 0, imgH > 0 {
            // scaledToFill: scale = max(dst/src) on each axis, then centre-crop the overflow.
            let scale = max(displaySize.width / imgW, displaySize.height / imgH)
            let offsetX = (displaySize.width - imgW * scale) / 2
            let offsetY = (displaySize.height - imgH * scale) / 2
            let r = review.matcherRect
            let mapped = CGRect(x: r.minX * scale + offsetX,
                                y: r.minY * scale + offsetY,
                                width: r.width * scale,
                                height: r.height * scale)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .foregroundStyle(.white)
                .frame(width: mapped.width, height: mapped.height)
                .position(x: mapped.midX, y: mapped.midY)
        }
    }

    /// A 0...1 score rendered as a 0-100 integer; "--" for the -1 unknown sentinel.
    private static func score100(_ s: Double) -> String {
        guard s >= 0 else { return "--" }
        return String(Int((s * 100).rounded()))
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
