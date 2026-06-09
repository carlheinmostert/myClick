import Foundation
import CoreGraphics

/// A frame as the Light Table surface consumes it: the decrypted render for display
/// plus the metadata needed to inspect / face-fix. The original is fetched on demand.
struct LightTableFrame: Identifiable {
    let id: UUID
    // `render`, `state`, and `faces` are `var` so a single frame can be patched in place after a
    // store mutation — no full reload + AES-decrypt + JPEG-decode of the whole table per gesture.
    var render: CGImage
    var state: PocketState
    let createdAt: Date
    var faces: [FaceRecord]

    init(_ item: PocketItem) {
        id = item.id; render = item.render; state = item.state
        createdAt = item.createdAt; faces = item.faces
    }

    var isKept: Bool { state == .stamped }
}

/// Bridges the store's string-typed FaceRecord and the UI's enum-typed ReviewFace.
enum FaceBridge {
    static func record(from f: ReviewFace) -> FaceRecord {
        FaceRecord(rect: f.rect, isMatch: f.isMatch, isHidden: f.isHidden,
                   source: f.source == .manual ? "manual" : "detected",
                   shape: f.shape == .ellipse ? "ellipse" : "rect")
    }
    static func face(from r: FaceRecord) -> ReviewFace {
        ReviewFace(rect: r.rect, isMatch: r.isMatch, isHidden: r.isHidden,
                   source: r.source == "manual" ? .manual : .detected,
                   shape: r.shape == "ellipse" ? .ellipse : .rect)
    }
}
