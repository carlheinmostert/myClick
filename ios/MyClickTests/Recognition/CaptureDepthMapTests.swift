import XCTest
import CoreGraphics
@testable import MyClick

final class CaptureDepthMapTests: XCTestCase {

    private func rampMap(width: Int = 8, height: Int = 8,
                         format: CaptureDepthMap.PixelFormat = .disparityFloat32) -> CaptureDepthMap {
        // Left = high disparity (near), right = low (far).
        var samples = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                samples[y * width + x] = Float(width - x) / Float(width)
            }
        }
        return CaptureDepthMap(width: width, height: height, format: format, samples: samples)
    }

    func test_encodeDecode_roundTrips() {
        let map = rampMap()
        let decoded = CaptureDepthMap.decode(map.encode())
        XCTAssertEqual(decoded, map)
    }

    func test_decode_rejectsCorruptPayload() {
        XCTAssertNil(CaptureDepthMap.decode(Data([0, 1, 2, 3])))
        XCTAssertNil(CaptureDepthMap.decode(Data()))
        var bad = rampMap().encode()
        bad[0] = 0x00
        XCTAssertNil(CaptureDepthMap.decode(bad))
    }

    func test_isValid_rejectsAllZeroAndNonFinite() {
        let zero = CaptureDepthMap(width: 2, height: 2, format: .depthFloat32,
                                   samples: [0, 0, 0, 0])
        XCTAssertFalse(zero.isValid)
        let nan = CaptureDepthMap(width: 2, height: 2, format: .depthFloat32,
                                  samples: [1, .nan, 1, 1])
        XCTAssertFalse(nan.isValid)
        XCTAssertTrue(rampMap().isValid)
    }

    func test_matchesImageSize_exactOnly() {
        let map = rampMap(width: 64, height: 32)
        XCTAssertTrue(map.matchesImageSize(CGSize(width: 64, height: 32)))
        XCTAssertFalse(map.matchesImageSize(CGSize(width: 32, height: 64)))
    }

    func test_median_inRect() throws {
        // samples L→R: 1.0, 0.75, 0.5, 0.25 → sorted [0.25, 0.5, 0.75, 1.0];
        // integer median at count/2 = 0.75.
        let map = rampMap(width: 4, height: 1)
        let m = try XCTUnwrap(map.median(in: CGRect(x: 0, y: 0, width: 4, height: 1)))
        XCTAssertEqual(Double(m), 0.75, accuracy: 0.001)
    }
}
