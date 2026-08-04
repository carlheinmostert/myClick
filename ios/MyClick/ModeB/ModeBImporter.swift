import CoreGraphics
import Foundation
import os
import RecognitionKit

/// Mode B's only new orchestration (spec §6): resolve the active context the same way the camera does,
/// gate on it, then seal each imported image through the EXISTING capture pipeline. One original is held
/// in memory at a time; the original lands in the encrypted pocket and is shredded on develop, exactly
/// like an OS-owned capture. No provenance here (Plan 2).
@MainActor
final class ModeBImporter {
    enum Result: Equatable {
        case imported(count: Int, banner: String?)
        case blocked(reason: String)
    }

    /// The OBSCURED render of the LAST photo successfully sealed in the most recent `importImages` run — the
    /// "last introduced onto the Light Table" for the Mode B path (#329), so the viewfinder's Light Table icon
    /// can preview the just-imported batch the same way it previews the last capture. Never the raw original
    /// (it is the same obscured render written to the pocket). nil if the last run sealed nothing.
    private(set) var lastSealedRender: CGImage?

    private static let log = Logger(subsystem: "camera.myclick", category: "ModeB")

    private let context: ModeBContextProviding
    private let recognizer: StillRecognizing
    private let obscurer: ImageObscuring
    private let store: EncryptedPocketStore
    private let session: LightTableSession

    init(context: ModeBContextProviding, recognizer: StillRecognizing, obscurer: ImageObscuring,
         store: EncryptedPocketStore, session: LightTableSession) {
        self.context = context
        self.recognizer = recognizer
        self.obscurer = obscurer
        self.store = store
        self.session = session
    }

    /// Import a picked batch, recognising + obscuring each image and sealing it into the encrypted pocket.
    ///
    /// OFF THE MAIN THREAD: the heavy per-image work (recognise with `CaptureProcessor` + obscure) is pure CPU
    /// and runs on a background executor (`Task.detached(.userInitiated)`), so the camera/Light Table UI stays
    /// responsive — you can scroll and the spinner animates — instead of freezing for the whole batch. The pocket
    /// WRITE (`putUndecided` — three JPEG encodes + AES seal + four file writes per photo) ALSO runs off-main,
    /// mirroring the capture path's burst-perf treatment of the same work; only the SwiftUI mutation
    /// (`appendPersisted`) hops back to the main actor. Because we `await` the off-main work BETWEEN images and append on the main actor each time, every
    /// sealed photo lands on the Light Table the instant it finishes — the batch visibly trickles in one-by-one
    /// rather than appearing all at once at the end.
    ///
    /// PROGRESS: `onProgress(done, total)` fires on the main actor after EACH image is attempted — `done` counts
    /// 1...N over `total == images.count`, so a progress affordance can advance steadily even past a skipped
    /// (fail-closed) photo. It is DEFAULTED to a no-op so existing call sites / tests compile unchanged. The
    /// returned `.imported(count:)` reflects only the photos actually SEALED — a fail-closed skip advances the
    /// bar but does not inflate the count.
    func importImages(_ images: [CGImage],
                      onProgress: @MainActor (_ done: Int, _ total: Int) -> Void = { _, _ in }) async -> Result {
        let snapshot = await context.currentContext()
        switch ModeBGate.decide(snapshot) {
        case .blocked(let reason):
            return .blocked(reason: reason)
        case .proceed(let roster, let banner, let clickIDs):
            var sealed = 0
            lastSealedRender = nil
            let total = images.count
            let recognizer = self.recognizer        // captured by value for the detached compute (no main-actor self)
            let obscurer = self.obscurer
            for (offset, image) in images.enumerated() {     // incremental: one original at a time (spec §6, §12)
                // Heavy CPU (recognise + obscure + bridge faces) OFF the main thread. Returns a small value
                // bundle (render + face records) or nil to fail closed — see `computeSeal`.
                let sealable = await Task.detached(priority: .userInitiated) {
                    Self.computeSeal(image, roster: roster, recognizer: recognizer, obscurer: obscurer)
                }.value
                // Store write OFF-main, then the SwiftUI append back on the main actor — see `persist`.
                if let sealable, await persist(sealable, original: image, clickIDs: clickIDs) {
                    sealed += 1
                    // Track the last successfully sealed obscured render — the "last introduced onto the table"
                    // for the viewfinder's Light Table icon thumbnail (#329). Obscured render only, never raw.
                    lastSealedRender = sealable.render
                }
                // Progress is per ATTEMPT (advances even on a fail-closed skip), so the bar reaches N of N.
                onProgress(offset + 1, total)
            }
            return .imported(count: sealed, banner: banner)
        }
    }

    /// The result of the off-main heavy step for one image: the OBSCURED render to write + the bridged face
    /// records. A value type with no reference to main-actor state, so it crosses the actor boundary cleanly.
    private struct Sealable {
        let render: CGImage
        let faces: [FaceRecord]
    }

    /// The HEAVY, main-actor-free half of the seal recipe (recognise -> obscure -> bridge faces). Pure CPU —
    /// it touches no actor-isolated state, so it runs on a background executor via `Task.detached`. Mirrors the
    /// capture path's recipe (ViewfinderModel ~1089–1115). Fail-closed: a recognition MISS obscures the WHOLE
    /// frame; an obscure/render FAILURE returns nil so the caller SKIPS the photo entirely — we NEVER write the
    /// unobscured original (doing so would leak the exact faces that needed hiding; the shutter path refuses it
    /// too, ViewfinderModel:918). `nonisolated static` so it has no implicit `self` to hop back to the main actor.
    private nonisolated static func computeSeal(_ image: CGImage, roster: [EnrolledPerson],
                                                recognizer: StillRecognizing, obscurer: ImageObscuring) -> Sealable? {
        let item = recognizer.process(image, roster: roster)
            ?? ReviewItem(id: UUID(), original: image,
                          faces: [ReviewFace(rect: CGRect(origin: .zero,
                                                          size: CGSize(width: image.width, height: image.height)),
                                             isMatch: false, isHidden: true)])
        guard let render = obscurer.obscure(image, blurring: item.blurRects) else {
            log.error("Mode B: obscure produced no render (faces present) — skipping to fail closed; the unobscured original is never written")
            return nil
        }
        return Sealable(render: render, faces: item.faces.map(FaceBridge.record))
    }

    /// Seal one computed photo: write the obscured render + encrypted original to the pocket OFF the main actor
    /// (the write is heavy — three JPEG encodes + AES seal + four file writes per photo — so it gets the same
    /// `Task.detached` treatment the capture path uses, ViewfinderModel ~1118), then hop back to the main actor
    /// for the one SwiftUI mutation (`appendPersisted`). Returns true when sealed, false when the write threw
    /// (the photo is dropped — still fail-closed, nothing unobscured is written). The `clearCaches()` defer drops
    /// the shared CoreImage GPU caches after each write so they don't ratchet up across a large school batch.
    private func persist(_ sealable: Sealable, original: CGImage, clickIDs: [UUID]) async -> Bool {
        let store = self.store   // Sendable (all-immutable members); captured by value into the detached write
        let writtenID: UUID? = await Task.detached(priority: .userInitiated) {
            defer { sharedObscurerContext.clearCaches() }
            do {
                return try store.putUndecided(original: original, render: sealable.render,
                                              faces: sealable.faces,
                                              mode: ProvenanceStamp.Mode.import.rawValue,
                                              clickRefs: clickIDs)
            } catch {
                Self.log.error("Mode B: failed to write imported photo to the pocket — dropping it (still fail-closed; no unobscured original written): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }.value
        guard let id = writtenID else { return false }
        session.appendPersisted(id: id, render: sealable.render, faces: sealable.faces)   // back on the main actor
        return true
    }
}
