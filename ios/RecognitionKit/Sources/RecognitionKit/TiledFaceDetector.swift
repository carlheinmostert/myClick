import CoreGraphics

/// Recall-maximising detector for the (non-real-time) capture path: runs the base detector on
/// the full image AND on overlapping tiles, so small faces are large enough in some tile to be
/// found, then merges all detections. NOT for the live viewfinder (too slow).
public struct TiledFaceDetector {
    private let detector: FaceDetector
    private let grid: Int
    private let overlap: Double
    private let iouThreshold: Double
    /// Minimum ratio of face-box width to tile shorter-side required to accept a tile detection.
    /// Filters spurious detections that are implausibly small even within their own tile.
    private let minFaceRatioInTile: Double

    public init(detector: FaceDetector = FaceDetector(), grid: Int = 3,
                overlap: Double = 0.2, iouThreshold: Double = 0.4,
                minFaceRatioInTile: Double = 0.15) {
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
                    guard b.rect.width >= minFacePx, b.rect.height >= minFacePx else { continue }
                    // Tile-local pixel coords -> full-image coords.
                    let r = b.rect.offsetBy(dx: tile.minX, dy: tile.minY)
                    all.append(FaceBox(rect: r, yaw: b.yaw, pitch: b.pitch, roll: b.roll))
                }
            }
        }
        return BoxMerging.nonMaxSuppress(all, iouThreshold: iouThreshold)
    }
}
