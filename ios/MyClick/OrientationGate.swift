import UIKit

// MARK: - OrientationGate — the single source of truth for which interface orientations are allowed (#F19)
//
// myClick is a camera-first app: the CAMERA surface must rotate to landscape (a photographer turns the phone
// sideways for a wide shot — the landscape fix "Model C" anchors the shutter to the physical orientation).
// The Stream and Light Table surfaces, by contrast, are vertical reading/review surfaces designed portrait-up
// (the Stream rains photos DOWN from Now; the Light Table's loupe + filmstrip lay out portrait) and read badly
// rotated — so they are PORTRAIT-LOCKED.
//
// iOS asks the AppDelegate which orientations a scene supports via
// `application(_:supportedInterfaceOrientationsFor:)`. That is a per-frame pull, not a push, so the app just
// keeps the current answer in this one mutable holder and asks UIKit to re-query it when the answer changes
// (see `RingNavShell`'s `.onChange(of: surface)`). Keeping the mask HERE — a single shared holder, read by the
// AppDelegate and written by the shell — means there is exactly one place the allowed set lives, and no view
// has to reach into the AppDelegate.
//
// THERE ARE TWO NARROWINGS, and both live in the same writer (`RingNavShell.applyOrientationGate(for:)`):
//   1. SURFACE. Stream and Light Table are portrait-locked; the camera is `.allButUpsideDown`.
//   2. A ROLLING VIDEO RECORDING (A37). While a Video clip is recording, the mask narrows to the SINGLE
//      orientation the clip started in, so the chrome physically cannot turn mid-clip. A movie track carries
//      exactly ONE preferred transform, frozen at `recorder.start` — so a clip whose orientation changed
//      partway cannot be expressed at all, and chrome that turned anyway would promise something the recording
//      never delivers. The user is TOLD (the recording HUD's held-rotation line) rather than left with a
//      control that quietly stopped responding.
//
// This is SEPARATE from `ViewfinderModel.physicalOrientation` (the landscape shutter-anchor signal): that
// tracks which way the phone is PHYSICALLY held so the capture stays upright; THIS gates which interface
// orientations the app will rotate its chrome INTO at all. Different jobs — the mask decides whether landscape
// is even permitted right now; `physicalOrientation` reacts to the device within what's allowed. THE MASK IS
// WHAT HOLDS ROTATION DURING A RECORDING; freezing `physicalOrientation` does not and cannot (build 2358 tried
// exactly that, the chrome kept turning, and the shutter cluster ended up on the wrong landscape edge).
final class OrientationGate {
    /// The single shared holder. The AppDelegate reads `shared.mask` on every supported-orientation query; the
    /// surface shell writes it when the active surface changes.
    static let shared = OrientationGate()

    /// The currently-allowed interface orientations. Defaults to `.allButUpsideDown` — the camera-home set —
    /// so a fresh launch (which lands on the camera) rotates to landscape as before. The shell narrows this to
    /// `.portrait` when a non-camera surface (Stream / Light Table) is in view, and to a single orientation
    /// while a Video clip is recording; it restores the surface's own set on return.
    var mask: UIInterfaceOrientationMask = .allButUpsideDown

    /// The one-orientation mask that pins the interface to exactly the way the phone is being held.
    /// `ViewfinderPhysicalOrientation` is already INTERFACE-true (the device<->interface landscape inversion
    /// is applied where it is derived), so this is a straight three-case map with no inversion of its own.
    static func mask(for orientation: ViewfinderPhysicalOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .portrait:       return .portrait
        case .landscapeLeft:  return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        }
    }

    /// THE WHOLE COMPOSITION, as a pure function so it is testable rather than buried in a view body.
    ///
    /// `heldRecordingOrientation` is non-nil exactly while a VIDEO clip is rolling (Live Photos auto-stop in
    /// ~1.5 s with still-like chrome and no HUD to explain a pin, so they are deliberately NOT held — an
    /// unexplained pin would be a silent fallback). Leaving the camera surface mid-recording hands orientation
    /// straight back to the surface, which is why the camera test comes first.
    ///
    /// NOTE WHAT IS *NOT* HERE: there is no stored "previous mask" to restore. The surface's mask is DERIVED,
    /// so ending a recording is not "put `.allButUpsideDown` back" — it is "recompute from the live surface",
    /// which is why the only writer must be the shell (the only thing that knows the surface).
    static func mask(isCameraSurface: Bool,
                     heldRecordingOrientation: ViewfinderPhysicalOrientation?) -> UIInterfaceOrientationMask {
        guard isCameraSurface else { return .portrait }
        if let held = heldRecordingOrientation { return mask(for: held) }
        return .allButUpsideDown
    }
}
