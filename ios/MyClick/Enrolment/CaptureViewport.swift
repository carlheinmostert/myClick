import SwiftUI
import RecognitionKit

/// The fixed 3:4 top region of the enrolment screen — the live camera feed (or the loud denied / no-input
/// states) with the live capture grid, get-ready countdown, and flip-camera affordance layered over it.
/// Lifted out of `EnrolmentView` as a self-contained subview (issue #344, phase 2).
///
/// This is a PURE structural extraction: the viewport holds NO view state of its own. It is a pure function
/// of the `EnrolmentModel` (read as an `@ObservedObject`; the parent keeps ownership) and the session's
/// single-look retake target. The `activeRecaptureSlot` derivation that used to live here as a private
/// computed now reads the shared `model.phase.recapturingPose` (one owner, shared with the control panel).
/// Rendering and behaviour are byte-identical to the inline `viewportArea` it replaces.
struct CaptureViewport: View {
    @ObservedObject var model: EnrolmentModel
    /// SINGLE-POSE RE-TAKE (item 3): the one look this session was entered to redo, or nil for a full sweep.
    /// Non-nil dims + locks every other cell in the live grid so only this one look is live. Held for the
    /// view's life by the parent and passed straight through to `LiveCaptureGrid`.
    let singleLookRetakeTarget: EnrolmentPose?

    var body: some View {
        viewportArea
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
            // The LIVE capture GRID (replacing the old spatial constellation): the SAME fixed compass the
            // review + person-card grids use — Front dead-centre, every angular look in its 3x3 cell, the
            // frontal smile in its dedicated row-4-centre tile — so capture and review read identically.
            // A filled cell shows its banked thumbnail; an empty cell is a dashed target; the directed
            // ACTIVE target cell pulses (motion-only) in lockstep with the spoken cue. Shown while capturing
            // OR during the get-ready beat (so the dashed grid is already in place when the harvest arms),
            // but never in review (the review grid takes over below) or pre-arm.
            //
            // MIRROR CONVENTION: this live grid lines up with the MIRRORED selfie preview, so it draws the
            // UN-flipped `CompassGrid.orderedCellPoses` ordering (the raw ordering the old constellation used)
            // — NOT the stored-crop grids' `mirroredSlot` flip (#287). The smile tile is centre-column and so
            // flip-invariant either way.
            if showConstellation {
                LiveCaptureGrid(thumbnails: model.thumbnails,
                                windowingPose: model.windowingPose,
                                activeRecaptureSlot: model.phase.recapturingPose,
                                activeTargetPose: model.activeTargetPose,
                                lockedTarget: singleLookRetakeTarget,
                                onTapFilled: { model.recapture($0) })
                    .allowsHitTesting(model.isCapturing)
                    .padding(16)
            }
            // One-time get-ready countdown, drawn LARGE and centred over the live preview. Neutral colour,
            // a subtle per-number scale+fade (motion, not colour). No biometric processing runs while this
            // shows — it is a pure framing beat before the harvest arms.
            if let count = model.countdown {
                countdownOverlay(count)
            }
            // Flip-camera affordance during capture (not in review / pre-arm).
            if model.isCapturing && model.phase != .review {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            Haptics.tap()   // light tap on the camera flip (issue #100)
                            model.flipCamera()
                        } label: {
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

    /// Whether the live capture grid should overlay the preview right now. Shown while capturing or during
    /// the get-ready beat (the dashed grid is already in place when the harvest arms), and only when the
    /// camera is actually feeding frames — never in review (the review grid takes over) or pre-arm.
    private var showConstellation: Bool {
        guard model.phase != .review else { return false }
        guard model.cameraState == .running || model.cameraState == .starting else { return false }
        return model.isCapturing || model.countdown != nil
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

    /// The large centred get-ready number over the preview. A small "Get ready" caption sits above it. Each
    /// number scales+fades in (`.id(count)` re-triggers the transition per tick) so the count feels alive —
    /// motion only, a single neutral colour, no colour-coding.
    private func countdownOverlay(_ count: Int) -> some View {
        VStack(spacing: 8) {
            Text("Get ready")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.9))
            Text("\(count)")
                .font(.system(size: 96, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .id(count)   // a fresh identity per number so the transition replays each tick
                .transition(.scale.combined(with: .opacity))
        }
        .shadow(radius: 8)
        .animation(.easeOut(duration: 0.35), value: count)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Get ready, capture starts in \(count)")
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
