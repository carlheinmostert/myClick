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

/// Centre-screen removal confirm copy (build 1568 F3). Names a recognised person when available;
/// falls back to the generic stranger / undetected wording. Pure so the wording is unit-tested.
enum RemovalConfirmCopy {
    static func title(personName: String?) -> String {
        if let name = personName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "Remove \(name) from this photo?"
        }
        return "Remove this person?"
    }
}
