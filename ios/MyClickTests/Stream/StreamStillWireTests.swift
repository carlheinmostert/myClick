import CoreGraphics
import ImageIO
import NotificationCryptoKit
import XCTest
@testable import MyClick

final class StreamStillWireTests: XCTestCase {

    func test_stillComponent_roundTrip() throws {
        let jpeg = try makeJPEG(width: 64, height: 48)
        let caps = try StreamStillWire.measureAndValidate(image: jpeg)
        XCTAssertEqual(caps.width, 64)
        XCTAssertEqual(caps.height, 48)
        XCTAssertEqual(caps.codec, .jpeg)
        let component = try StreamStillWire.encodeStillComponent(image: jpeg, caps: caps)
        XCTAssertEqual(try StreamStillWire.decodeStillComponentJPEG(component), jpeg)
        XCTAssertThrowsError(try StreamStillWire.decodeStillComponentJPEG(jpeg))
    }

    func test_observationSidecar_isCBOR_notFaceRegionJSON() throws {
        let jpeg = try makeJPEG(width: 40, height: 40)
        let caps = try StreamStillWire.measureAndValidate(image: jpeg)
        let person = UUID()
        let face = FaceRecord(
            id: UUID(),
            rect: CGRect(x: 4, y: 4, width: 12, height: 12),
            isMatch: true,
            isHidden: false,
            source: "detected",
            shape: "rect",
            name: "A",
            personID: person)
        let sidecar = try StreamStillWire.encodeObservationSidecar(
            image: jpeg, caps: caps, faces: [face], blurredPersonIDs: [])
        XCTAssertEqual(sidecar.first.map { $0 >> 5 }, 5)
        XCTAssertNotEqual(sidecar.first, UInt8(ascii: "{"))
        guard case let .map(map) = try DeterministicCBOR.decode(sidecar),
              case let .uint(version)? = map[0],
              case let .bstr(digest)? = map[1],
              case let .bstr(nonce)? = map[2],
              case .map = map[4]
        else {
            return XCTFail("expected observation-sidecar-v1 map")
        }
        XCTAssertEqual(version, 1)
        XCTAssertEqual(digest.count, 32)
        XCTAssertEqual(nonce.count, 16)
    }

    func test_byteCeiling_rejectsOversize() {
        let huge = Data(repeating: 0xFF, count: StreamStillWire.maxEncodedBytes + 1)
        XCTAssertThrowsError(try StreamStillWire.measureAndValidate(image: huge)) { error in
            guard let wire = error as? StreamStillWire.WireError,
                  case .overByteCap = wire else {
                return XCTFail("expected overByteCap, got \(error)")
            }
        }
    }

    private func makeJPEG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = ctx.makeImage()
        else { throw StreamStillWire.WireError.unreadableImage }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, "public.jpeg" as CFString, 1, nil)
        else { throw StreamStillWire.WireError.unreadableImage }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw StreamStillWire.WireError.unreadableImage }
        return data as Data
    }
}
