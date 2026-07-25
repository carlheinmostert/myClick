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
//   d/e) TAKE-BACK. Photo-level stack Undo (ADR-0035) is the authority; the legacy armUndo/undoProgress window
//      remains only for its unit tests and the toolbar-chip availability plumbing.
//
// PURE + TESTABLE: the countdown maths AND the CENTRE-SCREEN confirm-frame layout are static pure functions
// (unit-tested with no SwiftUI, no images, no wall-clock). The published state drives the editor's overlays; the
// session forwards this controller's `objectWillChange` so both the loupe editor and the host toolbar observe one
// truth.

import Foundation
import Combine
import SwiftUI

@MainActor
final class RemovalFlowController: ObservableObject {
    /// The quick-undo window length (spec item e) — the span over which the fast Undo affordance depletes.
    static let undoWindowSeconds: Double = 10

    /// The face erased inside the still-open quick-undo window (spec d/e); nil when no fast undo is offered.
    @Published private(set) var undoFaceID: UUID?

    /// The depleting countdown fraction for the undo affordance: 1 at arm, 0 at expiry (spec e).
    /// Legacy quick-undo progress; photo-level stack Undo (ADR-0035 / toolbar L1) is the authority.
    @Published private(set) var undoProgress: Double = 0

    /// A one-shot COMMAND channel: the host toolbar's Undo sets this true; the loupe editor — which owns the
    /// pre-removal snapshot + the live full-res render — consumes it, restores the person, and clears it. This
    /// lets the value-type SwiftUI editor be driven from the host WITHOUT an escaping closure over its `@State`.
    @Published var undoRequested: Bool = false

    /// The fast-undo window is open (drives the toolbar L1 Undo chip). On-photo Undo chrome removed (X32).
    var isUndoAvailable: Bool { undoFaceID != nil }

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

    private var countdownTask: Task<Void, Never>?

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

    /// The countdown fraction remaining (1 -> 0) after `elapsed` seconds of a `total`-second window. Clamped.
    static func progress(elapsed: Double, total: Double) -> Double {
        guard total > 0 else { return 0 }
        return max(0, min(1, 1 - elapsed / total))
    }

    /// Whether a `total`-second window has elapsed after `elapsed` seconds.
    static func isExpired(elapsed: Double, total: Double) -> Bool { elapsed >= total }

    // MARK: - undo window (spec d/e)

    /// LEGACY quick-undo window (no production callers — unit tests only; photo-level stack Undo, ADR-0035, is the
    /// take-back authority). Arms the window for a just-erased face: RE-ARMS (restarts) the 10s countdown if a
    /// prior window was still open, and drives `undoProgress` from 1 down to 0. `autostart:false` arms the state
    /// without the live ticker (for deterministic unit tests).
    func armUndo(for faceID: UUID, autostart: Bool = true) {
        countdownTask?.cancel()
        undoFaceID = faceID
        undoProgress = 1
        guard autostart else { countdownTask = nil; return }
        countdownTask = Task { @MainActor [weak self] in
            let total = Self.undoWindowSeconds
            let start = Date()
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(start)
                self?.undoProgress = Self.progress(elapsed: elapsed, total: total)
                if Self.isExpired(elapsed: elapsed, total: total) { break }
                try? await Task.sleep(nanoseconds: 100_000_000)   // ~10 Hz — smooth depletion, cheap
            }
            if !Task.isCancelled { self?.expireUndo() }
        }
    }

    /// The quick-undo window elapsed: fade the fast affordance. The removal itself stays reversible by
    /// re-running the tool — only the one-tap window closes (spec e).
    func expireUndo() {
        countdownTask?.cancel(); countdownTask = nil
        undoFaceID = nil
        undoProgress = 0
    }

    /// The editor CONSUMED the undo (restored the person): tear the window + the command flag down.
    func clearUndo() {
        undoRequested = false
        expireUndo()
    }

    /// The host toolbar's Undo was tapped — signal the editor to restore (one-shot command). No-op when the
    /// window has already closed, so a stale toolbar tap can never fire.
    func requestUndo() { if isUndoAvailable { undoRequested = true } }

    /// Full reset when the removal tool switches OFF or the surface closes — no dangling window or command
    /// survives into the next open (mirrors the session's `removeMode` reset).
    func reset() {
        countdownTask?.cancel(); countdownTask = nil
        undoFaceID = nil
        undoProgress = 0
        undoRequested = false
    }
}
