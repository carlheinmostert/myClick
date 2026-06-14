import SwiftUI

/// The Light Table's model: a persistent, pocket-backed session. No camera, no
/// view chrome. Power on/off is view presentation; this owns the frames + decisions.
@MainActor
final class LightTableSession: ObservableObject {
    @Published private(set) var frames: [LightTableFrame] = []
    @Published var currentIndex: Int = 0
    /// A user-facing message for the most recent failed action; nil when there's nothing to surface.
    /// The view shows it as a banner and clears it (tap or auto-dismiss).
    @Published var lastError: String?
    private var pendingShred: Set<UUID> = []
    private let store: EncryptedPocketStore

    /// The "Who is this?" teach collaborator (item 52, PROTOCOL §4.7) — the SAME `FaceCorrecting` the
    /// in-memory review tray drives, threaded here so the LIVE review surface (`LightTableInspectEditor`)
    /// can identify-and-teach a wrongly-obscured face against the pocket frame's decrypted original, not
    /// only the degraded `ReviewView` fallback. nil disables identify entirely (the inspect editor then
    /// keeps the plain reveal toggle, and `rosterMembers` is empty) — so existing constructions and tests
    /// that don't wire it are unchanged. When present it teaches the named member's profile from a corrected
    /// crop via the d1 core, exactly as `ReviewQueue` does.
    private let correction: (any FaceCorrecting)?
    /// Live snapshot of the roster members (id + name) for the inspect editor's "Who is this?" picker — only
    /// EXISTING people, so the picker can never offer "add a new person" (the never-mint guarantee, §4.7
    /// step 1). Returns [] when no correction collaborator is wired.
    private let rosterMembersProvider: () -> [(id: UUID, name: String)]

    init(store: EncryptedPocketStore,
         correction: (any FaceCorrecting)? = nil,
         rosterMembers: @escaping () -> [(id: UUID, name: String)] = { [] }) {
        self.store = store
        self.correction = correction
        self.rosterMembersProvider = rosterMembers
    }

    /// Frames the surface should show — excludes those mid-undo-window. This is the WHOLE table (undecided
    /// + kept), the count the home pill on the viewfinder reads; its semantics are load-bearing for tests
    /// and UI and must not change. The darkroom split below derives from it.
    var visibleFrames: [LightTableFrame] { frames.filter { !pendingShred.contains($0.id) } }
    var keeperCount: Int { visibleFrames.filter { $0.isKept }.count }

    /// The frames STILL ON THE TABLE, in CAPTURE ORDER (wave-lt-count). This is exactly `visibleFrames`
    /// (undecided + kept, excluding the mid-undo-window shreds) — `frames` is kept sorted by `displayOrder`
    /// (= capture order) by load / append / splice, so this preserves that order. A frame leaves this set
    /// only when it is shredded (`confirmShred`) or developed (`develop` removes the stamped frames); a keep
    /// leaves it here (it just moves to the drying line). `onTableCount` is the persistent half of the shared
    /// on-table total the viewfinder badge and the Light Table `/ total` both read; `onTableIndex1Based(of:)`
    /// gives a frame's plain capture-order position within it for the `index / total` label.
    var onTableFrames: [LightTableFrame] { visibleFrames }
    var onTableCount: Int { visibleFrames.count }

    /// This frame's 1-based position in capture order among the photos still on the table, or nil if it is
    /// not on the table (shredded / developed / mid-undo). Used for the `index / total` numbering label.
    func onTableIndex1Based(of id: UUID) -> Int? {
        onTableFrames.firstIndex(where: { $0.id == id }).map { $0 + 1 }
    }

    /// The plain `index / total` numbering string the Light Table plate / loupe chip shows (wave-lt-count).
    /// Pure and testable, separate from the SwiftUI view that renders it: `index` is the frame's 1-based
    /// capture-order position on the table, `total` the SHARED on-table count (persistent + still-processing).
    static func onTableLabel(index: Int, total: Int) -> String { "\(index) / \(total)" }

    /// The NEGATIVES strip: undecided frames only (mirroring `visibleFrames`'s pendingShred exclusion), IN
    /// STRIP ORDER. `currentIndex` pages THIS array — a kept print has left the strip, so it can't be the
    /// centred negative. Shrinks on a keep, grows on a take-back; `clampIndex()` keeps the index in range. The
    /// order is `frames`' order, which `load`/`appendPersisted`/`unkeepSplice` keep sorted by `displayOrder`
    /// (issue #153 item 2), so the strip reads the same after a reopen.
    var negativeFrames: [LightTableFrame] {
        frames.filter { $0.state == .undecided && !pendingShred.contains($0.id) }
    }

    /// The DRYING LINE: kept (stamped) frames, hanging as pegged prints (again excluding pendingShred), in the
    /// same strip order. The clothesline scrubs through these; switch-off develops them and clears the line.
    var keptFrames: [LightTableFrame] {
        frames.filter { $0.state == .stamped && !pendingShred.contains($0.id) }
    }

    func load() throws {
        frames = try store.loadAll().map(LightTableFrame.init).sorted { $0.displayOrder < $1.displayOrder }
        clampIndex()
    }

    /// Append ONE just-persisted capture to the in-memory `frames` without re-reading the disk. The
    /// store write (`putUndecided`) is the source of truth on disk; this keeps the open surface's
    /// in-memory view in sync cheaply. Mirrors the in-place-patch discipline below — a single new
    /// capture must NOT trigger a full `load()` (which re-decrypts + re-decodes the WHOLE pocket on the
    /// main actor, O(table size); that heavy reload on the capture hot path is exactly the shutter
    /// regression this method exists to avoid). The render passed is the obscured image the store
    /// already wrote — never the raw original. `createdAt` orders the frame in the strip; on the next
    /// real `load()` it reconciles to the store's exact value, so a best-effort capture-time stamp is
    /// acceptable here. `state` is `.undecided` for a fresh capture (it lands in the negatives strip).
    /// Re-clamps `currentIndex` against the grown strip. @MainActor: it mutates the @Published `frames`.
    ///
    /// `displayOrder` (issue #153 item 2) lands the new frame at the END of the strip order. When the caller
    /// knows the store-assigned value it passes it; otherwise (the default) we mint an end-of-order key one
    /// stride past the current in-memory maximum so the append lands last in the strip, exactly as the store's
    /// own end-of-order assignment will on the next real `load()` (which reconciles to the store's exact value).
    func appendPersisted(id: UUID, render: CGImage, state: PocketState = .undecided,
                         createdAt: Date = Date(), faces: [FaceRecord] = [],
                         displayOrder: Double? = nil) {
        let order = displayOrder
            ?? PocketOrder.appendOrder(after: frames.map(\.displayOrder), now: createdAt.timeIntervalSince1970)
        let item = PocketItem(id: id, render: render, state: state, createdAt: createdAt,
                              faces: faces, displayOrder: order)
        frames.append(LightTableFrame(item))
        frames.sort { $0.displayOrder < $1.displayOrder }
        clampIndex()
    }

    // Mutators persist via the store, then patch the in-memory `frames` array in place rather than
    // calling `load()` — `load()` re-decrypts and re-decodes every frame on the main actor (O(table
    // size) per gesture). Patching keeps the visible state in sync without touching the disk-backed
    // frames that didn't change.

    func keep(_ id: UUID) throws {
        try store.stamp(id)
        if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .stamped }
        // The kept frame just left the negatives strip (it now hangs on the line), so the strip shrank —
        // re-clamp `currentIndex` against the smaller `negativeFrames`.
        clampIndex()
    }

    func unkeep(_ id: UUID) throws {
        try store.unstamp(id)
        if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .undecided }
        // The taken-back frame re-entered the negatives strip, so it grew — re-clamp (the caller then
        // sets `currentIndex` to the returned frame's slot to fly it back to centre).
        clampIndex()
    }

    /// SPLICE-WHERE-YOU-ARE take-back (issue #153 item 1): bring the kept print back into the negatives strip
    /// at a CHOSEN strip position rather than its original capture slot. The returning frame is spliced between
    /// the two negatives whose strip-order keys straddle `order` — so it lands adjacent to wherever the user is
    /// viewing — and that new `displayOrder` is PERSISTED (in memory + on disk via the store) so the curated
    /// order survives a reopen. `order` is computed by the caller from the surrounding negatives' keys
    /// (`PocketOrder.spliceOrder`). Returns the index the spliced frame now occupies in `negativeFrames`, so
    /// the host can fly it to centre.
    @discardableResult
    func unkeepSplice(_ id: UUID, order: Double) throws -> Int? {
        try store.unstamp(id)
        try store.setOrder(id, order)
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].state = .undecided
            frames[i].displayOrder = order
        }
        // Re-sort so the spliced frame sits at its new strip position; the negatives projection follows.
        frames.sort { $0.displayOrder < $1.displayOrder }
        clampIndex()
        return negativeFrames.firstIndex(where: { $0.id == id })
    }

    /// The strip-order keys of the two negatives that would straddle a splice at `targetIndex` in the CURRENT
    /// `negativeFrames` (before the returning print joins): the key just below and just above the slot. The
    /// take-back uses these to compute the spliced `displayOrder` (issue #153 item 1) so the returning print
    /// lands between them. `targetIndex` is clamped to `[0, count]` — `count` means "after the last negative".
    func spliceNeighbourOrders(at targetIndex: Int) -> (lower: Double?, upper: Double?) {
        let negs = negativeFrames
        let i = min(max(0, targetIndex), negs.count)
        let lower = i > 0 ? negs[i - 1].displayOrder : nil
        let upper = i < negs.count ? negs[i].displayOrder : nil
        return (lower, upper)
    }

    /// Start the undo window: the frame leaves the strip but is not yet shredded.
    func requestShred(_ id: UUID) {
        pendingShred.insert(id)
        objectWillChange.send()
        clampIndex()
    }

    /// Undo: bring the frame back; nothing was destroyed.
    func cancelShred(_ id: UUID) {
        pendingShred.remove(id)
        objectWillChange.send()
    }

    /// The window elapsed: make the crypto-shred permanent.
    func confirmShred(_ id: UUID) throws {
        pendingShred.remove(id)
        try store.shred(id)
        frames.removeAll { $0.id == id }
        clampIndex()
    }

    /// Develop: print the grease-penciled keepers to Apple Photos (the store's commit).
    /// Keepers leave the table (originals shredded); undecided frames stay.
    func develop(using saver: PhotoSaving) async throws {
        try await store.commit(using: saver)
        // Commit develops the stamped frames and shreds their originals; undecided frames stay — so
        // dropping the stamped frames from `frames` mirrors the store without a full reload.
        frames.removeAll { $0.state == .stamped }
        clampIndex()
    }

    /// The original, for entering inspect / face-fix on a persisted frame.
    func original(of id: UUID) throws -> CGImage { try store.decryptOriginal(id) }

    /// Persist a manual face-fix (re-obscured render + corrected faces).
    func applyFaceFix(id: UUID, render: CGImage, faces: [ReviewFace]) throws {
        let records = faces.map(FaceBridge.record)
        try store.update(id, render: render, faces: records)
        // Patch the in-memory frame so the table shows the new render without a re-decode.
        if let i = frames.firstIndex(where: { $0.id == id }) {
            frames[i].render = render
            frames[i].faces = records
        }
    }

    // MARK: - "Who is this?" correction on the live surface (item 52, PROTOCOL §4.7)

    /// The EXISTING roster members the inspect editor's "Who is this?" picker offers (id + name). Only ever
    /// existing people — there is NO "add a new person" entry — so a correction can only re-label among
    /// already-consented members and never mints a biometric for a non-consenting subject (§4.7 step 1).
    /// Empty when no correction collaborator is wired (the inspect editor then keeps the plain reveal toggle).
    func rosterMembers() -> [(id: UUID, name: String)] { rosterMembersProvider() }

    /// Identify a wrongly-obscured face as roster member `personID`, teaching that member's profile from the
    /// tapped face crop on the IN-MEMORY decrypted `original` (item 52, PROTOCOL §4.7). The exact ReviewQueue
    /// teach contract, run against the inspect editor's working copy: teach FIRST (its outcome gates the
    /// un-blur), then for every CONFIRMED-face outcome the caller un-blurs the face in this frame; the one
    /// exception is `.notConfirmed` (proximity guard, spec §14) where nothing is taught AND nothing is
    /// un-blurred. The un-blur lives in the editor (it owns `editFaces` / the re-obscure / the persist), so
    /// this returns only the outcome — the same enum `ReviewView` maps to its honest notes — and the editor
    /// drives the reveal + persist. A guarded no-op (`.noop`) when no correction collaborator is wired.
    func identify(faceRect: CGRect, in original: CGImage, asPersonID personID: UUID) -> ReviewQueue.IdentifyOutcome {
        guard let correction else { return .noop }
        let name = rosterMembersProvider().first(where: { $0.id == personID })?.name ?? ""
        // Teach against the in-memory original (Flow A — never written): crop -> confirm the tapped face ->
        // score -> align -> embed -> zero the crop -> fold into the member's set. The outcome decides whether
        // the editor un-blurs (every confirmed-face case) or leaves the blur in place (`.faceNotConfirmed`).
        switch correction.teach(personID: personID, faceRect: faceRect, in: original) {
        case .taught:           return .taughtAndUnblurred
        case .faceNotConfirmed: return .notConfirmed(name: name)
        case .storageFailed:    return .storageFailed(name: name)
        case .tooPoorToLearn, .unknownPerson:
            // `.unknownPerson` should never occur (the picker only offers existing members); reported the
            // same honest way rather than crashing (fail-loud, no silent swallow). Either way the profile was
            // not improved this time — but the face still un-blurs.
            return .unblurredOnly(name: name)
        }
    }

    /// `currentIndex` pages the NEGATIVES strip, so it is clamped against `negativeFrames` (not the whole
    /// `visibleFrames` table). Called after every load / keep / unkeep / shred / develop so the centred
    /// negative is always a valid undecided frame.
    private func clampIndex() {
        if currentIndex >= negativeFrames.count { currentIndex = max(0, negativeFrames.count - 1) }
    }
}
