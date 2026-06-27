import Foundation
import CoreGraphics

// MARK: - FaceRegionSidecar — the group-key-sealed re-blur input (PROTOCOL.md §11.3)
//
// The face-region sidecar travels alongside a streamed blob, sealed under the Click GROUP key (so any
// member can re-blur a withdrawn child without the per-blob content key). It carries the COMPLETE subject
// face set — every recognised subject's region + whether it was blurred in THIS published copy — not just
// the clear ones. That is the PROTOCOL.md §11.3 monotone-region rule: a later re-blur may only ADD blur,
// never reveal a previously-blurred face, and to enforce "add only" the re-blurring device must see the
// full region map, including which faces are already blurred.
//
// It is deliberately small + Codable: serialised to JSON `Data`, sealed by `StreamCrypto.seal`, and on the
// re-blur path opened + decoded to drive `SegmentationObscurer` over the newly-withdrawn child's region.
// No biometric, no embedding, no name — only opaque person ids + pixel rects, the same shape the on-device
// `FaceRecord` already carries. The relay never sees it (it is ciphertext to the relay).

/// One subject face region in the sidecar.
struct FaceRegionEntry: Codable, Equatable {
    /// The recognised subject's opaque person id, when known (a routing tag — never a face, never a name).
    /// `nil` for a stranger / fail-closed obscure / manual blur that carries no person id.
    var personID: UUID?
    /// The face rect in the SHARED COPY's pixel space (top-left origin), the same coordinate space the
    /// obscurer's `boxes` use. Stored as four Doubles so the Codable wire shape is explicit and stable.
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    /// Whether this face is BLURRED in the published copy. A sharing-off child (or any fail-closed obscure)
    /// is `true`; a sharing-on recognised subject who stays clear is `false`. The monotone-region rule reads
    /// this: a re-blur may flip `false → true` for a newly-withdrawn child, never `true → false`.
    var blurred: Bool

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    init(personID: UUID?, rect: CGRect, blurred: Bool) {
        self.personID = personID
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
        self.blurred = blurred
    }
}

/// The sidecar payload: the complete subject region set for one published copy.
struct FaceRegionSidecar: Codable, Equatable {
    var regions: [FaceRegionEntry]

    /// Build the sidecar from the pocket record's `FaceRecord` set. Carries the COMPLETE subject set
    /// (PROTOCOL.md §11.3) — every face, with `blurred` reflecting the published copy's final mask: a face
    /// that was hidden in review, OR one the shared-copy build blurred for being sharing-off, is `blurred`.
    /// `name` is intentionally dropped (the sidecar is identity-free beyond the opaque person id).
    static func from(faces: [FaceRecord], blurredPersonIDs: Set<UUID>) -> FaceRegionSidecar {
        FaceRegionSidecar(regions: faces.map { f in
            // Use the REAL server person id (NOT the per-face review `id`): the sidecar's ids + blurred flags must
            // align with the masker (`StreamSharedCopy`), which keys on `personID`. A face with no person id is a
            // stranger/manual blur — `personID` nil, `blurred` driven by `isHidden`.
            let blurred = f.isHidden || (f.personID.map { blurredPersonIDs.contains($0) } ?? false)
            return FaceRegionEntry(personID: f.personID, rect: f.rect, blurred: blurred)
        })
    }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }

    static func decode(_ data: Data) throws -> FaceRegionSidecar {
        try JSONDecoder().decode(FaceRegionSidecar.self, from: data)
    }
}
