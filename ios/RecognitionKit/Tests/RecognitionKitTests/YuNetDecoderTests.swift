import XCTest
import Foundation
import CoreGraphics
@testable import RecognitionKit

/// Tests the PURE YuNet anchor-decode math (`YuNetDecoder`) — the load-bearing custom logic of the
/// YuNet integration — with NO CoreML runtime. The model conversion was done where CoreML could not be
/// run, so the decode is proven here as arithmetic against hand-computed expectations, not against a
/// live model. Uses a tiny synthetic 2x2 grid so every anchor's expected box/landmarks is computable by
/// hand. (The model-driven `FaceDetecting` behaviour is exercised, where possible, in
/// `YuNetFaceDetectorTests`, which skips when the model/fixtures are absent.)
final class YuNetDecoderTests: XCTestCase {

    // A 2x2 grid at stride 32 -> 4 anchors. Flat row-major index i -> (row: i/2, col: i%2).
    private let stride = 32
    private let cols = 2
    private let rows = 2

    /// Build the four flat head tensors for the 2x2 grid, with one "hot" anchor.
    private func tensors(hot: Int, cls hotCls: Float, obj hotObj: Float,
                         bbox hotBbox: [Float], kps hotKps: [Float])
        -> (cls: [Float], obj: [Float], bbox: [Float], kps: [Float]) {
        let n = rows * cols
        var cls = [Float](repeating: 0, count: n)
        var obj = [Float](repeating: 0, count: n)
        var bbox = [Float](repeating: 0, count: n * 4)
        var kps = [Float](repeating: 0, count: n * 10)
        cls[hot] = hotCls
        obj[hot] = hotObj
        for j in 0..<4 { bbox[hot * 4 + j] = hotBbox[j] }
        for j in 0..<10 { kps[hot * 10 + j] = hotKps[j] }
        return (cls, obj, bbox, kps)
    }

    private func decode(_ t: (cls: [Float], obj: [Float], bbox: [Float], kps: [Float]),
                        scaleX: CGFloat = 1, scaleY: CGFloat = 1,
                        padX: CGFloat = 0, padY: CGFloat = 0,
                        threshold: Double = 0.6) -> [FaceBox] {
        YuNetDecoder.decode(stride: stride, gridCols: cols, gridRows: rows,
                            cls: t.cls, obj: t.obj, bbox: t.bbox, kps: t.kps,
                            scaleX: scaleX, scaleY: scaleY, padX: padX, padY: padY,
                            confidenceThreshold: threshold)
    }

    // MARK: - no-face

    func test_noFace_allLowScores_returnsEmpty() {
        // Every anchor scores sqrt(0.5*0.5)=0.5 < 0.6 threshold -> no boxes.
        let n = rows * cols
        let boxes = YuNetDecoder.decode(stride: stride, gridCols: cols, gridRows: rows,
                                        cls: [Float](repeating: 0.5, count: n),
                                        obj: [Float](repeating: 0.5, count: n),
                                        bbox: [Float](repeating: 0, count: n * 4),
                                        kps: [Float](repeating: 0, count: n * 10),
                                        scaleX: 1, scaleY: 1, padX: 0, padY: 0,
                                        confidenceThreshold: 0.6)
        XCTAssertTrue(boxes.isEmpty, "all sub-threshold anchors must decode to no faces")
    }

    func test_score_isGeometricMean_clsAloneDoesNotPass() {
        // cls high but obj zero -> sqrt(1*0)=0 -> dropped. Proves the confidence is sqrt(cls*obj),
        // not cls alone (an anchor must be confident on BOTH heads).
        let t = tensors(hot: 3, cls: 1.0, obj: 0.0, bbox: [0, 0, 0, 0], kps: [Float](repeating: 0, count: 10))
        XCTAssertTrue(decode(t).isEmpty)
    }

    // MARK: - one obvious face

    func test_oneAnchor_decodesExpectedBoxAndEyes() {
        // Hot anchor i=3 -> (row 1, col 1). bbox deltas all 0:
        //   cx=(1+0)*32=32, cy=32, w=exp(0)*32=32, h=32 -> rect (16,16,32,32).
        // kps point0 (right eye) delta (0,0) -> (32,32); point1 (left eye) delta (0.5,0) -> (48,32).
        // FaceBox.leftEye is the IMAGE-LEFT eye: point0 (x=32) < point1 (x=48), so leftEye=point0.
        let kps: [Float] = [0, 0, 0.5, 0, 0, 0, 0, 0, 0, 0]
        let t = tensors(hot: 3, cls: 0.81, obj: 1.0, bbox: [0, 0, 0, 0], kps: kps)
        let boxes = decode(t)   // score = sqrt(0.81) = 0.9 >= 0.6
        XCTAssertEqual(boxes.count, 1)
        let box = boxes[0]
        assertRect(box.rect, CGRect(x: 16, y: 16, width: 32, height: 32))
        XCTAssertNotNil(box.leftEye); XCTAssertNotNil(box.rightEye)
        assertPoint(box.leftEye, CGPoint(x: 32, y: 32), "leftEye == image-left == YuNet point 0")
        assertPoint(box.rightEye, CGPoint(x: 48, y: 32), "rightEye == image-right == YuNet point 1")
        XCTAssertNil(box.yaw, "YuNet emits no pose")
        XCTAssertNil(box.smile)
    }

    func test_bboxDeltas_shiftAndScaleTheBox() {
        // Non-zero deltas: dx=0.25, dy=-0.25, dw=ln(2), dh=ln(0.5).
        //   cx=(1+0.25)*32=40, cy=(1-0.25)*32=24, w=exp(ln2)*32=64, h=exp(ln0.5)*32=16
        //   rect = (40-32, 24-8, 64, 16) = (8,16,64,16)
        let dw = Float(log(2.0)), dh = Float(log(0.5))
        let t = tensors(hot: 3, cls: 1.0, obj: 1.0, bbox: [0.25, -0.25, dw, dh],
                        kps: [Float](repeating: 0, count: 10))
        let boxes = decode(t)
        XCTAssertEqual(boxes.count, 1)
        assertRect(boxes[0].rect, CGRect(x: 8, y: 16, width: 64, height: 16))
    }

    // MARK: - resize inverse (scale + pad)

    func test_scaleAndPad_mapBackToOriginalSpace() {
        // Same hot anchor, but the model input was the original scaled by 2x and shifted by pad (10, 4).
        // model rect (16,16,32,32) -> orig: x=(16-10)/2=3, y=(16-4)/2=6, w=32/2=16, h=32/2=16.
        let t = tensors(hot: 3, cls: 1.0, obj: 1.0, bbox: [0, 0, 0, 0], kps: [Float](repeating: 0, count: 10))
        let boxes = decode(t, scaleX: 2, scaleY: 2, padX: 10, padY: 4)
        XCTAssertEqual(boxes.count, 1)
        assertRect(boxes[0].rect, CGRect(x: 3, y: 6, width: 16, height: 16))
    }

    // MARK: - union / dedupe with a Vision box (the #130 integration contract)

    func test_yunetBox_overlappingVisionBox_collapsesToOne() {
        // A YuNet box and a Vision box for the SAME face overlap heavily -> the existing NMS collapses
        // them to one (the larger kept), so the dual-engine union never double-counts a face.
        let yunet = FaceBox(rect: CGRect(x: 17, y: 17, width: 30, height: 30))           // YuNet (smaller)
        let vision = FaceBox(rect: CGRect(x: 16, y: 16, width: 32, height: 32),          // Vision (larger)
                             leftEye: CGPoint(x: 24, y: 26), rightEye: CGPoint(x: 40, y: 26))
        let merged = BoxMerging.nonMaxSuppress([yunet, vision], iouThreshold: 0.4)
        XCTAssertEqual(merged.count, 1, "overlapping YuNet+Vision boxes dedupe to one")
        assertRect(merged[0].rect, vision.rect)
    }

    func test_yunetBox_disjointFromVision_isUnioned_notDropped() {
        // The whole point of #130: a face YuNet finds that Vision MISSED (no overlap) must survive the
        // union as its own box, so the profile/yaw face gets a keep/hide decision instead of fail-open.
        let visionFace = FaceBox(rect: CGRect(x: 0, y: 0, width: 40, height: 40))
        let yunetOnlyFace = FaceBox(rect: CGRect(x: 200, y: 200, width: 36, height: 36))   // far apart
        let merged = BoxMerging.nonMaxSuppress([visionFace, yunetOnlyFace], iouThreshold: 0.4)
        XCTAssertEqual(merged.count, 2, "a YuNet-only (Vision-missed) face must be kept, not merged away")
    }

    // MARK: - helpers

    private func assertRect(_ a: CGRect, _ b: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.minX, b.minX, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(a.minY, b.minY, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(a.width, b.width, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(a.height, b.height, accuracy: 1e-6, file: file, line: line)
    }

    private func assertPoint(_ a: CGPoint?, _ b: CGPoint, _ msg: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        let p = a ?? CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        XCTAssertEqual(p.x, b.x, accuracy: 1e-6, msg, file: file, line: line)
        XCTAssertEqual(p.y, b.y, accuracy: 1e-6, msg, file: file, line: line)
    }
}
