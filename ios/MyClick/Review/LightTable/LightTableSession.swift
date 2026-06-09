import SwiftUI

/// The Light Table's model: a persistent, pocket-backed session. No camera, no
/// view chrome. Power on/off is view presentation; this owns the frames + decisions.
@MainActor
final class LightTableSession: ObservableObject {
    @Published private(set) var frames: [LightTableFrame] = []
    @Published var currentIndex: Int = 0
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

    func keep(_ id: UUID) throws { try store.stamp(id); try load() }
    func unkeep(_ id: UUID) throws { try store.unstamp(id); try load() }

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
        try load()
    }

    /// Develop: print the grease-penciled keepers to Apple Photos (the store's commit).
    /// Keepers leave the table (originals shredded); undecided frames stay.
    func develop(using saver: PhotoSaving) async throws {
        try await store.commit(using: saver)
        try load()
    }

    /// The original, for entering inspect / face-fix on a persisted frame.
    func original(of id: UUID) throws -> CGImage { try store.decryptOriginal(id) }

    /// Persist a manual face-fix (re-obscured render + corrected faces).
    func applyFaceFix(id: UUID, render: CGImage, faces: [ReviewFace]) throws {
        try store.update(id, render: render, faces: faces.map(FaceBridge.record))
        try load()
    }

    private func clampIndex() {
        if currentIndex >= visibleFrames.count { currentIndex = max(0, visibleFrames.count - 1) }
    }
}
