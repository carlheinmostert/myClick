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

    /// The opaque Click ids contributing to the live recognition context, mirrored from the viewfinder so
    /// the DEGRADED save path (pocket unavailable) can still stamp with the same Click set the healthy path
    /// reads off the pocket record. Best-effort: empty when no context is set. Names never enter here.
    var contributingClickIDs: [UUID] = []

    private let obscurer: ImageObscuring
    private let saver: PhotoSaving
    private let manualCapture: ManualFaceCapture
    /// The "Who is this?" correction collaborator (slice d2). nil disables identify entirely — the picker is
    /// then empty and `identify` is a no-op — so existing call sites / tests that don't wire it are unchanged.
    /// When present, it teaches the named member's profile from a corrected crop (PROTOCOL §4.7, via the d1
    /// core). The roster MEMBERS for the picker come from `rosterMembers`, snapshotted live each time so a
    /// just-finished enrolment shows up.
    private let correction: (any FaceCorrecting)?
    /// Live snapshot of the roster members (id + name) for the "Who is this?" picker — only EXISTING people,
    /// so the picker can never offer "add a new person" (the never-mint guarantee, §4.7 step 1). Returns []
    /// when no correction collaborator is wired.
    private let rosterMembersProvider: () -> [(id: UUID, name: String)]

    private enum Disposition { case discarded, skipped }
    private var lastDispatched: (item: ReviewItem, disposition: Disposition)?

    init(obscurer: ImageObscuring, saver: PhotoSaving, manualCapture: ManualFaceCapture = ManualFaceCapture(),
         correction: (any FaceCorrecting)? = nil,
         rosterMembers: @escaping () -> [(id: UUID, name: String)] = { [] }) {
        self.obscurer = obscurer
        self.saver = saver
        self.manualCapture = manualCapture
        self.correction = correction
        self.rosterMembersProvider = rosterMembers
    }

    var current: ReviewItem? { items.indices.contains(currentIndex) ? items[currentIndex] : nil }
    /// Total tray size — every card, including `.processing` placeholders (still cooking) and `.failed`
    /// cards. Drives the "is the tray non-empty?" visibility check, NOT a "ready to review" count.
    var count: Int { items.count }
    /// How many cards are actually `.ready` (faces decided, safe to render/save) — the truly-reviewable
    /// count, excluding in-flight placeholders and failed cards. This is the number the light box badge
    /// and progress ring mean by "ready"; using `count` there double-counts the in-flight shots that
    /// `ViewfinderModel.processingCount` already tracks (issue #40).
    var readyCount: Int { items.lazy.filter { $0.status == .ready }.count }

    #if DEBUG
    /// DEBUG burst-leak diagnosis: how many tray items still hold a full-res decoded original in memory.
    /// `releaseOriginal` should keep this near the in-flight cap; if it climbs with a burst the originals are
    /// being retained (a copy survives `releaseOriginal`). Read by `RetentionProbe`.
    var liveOriginalCount: Int { items.lazy.filter { $0.original != nil }.count }
    #endif

    func enqueue(_ item: ReviewItem) { items.append(item) }

    // MARK: - Asynchronous capture pipeline (issue #40)
    //
    // The shutter is decoupled from processing. A press drops a `.processing` PLACEHOLDER into the tray
    // immediately (so the count bumps and the photographer sees their shot is "in the oven"), the
    // viewfinder is freed, and the heavy obscure pass runs OFF the critical path. When it finishes it
    // RESOLVES the placeholder in place — by id, so a scrub/another capture in the meantime can never
    // resolve the wrong card — to `.ready` (the finished, safe, saveable card) or `.failed` (a loud
    // retry/discard card). FAIL-CLOSED: a placeholder is never saveable and never renders the raw
    // original; only a `.ready` item ever produces a usable obscured image (see `obscuredImage`).

    /// Drop a `.processing` placeholder for a just-pressed shutter. `currentIndex` is left untouched so
    /// the photographer keeps reviewing whatever card they were on; the placeholder appends at the back.
    func enqueuePlaceholder(id: UUID, original: CGImage) {
        items.append(.placeholder(id: id, original: original))
    }

    /// Resolve a placeholder (by id) into the finished, safe item the obscure pass produced. The
    /// resolved item carries `.ready` so it becomes renderable + saveable. If the placeholder is gone
    /// (the user discarded it while it processed), this is a no-op — fail-closed and idempotent, no
    /// exception-driven control flow. The `currentIndex` is re-clamped in case the array changed.
    func resolve(id: UUID, with resolved: ReviewItem) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        // BURST-MEMORY LEAK FIX: keep the SLOT's id (the `captureID` this card was enqueued under), NOT the
        // pipeline's freshly-minted `ReviewItem(id: UUID(), …)`. `releaseOriginal`/`markFailed` are keyed by the
        // captureID; if resolve adopts the pipeline's UUID the card can no longer be found by captureID, so the
        // post-persist `releaseOriginal(captureID)` silently no-ops and the ~48 MB decoded original is never
        // freed — across a burst that stacks ~one full-res original per shot (≈1.5 GB CoreImage) into a Jetsam.
        var ready = ReviewItem(id: id, original: resolved.original, faces: resolved.faces, status: .ready)
        ready.recognitionUnavailable = resolved.recognitionUnavailable
        items[i] = ready
        clampIndex()
    }

    /// Mark a placeholder (by id) as `.failed` — the obscure pass could not make the photo safe. The
    /// card stays in the tray as a loud "couldn't make this safe — retry / discard" card; it is NEVER
    /// auto-saved and NEVER leaked (a failed item has no usable obscured render). The held original is
    /// released so an unobscurable frame is not retained. No-op if the placeholder is already gone.
    func markFailed(id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        // Drop the in-memory original: we could not decide its faces, so we must not keep showing or
        // holding it. Rebuild the item with a nil original and `.failed` status.
        items[i] = ReviewItem(id: items[i].id, original: nil, faces: [], status: .failed)
        clampIndex()
    }

    /// Release the in-memory decoded original from a `.ready` tray item once it has been SUCCESSFULLY
    /// persisted to the encrypted pocket (the Light Table's on-disk store). After persist succeeds the
    /// obscured render AND the encrypted original both live on disk, so the ~48 MB full-res decode held
    /// here in RAM is redundant — and during a rapid burst it is exactly what stacks up (~48 MB per
    /// `.ready` shot) and tips the process over Jetsam. Dropping it the instant the pocket has the frame
    /// bounds the resident decoded originals to the in-flight cap.
    ///
    /// This rebuilds the item with `original: nil` but KEEPS it `.ready` and KEEPS its decided faces — so
    /// it does NOT change `items.count` or `readyCount` (the ring/badge are unaffected) and the item is
    /// still a fully-decided, counted, saveable card. On the healthy Light Table path the teach + save
    /// re-fetch the original from the pocket via `decryptOriginal`, NOT from here, so this loses nothing
    /// recoverable. No-op (idempotent, no exception-driven control flow) if the id is gone or the item is
    /// not `.ready` — only the success path's persist-succeeded call ever reaches a `.ready` item with an
    /// original. Mirrors how `markFailed` rebuilds an item, but stays `.ready` and keeps the faces.
    func releaseOriginal(id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].status == .ready else { return }
        var dropped = ReviewItem(id: items[i].id, original: nil, faces: items[i].faces, status: .ready)
        dropped.recognitionUnavailable = items[i].recognitionUnavailable   // keep the banner state intact
        items[i] = dropped
    }

    /// Obscured render of an item (for display and save). Nil if rendering fails.
    func obscured(_ item: ReviewItem) -> CGImage? { obscuredImage(for: item, using: obscurer) }

    /// Flip a face's hide/show state on the current card (tap-to-fix). Only a `.ready` card has decided
    /// faces to toggle; a placeholder/failed card has none, so this is a guarded no-op there.
    func toggleFace(_ index: Int) {
        guard items.indices.contains(currentIndex), items[currentIndex].status == .ready,
              items[currentIndex].faces.indices.contains(index) else { return }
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
        // Only a `.ready` card has a held original to reverse-detect against; a placeholder/failed card
        // is not editable (it has no decided faces and may have released its frame). Guarded no-op there.
        guard items.indices.contains(currentIndex), items[currentIndex].status == .ready,
              let original = items[currentIndex].original else { return nil }
        let face = manualCapture.face(atImagePoint: imagePoint, in: original)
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

    // MARK: - "Who is this?" correction (slice d2, PROTOCOL §4.7)

    /// The EXISTING roster members the "Who is this?" picker offers (id + name). Only ever existing people —
    /// there is NO "add a new person" entry — so a correction can only re-label among already-consented
    /// members and never mints a biometric for a non-consenting subject (§4.7 step 1). Empty when no
    /// correction collaborator is wired.
    func rosterMembers() -> [(id: UUID, name: String)] { rosterMembersProvider() }

    /// The result of identifying a wrongly-obscured face as a roster member. For every CONFIRMED-face
    /// outcome the face is un-blurred in THIS photo (identity is the user's assertion — §4.7: a human looked
    /// at a specific face and chose to act); the one exception is `.notConfirmed` (proximity guard, spec
    /// §14): reverse-detection could not confirm the face under the finger, so nothing is taught AND nothing
    /// is un-blurred (fail-closed — "Show anyway" remains the explicit reveal path). Every refusal carries
    /// its honest reason so the view never shows a misleading note.
    enum IdentifyOutcome: Equatable {
        /// Un-blurred AND the member's profile learned this capture (cleared the quality gate).
        case taughtAndUnblurred
        /// Un-blurred, but the crop was too poor to fold into the profile (gate refused, or align/embed
        /// failed). The note tells the user honestly. Carries the member's name for the copy.
        case unblurredOnly(name: String)
        /// G10 — un-blurred, but the face sits under the identification floor: too far away to add to a
        /// profile. A SEPARATE case from `.unblurredOnly` so the note can say "too far away", never "too
        /// blurry" — two different refusals, two honest sentences. Carries the member's name for the copy.
        case unblurredOnlyTooSmall(name: String)
        /// NOT un-blurred and nothing taught: reverse-detection could not confirm the tapped face (none
        /// found, or only a non-overlapping neighbour — proximity guard, spec §14). Carries the member's
        /// name for the honest refusal copy.
        case notConfirmed(name: String)
        /// Un-blurred, but the profile WRITE failed (storage, not quality — spec §14: honest failure).
        /// Carries the member's name for the copy.
        case storageFailed(name: String)
        /// Nothing happened: no current card, the face id wasn't found, or no correction collaborator wired.
        case noop
    }

    /// Identify the obscured face `faceID` on the current card as roster member `personID`: teach that
    /// member's profile from the in-memory crop (best-effort + quality-gated, PROTOCOL §4.7 via the d1 core
    /// `appendCorrection`) and un-blur it in this photo (re-label it a recognised member).
    ///
    /// The TEACH runs first because its outcome gates the un-blur: when reverse-detection cannot CONFIRM the
    /// tapped face (`.faceNotConfirmed`, proximity guard spec §14) the face stays blurred — we will not
    /// reveal (or teach) a face we could not confirm is the one under the finger. Every other outcome
    /// un-blurs: it flips the face to `isMatch = true`, `isHidden = false`, and stamps the member's name so
    /// the review caption reads it (and the obscure re-runs with this face no longer in the blur set); a
    /// poor crop or a failed write un-blurs here but does NOT improve the profile, and that split is
    /// reported in the outcome (never silently swallowed). Only a `.ready` card has a held original to
    /// correct against; a placeholder/failed card is a guarded no-op.
    @discardableResult
    func identify(faceID: UUID, asPersonID personID: UUID) -> IdentifyOutcome {
        guard let correction,
              items.indices.contains(currentIndex), items[currentIndex].status == .ready,
              let original = items[currentIndex].original,
              let faceIndex = items[currentIndex].faces.firstIndex(where: { $0.id == faceID })
        else { return .noop }

        let name = rosterMembersProvider().first(where: { $0.id == personID })?.name ?? ""
        let faceRect = items[currentIndex].faces[faceIndex].rect

        // TEACH FIRST: hand the in-memory original + face rect to the correction service, which crops ->
        // confirms the tapped face -> scores -> aligns -> embeds -> zeroes the crop -> calls the d1 core.
        let outcome = correction.teach(personID: personID, faceRect: faceRect, in: original)

        // The proximity guard refused: the face under the finger could not be confirmed, so it stays
        // blurred and nothing was learned. The view surfaces the honest line (spec §14).
        if outcome == .faceNotConfirmed { return .notConfirmed(name: name) }

        // UN-BLUR (every confirmed-face outcome): re-label the face as the named recognised member. The
        // obscure render (driven by `blurRects` = hidden faces) drops it on the next render, and the caption
        // picks up the name.
        items[currentIndex].faces[faceIndex].isMatch = true
        items[currentIndex].faces[faceIndex].isHidden = false
        items[currentIndex].faces[faceIndex].name = name
        // Stamp the ROSTER PERSON ID too (build-1518 lens ledger fix): without it the identified member
        // persisted as a named match with `personID == nil`, which the publish/distribute path then
        // fail-closed obscured in every shared copy (ledger reason "id?"). The id is this method's own
        // parameter — the stable identity per-Click sharing consent is keyed on.
        items[currentIndex].faces[faceIndex].personID = personID

        switch outcome {
        case .taught:
            return .taughtAndUnblurred
        case .storageFailed:
            // The capture was good — the WRITE failed. Honest split: un-blurred here, profile not updated,
            // and the note says storage, not "too blurry" (spec §14).
            return .storageFailed(name: name)
        case .tooPoorToLearn, .unknownPerson:
            // `.unknownPerson` should never occur (the picker only offers existing members), but if it does we
            // still un-blurred and we report it the same honest way rather than crashing (fail-loud, no silent
            // swallow). Either way the profile was not improved this time.
            return .unblurredOnly(name: name)
        case .tooSmallToLearn:
            // G10 — the service's identification-floor refusal (defence in depth: the menu already withholds
            // roster names for a sub-floor face). Un-blurred like `.tooPoorToLearn`, but reported apart so
            // the note says "too far away", never "too blurry".
            return .unblurredOnlyTooSmall(name: name)
        case .faceNotConfirmed:
            return .notConfirmed(name: name)   // unreachable (handled above); keeps the switch exhaustive
        }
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
        // FAIL-CLOSED (issue #40): only a `.ready` card can be saved. A `.processing` placeholder has
        // not had its faces decided and a `.failed` card could not be made safe — neither produces a
        // usable obscured render (`obscured` returns nil for both), so the guard below already refuses
        // them. The explicit status check makes the intent unmistakable and gives a clear message.
        guard let item = current, item.status == .ready else {
            lastError = "This photo isn't ready to save yet. Nothing was written."
            return false
        }
        guard let out = obscured(item) else {
            lastError = "Couldn't prepare this photo to save. Nothing was written."
            return false
        }
        do {
            // DEGRADED fallback (pocket unavailable). Best-effort provenance: mode is capture (this path only
            // ever runs for a live capture), counts come from the in-memory item's final face set (the same
            // kept/obscured derivation the healthy path recomputes), and the Click ids come from the live
            // recognition context mirrored onto the queue (the photo never went through the pocket, so there
            // is no persisted ref). Names never enter — only opaque ids.
            let appVersion = "\(BuildInfo.number) · \(SupabaseConfig.environmentName)"
            let stamp = ProvenanceStamp(
                mode: .capture,
                clickIDs: contributingClickIDs,
                kept: item.keptYoursCount,
                obscured: item.hiddenCount,
                timestamp: Date(),
                appVersion: appVersion)
            try await saver.save(out, stamp: stamp)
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
    ///
    /// WHY `async` (do NOT drop it): the body is currently synchronous — there is no internal
    /// `await` today. The keyword is part of the call-site contract, not an implementation detail.
    /// Callers `await queue.undo()` so the suspension point lets all of this method's @MainActor
    /// state mutations (which change `current` / `item.id`) fully settle before the next step in an
    /// animation sequence runs — see ReviewView's undo grow-in, which depends on the restored item
    /// being current *after* the await before it renders the entry transform. Keeping `async` also
    /// future-proofs the signature: if undo later needs to await (e.g. persistence, re-render), the
    /// many `await q.undo()` call sites and tests don't have to change. Drop `async` and that
    /// ordering guarantee — and the freedom to add awaits later without a churning signature change —
    /// goes with it.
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
