// MyClick/Review/ReviewQueue.swift
import SwiftUI
import CoreGraphics

/// The private in-app review tray. Holds pending items in memory (never to disk). `currentIndex`
/// points at the card under review; the carousel can scrub it to any item still in the tray
/// (jump-to-review, no reorder). Save renders the obscured image and writes it to Photos; discard
/// destroys; skip rotates to the back; undo restores the last discarded/skipped card (not saves).
@MainActor
final class ReviewQueue: ObservableObject {
    @Published private(set) var items: [ReviewItem] = []
    /// The index of the card under review. The carousel scrubber jumps this around (no reorder); all
    /// ops (save/discard/skip/toggleFace) act on `items[currentIndex]`. Kept clamped to a valid index
    /// after every removal so it always points at a sensible next item.
    @Published private(set) var currentIndex: Int = 0
    /// Set when a save fails (render failure or a Photos write throw) so the screen can surface it.
    /// Cleared by the view after presenting; mirrors the viewfinder's `lastError` alert pattern.
    @Published var lastError: String?
    /// Whether there is a discarded/skipped card to restore. Published so the Undo control can dim +
    /// disable when there is nothing to undo (a save is not undoable, so an empty undo would otherwise
    /// play a misleading grow-in animation with nothing restored). Mirrors `lastDispatched`: true
    /// after a discard/skip, false after a save or once an undo has consumed it.
    @Published private(set) var canUndo: Bool = false

    private let obscurer: ImageObscuring
    private let saver: PhotoSaving
    private let manualCapture: ManualFaceCapture

    private enum Disposition { case discarded, skipped }
    private var lastDispatched: (item: ReviewItem, disposition: Disposition)?

    init(obscurer: ImageObscuring, saver: PhotoSaving, manualCapture: ManualFaceCapture = ManualFaceCapture()) {
        self.obscurer = obscurer
        self.saver = saver
        self.manualCapture = manualCapture
    }

    var current: ReviewItem? { items.indices.contains(currentIndex) ? items[currentIndex] : nil }
    var count: Int { items.count }

    func enqueue(_ item: ReviewItem) { items.append(item) }

    /// Obscured render of an item (for display and save). Nil if rendering fails.
    func obscured(_ item: ReviewItem) -> CGImage? { obscuredImage(for: item, using: obscurer) }

    /// Flip a face's hide/show state on the current card (tap-to-fix).
    func toggleFace(_ index: Int) {
        guard items.indices.contains(currentIndex), items[currentIndex].faces.indices.contains(index) else { return }
        items[currentIndex].faces[index].isHidden.toggle()
    }

    /// Reverse-detect a face at `imagePoint` (image pixel coords) on the current card's in-memory
    /// original and append the resulting hidden, blur-only `ReviewFace`. The human backstop for a
    /// missed face (step F): a tap ALWAYS adds a blur (fail-closed tier chain guarantees it). No
    /// embeddings are computed; nothing is written to disk.
    ///
    /// Returns the new face's `id` so the caller can auto-SELECT it (issue D): a manual blur is born
    /// selected, with its 3-handle toolbar already showing so it can be moved/resized immediately —
    /// no second tap. Returns nil only if there is no current item (nothing was added).
    @discardableResult
    func addManualFace(atImagePoint imagePoint: CGPoint) -> UUID? {
        guard items.indices.contains(currentIndex) else { return nil }
        let face = manualCapture.face(atImagePoint: imagePoint, in: items[currentIndex].original)
        items[currentIndex].faces.append(face)
        return face.id
    }

    /// Move/resize a MANUAL face by id (live drag from the review overlay). Detected faces are not
    /// adjustable — their outline is precise — so a non-manual id is a no-op.
    func updateManualFace(id: UUID, rect: CGRect) {
        guard items.indices.contains(currentIndex),
              let i = items[currentIndex].faces.firstIndex(where: { $0.id == id }),
              items[currentIndex].faces[i].source == .manual else { return }
        items[currentIndex].faces[i].rect = rect
    }

    /// Remove a face by id (an accidental manual add is undoable by removing it, like toggling a
    /// detected marker reveals it).
    func removeFace(id: UUID) {
        guard items.indices.contains(currentIndex) else { return }
        items[currentIndex].faces.removeAll { $0.id == id }
    }

    /// Point the review card at the item at `index` (carousel scrub / tap). Clamps to a valid index;
    /// no reorder, no mutation of the tray.
    func jumpTo(_ index: Int) {
        currentIndex = clamped(index)
    }

    /// Point the review card at a specific item if it is still in the tray.
    func select(_ item: ReviewItem) {
        if let idx = items.firstIndex(where: { $0.id == item.id }) { currentIndex = idx }
    }

    /// Render the obscured image and write it to Photos, then drop the current item. Returns `true`
    /// only after a successful write + removal; `false` on a render failure or a write throw (the
    /// item stays in the tray and `lastError` is set so the screen can surface it). Fail-closed and
    /// fail-loud: the view must not advance the counter / animate the card away unless this is `true`.
    /// Saves are not undoable. The item is removed BY ID after the await (not by index), so a scrub
    /// during the await can never drop the wrong card (FIX 7).
    @discardableResult
    func save() async -> Bool {
        guard let item = current, let out = obscured(item) else {
            lastError = "Couldn't prepare this photo to save. Nothing was written."
            return false
        }
        do {
            try await saver.save(out)
            if let i = items.firstIndex(where: { $0.id == item.id }) { items.remove(at: i) }
            clampIndex()
            lastDispatched = nil
            canUndo = false                 // a save is not undoable
            return true
        } catch {
            lastError = "Couldn't save this photo. It's still here to try again."
            return false
        }
    }

    /// Destroy the current item; nothing is written.
    func discard() {
        guard items.indices.contains(currentIndex) else { return }
        let item = items.remove(at: currentIndex)
        clampIndex()
        lastDispatched = (item, .discarded)
        canUndo = true
    }

    /// Move the current item to the back (decide later). `currentIndex` stays put so it now points at
    /// whatever slid into this slot (or clamps to the end if it was the last item).
    func skip() {
        guard items.indices.contains(currentIndex) else { return }
        let item = items.remove(at: currentIndex)
        items.append(item)
        clampIndex()
        lastDispatched = (item, .skipped)
        canUndo = true
    }

    /// Restore the last discarded/skipped card at the current index and point at it. No-op after a
    /// save. Restore position is intentionally simple (at currentIndex); exact placement is tunable.
    func undo() async {
        guard let last = lastDispatched else { return }
        switch last.disposition {
        case .discarded:
            let at = clamped(currentIndex)
            items.insert(last.item, at: at)
            currentIndex = at
        case .skipped:
            // The skipped item went to the back; pull it back to the current index.
            if let idx = items.firstIndex(where: { $0.id == last.item.id }) {
                let it = items.remove(at: idx)
                let at = clamped(currentIndex)
                items.insert(it, at: at)
                currentIndex = at
            } else {
                let at = clamped(currentIndex)
                items.insert(last.item, at: at)
                currentIndex = at
            }
        }
        lastDispatched = nil
        canUndo = false                     // nothing left to undo until the next discard/skip
    }

    /// Clamp to a valid index for the current item count. Empty tray -> 0.
    private func clamped(_ index: Int) -> Int {
        guard !items.isEmpty else { return 0 }
        return min(max(0, index), items.count - 1)
    }

    /// Re-clamp `currentIndex` after a mutation so it always points at a sensible item.
    private func clampIndex() {
        currentIndex = clamped(currentIndex)
    }
}
