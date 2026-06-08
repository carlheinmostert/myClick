import CoreGraphics

/// Injection seam for the recall-maximising tiled detector that drives the still (capture) path's
/// first pass. `TiledFaceDetector` (Vision, full + overlapping tiles) is the only conformer today;
/// the seam exists so the still pipeline's fail-closed contract can be exercised with a test double
/// (e.g. a detector that throws) WITHOUT a real Vision/hardware run. Mirrors `FaceDetecting`'s shape
/// but is a distinct role: this is the load-bearing first pass whose throw fails the whole still
/// (fail-closed), whereas `FaceDetecting` covers the fail-soft secondary/dual-engine union.
/// Conformers return [] for a genuine no-face image and throw only on a real failure.
public protocol TiledFaceDetecting {
    func detectFaces(in image: CGImage) throws -> [FaceBox]
}

/// Recall-maximising detector for the (non-real-time) capture path: runs the base detector on
/// the full image AND on overlapping tiles, so small faces are large enough in some tile to be
/// found, then merges all detections. NOT for the live viewfinder (too slow).
public struct TiledFaceDetector: TiledFaceDetecting {
    private let detector: FaceDetector
    private let grid: Int
    private let overlap: Double
    private let iouThreshold: Double
    /// Minimum ratio of face-box width to tile shorter-side required to accept a tile detection.
    /// Filters spurious detections that are implausibly small even within their own tile.
    private let minFaceRatioInTile: Double

    /// Default tile grid. Raised 3 -> 5 (issue #130 / closing #51): a denser grid makes each tile
    /// smaller, so small frontal faces are proportionally larger inside a tile and Vision locks them
    /// (case 8 / `IMG_2008` went 2 -> 5 detections on the bench). Each extra tile is one more crop pass.
    public static let defaultGrid: Int = 5
    /// Default minimum face-box width as a fraction of the tile's shorter side. Lowered 0.15 -> 0.06
    /// (issue #130 / closing #51): the old floor rejected the small frontal faces the denser grid now
    /// surfaces. Lower = keeps smaller in-tile detections (more recall); too low admits edge-crop
    /// false positives. Exposed through `RecognitionConfig` + a dev-only Settings slider for on-device
    /// tuning. Profile / yaw-turned faces are a SEPARATE root cause Vision can't detect at any floor —
    /// this knob does not address those; they need a different detector entirely.
    public static let defaultMinFaceRatioInTile: Double = 0.06

    public init(detector: FaceDetector = FaceDetector(), grid: Int = TiledFaceDetector.defaultGrid,
                overlap: Double = 0.2, iouThreshold: Double = 0.4,
                minFaceRatioInTile: Double = TiledFaceDetector.defaultMinFaceRatioInTile) {
        self.detector = detector
        self.grid = max(1, grid)
        self.overlap = overlap
        self.iouThreshold = iouThreshold
        self.minFaceRatioInTile = minFaceRatioInTile
    }

    public func detectFaces(in image: CGImage) throws -> [FaceBox] {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let full = CGRect(x: 0, y: 0, width: w, height: h)

        var all = try detector.detectFaces(in: image)   // full-image pass

        let tileW = w / CGFloat(grid), tileH = h / CGFloat(grid)
        let padX = tileW * overlap, padY = tileH * overlap
        for gy in 0..<grid {
            for gx in 0..<grid {
                let tile = CGRect(x: CGFloat(gx) * tileW - padX,
                                  y: CGFloat(gy) * tileH - padY,
                                  width: tileW + 2 * padX,
                                  height: tileH + 2 * padY)
                    .integral.intersection(full)
                guard !tile.isEmpty, let crop = image.cropping(to: tile) else { continue }
                let minFacePx = min(tile.width, tile.height) * minFaceRatioInTile
                // A tile that is too small for Vision to process is skipped rather than propagated;
                // the full-image pass already covers the content.
                let boxes = (try? detector.detectFaces(in: crop)) ?? []
                for b in boxes {
                    // Reject boxes that are too small relative to the tile — these are
                    // almost always false positives from low-context edge crops.
                    guard b.rect.width >= minFacePx else { continue }
                    // Tile-local pixel coords -> full-image coords.
                    let r = b.rect.offsetBy(dx: tile.minX, dy: tile.minY)
                    all.append(FaceBox(rect: r, yaw: b.yaw, pitch: b.pitch, roll: b.roll))
                }
            }
        }
        return BoxMerging.nonMaxSuppress(all, iouThreshold: iouThreshold)
    }
}
