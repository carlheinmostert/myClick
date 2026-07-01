import SwiftUI
import UIKit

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
                while Date() < deadline {
                    focus.wrappedValue = true
                    // Give the runloop + the field a beat to accept first responder.
                    try? await Task.sleep(nanoseconds: 80_000_000)  // 0.08s
                    if focus.wrappedValue { break }
                }
                if focus.wrappedValue {
                    // Select-all a beat after the field is first responder so the whole default
                    // name is selected and a single keystroke replaces it wholesale.
                    try? await Task.sleep(nanoseconds: 60_000_000)  // 0.06s
                    selectAllInFirstResponder()
                }
            }
        }
    }

    /// Select all text in whatever text input is currently first responder — the field we just focused. We
    /// route through `UIApplication.sendAction(_:to:from:for:)` with a `nil` target so UIKit delivers
    /// `selectAll(_:)` to the first responder, which is the focused `TextField`'s backing `UITextField`.
    /// Fail-soft: if nothing is first responder yet (rare race) it is a harmless no-op — the field stays
    /// focused with the cursor at the end, never a crash.
    private func selectAllInFirstResponder() {
        UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
    }
}
