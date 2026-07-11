import UIKit

/// When any sheet / confirmationDialog / alert / parent modal sits over the Light Table, the filmstrip's
/// `.highPriorityGesture` + plate `.onTapGesture` (face "Who is this?") must NOT receive those taps.
///
/// Device Fail (X29 / build 1595): Import Photos dialog/sheet taps passed through to face markers behind.
/// SwiftUI presentations do not always silence descendant `highPriorityGesture` owners; gating
/// `.allowsHitTesting` on the strip (and sibling interactive chrome) is the structural fix — same pattern
/// already used while the loupe is open (`inspecting == nil`).
enum LightTableOverlayHitGate {
    /// True when underlying Light Table content (strip, publish rack, plate taps) must ignore hits.
    static func blocksUnderlyingHits(
        showingImportSource: Bool,
        importPickerPresented: Bool,
        identityMenuPresented: Bool,
        blockingAlertPresented: Bool,
        externalModalPresented: Bool
    ) -> Bool {
        showingImportSource
            || importPickerPresented
            || identityMenuPresented
            || blockingAlertPresented
            || externalModalPresented
    }

    /// Window-level gate for UIKit observers (e.g. `LoupeTapCatcher`) that are not silenced by SwiftUI
    /// `.allowsHitTesting` — any presented view controller means a sheet/alert owns the glass.
    static func windowHasPresentedModal(_ window: UIWindow?) -> Bool {
        guard let root = window?.rootViewController else { return false }
        return topPresented(from: root) != root
    }

    private static func topPresented(from root: UIViewController) -> UIViewController {
        var current = root
        while let next = current.presentedViewController {
            current = next
        }
        return current
    }
}
