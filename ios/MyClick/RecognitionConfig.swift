import Foundation
import RecognitionKit

/// Spike-wide recognition + obscure tuning, gathered in one place so the values are auditable
/// together rather than scattered across the obscurer files.
///
/// The match threshold was calibrated on real faces: same-person cosine ~0.38 (one template),
/// stranger ~0.10. 0.30 sits comfortably between, above strangers and below same-person
/// (multi-template enrolment lifts same-person further). Tune on device.
///
/// The obscure tuning is shared by all three obscurers (`FaceObscurer`, `EllipseObscurer`,
/// `SegmentationObscurer`) — they read these from the injected config rather than each declaring
/// its own copy. Per-strategy geometry that genuinely differs (ellipse vs head-region expansion)
/// stays on the individual obscurers; only the values that are identical across strategies live here.
struct RecognitionConfig {
    /// Cosine-similarity cut-off for "this is a recognised face". Above strangers, below same-person.
    /// Derived from `Matcher.defaultThreshold` so RecognitionKit is the single source of truth for the
    /// threshold — the app, the on-device matcher, and the test-bench sweep all read one number.
    var matchThreshold: Double = Matcher.defaultThreshold

    /// Minimum detected-face width as a fraction of a tile's shorter side, for the still path's tiled
    /// detector (`TiledFaceDetector`). Lower recovers smaller frontal faces (issue #130 / closing #51);
    /// too low admits edge-crop false positives. Sourced from RecognitionKit's
    /// `TiledFaceDetector.defaultMinFaceRatioInTile` so the detector default is the single source of
    /// truth, and exposed as a dev-only Settings slider (`AppSettings.minFaceRatioOverride`) for
    /// on-device tuning, mirroring the match-threshold slider (#104).
    var minFaceRatioInTile: Double = TiledFaceDetector.defaultMinFaceRatioInTile

    /// Whether the still path unions in the YuNet secondary detector (profile / yaw-turned faces Vision
    /// misses — issue #130). DEFAULT OFF: YuNet is now functionally correct (the conversion + decode bugs
    /// are fixed) but it earns no measured recall on the current bench and can over-blur non-face subjects
    /// (e.g. a pet), so it ships behind a switch until validated on profile-heavy footage. Production reads
    /// this `false`; developer builds expose a live Settings > Developer toggle
    /// (`AppSettings.yuNetSecondaryEnabled`) so the lift can be debugged interactively, mirroring the
    /// match-threshold (#104) and min-face-in-tile (#130) sliders. Flip this default (and drop the gate)
    /// once the profile-face benefit is demonstrated. Live/viewfinder is unaffected either way — the engine
    /// only consults secondary detectors in `recognizeStill`.
    var secondaryDetectorEnabled: Bool = false

    /// Gaussian blur radius as a fraction of face-box width. Full-resolution faces can be 400+ px
    /// wide; a fixed radius would be visibly insufficient, so the blur scales with face width.
    var blurScale: Double = 0.6
    /// Floor for the scaled blur radius so small faces are still genuinely obscured.
    var minBlurRadius: Double = 8
    /// Feather radius as a fraction of box width (soft mask edge) for the feathered obscurers.
    var ellipseFeatherScale: Double = 0.12
    /// Floor for the feather radius so small faces keep a soft edge.
    var minEllipseFeather: Double = 3
    /// Hard cap on the feather radius as a fraction of box width. The feather ramp lives entirely
    /// *outside* the face (the opaque core is grown outward by the feather radius before blurring),
    /// so the cap stops a large feather from pushing the soft edge so far it veils unrelated content
    /// — it can never eat inward into the face. Keeps the outward-only feather bounded.
    var maxFeatherScale: Double = 0.35
    /// After the outward feather, the mask is re-thresholded so every pixel at or above this alpha
    /// snaps to fully opaque (1.0). This keeps the obscured core a hard 1.0 — no translucent ring
    /// over identifying features — and confines the soft ramp to the grown margin outside the face.
    /// A face pixel can only leak if its mask alpha drops below 1.0; the threshold guarantees it does
    /// not within the original (un-grown) head region. Fail-closed: lower = more opaque coverage.
    var maskOpaqueThreshold: Double = 0.5

    /// The single shared tuning used everywhere unless a call site overrides it.
    static let `default` = RecognitionConfig()
}
