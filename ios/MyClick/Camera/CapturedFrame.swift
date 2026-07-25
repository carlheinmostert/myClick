// MyClick/Camera/CapturedFrame.swift
import CoreGraphics
import CoreImage
import ImageIO
import os
import UIKit

/// COMPRESSED-HOLD CAPTURE WRAPPER (rapid-fire burst MEMORY crash fix).
///
/// THE PROBLEM IT SOLVES. `AVCapturePhotoOutput` hands us a finished still, and the proven path used to
/// decode it to a full-resolution 12MP `CGImage` (~36-48MB) the INSTANT it was grabbed — then held that
/// decoded image all the way through the waiting line ahead of the obscure stage. Capture is upstream of the
/// burst-backpressure permit gate and can't be throttled (every press mints one shot), so under rapid fire
/// those decoded originals STACK in the tray's `.processing` placeholders + the suspended `processCapture`
/// tasks: 9 waiting shots ~= 0.5GB before the obscure working set is even added, peaking near Jetsam.
///
/// THE INSIGHT. The output already hands us the COMPRESSED original — `AVCapturePhoto.fileDataRepresentation()`
/// (a ~3-5MB JPEG/HEIC) — BEFORE any decode. So we HOLD the compressed bytes (plus the upright orientation the
/// decode needs) and decode to a `CGImage` only at obscure-time (and again if review re-decodes), freeing the
/// `CGImage` the moment the consumer is done. Each waiting shot shrinks ~10x; the waiting line holds ~5MB
/// blobs, not ~48MB decodes. This is privacy-IDENTICAL: the bytes live ONLY in RAM, are never written to disk
/// (the Mode A "no recoverable cleartext original ever persists on disk" guarantee is untouched), and the
/// decoded pixels and obscure fidelity are byte-for-byte what the old eager-decode produced.
///
/// OPTIONAL DEPTH PAYLOAD (Mode A depth-guided DoF): when `AVDepthData` was available at shutter, the capture
/// path attaches a sealed-ready `CaptureDepthMap.encode()` blob here (still RAM-only until pocket seal). Nil
/// for SimRig, Mode B, and devices/formats without depth — fail closed to segmentation DoF.
///
/// TWO BACKINGS, one decode contract:
///  - `.compressed(data:orientation:depthPayload:)` — the real capture path.
///  - `.seeded(cgImage:depthPayload:)` — the camera-less SimRig path.
///
/// Value type so it copies cheaply (Swift `Data` is copy-on-write; a `CGImage` is a refcounted handle) — the
/// wrapper itself adds no per-copy pixel cost.
enum CapturedFrame {
    /// The real capture: the output's compressed bytes + the upright orientation to apply when decoding.
    case compressed(data: Data, orientation: CGImagePropertyOrientation, depthPayload: Data?)
    /// The SimRig seed: a ready-made device-shaped `CGImage` with no compressed backing.
    case seeded(cgImage: CGImage, depthPayload: Data?)

    /// Optional Mode A capture-depth envelope (`CaptureDepthMap.encode()`), or nil.
    var depthPayload: Data? {
        switch self {
        case let .compressed(_, _, depthPayload), let .seeded(_, depthPayload):
            return depthPayload
        }
    }

    /// Decode to a full-resolution, upright `CGImage`. For `.compressed` this re-decodes the held bytes and
    /// applies the upright orientation — so the caller should call it ONCE where the original is actually
    /// needed (the obscure pass; a re-review re-decode; the pocket encrypt) and let the returned image free as
    /// soon as that consumer is done, never holding it across the waiting line. For `.seeded` it returns the
    /// seeded image directly (no decode). Returns nil only if the bytes cannot be decoded (a corrupt/empty
    /// representation) — the caller surfaces that the same fail-closed way a nil capture already takes.
    func decode() -> CGImage? {
        switch self {
        case let .seeded(cgImage, _):
            return cgImage
        case let .compressed(data, orientation, _):
            guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
                CapturedFrame.log.error(
                    "decode failed: CGImageSourceCreateWithData returned nil (corrupt/empty representation, \(data.count, privacy: .public) bytes)")
                return nil
            }
            guard let base = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                CapturedFrame.log.error(
                    "decode failed: CGImageSourceCreateImageAtIndex(0) returned nil (source had no decodable image, \(data.count, privacy: .public) bytes)")
                return nil
            }
            // Apply the upright orientation exactly as the old eager decode did via `.oriented(...)`. The
            // orientation was computed on the camera preview queue at capture time (where `videoInput`/
            // `position` are race-free) and frozen into this value, so the decode is deterministic and needs
            // no live camera state.
            let ci = CIImage(cgImage: base).oriented(orientation)
            guard let out = CapturedFrame.decodeContext.createCGImage(ci, from: ci.extent) else {
                CapturedFrame.log.error(
                    "decode failed: CIContext.createCGImage returned nil (could not render decoded frame, \(data.count, privacy: .public) bytes)")
                return nil
            }
            return out
        }
    }

    /// A CHEAP, small proxy `CGImage` for sizing the review-tray `.processing` PLACEHOLDER without holding the
    /// full-res decode. The placeholder is never rendered (the tray only renders a `.ready` item's obscured
    /// image — fail-closed), so it needs the original only to report dimensions; a downscaled thumbnail carries
    /// the correct aspect/proportions at a few tens of KB instead of ~48MB. For `.seeded` the image is already
    /// in hand and is returned directly (the rig is not memory-bound). Returns nil only if decode/downscale
    /// fails, in which case the caller passes a tiny stand-in (sizing falls back defensively to `.zero`).
    func placeholderProxy() -> CGImage? {
        switch self {
        case let .seeded(cgImage, _):
            return cgImage
        case let .compressed(data, orientation, _):
            // Decode ONLY a thumbnail straight from the compressed source — `CGImageSourceCreateThumbnailAtIndex`
            // never materialises the full 12MP image, so a rapid burst of placeholders cannot transiently spike
            // memory ahead of the permit gate (a full decode here, even discarded right after, would stack under
            // overlapping `processCapture` tasks). Apply the same upright orientation `decode()` uses so the
            // placeholder's aspect matches the final card.
            guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: CapturedFrame.proxyMaxDimension,
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            let ci = CIImage(cgImage: thumb).oriented(orientation)
            return CapturedFrame.decodeContext.createCGImage(ci, from: ci.extent)
        }
    }

    /// The longest-side pixel cap for the placeholder proxy. Small enough to be a few tens of KB (the
    /// placeholder is never shown), large enough to keep the capture's aspect ratio exact for any sizing read.
    private static let proxyMaxDimension = 256

    /// A dedicated `CIContext` for the on-demand capture decode, separate from the preview / capture-decode
    /// contexts in `CameraSession` so an obscure-time re-decode never serialises against a live preview frame
    /// at CoreImage's per-context render lock. One shared instance (context creation is the expensive part).
    // `cacheIntermediates: false` (burst CoreImage leak fix): this context decodes one 12 MP still per capture
    // and never reuses intermediates between decodes, so CoreImage's default intermediate cache only
    // ACCUMULATES (~50 MB per capture). The on-device VM breakdown named "CoreImage" as the ~2 GB that stayed
    // stuck after a burst even with every photo deleted — the capture-path contexts caching renders. Disabling
    // the intermediate cache stops the pile-up at the source for one-shot decodes (nothing to reuse anyway).
    private static let decodeContext = CIContext(options: [.cacheIntermediates: false])

    /// Diagnostic channel for decode failures. `decode()` stays fail-closed (returns nil on a corrupt/empty
    /// representation, exactly as before); this only records WHY the nil happened so a silent decode miss in the
    /// field is observable. No image bytes are logged — only the failure reason and the compressed byte count.
    private static let log = Logger(subsystem: "camera.myclick", category: "CapturedFrame")

}
