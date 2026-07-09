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
    /// The stranger / fail-closed boxes this frame's detection decided to blur. The viewfinder CACHES
    /// these between detection passes (the live-detection throttle, build-417 fix) so a preview-only
    /// frame can be obscured with `obscureOnly(_:blurring:)` — the SAME blur — without re-running the
    /// heavy detect -> embed -> match. LIVE PREVIEW ONLY — never the saved-photo contract (the shutter
    /// re-detects at full fidelity in `CaptureProcessor`).
    let blurBoxes: [CGRect]
}

/// The live-viewfinder trunk. Delegates the whole detect -> crop -> embed -> match decision to the
/// shared `RecognitionEngine` (the FAST single-pass `recognizeLive` path the bench measures), then
/// layers on the app-only concern: split the engine's verdicts into the obscure pass (strangers /
/// fail-closed) and the recognised-face "trust display" (matches, with names). The obscure output is
/// the saved-frame contract; the recognised markers are drawn as a SwiftUI overlay only, never baked
/// into a photo.
struct FrameProcessor {
    let pipeline: RecognitionPipeline
    let obscurer: ImageObscuring
    /// Optional override for tests. Production leaves this nil so the live viewfinder always uses
    /// `mosaic(.square)` — it does **not** read Settings Strangers. Live cannot honestly show every
    /// Settings style at preview cadence; locking to a true live-capable mosaic removes stand-in lies.
    /// Still capture / develop / Mode B / video async render still use `AppSettings.storedObscureStyle()`
    /// at `.develop` quality (elsewhere). Rendered here at `.live` quality.
    let liveStyleOverride: ObscureStyle?
    /// The shared recognition engine, composed from this processor's pipeline so the live path runs
    /// the identical detect -> crop -> embed -> match kernel the still path and the bench share.
    private let engine: RecognitionEngine

    /// The style the LIVE preview renders right now — always square mosaic unless a test override is set.
    var liveStyle: ObscureStyle {
        liveStyleOverride ?? .mosaic(.square)
    }

    init(pipeline: RecognitionPipeline, obscurer: ImageObscuring,
         liveStyle: ObscureStyle? = nil) {
        self.pipeline = pipeline
        self.obscurer = obscurer
        self.liveStyleOverride = liveStyle
        self.engine = RecognitionEngine(pipeline: pipeline)
    }

    func process(_ image: CGImage, roster: [EnrolledPerson]) -> FrameResult? {
        // The app delivers an already-upright preview frame, so orientation is `.up` (a no-op in the
        // engine). Detection and the per-face embed -> match now live ONCE in the engine; nothing about
        // that decision is duplicated here. Fail-closed: engine returns nil (detector failed) -> nil
        // (no clear frame), so the viewfinder never shows an unguarded image.
        guard let recognized = engine.recognizeLive(in: image, orientation: .up, against: roster)
        else { return nil }

        // Split the engine's verdicts: a match feeds the live trust display (box + name); everything
        // else (strangers AND fail-closed undecidables, which the engine returns as non-matches) goes
        // into the obscure pass. A stranger's embedding was already discarded inside the engine.
        var blurBoxes: [CGRect] = []
        var recognised: [RecognisedFace] = []
        for face in recognized {
            if face.isMatch {
                recognised.append(RecognisedFace(rect: face.rect, name: face.personName ?? ""))
            } else {
                blurBoxes.append(face.rect)
            }
        }
        guard let out = obscurer.obscure(image, blurring: blurBoxes, style: liveStyle, quality: .live)
        else { return nil }
        return FrameResult(image: out, recognised: recognised, blurBoxes: blurBoxes)
    }

    /// Obscure a preview frame using an ALREADY-DECIDED set of blur boxes, WITHOUT running detection
    /// (the live-detection throttle, build-417 fix). The viewfinder runs the heavy detect -> embed ->
    /// match pass only at the throttled cadence; between those passes it displays new preview frames
    /// obscured with the LAST pass's `blurBoxes` via this method. It uses the SAME `obscurer` instance as
    /// `process`, so the blur is pixel-identical to a freshly-detected frame's — the only difference is
    /// that the box SET is up to one detection-interval stale, which is acceptable for the live preview
    /// (the saved photo always re-detects at full fidelity at the shutter). Fail-closed: a nil obscure
    /// result propagates nil (the caller shows nothing rather than a clear frame). When `boxes` is empty
    /// the obscurer returns the frame unchanged (a cheap passthrough — no GPU composite), which is why
    /// throttling matters most when strangers are actually in frame.
    func obscureOnly(_ image: CGImage, blurring boxes: [CGRect]) -> CGImage? {
        obscurer.obscure(image, blurring: boxes, style: liveStyle, quality: .live)
    }
}
