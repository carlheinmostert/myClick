import CoreGraphics
import RecognitionKit

/// One recognised face surfaced to the live viewfinder for the "trust display": its box (in the
/// source image's pixel coords, top-left origin, same space as `FaceBox.rect`) and the matched
/// person's name. LIVE PREVIEW ONLY — never written into the saved photo.
struct RecognisedFace: Equatable {
    let rect: CGRect
    let name: String
}

/// What `FrameProcessor.process` hands back: the obscured frame plus the recognised faces (with
/// names) for the live overlay. Strangers are NOT included here — their boxes go into the obscure
/// pass and their embeddings are discarded.
struct FrameResult {
    let image: CGImage
    let recognised: [RecognisedFace]
}

/// The shared trunk for both the live viewfinder and the shutter:
/// detect -> embed -> match -> collect stranger boxes (fail-closed) -> obscure.
/// Recognised faces are ALSO surfaced (with names) for the live "trust display"; this never changes
/// the obscured output, and the markers are drawn as a SwiftUI overlay only, never baked into a photo.
struct FrameProcessor {
    let pipeline: RecognitionPipeline
    let obscurer: ImageObscuring

    func process(_ image: CGImage, roster: [EnrolledPerson]) -> FrameResult? {
        let faces: [FaceBox]
        do {
            faces = try pipeline.detectFaces(in: image)
        } catch {
            return nil   // detector failed: cannot guarantee obscuring -> fail closed (no frame)
        }
        var blurBoxes: [CGRect] = []
        var recognised: [RecognisedFace] = []
        for face in faces {
            guard let crop = image.cropping(to: face.rect),
                  let embedding = try? pipeline.embed(face: crop) else {
                blurBoxes.append(face.rect)   // fail-closed: cannot decide -> obscure
                continue
            }
            let result = pipeline.match(embedding, against: roster)
            if result.isMatch {
                recognised.append(RecognisedFace(rect: face.rect, name: result.person?.name ?? ""))
            } else {
                blurBoxes.append(face.rect)   // stranger embedding discarded after the decision
            }
        }
        guard let out = obscurer.obscure(image, blurring: blurBoxes) else { return nil }
        return FrameResult(image: out, recognised: recognised)
    }
}
