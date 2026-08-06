import SwiftUI
import UIKit

/// THE GLASS, READ FROM THE WINDOW — an ADDITIONAL source alongside the `GeometryReader` measurement that
/// `ViewfinderView` takes at its own full-bleed root and mirrors into `model.deviceScreenSize`. It does not
/// replace that reader and it does not write to the model; callers choose it, and fall back to what they
/// already had when it refuses.
///
/// WHY A SECOND SOURCE EXISTS AT ALL. A `GeometryReader` reports ITS OWN REGION. That region is whatever the
/// view tree ABOVE it proposed, so any modifier sitting between the app root and the reader — a fixed
/// `.frame`, a safe-area inset, a heavy full-bleed sibling co-mounting over it — moves it, and the reader has
/// no way to tell a true glass measurement from a perturbed one. It answers "how big is the box I was handed".
/// A window's `bounds` and `safeAreaInsets` are properties OF THE WINDOW: nothing in the SwiftUI tree above a
/// view can perturb them, so they answer "how big is the glass". When the two disagree, that disagreement is
/// itself the finding — which is why the ring's DEBUG channel trace prints both side by side.
///
/// DELIBERATELY NOT `UIScreen.main`. It reported a phantom ~655pt width on a 402pt screen in build 957 and
/// inflated the whole ring overlay. It is not in this chain at any priority, and must not be added to it.
///
/// IT REFUSES RATHER THAN GUESSES. Every state in which the window cannot be read with confidence returns
/// nil, so a caller falls through to its own existing source instead of adopting an invented number. No
/// silent fallbacks: this type never substitutes a plausible-looking value for a measurement it does not have.
@MainActor
enum DeviceGlass {
    /// One window-true reading: the size of the glass, and the safe area inset into it.
    struct Reading: Equatable {
        /// The window's bounds size, in points, in the CURRENT interface orientation.
        let size: CGSize
        /// The window's safe-area insets, mapped into SwiftUI's edge vocabulary.
        let safeArea: EdgeInsets
    }

    /// The glass under the foreground-active scene's key window, or nil when it cannot be read with confidence.
    ///
    /// REFUSES on any of:
    ///   - no `foregroundActive` `UIWindowScene` (backgrounded, or the scene has not connected yet),
    ///   - no key window on that scene,
    ///   - bounds of 1pt or less on either axis — a window that has not been laid out,
    ///   - an all-zero top AND bottom inset pair, which on every device this app supports means the window has
    ///     not settled rather than that the glass genuinely has no safe area.
    ///
    /// Cheap enough to call from a view body: a scan of the connected scenes and two property reads.
    static func current() -> Reading? {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return nil }
        guard let window = scene.keyWindow else { return nil }

        let bounds = window.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return nil }

        let insets = window.safeAreaInsets
        guard insets.top != 0 || insets.bottom != 0 else { return nil }

        // UIKit insets are PHYSICAL (left/right); SwiftUI's are DIRECTIONAL (leading/trailing). In a
        // left-to-right layout the mapping below is exact. The app has no right-to-left layout today; if one
        // is ever added, this is the line that has to learn about it.
        return Reading(size: bounds,
                       safeArea: EdgeInsets(top: insets.top,
                                            leading: insets.left,
                                            bottom: insets.bottom,
                                            trailing: insets.right))
    }
}
