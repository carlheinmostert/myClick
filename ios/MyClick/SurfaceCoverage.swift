import SwiftUI

// MARK: - Surface coverage — "this subtree is hidden behind something, stop the clocks"
//
// SwiftUI has no built-in notion of "covered". A view pushed onto a NavigationStack does not unmount the
// root it covered, and `onAppear`/`onDisappear` do not fire for it either — so a decorative
// `TimelineView` on the root keeps ticking, drawing, and competing for the main thread behind a screen
// nobody can see. On the Clicks hub that is one `TimelineView` + `Canvas` + `.drawingGroup()` offscreen
// pass PER streaming row, all still running under a pushed ClickDetailView.
//
// The hub already had a pause signal — `HubScrollDecorationPolicy.matrixAnimates(isScrolling:)` — but a
// COVERED list is not a SCROLLING list, so that signal reads "idle, keep animating" at exactly the moment
// the work is most wasted. This environment value is the missing vocabulary.
//
// WHAT IT BUYS: render and main-thread work only. It is a drawing gate, nothing more. It does not touch
// the camera queue — detect, embed, match and obscure all keep running at full rate regardless. Make no
// battery or thermal claim on the strength of this flag.
//
// FAIL-SAFE DIRECTION: the default is `false` (not covered), so any surface that never opts in behaves
// exactly as it did before. The flag can only ever *stop* work that was already running, and un-setting it
// must always restore motion — a covered surface that stays frozen after it is uncovered is a regression,
// not a saving.

/// Environment flag: true while this subtree is visually covered by a pushed or presented screen.
///
/// Deliberately defaults to `false` so an un-adopted surface keeps its existing behaviour.
struct SurfaceIsCoveredKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    /// True while the surrounding subtree sits behind a pushed/presented screen and cannot be seen.
    ///
    /// Read this to pause per-frame decorative work (`TimelineView` schedules, `Canvas` redraws). Do NOT
    /// use it to unmount views or swap a live `Canvas` for a cached bitmap — that view-tree swap is what
    /// hitched the hub in builds 1598/1602. Pause the schedule; keep the identity.
    var surfaceIsCovered: Bool {
        get { self[SurfaceIsCoveredKey.self] }
        set { self[SurfaceIsCoveredKey.self] = newValue }
    }
}

extension View {
    /// Marks this subtree as covered (or uncovered) for descendants that gate per-frame work.
    ///
    /// The caller owns the condition. For a `NavigationStack` root that is typically
    /// "a path entry exists, or a presented destination is showing".
    ///
    /// When the covering surface is a view that participates in an `.equatable()` comparison, the flag
    /// must ALSO be a stored property on that view and take part in its `==` — otherwise the equatable
    /// short-circuit suppresses the body re-evaluation and the environment never updates.
    func surfaceCovered(_ covered: Bool) -> some View {
        environment(\.surfaceIsCovered, covered)
    }
}
