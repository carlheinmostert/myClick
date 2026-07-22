import Foundation

/// Pure visibility rule for the viewfinder zoom factor capsule (variant G).
///
/// Settings › Viewfinder › Show zoom pill is the preference. Chrome owns drawing the capsule;
/// this helper is the single place preference + active-gesture state become "is the pill on screen".
/// Off + idle → hidden; Off + dragging/pinching → shown; On → always shown.
enum ZoomPillVisibility {
    /// - Parameters:
    ///   - showZoomPill: `AppSettings.showZoomPill` (default On).
    ///   - isZoomGesturing: true while a real zoom drag/pinch is in progress (engine/chrome).
    static func isVisible(showZoomPill: Bool, isZoomGesturing: Bool) -> Bool {
        showZoomPill || isZoomGesturing
    }
}
