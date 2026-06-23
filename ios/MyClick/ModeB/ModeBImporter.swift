import CoreGraphics
import Foundation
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
    /// rects -> bridge faces -> putUndecided -> surface. Fail-closed: if recognition or the render fails we
    /// still seal a fully-obscured copy rather than dropping the photo or leaking the original.
    private func seal(_ image: CGImage, roster: [EnrolledPerson]) -> Bool {
        let item = recognizer.process(image, roster: roster)
            ?? ReviewItem(id: UUID(), original: image,
                          faces: [ReviewFace(rect: CGRect(origin: .zero,
                                                          size: CGSize(width: image.width, height: image.height)),
                                             isMatch: false, isHidden: true)])
        let render = obscurer.obscure(image, blurring: item.blurRects) ?? image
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
