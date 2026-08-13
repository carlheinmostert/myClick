// MyClick/Viewfinder/CaptureFormatSettings.swift
//
// Camera Format settings contract (workline AR) — aspect + quality per capture mode.
// UI chrome and the (pipeline-owned) AVCaptureSession reconfiguration both read this
// type. Persistence keys match docs/design/camera-format/camera-format.md.

import Combine
import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Viewfinder framing aspects. Saved still/movie is a tight center crop; preview chrome
/// is always full viewfinder width in portrait (letterbox top/bottom only) — see
/// `CaptureAspectMaskGeometry.presentation`.
enum CaptureAspectRatio: String, CaseIterable, Equatable, Codable, Sendable {
    case fourByThree = "4:3"
    case sixteenByNine = "16:9"
    case oneByOne = "1:1"

    var displayLabel: String { rawValue }

    /// Landscape-canonical width/height (4/3, 16/9, 1). Prefer `widthOverHeight(fitting:)`
    /// for crop / mask / face-marker math so portrait buffers get an upright frame.
    var widthOverHeight: CGFloat {
        widthOverHeight(fitting: CGSize(width: 4, height: 3))
    }

    /// Width / height of the active capture frame inside `size`.
    /// - Landscape (`width ≥ height`): 4:3 → 4/3, 16:9 → 16/9, 1:1 → 1
    /// - Portrait (`height > width`): 4:3 → 3/4, 16:9 → 9/16, 1:1 → 1
    ///   (flip the ratio with orientation — upright tall frame; export may side-crop
    ///   a 3:4 sensor, but preview presentation stays full-width / letterbox-only).
    func widthOverHeight(fitting size: CGSize) -> CGFloat {
        let isPortrait = size.height > size.width
        switch self {
        case .fourByThree:
            return isPortrait ? 3.0 / 4.0 : 4.0 / 3.0
        case .sixteenByNine:
            return isPortrait ? 9.0 / 16.0 : 16.0 / 9.0
        case .oneByOne:
            return 1.0
        }
    }
}

/// Pixel-space center crop for Format exports. Applied to upright stills (after ADR-0002
/// orientation) and to upright-baked movie frames so still + movie share one framing.
enum CaptureAspectCrop {
    /// Axis-aligned center crop rect inside `size` for `aspect`. Integral, clamped, never empty
    /// when `size` is positive. Matches `CaptureAspectMaskGeometry.activeFrame` for the same inputs.
    static func centerCropRect(in size: CGSize, aspect: CaptureAspectRatio) -> CGRect {
        let frame = CaptureAspectMaskGeometry.activeFrame(
            in: CGRect(origin: .zero, size: size),
            aspect: aspect.widthOverHeight(fitting: size))
        // CGImage.cropping uses top-left integer pixels; snap inward so we never read past edges.
        let x = max(0, floor(frame.minX))
        let y = max(0, floor(frame.minY))
        let maxW = max(0, size.width - x)
        let maxH = max(0, size.height - y)
        let w = min(maxW, ceil(frame.width))
        let h = min(maxH, ceil(frame.height))
        return CGRect(x: x, y: y, width: max(1, w), height: max(1, h))
    }

    /// True when the crop would leave the full image (within 1 px).
    static func isIdentity(size: CGSize, aspect: CaptureAspectRatio) -> Bool {
        guard size.width > 0, size.height > 0 else { return true }
        let r = centerCropRect(in: size, aspect: aspect)
        return abs(r.width - size.width) < 1.5 && abs(r.height - size.height) < 1.5
            && abs(r.minX) < 1.5 && abs(r.minY) < 1.5
    }

    /// Center-crop an upright `CGImage`. Returns the original when the crop is identity; nil only if
    /// CoreGraphics refuses the crop (degenerate).
    static func crop(_ image: CGImage, to aspect: CaptureAspectRatio) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        if isIdentity(size: size, aspect: aspect) { return image }
        let rect = centerCropRect(in: size, aspect: aspect)
        return image.cropping(to: rect)
    }

    /// Center-crop an upright `CIImage` (extent-origin may be non-zero). Output is translated to
    /// origin zero so writers can size from `extent`.
    static func crop(_ image: CIImage, to aspect: CaptureAspectRatio) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let local = centerCropRect(in: extent.size, aspect: aspect)
            .offsetBy(dx: extent.minX, dy: extent.minY)
        let cropped = image.cropped(to: local)
        if cropped.extent.origin == .zero { return cropped }
        return cropped.transformed(by: CGAffineTransform(
            translationX: -cropped.extent.minX, y: -cropped.extent.minY))
    }

    /// Fit `size` inside a quality ceiling (long/short edge), preserving aspect; even-floor for H.264.
    static func fittedEvenDimensions(size: CGSize, maxLongEdge: Int, maxShortEdge: Int)
        -> (width: Int, height: Int) {
        let w = max(1, Int(size.width.rounded(.down)))
        let h = max(1, Int(size.height.rounded(.down)))
        let longEdge = max(w, h)
        let shortEdge = min(w, h)
        if longEdge <= maxLongEdge, shortEdge <= maxShortEdge {
            return (evenFloor(w), evenFloor(h))
        }
        let scale = min(Double(maxLongEdge) / Double(longEdge),
                        Double(maxShortEdge) / Double(shortEdge))
        return (evenFloor(Int((Double(w) * scale).rounded(.down))),
                evenFloor(Int((Double(h) * scale).rounded(.down))))
    }

    private static func evenFloor(_ n: Int) -> Int { max(2, n - (n % 2)) }
}

/// WHERE A CAPTURED CLIP'S UPRIGHT + CROP + QUALITY-SCALE LIVE — a sealed record of the geometry the RENDER pass
/// owes the movie, rather than work the capture pass already did.
///
/// WHY IT EXISTS. The capture recorder used to run the whole CoreImage pass on EVERY frame in real time: orient
/// upright, centre-crop to the photographer's aspect, scale to the quality ceiling, render into a fresh pixel
/// buffer, append through a pixel-buffer adaptor. That does not fit a 33 ms frame budget — the hardware delivered
/// about 30 fps and only about 22 fps reached the file, every loss stamped `FrameWasLate`. None of that work is
/// needed until develop time, and the render pass already decodes and re-encodes every frame to obscure faces, so
/// it can do the same three operations inside a pass it was paying for anyway. The scratch original is now written
/// untouched and this value rides beside it in the pocket sidecar.
///
/// ORIENTATION TRAVELS TWICE AND THIS IS THE AUTHORITY. The scratch movie also carries
/// `CameraSession.recordingTransform(for:)` on its writer input, so the file is self-describing to any player that
/// opens it. The render must NOT read that back: a display transform expresses ROTATION only — never the crop, and
/// never the quality downscale — and splitting one geometry across two carriers is how a 90-degree bug is born.
/// One record, read once.
enum CaptureGeometry: Equatable, Sendable {
    /// The sealed original is RAW sensor pixels. The render applies, in this order:
    /// `.oriented(upright)` -> `CaptureAspectCrop.crop(_:to:)` -> scale to `fittedEvenDimensions`.
    case deferred(upright: CGImagePropertyOrientation,
                  aspect: CaptureAspectRatio,
                  maxLongEdge: Int,
                  maxShortEdge: Int)

    /// The movie is ALREADY in its final geometry: upright, crop and scale are in its pixels, and whatever display
    /// transform it carries is the whole of the rest. THREE things are this, and none of them is a fallback —
    /// a clip captured before the deferral (stamped by the one-time migration in `EncryptedPocketStore.reconcile`),
    /// an already-rendered movie fed back through the render (the Stream recipient re-mask), and every synthetic
    /// identity-transform movie the tests build.
    case legacyPreBaked
}

extension CaptureGeometry {
    /// The upright, cropped, quality-fitted PIXEL SIZE a source frame of `sourceSize` renders to — the render
    /// writer's output dimensions, and the space the Pass-1 timeline's boxes therefore live in. Nil for
    /// `.legacyPreBaked`, whose source size is already the answer.
    ///
    /// IT MUST AGREE WITH `prepare(_:)` TO THE PIXEL, AND NOTHING WILL TELL YOU IF IT DOES NOT. The render writer
    /// is configured from this and then fed frames from that — and Pass 2 renders each frame into a pool buffer
    /// of the WRITER's size, which SCALES it. Measured, not assumed: forcing the two apart produces a silently
    /// squashed movie, not a rejected append and not an error. So both come from the same two calls
    /// (`CaptureAspectCrop.centerCropRect` then `fittedEvenDimensions`) and neither may be re-derived
    /// independently; `CaptureGeometryTests` pins them equal.
    func renderedSize(forSourceSize sourceSize: CGSize) -> (width: Int, height: Int)? {
        guard case let .deferred(upright, aspect, maxLongEdge, maxShortEdge) = self else { return nil }
        let uprightSize = Self.uprightSize(sourceSize, orientation: upright)
        // `CaptureAspectCrop.crop(_ image: CIImage, …)` always takes `centerCropRect` — unlike its CGImage
        // sibling it has no identity short-circuit — so mirroring that one call is exact.
        let cropped = CaptureAspectCrop.centerCropRect(in: uprightSize, aspect: aspect).size
        return CaptureAspectCrop.fittedEvenDimensions(size: cropped,
                                                      maxLongEdge: maxLongEdge,
                                                      maxShortEdge: maxShortEdge)
    }

    /// Apply the geometry to one decoded frame, returning the prepared image and the EXACT integral bounds to
    /// rasterise it from. A no-op pair for `.legacyPreBaked`.
    ///
    /// This is the pass that used to run on the camera's sample-buffer queue (the recorder's `append` +
    /// `makePixelBuffer`), moved verbatim: same orientation call, same crop call, same non-uniform scale onto the
    /// same integral target rect. Verbatim is the point — every frame entering Pass 1, Pass 2, the timeline and
    /// the poster has to frame identically to what capture used to bake, or the whole change is a silent
    /// re-framing of everybody's footage.
    func prepare(_ image: CIImage) -> (image: CIImage, bounds: CGRect) {
        guard case let .deferred(upright, aspect, maxLongEdge, maxShortEdge) = self else {
            return (image, image.extent)
        }
        let cropped = CaptureAspectCrop.crop(image.oriented(upright), to: aspect)
        let fitted = CaptureAspectCrop.fittedEvenDimensions(size: cropped.extent.size,
                                                            maxLongEdge: maxLongEdge,
                                                            maxShortEdge: maxShortEdge)
        let bounds = CGRect(x: 0, y: 0, width: fitted.width, height: fitted.height)
        guard cropped.extent.width > 0, cropped.extent.height > 0 else { return (cropped, bounds) }
        let scaled = cropped.transformed(by: CGAffineTransform(
            scaleX: bounds.width / cropped.extent.width,
            y: bounds.height / cropped.extent.height))
        return (scaled, bounds)
    }

    /// The extent `CIImage.oriented(_:)` leaves behind: the four quarter-turns transpose the axes, the four
    /// mirrors alone do not. Capture never produces a mirrored value (`CameraOrientationTests` pins that), but
    /// the transposing mirrors are grouped with their rotations here so a future caller cannot get a half-answer.
    private static func uprightSize(_ size: CGSize, orientation: CGImagePropertyOrientation) -> CGSize {
        switch orientation {
        case .left, .right, .leftMirrored, .rightMirrored:
            return CGSize(width: size.height, height: size.width)
        default:
            return size
        }
    }
}

/// ON-DISK SHAPE, written by hand rather than synthesised. The sidecar is ours and encrypted, but it is also
/// long-lived, so the discriminator is an explicit `kind` string (the same idiom `mode` / `styleToken` / `dofTier`
/// already use on `PocketRecord`) instead of the synthesised enum encoding, whose key is the Swift case name and
/// therefore renames with it. An unknown `kind`, or an orientation raw value outside the enum, THROWS — a
/// geometry we cannot read is not a geometry we may guess at.
extension CaptureGeometry: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, uprightOrientation, aspect, maxLongEdge, maxShortEdge
    }

    private enum Kind: String, Codable {
        case deferred
        case legacyPreBaked
    }

    /// THE EIGHT DECLARED EXIF ORIENTATIONS, LISTED OUT — because `CGImagePropertyOrientation(rawValue:)` cannot
    /// reject anything. It is an imported NON-EXHAUSTIVE C enum, so its failable initialiser accepts any `UInt32`
    /// and hands back a value with no matching case; measured, not assumed (`rawValue: 99` comes back non-nil).
    /// The obvious `guard let upright = CGImagePropertyOrientation(rawValue: raw)` is therefore DEAD CODE, and a
    /// corrupt sidecar would decode to a nonsense orientation that `prepare` would quietly treat as upright —
    /// a clip rendered sideways with nothing anywhere saying so. Membership is the only check that rejects.
    private static let knownOrientations: Set<UInt32> = Set(
        [CGImagePropertyOrientation.up, .upMirrored, .down, .downMirrored,
         .left, .leftMirrored, .right, .rightMirrored].map(\.rawValue))

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .legacyPreBaked:
            self = .legacyPreBaked
        case .deferred:
            let raw = try container.decode(UInt32.self, forKey: .uprightOrientation)
            guard Self.knownOrientations.contains(raw),
                  let upright = CGImagePropertyOrientation(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .uprightOrientation, in: container,
                    debugDescription: "unknown CGImagePropertyOrientation raw value \(raw)")
            }
            self = .deferred(upright: upright,
                             aspect: try container.decode(CaptureAspectRatio.self, forKey: .aspect),
                             maxLongEdge: try container.decode(Int.self, forKey: .maxLongEdge),
                             maxShortEdge: try container.decode(Int.self, forKey: .maxShortEdge))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .legacyPreBaked:
            try container.encode(Kind.legacyPreBaked, forKey: .kind)
        case let .deferred(upright, aspect, maxLongEdge, maxShortEdge):
            try container.encode(Kind.deferred, forKey: .kind)
            try container.encode(upright.rawValue, forKey: .uprightOrientation)
            try container.encode(aspect, forKey: .aspect)
            try container.encode(maxLongEdge, forKey: .maxLongEdge)
            try container.encode(maxShortEdge, forKey: .maxShortEdge)
        }
    }
}

/// Photo / Live still quality. Bracket copy shows estimated HEIF file size in MB
/// (Standard lower bpp than High — they often share pixel dimensions but differ in
/// `photoQualityPrioritization`).
enum PhotoCaptureQuality: String, CaseIterable, Equatable, Codable, Sendable {
    case standard
    case high

    /// HEIF heuristic bits-per-pixel. Tuned so a ~12 MP still reads ~2.1 MB / ~3.8 MB.
    private static let standardHEIFBitsPerPixel: Double = 1.4
    private static let highHEIFBitsPerPixel: Double = 2.53

    /// Fallback when the session has not yet reported max still dimensions (~12 MP).
    static let defaultEstimatePixelCount: Int = 12_000_000

    /// Estimated on-disk HEIF size in megabytes for `pixelCount` still pixels.
    func estimatedMegabytes(pixelCount: Int) -> Double {
        let pixels = Double(max(1, pixelCount))
        let bpp: Double
        switch self {
        case .standard: bpp = Self.standardHEIFBitsPerPixel
        case .high: bpp = Self.highHEIFBitsPerPixel
        }
        return pixels * bpp / 8.0 / 1_000_000.0
    }

    /// Cloud chip label, e.g. `Standard (~2.1 MB)` / `High (~3.8 MB)`.
    /// Pass the device’s max still pixel count when known; otherwise uses the 12 MP default.
    func cloudLabel(pixelCount: Int? = nil) -> String {
        let count = pixelCount ?? Self.defaultEstimatePixelCount
        let mb = estimatedMegabytes(pixelCount: count)
        let bracket = String(format: "~%.1f MB", mb)
        switch self {
        case .standard:
            return "Standard (" + bracket + ")"
        case .high:
            return "High (" + bracket + ")"
        }
    }
}

/// Video quality presets. Fail loud (disable chip) when a device cannot deliver — never
/// silently downgrade under the same label.
enum VideoCaptureQuality: String, CaseIterable, Equatable, Codable, Sendable {
    case good
    case better
    case best

    var cloudLabel: String {
        switch self {
        case .good: return "Good (1080p30)"
        case .better: return "Better (1080p60)"
        case .best: return "Best (4K30)"
        }
    }

    /// Short-edge pixel target (1080p / 4K).
    var targetHeight: Int {
        switch self {
        case .good, .better: return 1080
        case .best: return 2160
        }
    }

    /// Long-edge pixel target paired with `targetHeight`.
    var targetWidth: Int {
        switch self {
        case .good, .better: return 1920
        case .best: return 3840
        }
    }

    var targetFrameRate: Int {
        switch self {
        case .good, .best: return 30
        case .better: return 60
        }
    }

    /// Fixed under-the-hood Live Photo movie fidelity (not user-facing). Matches Good.
    static let livePhotoMovieDefault: VideoCaptureQuality = .good
}

/// On-device Format memory. Aspect + quality are per-mode; Live Photo reads/writes the
/// photo keys only (no Live movie quality row). Hosts mutate on the main thread (SwiftUI).
final class CaptureFormatSettings: ObservableObject {

    static let photoAspectKey = "format.aspect.photo"
    static let videoAspectKey = "format.aspect.video"
    static let photoQualityKey = "format.quality.photo"
    static let videoQualityKey = "format.quality.video"

    static let defaultPhotoAspect: CaptureAspectRatio = .fourByThree
    static let defaultVideoAspect: CaptureAspectRatio = .sixteenByNine
    static let defaultPhotoQuality: PhotoCaptureQuality = .standard
    static let defaultVideoQuality: VideoCaptureQuality = .good

    private let defaults: UserDefaults

    @Published var photoAspect: CaptureAspectRatio {
        didSet { defaults.set(photoAspect.rawValue, forKey: Self.photoAspectKey) }
    }
    @Published var videoAspect: CaptureAspectRatio {
        didSet { defaults.set(videoAspect.rawValue, forKey: Self.videoAspectKey) }
    }
    @Published var photoQuality: PhotoCaptureQuality {
        didSet { defaults.set(photoQuality.rawValue, forKey: Self.photoQualityKey) }
    }
    @Published var videoQuality: VideoCaptureQuality {
        didSet { defaults.set(videoQuality.rawValue, forKey: Self.videoQualityKey) }
    }

    /// Max still pixel count from the live photo output (width × height). Nil → ~12 MP default estimate.
    var photoQualityPixelCount: Int? = nil

    /// When false, the Better (1080p60) chip is disabled (device cannot deliver). Pipeline fills this.
    @Published var videoBetterAvailable: Bool = true
    /// When false, the Best (4K30) chip is disabled.
    @Published var videoBestAvailable: Bool = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.photoAspect = Self.loadAspect(defaults: defaults, key: Self.photoAspectKey,
                                           fallback: Self.defaultPhotoAspect)
        self.videoAspect = Self.loadAspect(defaults: defaults, key: Self.videoAspectKey,
                                           fallback: Self.defaultVideoAspect)
        self.photoQuality = Self.loadPhotoQuality(defaults: defaults)
        self.videoQuality = Self.loadVideoQuality(defaults: defaults)
    }

    /// Active aspect for the current capture mode. Live uses Photo.
    func aspect(for mode: CaptureMode) -> CaptureAspectRatio {
        switch mode {
        case .photo, .live: return photoAspect
        case .video: return videoAspect
        }
    }

    /// Apply aspect for the mode. Live writes the photo key. No-op when `locked` (recording).
    func setAspect(_ aspect: CaptureAspectRatio, for mode: CaptureMode, locked: Bool) {
        guard !locked else { return }
        switch mode {
        case .photo, .live: photoAspect = aspect
        case .video: videoAspect = aspect
        }
    }

    func setPhotoQuality(_ quality: PhotoCaptureQuality, locked: Bool) {
        guard !locked else { return }
        photoQuality = quality
    }

    func setVideoQuality(_ quality: VideoCaptureQuality, locked: Bool) {
        guard !locked else { return }
        videoQuality = quality
    }

    /// Whether a video quality chip may be selected on this device.
    func isVideoQualityAvailable(_ quality: VideoCaptureQuality) -> Bool {
        switch quality {
        case .good: return true
        case .better: return videoBetterAvailable
        case .best: return videoBestAvailable
        }
    }

    func photoQualityCloudLabel(for quality: PhotoCaptureQuality) -> String {
        quality.cloudLabel(pixelCount: photoQualityPixelCount)
    }

    /// Format is locked while Video is recording (Live auto-clip does not lock Format).
    static func isLocked(captureMode: CaptureMode, isRecordingVideo: Bool) -> Bool {
        captureMode == .video && isRecordingVideo
    }

    /// Sheet hint: mode name, plus " · locked" while recording.
    static func sheetHint(captureMode: CaptureMode, isLocked: Bool) -> String {
        let mode = captureMode.accessibilityName
        return isLocked ? "\(mode) · locked" : mode
    }

    // MARK: - Persistence helpers (testable)

    static func loadAspect(defaults: UserDefaults, key: String,
                           fallback: CaptureAspectRatio) -> CaptureAspectRatio {
        guard let raw = defaults.string(forKey: key),
              let value = CaptureAspectRatio(rawValue: raw) else {
            return fallback
        }
        return value
    }

    static func loadPhotoQuality(defaults: UserDefaults) -> PhotoCaptureQuality {
        guard let raw = defaults.string(forKey: photoQualityKey),
              let value = PhotoCaptureQuality(rawValue: raw) else {
            return defaultPhotoQuality
        }
        return value
    }

    static func loadVideoQuality(defaults: UserDefaults) -> VideoCaptureQuality {
        guard let raw = defaults.string(forKey: videoQualityKey),
              let value = VideoCaptureQuality(rawValue: raw) else {
            return defaultVideoQuality
        }
        return value
    }

    // MARK: - Construction-free readers (camera queue / tests)

    static func storedPhotoAspect(defaults: UserDefaults = .standard) -> CaptureAspectRatio {
        loadAspect(defaults: defaults, key: photoAspectKey, fallback: defaultPhotoAspect)
    }

    static func storedVideoAspect(defaults: UserDefaults = .standard) -> CaptureAspectRatio {
        loadAspect(defaults: defaults, key: videoAspectKey, fallback: defaultVideoAspect)
    }

    static func storedPhotoQuality(defaults: UserDefaults = .standard) -> PhotoCaptureQuality {
        loadPhotoQuality(defaults: defaults)
    }

    static func storedVideoQuality(defaults: UserDefaults = .standard) -> VideoCaptureQuality {
        loadVideoQuality(defaults: defaults)
    }

    /// Aspect for a capture mode without constructing the ObservableObject. Live → photo keys.
    static func storedAspect(for mode: CaptureMode, defaults: UserDefaults = .standard) -> CaptureAspectRatio {
        switch mode {
        case .photo, .live: return storedPhotoAspect(defaults: defaults)
        case .video: return storedVideoAspect(defaults: defaults)
        }
    }
}

// MARK: - Aspect mask geometry (preview-only)

/// Pure crop / mask math for the viewfinder Format masks. Preview chrome is full width
/// in portrait (letterbox top/bottom) — never pillarbox the live preview. Dimmed regions
/// are outside the active aspect frame. Not baked into exports.
enum CaptureAspectMaskGeometry {
    /// Axis-aligned center crop of `container` to `aspect` (width/height).
    /// Portrait containers that are taller than the target → full width + letterbox.
    /// Landscape containers wider than the target → full height + side masks (symmetry).
    static func activeFrame(in container: CGRect, aspect widthOverHeight: CGFloat) -> CGRect {
        guard container.width > 0, container.height > 0, widthOverHeight > 0 else { return container }
        let containerAspect = container.width / container.height
        if containerAspect > widthOverHeight {
            // Container wider than target → full height, mask left/right.
            let height = container.height
            let width = height * widthOverHeight
            let x = container.minX + (container.width - width) / 2
            return CGRect(x: x, y: container.minY, width: width, height: height)
        } else {
            // Container taller than target → full width, mask top/bottom.
            let width = container.width
            let height = width / widthOverHeight
            let y = container.minY + (container.height - height) / 2
            return CGRect(x: container.minX, y: y, width: width, height: height)
        }
    }

    /// Where `imageSize` lands inside `viewSize` under `.scaledToFit` (legacy / no-Format hosts).
    static func fittedImageRect(imageSize: CGSize, in viewSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              viewSize.width > 0, viewSize.height > 0 else {
            return .zero
        }
        let scale = min(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (viewSize.width - w) / 2,
            y: (viewSize.height - h) / 2,
            width: w,
            height: h
        )
    }

    /// Viewfinder presentation: active Format frame fills the viewfinder on the primary
    /// axis (full width in portrait; full height in landscape by symmetry), letterboxing
    /// the other axis. Live image is scaled so the **export crop** maps onto that active
    /// rect (width-fill of the crop — side gutters of unused sensor are not shown).
    static func presentation(imageSize: CGSize, viewSize: CGSize,
                             aspect: CaptureAspectRatio)
        -> (presentedImage: CGRect, active: CGRect) {
        let view = CGRect(origin: .zero, size: viewSize)
        let active = activeFrame(
            in: view,
            aspect: aspect.widthOverHeight(fitting: imageSize))
        let crop = CaptureAspectCrop.centerCropRect(in: imageSize, aspect: aspect)
        guard imageSize.width > 0, imageSize.height > 0,
              crop.width > 0, crop.height > 0,
              active.width > 0, active.height > 0 else {
            let fitted = fittedImageRect(imageSize: imageSize, in: viewSize)
            return (fitted, active)
        }
        let scale = active.width / crop.width
        let presented = CGRect(
            x: active.minX - crop.minX * scale,
            y: active.minY - crop.minY * scale,
            width: imageSize.width * scale,
            height: imageSize.height * scale)
        return (presented, active)
    }

    /// Active Format frame + the presented sensor rect that fills it (export-crop → active).
    /// `fittedImage` is the presented image rect (name kept for preference-key callers).
    static func activeFrame(imageSize: CGSize, viewSize: CGSize,
                            aspect: CaptureAspectRatio) -> (fittedImage: CGRect, active: CGRect) {
        let pair = presentation(imageSize: imageSize, viewSize: viewSize, aspect: aspect)
        return (pair.presentedImage, pair.active)
    }

    /// Map an image-pixel rect into display space under `presentation` (or scaledToFit when
    /// `presentedImage` is nil / empty).
    static func displayRect(forImageRect imageRect: CGRect,
                            imageSize: CGSize,
                            presentedImage: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              presentedImage.width > 0, presentedImage.height > 0 else { return .zero }
        let scale = presentedImage.width / imageSize.width
        return CGRect(
            x: presentedImage.minX + imageRect.minX * scale,
            y: presentedImage.minY + imageRect.minY * scale,
            width: imageRect.width * scale,
            height: imageRect.height * scale)
    }
}

// MARK: - Face markers in the active Format frame

/// Maps live recognition / trust-display face boxes into the active Format aspect.
/// Detection runs on the full sensor; markers must not appear in the masked letterbox /
/// pillarbox as if they were in-frame (fail-closed). Uses the same center-crop geometry as
/// `CaptureAspectCrop` / `CaptureAspectMaskGeometry`.
enum CaptureAspectFaceMarkers {
    /// Minimum intersection size (image pixels) after clip. Smaller leftovers are dropped.
    static let minimumClippedEdge: CGFloat = 0.5

    /// Image-pixel center crop for `aspect` — identical contract to export / mask crop.
    static func activeCrop(imageSize: CGSize, aspect: CaptureAspectRatio) -> CGRect {
        CaptureAspectCrop.centerCropRect(in: imageSize, aspect: aspect)
    }

    /// Clip a full-sensor face rect (image pixels, top-left origin) to the active Format frame.
    /// Returns `nil` when the face does not meaningfully intersect the crop (no marker outside).
    static func clippedFaceRect(_ faceRect: CGRect,
                                imageSize: CGSize,
                                aspect: CaptureAspectRatio) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0,
              faceRect.width > 0, faceRect.height > 0 else { return nil }
        let crop = activeCrop(imageSize: imageSize, aspect: aspect)
        let clipped = faceRect.intersection(crop)
        guard !clipped.isNull,
              clipped.width >= minimumClippedEdge,
              clipped.height >= minimumClippedEdge else {
            return nil
        }
        return clipped
    }

    /// Transform a face box from full-sensor normalized space `[0,1]×[0,1]` (top-left origin)
    /// into active-frame normalized space (same origin, relative to the center crop).
    /// Intersects with the crop first; returns `nil` when nothing remains inside the frame.
    /// `imageSize` orients the aspect ratio (portrait vs landscape); default is landscape-canonical.
    static func normalizedInActiveFrame(_ normalizedFullSensor: CGRect,
                                        aspect: CaptureAspectRatio,
                                        imageSize: CGSize = CGSize(width: 4, height: 3)) -> CGRect? {
        guard normalizedFullSensor.width > 0, normalizedFullSensor.height > 0 else { return nil }
        // Unit sensor in normalized space; ratio is oriented from the real pixel size.
        let unit = CGSize(width: 1, height: 1)
        let crop = CaptureAspectMaskGeometry.activeFrame(
            in: CGRect(origin: .zero, size: unit),
            aspect: aspect.widthOverHeight(fitting: imageSize))
        guard crop.width > 0, crop.height > 0 else { return nil }
        let clipped = normalizedFullSensor.intersection(crop)
        guard !clipped.isNull,
              clipped.width > 0,
              clipped.height > 0 else {
            return nil
        }
        return CGRect(
            x: (clipped.minX - crop.minX) / crop.width,
            y: (clipped.minY - crop.minY) / crop.height,
            width: clipped.width / crop.width,
            height: clipped.height / crop.height
        )
    }

    /// Clip recognised faces to the active aspect in image-pixel space. Faces wholly outside
    /// the crop are dropped; straddling boxes are trimmed to the intersection.
    static func facesInActiveFrame(_ faces: [RecognisedFace],
                                   imageSize: CGSize,
                                   aspect: CaptureAspectRatio) -> [RecognisedFace] {
        faces.compactMap { face in
            guard let rect = clippedFaceRect(face.rect, imageSize: imageSize, aspect: aspect)
            else { return nil }
            return RecognisedFace(rect: rect, name: face.name)
        }
    }
}
