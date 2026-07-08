// MyClick/Review/LightTable/RemovalFlowController.swift
//
// THE REMOVE-PERSON UX STATE MACHINE (Obscure Styles design spec section 4.2 — the guarded remove flow).
//
// The removal TOOL itself (PersonRemover / the session's rerender inpaint) is unchanged; this owns the small,
// deliberate CHOREOGRAPHY around it so a stranger is never erased by a stray tap:
//
//   c) SELECT -> CONFIRM. A tap on a removable stranger marks them; the erase runs only on an explicit Confirm.
//      Tapping clear picture / Cancel deselects. (v2: the old zoom-gate is GONE — a whole-body outline is a big
//      target, so a tap SELECTS directly at ANY zoom, no magnify step.)
//   d/e) UNDO WINDOW. A successful erase arms a ~10s quick-undo window with a depleting countdown; when it
//      elapses the fast affordance fades (the removal stays reversible by re-running the tool). A second erase
//      re-arms the window.
//
// PURE + TESTABLE: the tap decision and the countdown maths are static pure functions (unit-tested with no
// SwiftUI, no images, no wall-clock). The published state drives the editor's overlays; the session forwards
// this controller's `objectWillChange` so both the loupe editor and the host toolbar observe one truth.

import Foundation
import Combine

@MainActor
final class RemovalFlowController: ObservableObject {
    /// The quick-undo window length (spec item e) — the span over which the fast Undo affordance depletes.
    static let undoWindowSeconds: Double = 10

    /// What a tap should do in removal mode, given whether a removable stranger sits under the finger. The PURE
    /// decision the editor drives (spec item c). v2: NO zoom step — a whole-body target is tappable at any zoom.
    enum TapOutcome: Equatable {
        case select(UUID)      // a stranger's body under the tap: mark them for confirm (spec c)
        case ignore            // clear picture / a kept subject: deselect / no-op
    }

    /// The stranger currently MARKED for removal (spec c) — a lightweight confirm affordance shows while non-nil.
    @Published private(set) var selectedFaceID: UUID?

    /// The face erased inside the still-open quick-undo window (spec d/e); nil when no fast undo is offered.
    @Published private(set) var undoFaceID: UUID?

    /// The depleting countdown fraction for the undo affordance: 1 at arm, 0 at expiry (spec e). Drives the
    /// ring/bar the editor draws over the on-photo Undo button.
    @Published private(set) var undoProgress: Double = 0

    /// A one-shot COMMAND channel: the host toolbar's Undo sets this true; the loupe editor — which owns the
    /// pre-removal snapshot + the live full-res render — consumes it, restores the person, and clears it. This
    /// lets the value-type SwiftUI editor be driven from the host WITHOUT an escaping closure over its `@State`.
    @Published var undoRequested: Bool = false

    /// A stranger is marked and awaiting confirm.
    var isSelecting: Bool { selectedFaceID != nil }
    /// The fast-undo window is open (drives the toolbar undo chip + the on-photo Undo affordance).
    var isUndoAvailable: Bool { undoFaceID != nil }

    private var countdownTask: Task<Void, Never>?

    // MARK: - pure decisions (unit-tested with no SwiftUI / no clock)

    /// The select decision (spec c): a stranger's body under the tap -> select them for confirm; clear picture ->
    /// ignore (the caller deselects). v2: no zoom gate — a whole-body outline is a large target tappable at any
    /// zoom, so a tap acts directly with no magnify step.
    static func tapOutcome(strangerUnderTap: UUID?) -> TapOutcome {
        if let id = strangerUnderTap { return .select(id) }
        return .ignore
    }

    /// The CENTRE of the frame region — where the select -> confirm affordance is anchored (v2 change i: the
    /// confirm bar is a centred, modal-weight card, not a bottom-corner bar). Pure so the centred layout is
    /// unit-checked (the previous bottom-anchored constant put it off the bottom-left on device).
    static func confirmBarCenter(in region: CGRect) -> CGPoint {
        CGPoint(x: region.midX, y: region.midY)
    }

    /// The countdown fraction remaining (1 -> 0) after `elapsed` seconds of a `total`-second window. Clamped.
    static func progress(elapsed: Double, total: Double) -> Double {
        guard total > 0 else { return 0 }
        return max(0, min(1, 1 - elapsed / total))
    }

    /// Whether a `total`-second window has elapsed after `elapsed` seconds.
    static func isExpired(elapsed: Double, total: Double) -> Bool { elapsed >= total }

    // MARK: - selection (spec c)

    func select(_ id: UUID) { selectedFaceID = id }
    func cancelSelection() { selectedFaceID = nil }

    // MARK: - undo window (spec d/e)

    /// Arm the quick-undo window for a just-erased face. Clears any live selection, RE-ARMS (restarts) the 10s
    /// countdown if a prior window was still open, and drives `undoProgress` from 1 down to 0. `autostart:false`
    /// arms the state without the live ticker (for deterministic unit tests).
    func armUndo(for faceID: UUID, autostart: Bool = true) {
        countdownTask?.cancel()
        selectedFaceID = nil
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

    /// Full reset when the removal tool switches OFF or the surface closes — no dangling selection, window, or
    /// command survives into the next open (mirrors the session's `removeMode` reset).
    func reset() {
        countdownTask?.cancel(); countdownTask = nil
        selectedFaceID = nil
        undoFaceID = nil
        undoProgress = 0
        undoRequested = false
    }
}
