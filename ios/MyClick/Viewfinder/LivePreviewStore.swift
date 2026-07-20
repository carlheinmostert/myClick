import CoreGraphics
import SwiftUI

/// THE PER-FRAME CAMERA STATE, split out of `ViewfinderModel` so it invalidates only the views that
/// actually draw the live preview — never the whole ring shell.
///
/// ## The measurement this exists to fix (AF99c)
///
/// `ShellRenderProbe` armed, one 5-second bean-handle drag on build 1922:
///
///     shell re-rendered 78x in 5s (worst second: 18)
///     cause: ViewfinderModel 77, AppSettings 1
///
/// 78 renders / 5s is 15.6 Hz, and the worst second landed on exactly **18** — which is
/// `CameraSession.minFrameInterval` (`1.0 / 18.0`), the hard cap on preview frame delivery. Nothing
/// else in the app runs at 18 Hz. The shell was re-rendering **once per delivered camera frame**.
///
/// The mechanism is `ObservableObject` invalidation being OBJECT-level, not property-level.
/// `ViewfinderModel` carried 45 `@Published` properties and `RingNavShell` observes it wholesale
/// (`@ObservedObject var model: ViewfinderModel`). Every delivered frame wrote two of them —
/// `displayImage` and `debugCamera`, both in `publishPreviewFrame` — so every frame invalidated the
/// shell body, which wraps the camera preview PLUS both overlay surfaces. That is why the drag
/// stutter felt identical on all three surfaces: it was one cause repainting all three.
///
/// ## Why a separate object, and not a narrower subscription
///
/// This is the SAME move `LiveFrameStore` already made in this codebase, for the same reason: keep
/// high-frequency data off the shared model so it cannot invalidate observers that never read it.
/// `LiveFrameStore` did it for the frosted card backdrop (and throttles to 1 Hz on top); this does it
/// for the live preview itself (no throttle — the preview must track the camera exactly).
///
/// Narrowing what the shell observes was the alternative and it does not work here: the shell
/// legitimately reads and must react to `deviceScreenSize`, `deviceSafeArea`, `physicalOrientation`,
/// `contributingClicks`, `streamingClickIDs`, `processingCount`, `onTableCount`,
/// `localRosterGeneration` and `familyClickIDs` on the same model. The shell has to keep observing
/// `ViewfinderModel`; what it must stop hearing is the per-frame traffic.
///
/// ## Who observes this
///
/// ONLY the small views that render this data — `LivePreviewLayer` (the preview image plus the
/// recognised-face trust-display overlay) and `CameraStateReadout` (the dev-gated `cam` line). Both
/// live in `ViewfinderView.swift`. `RingNavShell` and `ViewfinderView` deliberately do NOT observe
/// this object: they read `model.livePreview.displayImage` as a plain snapshot for the cross-drag
/// camera freeze and the Light Table hand-off, which is exactly the freeze semantics their existing
/// comments already assume ("camera is stopped on LT open — last obscured frame is a stable freeze").
/// `ViewfinderModel` does NOT relay this object's `objectWillChange` either — a relay would put the
/// per-frame traffic straight back on the shell.
///
/// ## Privacy posture — unchanged
///
/// Everything here is the already-OBSCURED display frame and the recognised-face boxes/names that the
/// pipeline already decided to keep. No raw unconsented face reaches this object, no recognition
/// decision is taken here, and nothing here is ever baked into a saved photo. This type moves WHO
/// GETS NOTIFIED; it changes no recognition behaviour whatsoever.
@MainActor
final class LivePreviewStore: ObservableObject {
    /// Callable from `ViewfinderModel` (which is not `@MainActor`); every mutation below is main-actor
    /// isolated, matching `LiveFrameStore`.
    nonisolated init() {}

    /// The obscured display frame the viewfinder shows. `nil` before the first processed frame —
    /// `LivePreviewLayer` shows a spinner rather than anything unprocessed (fail-closed, unchanged).
    @Published private(set) var displayImage: CGImage?

    /// Recognised faces for the current displayed frame, for the live white outline + name overlay.
    /// These are the TEMPORALLY SMOOTHED boxes (see `FaceStabilizer`), not the raw per-frame
    /// detections, so a still face's outline doesn't buzz. The smoothing state itself
    /// (`ViewfinderModel.stabilized`) stays on the model — only this published projection lives here.
    /// LIVE PREVIEW ONLY — never baked into the saved photo.
    @Published private(set) var recognisedFaces: [RecognisedFace] = []

    /// DIAGNOSTIC readout for the gated developer overlay (issue #4): the live `camera.debugCameraState`
    /// (cached/actual camera position + last orientation), refreshed from the frame callback so flipping
    /// can be watched toggle front<->back cleanly. Dev builds only; empty until the first frame.
    @Published private(set) var debugCamera: String = ""

    /// Publish one delivered preview frame. Called from `ViewfinderModel.publishPreviewFrame` at camera
    /// rate (capped at 18 fps by `CameraSession.minFrameInterval`), already past the X38 publish gate.
    /// Both values are written unconditionally, exactly as they were on the model — `@Published` fires
    /// on assignment regardless of equality, and the preview must not skip frames.
    func publishFrame(_ image: CGImage?, camState: String) {
        displayImage = image
        debugCamera = camState
    }

    /// Drop the displayed frame and its face markers, returning the layer to its no-frame state.
    ///
    /// Called from exactly one place: `ViewfinderModel.cameraSession(_:didFailInputWith:)`, the single
    /// authoritative "this session has no video input" signal. The viewfinder renders FRAME-FIRST — a
    /// delivered frame always beats the camera-state message — so without this a camera lost mid-session
    /// would leave its last good frame frozen on screen with the "camera isn't available" message
    /// unreachable behind it. Face markers go with the frame: a white outline naming someone, floating
    /// over a still that is no longer live, is the most misleading thing this surface could draw.
    ///
    /// NOT called on `stop()`. A normal teardown (the Light Table opening, the app backgrounding) keeps
    /// its last frame exactly as before — that is the calm behaviour, and the camera is coming back.
    func clearDisplayFrame() {
        displayImage = nil
        recognisedFaces = []
    }

    /// Publish the smoothed recognised-face set. Called only on DETECTION frames
    /// (`ViewfinderModel.liveDetectionInterval`, ~4 Hz) and on the burst-suspend transition, which is
    /// precisely when it was written on the model — the cadence is untouched.
    func publishRecognisedFaces(_ faces: [RecognisedFace]) {
        recognisedFaces = faces
    }
}
