import SwiftUI
import UIKit

// Help-contract enforcement dry-run: intentionally changes a covered file without its contract.
/// **Auto-focus on create** (#5) — the one-shot focus + select-all + keyboard-pop applied to a freshly
/// minted entity's inline name field, so the user can immediately type a real name over the default.
///
/// House rule: we never show a blank form — an entity is minted with a sensible default name and the user
/// renames it inline (no Save button). On the FIRST appearance of a just-created entity, the name field
/// should grab focus, SELECT ALL of the default text (so a single keystroke replaces "New place" wholesale),
/// and pop the keyboard. This must happen ONLY on the create transition — NEVER when re-opening an existing
/// entity (where focusing the field and selecting its text would be jarring and risk an accidental rename).
///
/// ## How a screen uses it
///
/// Hold a one-shot `@State` latch and the field's `@FocusState`, then:
/// ```
/// .autoFocusSelectAllOnCreate(shouldFocus, focus: $nameFocused, didRun: $didAutoFocusName)
/// ```
/// where `shouldFocus` is true only on the create path (an init flag). The modifier sets focus once, asks
/// UIKit to select-all the now-first-responder field, flips the `didRun` latch, and never fires again.
extension View {
    /// Apply to a name `TextField` (or its container) to auto-focus + select-all + pop the keyboard ONCE,
    /// on a create transition only. No-ops when `shouldFocus` is false (the edit path) or once `didRun` is
    /// already set (so a re-render / re-appear can't re-fire it).
    ///
    /// - Parameters:
    ///   - shouldFocus: true only on the create path — gate it on an init flag, never a constant true.
    ///   - focus: the field's `@FocusState` binding to raise.
    ///   - didRun: a one-shot `@State` latch the modifier flips so it fires exactly once.
    func autoFocusSelectAllOnCreate(_ shouldFocus: Bool,
                                    focus: FocusState<Bool>.Binding,
                                    didRun: Binding<Bool>) -> some View {
        modifier(AutoFocusSelectAllOnCreate(shouldFocus: shouldFocus, focus: focus, didRun: didRun))
    }
}

private struct AutoFocusSelectAllOnCreate: ViewModifier {
    let shouldFocus: Bool
    let focus: FocusState<Bool>.Binding
    @Binding var didRun: Bool

    func body(content: Content) -> some View {
        content.onAppear {
            // #region agent log
            // F6-H3: log the onAppear entry + the gate state, so we can see whether the auto-focus
            // path even runs on device and whether `shouldFocus`/`didRun` gate it out.
            F6LT3DebugLog.event("autoFocus.onAppear", hypothesisId: "F6-H3",
                                payload: ["shouldFocus": shouldFocus,
                                          "didRunAlready": didRun])
            // #endregion
            guard shouldFocus, !didRun else { return }
            didRun = true
            // DEFER + RETRY (F6). When the name field lives in a nav-bar toolbar (an inline-editable
            // name hosted in `ToolbarItem(.principal)`, the house pattern), the toolbar's backing
            // UITextField is NOT yet in the responder chain at `.onAppear` — it mounts a beat AFTER
            // the body appears, and the exact timing varies (push animation ~0.35s, cold-start
            // load, device speed). A single fixed delay can miss the window and the raise is
            // silently dropped (no keyboard, no select-all). Retry the focus raise on a short
            // cadence over a bounded window so the raise lands as soon as the field mounts; once
            // focus reads back true, select-all a further beat later. Bounded so a field that never
            // mounts (a rig without a toolbar) gives up cleanly without spinning.
            Task { @MainActor in
                let deadline = Date().addingTimeInterval(1.2)
                var attempt = 0
                var uikitLanded = false
                while Date() < deadline {
                    attempt += 1
                    focus.wrappedValue = true
                    // Give the runloop + the field a beat to accept first responder.
                    try? await Task.sleep(nanoseconds: 80_000_000)  // 0.08s
                    var focusedNow = focus.wrappedValue
                    // #region agent log
                    // F6-H3: each retry attempt — the attempt number + whether the FocusState binding
                    // reads back true after the raise (the proxy for "the field is in the hierarchy
                    // and accepted first responder"). A loop that exhausts the window with
                    // focusedNow always false = the field never mounted on device.
                    F6LT3DebugLog.event("autoFocus.retry", hypothesisId: "F6-H3",
                                        payload: ["attempt": attempt,
                                                  "focusedAfterRaise": focusedNow])
                    // #endregion
                    if !focusedNow {
                        // F6-H3 fix (device, build 1116): on iOS 17+ the `@FocusState` raise is
                        // silently dropped for a `TextField` hosted in `ToolbarItem(.principal)` —
                        // the toolbar's backing `UITextField` mounts inside a `UINavigationBar`
                        // hosting controller that the SwiftUI focus system does not reliably reach
                        // (confirmed on device: `focusedAfterRaise:false` across all 15 retries).
                        // Fall back to the UIKit path: find that `UITextField` in the current scene's
                        // navigation bar and raise it to first responder directly. This is the
                        // reliable focus path for toolbar-hosted fields; it is NOT a sleep/delay fix
                        // — it is a direct, synchronous `becomeFirstResponder()` on the real field.
                        let uikitFound = Self.becomeFirstResponderInNavigationBar()
                        // #region agent log
                        F6LT3DebugLog.event("autoFocus.uikitFallback", hypothesisId: "F6-H3",
                                            payload: ["attempt": attempt,
                                                      "uikitFirstResponderFound": uikitFound])
                        // #endregion
                        if uikitFound {
                            uikitLanded = true
                            focusedNow = true
                        }
                    }
                    if focusedNow { break }
                }
                let finalFocused = focus.wrappedValue || uikitLanded
                // #region agent log
                // F6-H3: the loop's exit state — did focus ever land (via FocusState OR the UIKit
                // fallback), and did select-all run.
                F6LT3DebugLog.event("autoFocus.loopExit", hypothesisId: "F6-H3",
                                    payload: ["attempts": attempt,
                                              "finalFocused": finalFocused,
                                              "uikitLanded": uikitLanded,
                                              "selectAllWillRun": finalFocused])
                // #endregion
                if finalFocused {
                    // Select-all a beat after the field is first responder so the whole default
                    // name is selected and a single keystroke replaces it wholesale.
                    try? await Task.sleep(nanoseconds: 60_000_000)  // 0.06s
                    selectAllInFirstResponder()
                    // #region agent log
                    F6LT3DebugLog.event("autoFocus.selectAllSent", hypothesisId: "F6-H3",
                                        payload: ["focusedAtSelectAll": focus.wrappedValue,
                                                  "uikitLanded": uikitLanded])
                    // #endregion
                }
            }
        }
    }

    /// Select all text in whatever text input is currently first responder — the field we just focused. We
    /// route through `UIApplication.sendAction(_:to:from:for:)` with a `nil` target so UIKit delivers
    /// `selectAll(_:)` to the first responder, which is the focused `TextField`'s backing `UITextField`.
    /// Fail-soft: if nothing is first responder yet (a rare race) it is a harmless no-op — the field stays
    /// focused with the cursor at the end, never a crash.
    private func selectAllInFirstResponder() {
        UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
    }

    // MARK: - F6-H3 UIKit fallback

    /// Find the `TextField`'s backing `UITextField` inside the current scene's navigation bar and raise it
    /// to first responder directly. Used when the SwiftUI `@FocusState` raise is silently dropped for a
    /// `ToolbarItem(.principal)`-hosted field (the iOS 17+ toolbar-mounts-in-a-separate-bar quirk). Returns
    /// `true` when a field was found AND `becomeFirstResponder()` accepted it.
    private static func becomeFirstResponderInNavigationBar() -> Bool {
        guard let window = keyWindow() else { return false }
        guard let field = firstTextFieldInNavigationBar(under: window) else { return false }
        return field.becomeFirstResponder()
    }

    /// The foreground-active scene's key window — the window the just-pushed screen lives in. SwiftUI
    /// toolbar `TextField`s mount inside the hosting scene's `UINavigationBar`, so this is the right window
    /// to walk. Falls back to any key window across connected scenes if the active one reports none.
    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }),
           let key = active.windows.first(where: { $0.isKeyWindow }) {
            return key
        }
        return scenes.flatMap(\.windows).first(where: { $0.isKeyWindow })
    }

    /// Depth-first walk for the first `UITextField` that lives inside a `UINavigationBar`. The SwiftUI
    /// toolbar-principal `TextField` is hosted in the bar's content stack, so once we reach a bar we search
    /// its whole sub-hierarchy for a `UITextField`. We do NOT touch fields outside a navigation bar (a
    /// body-level `TextField`, a search bar) — the toolbar field is the only one we ever auto-focus.
    private static func firstTextFieldInNavigationBar(under view: UIView) -> UITextField? {
        for sub in view.subviews {
            if let bar = sub as? UINavigationBar, let field = firstTextField(in: bar) {
                return field
            }
            if let found = firstTextFieldInNavigationBar(under: sub) {
                return found
            }
        }
        return nil
    }

    /// Depth-first search for the first `UITextField` within a given view's hierarchy.
    private static func firstTextField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        for sub in view.subviews {
            if let found = firstTextField(in: sub) { return found }
        }
        return nil
    }
}
