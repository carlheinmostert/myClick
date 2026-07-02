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
// This is SEPARATE from `ViewfinderModel.physicalOrientation` (the landscape shutter-anchor signal): that
// tracks which way the phone is PHYSICALLY held so the capture stays upright; THIS gates which interface
// orientations the app will rotate its chrome INTO at all. Different jobs — the mask decides whether landscape
// is even permitted for the current surface; `physicalOrientation` reacts to the device within what's allowed.
final class OrientationGate {
    /// The single shared holder. The AppDelegate reads `shared.mask` on every supported-orientation query; the
    /// surface shell writes it when the active surface changes.
    static let shared = OrientationGate()

    /// The currently-allowed interface orientations. Defaults to `.allButUpsideDown` — the camera-home set —
    /// so a fresh launch (which lands on the camera) rotates to landscape as before. The shell narrows this to
    /// `.portrait` when a non-camera surface (Stream / Light Table) is in view, and restores it on return.
    var mask: UIInterfaceOrientationMask = .allButUpsideDown
}
