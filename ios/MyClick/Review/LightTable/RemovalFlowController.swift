// MyClick/Review/LightTable/RemovalFlowController.swift
//
// THE REMOVE-PERSON UX STATE MACHINE (Obscure Styles design spec section 4.2 — the guarded remove flow).
//
// The removal TOOL itself (PersonRemover / the session's rerender inpaint) is unchanged; this owns the small,
// deliberate CHOREOGRAPHY around it so a stranger is never erased by a stray gesture:
//
//   c) BRUSH -> ARM-CONFIRM RING (X54). The user brushes over the person to remove (the reusable person-brush
//      gesture); once a target resolves it shows the shared two-tap ActionTile ring, and the second tap erases.
//      (v2: the old whole-scene silhouette tap-target is GONE — targeting is a brush, not a tap.)
//   d/e) TAKE-BACK. Photo-level stack Undo (ADR-0035) is the SOLE authority: the toolbar's Undo calls
//      `LightTableSession.undoEdit`, and the loupe adopts the restored state (`LoupeEditStackResync`).
//      The legacy ~10s quick-undo window that used to live here — `armUndo` / `undoFaceID` / `undoProgress` /
//      `isUndoAvailable` / `requestUndo` / `undoRequested` and their countdown maths — is DELETED. It had no
//      production caller after the host was rewired to the stack; `armUndo` was never called, so the window
//      could never open, and the one view still listening for `undoRequested` was listening for a signal
//      nothing ever sent. Its green unit tests certified a machine nothing drove, and they went with it.
//
// PURE + TESTABLE: the CENTRE-SCREEN confirm-frame layout is a static pure function (unit-tested with no
// SwiftUI, no images, no wall-clock). The published state drives the editor's overlays; the session forwards
// this controller's `objectWillChange` so both the loupe editor and the host toolbar observe one truth.

import Foundation
import Combine
import SwiftUI

@MainActor
final class RemovalFlowController: ObservableObject {

    /// PROCESSING FLAG (item 2): true WHILE a LaMa erase is running. The removal UI shows a spinner over the
    /// photo while it is set, so the user gets feedback instead of a silent, seconds-long freeze. Cleared on
    /// success OR failure (the `withRemoving` wrapper `defer`s the reset so it can never get stuck on). The
    /// erase itself is heavy, real work (the fp32 model on a full photo), so this is not cosmetic.
    @Published private(set) var isRemoving: Bool = false

    /// Run an erase operation with the processing flag held for its duration (item 2). Sets `isRemoving` true,
    /// yields once so SwiftUI can mount + paint the spinner BEFORE the heavy work starts (build 1568 F2 —
    /// without the yield the MainActor-bound erase starved the first frame), awaits the operation, and ALWAYS
    /// clears the flag on the way out (success, refusal, or throw) via `defer` — so a spinner can never hang.
    /// Returns the operation's result. Unit-tested to prove the flag flips on then off around the async work.
    @discardableResult
    func withRemoving<T>(_ operation: () async -> T) async -> T {
        isRemoving = true
        defer { isRemoving = false }
        await Task.yield()
        return await operation()
    }

    // MARK: - pure layout (unit-tested with no SwiftUI live view)

    /// THE CENTRE-SCREEN CONFIRM FRAME (spec item i — the regression this rebuild must nail). Computes the
    /// confirm card's frame CENTRED in `container`, then CLAMPED so it stays fully inside the safe-area-inset
    /// visible rect. Pure so the centring is provable off-device across screen sizes + insets (the camera-less
    /// simulator can't show the live overlay; earlier "centred" attempts still rendered off-screen bottom-left
    /// on device, so the maths is unit-tested hard here). Horizontal centring is exact for symmetric insets:
    /// `frame.midX == container.width / 2`. The card is assumed to fit inside the visible rect (its width is
    /// capped to the container in the view); if a pathological inset makes it not fit, the clamp keeps the top-
    /// left corner within the visible rect so it is never pushed off-screen.
    static func confirmFrame(cardSize: CGSize, container: CGSize, safeArea: EdgeInsets) -> CGRect {
        let visibleMinX = safeArea.leading
        let visibleMinY = safeArea.top
        let visibleMaxX = max(visibleMinX, container.width - safeArea.trailing)
        let visibleMaxY = max(visibleMinY, container.height - safeArea.bottom)

        // Centre in the FULL container (so symmetric insets leave the card exactly centred), then clamp into the
        // visible rect. `max(lowerBound, …)` before `min` guarantees a valid range even if the card is wider than
        // the visible rect (clamp wins toward the top-left visible corner rather than producing an inverted range).
        let centredX = (container.width - cardSize.width) / 2
        let centredY = (container.height - cardSize.height) / 2
        let x = min(max(centredX, visibleMinX), max(visibleMinX, visibleMaxX - cardSize.width))
        let y = min(max(centredY, visibleMinY), max(visibleMinY, visibleMaxY - cardSize.height))
        return CGRect(x: x, y: y, width: cardSize.width, height: cardSize.height)
    }
}
