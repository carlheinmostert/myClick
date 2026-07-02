import SwiftUI

/// **Done-to-root** — the express exit out of a deep drill-through (#4). A screen reached more than one
/// level deep inside a flow (Clicks → a Click → Members → a member's place, say) should offer one tap that
/// pops the WHOLE navigation stack back to the flow's ROOT — not the single hop the system back chevron
/// gives. "Done" is purely navigational: the app auto-saves everywhere (no Save buttons, house rule), so
/// leaving never loses anything. The back chevron stays for one-level-back; "Done" is the express exit.
///
/// ## How it works (mirrors `EnrolNewDependentAction`)
///
/// The flow's HOST — the view that owns the `NavigationStack(path:)` — installs a closure that clears its
/// path (`.popToFlowRootAction { path.removeAll() }`). Every screen pushed below reads the action from the
/// environment and, when a host installed one, shows a trailing "Done" button via `.doneToFlowRoot()` that
/// calls it. When NO host installed one (a one-level-deep root, a rig, a preview), the action's
/// `isAvailable` is false and `.doneToFlowRoot()` adds nothing — so a screen that can be a shallow root
/// never shows a spurious "Done" with nowhere to pop to.
///
/// This coexists with the `FloatingToolPill` nav hub: "Done" is the express exit, the pill stays the hub.
struct PopToFlowRootAction {
    fileprivate let handler: (() -> Void)?
    /// True when a host installed a real pop-to-root closure — only then does `.doneToFlowRoot()` surface
    /// the "Done" button. False (the default) keeps deep-screen toolbars clean where there is no flow root.
    var isAvailable: Bool { handler != nil }
    func callAsFunction() { handler?() }
}

private struct PopToFlowRootKey: EnvironmentKey {
    static let defaultValue = PopToFlowRootAction(handler: nil)
}

extension EnvironmentValues {
    /// The "pop the whole stack to the flow root" action (see `PopToFlowRootAction`). Read with
    /// `@Environment(\.popToFlowRoot)`; surface it with `.doneToFlowRoot()` on a deep screen.
    var popToFlowRoot: PopToFlowRootAction {
        get { self[PopToFlowRootKey.self] }
        set { self[PopToFlowRootKey.self] = newValue }
    }
}

extension View {
    /// Install the pop-to-flow-root closure for everything below — the flow's host (the view owning the
    /// `NavigationStack(path:)`) wires this to clear its path. A `nil` handler clears it (the inert default,
    /// so deep screens hide their "Done").
    func popToFlowRootAction(_ handler: (() -> Void)?) -> some View {
        environment(\.popToFlowRoot, PopToFlowRootAction(handler: handler))
    }

    /// Add the top-right **Done** button that pops the whole stack to the flow root — but ONLY when a host
    /// installed a `popToFlowRootAction` (so a one-level-deep root, a rig, or a preview shows nothing). Apply
    /// to any screen reached more than one level deep; deep screens inherit it through the nav-scaffold this
    /// way instead of each hand-rolling the toolbar. "Done" is navigational only — the app auto-saves.
    func doneToFlowRoot() -> some View {
        modifier(DoneToFlowRootModifier())
    }
}

/// The toolbar modifier behind `.doneToFlowRoot()`. Reads the installed pop-to-root action and, when it
/// exists, adds a trailing "Done" button that calls it. When absent, adds nothing.
private struct DoneToFlowRootModifier: ViewModifier {
    @Environment(\.popToFlowRoot) private var popToFlowRoot

    func body(content: Content) -> some View {
        // #region agent log
        // F6-H1 + F6-H2: log the render-time value of the gate flag. H1: is the Done button gated
        // behind a flag that isn't set on device? H2: did the body even evaluate the Done-button
        // branch? `isAvailable` is false => the button is NEVER added to the toolbar (the prime
        // suspect for "the Done button is nowhere to be seen"). Logged on every body pass so we
        // can see whether it flips across the create-flow transition.
        F6LT3DebugLog.event("doneToFlowRoot.render", hypothesisId: "F6-H1/F6-H2",
                            payload: ["isAvailable": popToFlowRoot.isAvailable])
        // #endregion
        return content.toolbar {
            if popToFlowRoot.isAvailable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        // #region agent log
                        // F6-H4: the Done button's tap fired. Log that the popToFlowRoot closure is
                        // about to be called (vs a different dismiss closure) so we can confirm
                        // which action the button actually invokes on device.
                        F6LT3DebugLog.event("doneToFlowRoot.tap", hypothesisId: "F6-H4")
                        // #endregion
                        popToFlowRoot()
                    }
                    .accessibilityIdentifier("done-to-flow-root")
                    .accessibilityHint("Closes back to the start of this flow.")
                }
            }
        }
    }
}
