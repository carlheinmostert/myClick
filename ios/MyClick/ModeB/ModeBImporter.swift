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

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "myClick", category: "ModeB")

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

    func importImages(_ images: [CGImage]) async -> Result {
        let snapshot = await context.currentContext()
        switch ModeBGate.decide(snapshot) {
        case .blocked(let reason):
            return .blocked(reason: reason)
        case .proceed(let roster, let banner):
            var sealed = 0
            for image in images {                      // incremental: one original at a time (spec §6, §12)
                if seal(image, roster: roster) { sealed += 1 }
            }
            return .imported(count: sealed, banner: banner)
        }
    }

    /// Mirror the capture path's seal recipe (ViewfinderModel ~1089–1115): recognise -> obscure the hidden
    /// rects -> bridge faces -> putUndecided -> surface. Fail-closed at every step: a recognition MISS obscures
    /// the WHOLE frame; an obscure/render FAILURE skips the photo entirely — we NEVER write the unobscured
    /// original (doing so would leak the exact faces that needed hiding; the shutter path refuses it too,
    /// ViewfinderModel:918).
    private func seal(_ image: CGImage, roster: [EnrolledPerson]) -> Bool {
        let item = recognizer.process(image, roster: roster)
            ?? ReviewItem(id: UUID(), original: image,
                          faces: [ReviewFace(rect: CGRect(origin: .zero,
                                                          size: CGSize(width: image.width, height: image.height)),
                                             isMatch: false, isHidden: true)])
        guard let render = obscurer.obscure(image, blurring: item.blurRects) else {
            Self.log.error("Mode B: obscure produced no render (faces present) — skipping to fail closed; the unobscured original is never written")
            return false
        }
        let faces = item.faces.map(FaceBridge.record)
        do {
            let id = try store.putUndecided(original: image, render: render, faces: faces)
            session.appendPersisted(id: id, render: render, faces: faces)
            return true
        } catch {
            return false
        }
    }
}
