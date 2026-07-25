import Foundation

/// Pure policy for "does the loupe brush own the one-finger drag on THIS photo?" (build 1568 F6).
/// Extracted so the fit-zoom paging-vs-paint gate is unit-testable without SwiftUI. The loupe's
/// `brushArmed` and the strip's coarser `editToolArmed` must agree on the photo-scoped case: when a
/// DoF or removal brush is armed for the inspected photo, paging is OFF and the brush owns the drag.
enum LoupeBrushGesturePolicy {
    /// True when a brush overlay is mounted for this photo and must own one-finger drags.
    static func brushArmed(editable: Bool,
                           dofBrushMode: Bool, dofOnThisPhoto: Bool,
                           removeMode: Bool, removeBrushMode: Bool) -> Bool {
        guard editable else { return false }
        return (dofBrushMode && dofOnThisPhoto) || (removeMode && removeBrushMode)
    }

    /// True when the fit-zoom loupe-slide (photo-to-photo paging) may claim a one-finger drag.
    /// Inverse of `brushArmed` — when the brush is armed, paging is suppressed.
    static func pagingEnabled(brushArmed: Bool) -> Bool { !brushArmed }
}

/// Floating-toolbar chrome vs plate-brush ownership (X32 / build 1598).
///
/// Erase brush and DoF refine arm from an L2 toggle under an open branch. While that branch is open the
/// toolbar mounts a full-glass dismiss scrim — which stole plate drags, so strokes never reached
/// `PersonBrushOverlay` (Carl: "brush does not actually paint"). Pure so the gate is unit-tested.
enum FloatingToolbarBrushChromePolicy {
    /// Mount the L2 dismiss scrim only when a branch is open, the bar is expanded, and no plate brush
    /// currently owns one-finger drags.
    static func showsDismissScrim(branchOpen: Bool, isCollapsed: Bool, plateBrushArmed: Bool) -> Bool {
        branchOpen && !isCollapsed && !plateBrushArmed
    }

    /// After an L2 toggle leaves a plate brush armed, retract L2 chrome WITHOUT `onBranchClose` —
    /// closing Remove/DoF would tear the mode down and disarm the brush we just armed.
    static func shouldRetractBranchKeepingMode(plateBrushArmedAfterToggle: Bool) -> Bool {
        plateBrushArmedAfterToggle
    }
}

/// Centre-screen removal confirm copy (build 1568 F3). Names a recognised person when available;
/// falls back to the generic stranger / undetected wording. Pure so the wording is unit-tested.
enum RemovalConfirmCopy {
    static func title(personName: String?) -> String {
        if let name = personName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "Remove \(name) from this photo?"
        }
        return "Remove this person?"
    }

    /// The ARMED confirm cue for the arm-confirm removal ring (X54) — the second-tap prompt that REPLACED the
    /// centre-screen modal card. Names a recognised person when available (the named confirm, build 1568 F3);
    /// falls back to the generic wording. Pure so the wording is unit-tested.
    static func armedCue(personName: String?) -> String {
        if let name = personName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "Tap again to remove \(name)"
        }
        return "Tap again to remove this person"
    }
}
