import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import MyClick

final class ProvenanceWriterReaderTests: XCTestCase {

    private let clickID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!

    /// A real, decodable JPEG with a known orientation set in its EXIF — built once with ImageIO so the
    /// round-trip runs against genuine JPEG bytes (not a fake), exactly like the develop path produces.
    private func jpeg(orientation: Int = 6, w: Int = 16, h: Int = 16) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = ctx.makeImage()!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        let props: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func sampleStamp() -> ProvenanceStamp {
        ProvenanceStamp(mode: .import, clickIDs: [clickID], kept: 2, obscured: 1,
                        timestamp: Date(timeIntervalSince1970: 1_750_000_000), appVersion: "734 · staging")
    }

    func test_writeThenRead_roundTripsTheStamp() throws {
        let stamped = try ProvenanceWriter.embed(sampleStamp(), into: jpeg())
        let read = try XCTUnwrap(ProvenanceReader.read(from: stamped))
        XCTAssertEqual(read.mode, .import)
        XCTAssertEqual(read.clickIDs, [clickID])
        XCTAssertEqual(read.kept, 2)
        XCTAssertEqual(read.obscured, 1)
    }

    func test_unstampedJPEG_readsAsNil() throws {
        XCTAssertNil(ProvenanceReader.read(from: jpeg()))
    }

    func test_exifContainer_carriesTheToken_independently() throws {
        // Prove EXIF holds the token on its own: read the EXIF UserComment directly and parse it.
        let stamped = try ProvenanceWriter.embed(sampleStamp(), into: jpeg())
        let src = CGImageSourceCreateWithData(stamped as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as! [CFString: Any]
        let comment = try XCTUnwrap(exif[kCGImagePropertyExifUserComment] as? String)
        XCTAssertNotNil(ProvenanceStamp(token: comment))
    }

    func test_xmpContainer_carriesTheToken_independently() throws {
        // Prove XMP holds the token on its own: walk the CGImageMetadata under the myClick namespace.
        let stamped = try ProvenanceWriter.embed(sampleStamp(), into: jpeg())
        let src = CGImageSourceCreateWithData(stamped as CFData, nil)!
        let meta = try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(src, 0, nil))
        let path = "\(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)" as CFString
        let tag = try XCTUnwrap(CGImageMetadataCopyTagWithPath(meta, nil, path))
        let value = try XCTUnwrap(CGImageMetadataTagCopyValue(tag) as? String)
        XCTAssertNotNil(ProvenanceStamp(token: value))
    }

    func test_orientation_isPreserved_afterStamping() throws {
        let stamped = try ProvenanceWriter.embed(sampleStamp(), into: jpeg(orientation: 6))
        let src = CGImageSourceCreateWithData(stamped as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        XCTAssertEqual(props[kCGImagePropertyOrientation] as? Int, 6)   // not rotated, not stripped
    }

    // MARK: photographer email — present in BOTH containers (ADR-0025)

    private let photographer = "carl@myclickapp.com"

    private func stampWithEmail() -> ProvenanceStamp {
        ProvenanceStamp(mode: .capture, clickIDs: [clickID], kept: 2, obscured: 1,
                        timestamp: Date(timeIntervalSince1970: 1_750_000_000), appVersion: "734 · staging",
                        photographerEmail: photographer)
    }

    /// The developed photo carries the photographer email back through the reader (either container).
    func test_writeThenRead_carriesPhotographerEmail() throws {
        let stamped = try ProvenanceWriter.embed(stampWithEmail(), into: jpeg())
        let read = try XCTUnwrap(ProvenanceReader.read(from: stamped))
        XCTAssertEqual(read.photographerEmail, photographer)
    }

    /// EXIF UserComment (tag 0x9286) holds the email on its own — read the EXIF token directly and parse it.
    func test_exifContainer_carriesPhotographerEmail_independently() throws {
        let stamped = try ProvenanceWriter.embed(stampWithEmail(), into: jpeg())
        let src = CGImageSourceCreateWithData(stamped as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as! [CFString: Any]
        let comment = try XCTUnwrap(exif[kCGImagePropertyExifUserComment] as? String)
        XCTAssertEqual(ProvenanceStamp(token: comment)?.photographerEmail, photographer)
    }

    /// The custom XMP provenance namespace holds the email on its own — walk the metadata and parse the token.
    func test_xmpContainer_carriesPhotographerEmail_independently() throws {
        let stamped = try ProvenanceWriter.embed(stampWithEmail(), into: jpeg())
        let src = CGImageSourceCreateWithData(stamped as CFData, nil)!
        let meta = try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(src, 0, nil))
        let path = "\(ProvenanceNamespace.xmpPrefix):\(ProvenanceNamespace.xmpProperty)" as CFString
        let tag = try XCTUnwrap(CGImageMetadataCopyTagWithPath(meta, nil, path))
        let value = try XCTUnwrap(CGImageMetadataTagCopyValue(tag) as? String)
        XCTAssertEqual(ProvenanceStamp(token: value)?.photographerEmail, photographer)
    }
}
