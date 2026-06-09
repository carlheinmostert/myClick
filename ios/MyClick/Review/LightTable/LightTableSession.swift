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

    init(store: EncryptedPocketStore) { self.store = store }

    /// Frames the surface should show — excludes those mid-undo-window.
    var visibleFrames: [LightTableFrame] { frames.filter { !pendingShred.contains($0.id) } }
    var keeperCount: Int { visibleFrames.filter { $0.isKept }.count }

    func load() throws {
        frames = try store.loadAll().map(LightTableFrame.init)
        clampIndex()
    }

    // Mutators persist via the store, then patch the in-memory `frames` array in place rather than
    // calling `load()` — `load()` re-decrypts and re-decodes every frame on the main actor (O(table
    // size) per gesture). Patching keeps the visible state in sync without touching the disk-backed
    // frames that didn't change.

    func keep(_ id: UUID) throws {
        try store.stamp(id)
        if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .stamped }
    }

    func unkeep(_ id: UUID) throws {
        try store.unstamp(id)
        if let i = frames.firstIndex(where: { $0.id == id }) { frames[i].state = .undecided }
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

    private func clampIndex() {
        if currentIndex >= visibleFrames.count { currentIndex = max(0, visibleFrames.count - 1) }
    }
}
