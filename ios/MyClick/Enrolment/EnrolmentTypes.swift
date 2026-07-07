import AVFoundation

/// Which camera the live preview / capture is pointed at, framed by intent rather than by hardware
/// position. "Myself" is the front (selfie) camera; "In front of me" is the rear camera.
enum Facing {
    case myself    // front / selfie
    case inFront   // rear

    var position: AVCaptureDevice.Position {
        switch self {
        case .myself:  return .front
        case .inFront: return .back
        }
    }
}

/// Where the camera is in its lifecycle, so the view can show a live preview, a "starting" placeholder,
/// or a loud "access needed" / "no camera" state — never an eternal silent spinner.
enum CameraAccessState: Equatable {
    case starting          // permission resolved (or being resolved); waiting on the first frame
    case running           // session up and delivering frames
    case denied            // user denied / restricted — show message + open-Settings button
    case noInput           // session came up with no usable video input (fail loud)
}

/// Where the enrolment flow is right now. Capture (harvest or single-slot recapture) vs review.
enum EnrolmentPhase: Equatable {
    /// DIRECTED capture (item C): at any instant there is exactly ONE active target pose (the directed
    /// cursor; `EnrolmentModel.directedOrder`), and only a frame matching THAT pose can fill its slot. A
    /// matching-but-non-target pose is rejected — the loop never accidentally banks a different slot. On a
    /// good capture the cursor advances to the next still-empty pose, which is announced (voice) and pulses
    /// (motion). This is a strict NARROWING of the old opportunistic harvest, not a new phase: the same
    /// best-of-window + subject-lock machinery runs, gated to one slot per frame.
    case harvesting
    /// Hunting for exactly one look (a redo): every other angle is ignored until this cell fills.
    case recapturing(EnrolmentPose)
    /// All cells filled (or returned from a recapture); the user names + confirms here.
    case review

    /// The single look a `.recapturing` redo is hunting, or nil in any other phase. A pure derivation of
    /// the phase's own associated value — the one place the recapture slot is unwrapped, so the capture
    /// viewport and the control panel (which both need it) read ONE owner instead of each re-deriving it.
    /// Extracted from `EnrolmentView.activeRecaptureSlot` unchanged (issue #344, phase 2).
    var recapturingPose: EnrolmentPose? {
        if case .recapturing(let pose) = self { return pose }
        return nil
    }
}
