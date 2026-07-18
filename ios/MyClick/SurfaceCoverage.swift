import SwiftUI

// MARK: - Surface coverage — "this surface is hidden behind something; stop the per-frame work"
//
// The app runs several INDEPENDENT per-frame workloads that all land on the MAIN THREAD: the camera
// preview publish (`ViewfinderModel.displayImage`, ~18 Hz, observed by three separate views) and the
// Matrix rain clocks (a `TimelineView(.animation)` + `Canvas` + `.drawingGroup()` per streaming row, 20 Hz).
// None of them had any notion of "the surface I decorate is currently COVERED", so they kept running at
// full rate underneath a pushed screen or a presented sheet. That is what made a slow, deliberate drag on
// a covering screen stutter: measured on device, app content stayed pixel-identical for 3-5 captured
// frames and then jumped 20-45pt (~7 fps effective redraw on a 120 Hz display) while the status bar kept
// animating smoothly — main-thread starvation, not GPU saturation. The screen being dragged was an
// innocent bystander; the work was happening behind it.
//
// This file is the ONE vocabulary for that idea, in the two shapes the app actually needs:
//
//   * `View.surfaceCovered(_:)` / `EnvironmentValues.surfaceIsCovered` — the DECLARATIVE half, for
//     view-local animation clocks. A surface that can be covered by its OWN navigation (the Clicks hub,
//     whose `NavigationStack` pushes `ClickDetailView` over its own rows) marks its content covered, and
//     any descendant owning a clock reads the environment and pauses. `MatrixFlowView` does exactly this,
//     so EVERY Matrix surface — the hub's streaming rows today, anything added later — stops when it is
//     off screen without the new call site wiring anything up. The generality is deliberate: that area
//     regressed twice (build 1598 froze the rain permanently, build 1602 never froze it at all) precisely
//     because each fix was a bespoke, per-call-site special case bolted onto one signal.
//
//   * `View.coversCameraPreview(_:model:token:)` — the IMPERATIVE half, for the camera. The live preview
//     is not a view-local clock; it is an AVFoundation frame pump feeding `@Published displayImage`, with
//     three live observers above it (RingNavShell, MyClicksHubView, ViewfinderView) and a full-screen
//     `Image` rebuilt from a fresh `CGImage` every frame. A screen that fully covers the camera declares
//     so, and the model stops publishing until every declared cover is released.
//
// COVERING THE CAMERA FREEZES THE FROSTED BACKDROP, ON PURPOSE. The blurred camera feed behind the grey
// card plates (`FrostedViewfinderBackdrop`, fed by `LiveFrameStore`) holds its LAST frame while a card
// screen is open, instead of drifting at 1 Hz. Carl signed this off explicitly: a still backdrop is a fair
// price for a smooth scroll, and far cheaper than a second downscaled-thumbnail pipeline built only to
// keep it moving behind a screen the user is reading.

// MARK: - Declarative: is the enclosing surface covered?

private struct SurfaceIsCoveredKey: EnvironmentKey {
    /// UNCOVERED by default, so a surface that never declares coverage behaves exactly as it always has.
    /// Fail-safe direction: the failure mode of a missing declaration is "the clock keeps running" (the
    /// old behaviour), never "the clock never restarts" (the build-1598 regression).
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the enclosing surface is fully hidden behind something presented over it — a push onto
    /// its own `NavigationStack`, a sheet, a full-screen cover.
    ///
    /// Read this from any view that owns an animation clock or other per-frame work, and stop that work
    /// while it is true. Do NOT use it to swap the view tree for a cheaper one: tearing a `Canvas` down
    /// and standing a bitmap up in its place is itself a hitch (the documented build-1598 / X12 finding).
    /// PAUSE the schedule and keep the identity.
    var surfaceIsCovered: Bool {
        get { self[SurfaceIsCoveredKey.self] }
        set { self[SurfaceIsCoveredKey.self] = newValue }
    }
}

extension View {
    /// Declare that everything below this point is COVERED (or has been uncovered again).
    ///
    /// Applied by a surface that knows its own navigation state — e.g. the Clicks hub sets this from
    /// `!path.isEmpty || showCreate`, because a pushed `ClickDetailView` completely hides the hub's rows
    /// while their rain clocks would otherwise keep ticking.
    func surfaceCovered(_ covered: Bool) -> some View {
        environment(\.surfaceIsCovered, covered)
    }
}

// MARK: - Imperative: does this screen cover the live camera preview?

extension View {
    /// Declare that this screen COVERS the live camera preview while `covered` is true, so the model can
    /// stop publishing frames nothing on screen can see.
    ///
    /// `token` names this particular cover. Covers are held in a SET, not counted, so the calls are
    /// idempotent and order-independent — a doubled acquire or a doubled release cannot leave the camera
    /// stranded. Give each presentation its own token (`"viewfinder.hub"`, `"ring.settings"`, …); two
    /// sites that genuinely mean the same cover may safely share one.
    ///
    /// RESUMES FAIL SAFE. A stuck cover means a dead, frozen viewfinder — far worse than the stutter this
    /// fixes — so the release side is wired three ways: on the `covered` transition, on `onAppear` (which
    /// re-asserts the true state after a return), and unconditionally on `onDisappear`. If any of those
    /// fires spuriously the result is only that publishing resumes early, i.e. the old behaviour.
    func coversCameraPreview(_ covered: Bool, model: ViewfinderModel, token: String) -> some View {
        modifier(CameraPreviewCoverModifier(covered: covered, model: model, token: token))
    }
}

private struct CameraPreviewCoverModifier: ViewModifier {
    let covered: Bool
    let model: ViewfinderModel
    let token: String

    func body(content: Content) -> some View {
        content
            .onChange(of: covered) { _, isCovered in
                model.setPreviewCovered(isCovered, token: token)
            }
            // Re-assert on appear: a screen returning to the stack may have had its cover released by the
            // `onDisappear` below while its own `covered` state never changed.
            .onAppear {
                model.setPreviewCovered(covered, token: token)
            }
            // Always release on disappear. This is the fail-safe leg: a presenter torn down while holding
            // a cover would otherwise strand the viewfinder paused forever.
            .onDisappear {
                model.setPreviewCovered(false, token: token)
            }
    }
}
