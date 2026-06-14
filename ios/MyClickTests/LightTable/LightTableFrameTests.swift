import XCTest
import CoreGraphics
@testable import MyClick

final class LightTableFrameTests: XCTestCase {
    func test_faceBridge_roundTrips() {
        let rf = ReviewFace(rect: CGRect(x: 1, y: 2, width: 3, height: 4),
                            isMatch: true, isHidden: false, source: .manual, shape: .ellipse)
        let record = FaceBridge.record(from: rf)
        XCTAssertEqual(record.source, "manual")
        XCTAssertEqual(record.shape, "ellipse")
        let back = FaceBridge.face(from: record)
        XCTAssertEqual(back.rect, rf.rect)
        XCTAssertEqual(back.isMatch, true)
        XCTAssertEqual(back.source, .manual)
        XCTAssertEqual(back.shape, .ellipse)
    }

    func test_frame_fromPocketItem() {
        // a 1x1 image
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let img = ctx.makeImage()!
        let id = UUID()
        let item = PocketItem(id: id, thumbnail: img, state: .stamped,
                              createdAt: Date(timeIntervalSince1970: 0),
                              faces: [FaceRecord(rect: .zero, isMatch: false, isHidden: true,
                                                 source: "detected", shape: "rect")],
                              displayOrder: 42)
        let frame = LightTableFrame(item)
        XCTAssertEqual(frame.id, id)
        XCTAssertTrue(frame.isKept)             // stamped
        XCTAssertEqual(frame.faces.count, 1)
        XCTAssertEqual(frame.displayOrder, 42)  // the strip-order key carries through (issue #153 item 2)
        // A frame from a pocket item starts THUMBNAIL-ONLY (wave-lazy-render) — the full render is hydrated
        // lazily, so it is nil until the frame enters the hydration window. `displayRender` falls back to the
        // thumbnail.
        XCTAssertNil(frame.render)
        XCTAssertEqual(frame.displayRender.width, img.width)
    }
}
