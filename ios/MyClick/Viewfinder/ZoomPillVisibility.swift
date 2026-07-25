import Foundation

/// Pure visibility rule for the viewfinder zoom / EV pull capsule (variant G + focus).
///
/// Settings › Viewfinder › Show zoom pill is the preference. Chrome owns drawing the capsule;
/// this helper is the single place preference + gesture + focus-chrome state become "is the pill on screen".
///
/// - On → always shown (zoom or EV figures).
/// - Off + idle → hidden.
/// - Off + zoom dragging/pinching → shown.
/// - Focus chrome up → always shown (EV readout must not vanish mid-adjust).
enum ZoomPillVisibility {
    /// - Parameters:
    ///   - showZoomPill: `AppSettings.showZoomPill` (default On).
    ///   - isZoomGesturing: true while a real zoom drag/pinch is in progress (engine/chrome).
    ///   - focusChromeVisible: true while unlocked reticle or AE/AF Lock chrome is up.
    static func isVisible(showZoomPill: Bool,
                          isZoomGesturing: Bool,
                          focusChromeVisible: Bool = false) -> Bool {
        focusChromeVisible || showZoomPill || isZoomGesturing
    }
}
