import CoreGraphics
import Dispatch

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
                overlap: Double = 0.2,
                iouThreshold: Double = RecognitionKitConstants.defaultIoUMergeThreshold,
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

        // Precompute the tile rects in the SAME (gy, gx) order the serial loop used. With the default
        // 5x5 grid this is 25 tile passes plus the full-image pass — 26 Vision detections that used to
        // run one after another and dominated every capture. They are mutually independent (FaceDetector
        // is stateless — a fresh VNImageRequestHandler per call), so they run CONCURRENTLY below. Each
        // pass writes ONLY its own preallocated slot, so completion order is irrelevant; the candidate
        // list is then reassembled in the exact serial order (full first, then tiles in (gy, gx) order)
        // so the input to NMS is byte-identical to the serial version and recall cannot change.
        let tileW = w / CGFloat(grid), tileH = h / CGFloat(grid)
        let padX = tileW * overlap, padY = tileH * overlap
        var tiles: [CGRect] = []
        tiles.reserveCapacity(grid * grid)
        for gy in 0..<grid {
            for gx in 0..<grid {
                tiles.append(CGRect(x: CGFloat(gx) * tileW - padX,
                                    y: CGFloat(gy) * tileH - padY,
                                    width: tileW + 2 * padX,
                                    height: tileH + 2 * padY)
                    .integral.intersection(full))
            }
        }

        // Slot 0 is the full-image pass; its throw is fail-closed for the whole detector (captured and
        // rethrown after the barrier, exactly as the serial `try` propagated). Slots 1... are the tiles,
        // fail-soft (try?) as before. The full-image pass's error is written into its OWN preallocated
        // slot (`errorSlots[0]`) rather than a shared `var`: a write to a disjoint array element is not a
        // captured-mutable-`var` capture, so Swift 6 strict concurrency accepts it. The error is read out
        // of the slot only after the concurrentPerform barrier (which establishes happens-before), exactly
        // as the serial `try` propagated — behaviour is identical (#333).
        let slotCount = tiles.count + 1
        var slots = Array<[FaceBox]>(repeating: [], count: slotCount)
        var errorSlots = Array<Error?>(repeating: nil, count: slotCount)

        slots.withUnsafeMutableBufferPointer { slotBuf in
            errorSlots.withUnsafeMutableBufferPointer { errBuf in
                DispatchQueue.concurrentPerform(iterations: slotCount) { i in
                    if i == 0 {
                        do { slotBuf[0] = try detector.detectFaces(in: image) }
                        catch { errBuf[0] = error }
                        return
                    }
                    let tile = tiles[i - 1]
                    guard !tile.isEmpty, let crop = image.cropping(to: tile) else { return }
                    let minFacePx = min(tile.width, tile.height) * minFaceRatioInTile
                    // A tile that is too small for Vision to process is skipped rather than propagated;
                    // the full-image pass already covers the content.
                    let boxes = (try? detector.detectFaces(in: crop)) ?? []
                    var out: [FaceBox] = []
                    for b in boxes {
                        // Reject boxes that are too small relative to the tile — these are
                        // almost always false positives from low-context edge crops.
                        guard b.rect.width >= minFacePx else { continue }
                        // Tile-local pixel coords -> full-image coords.
                        let r = b.rect.offsetBy(dx: tile.minX, dy: tile.minY)
                        out.append(FaceBox(rect: r, yaw: b.yaw, pitch: b.pitch, roll: b.roll))
                    }
                    slotBuf[i] = out
                }
            }
        }

        if let e = errorSlots[0] { throw e }   // full-image pass failed -> fail closed, exactly as serial

        var all = slots[0]
        for k in 1..<slotCount { all.append(contentsOf: slots[k]) }
        return BoxMerging.nonMaxSuppress(all, iouThreshold: iouThreshold)
    }
}
