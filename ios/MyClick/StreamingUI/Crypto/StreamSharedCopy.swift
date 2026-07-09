import Foundation
import CoreGraphics

// MARK: - StreamSharedCopy — the publish-time masking of sharing-off children (PROTOCOL.md §11.1/§11.16)
//
// At Publish, the copy that goes to a Click must blur any recognised subject who is NOT distribution-on
// ("sharing-off") for THAT Click — a child whose guardian has not consented to that Click distributing
// their photos. The reviewed render the pocket holds already blurred strangers + hidden faces at review
// time; this ADDS blur for the sharing-off subjects on top, producing the per-Click shared copy.
//
// It reuses the app's EXISTING obscurer (`SegmentationObscurer`) — the same feathered, segmentation-backed
// blur the review/save path uses — over the sharing-off subjects' face rects. It writes NO new blur.
//
// FAIL-CLOSED (PROTOCOL.md §11.16; CLAUDE.md "no silent fallbacks"): a subject whose distribute flag is
// FALSE *or UNKNOWN* (absent from the fresh read) is blurred. Only an explicit `true` keeps a face clear.
// So a stale/missing consent read can only ever over-blur, never leak a child who isn't cleared.
struct StreamSharedCopy {

    let obscurer: ImageObscuring

    init(obscurer: ImageObscuring = SegmentationObscurer()) {
        self.obscurer = obscurer
    }

    /// The set of person ids the shared copy BLURRED for being sharing-off (or unknown) — so the caller can
    /// stamp the face-region sidecar's `blurred` flags to match the pixels (the monotone-region rule).
    struct Result {
        /// The shared-copy JPEG: the reviewed render with sharing-off subjects additionally blurred.
        let jpeg: Data
        /// The person ids whose faces this build blurred (sharing-off / unknown). Empty when all subjects
        /// are sharing-on (the first end-to-end test case → the reviewed copy as-is).
        let blurredPersonIDs: Set<UUID>
    }

    /// Build the per-Click shared copy from the reviewed render + its face set.
    ///
    /// - Parameters:
    ///   - reviewedJPEG: the already-obscured reviewed render bytes (from `EncryptedPocketStore.sealableReviewedCopy`).
    ///   - faces: the capture's `FaceRecord` set (subject person id + rect + isHidden).
    ///   - distributeByPerson: a FRESH read of per-person distribution consent for the TARGET Click. Missing
    ///     keys are treated as `false` (fail-closed).
    /// - Returns: the shared-copy JPEG + the set of person ids it blurred.
    func build(reviewedJPEG: Data, faces: [FaceRecord], distributeByPerson: [UUID: Bool]) throws -> Result {
        // Which RECOGNISED subjects (a person id, not yet hidden) must be blurred for this Click? Anyone whose
        // distribute flag is not an explicit true — sharing-off OR unknown — is blurred (fail-closed). A face
        // already hidden at review is already blurred in `reviewedJPEG`, so it needn't be re-added (but doing
        // so would be harmless); we only ADD blur for currently-clear sharing-off subjects.
        var blurredPersonIDs: Set<UUID> = []
        var addRects: [CGRect] = []
        for face in faces {
            // Show-anyway = A (#669): editorial reveals are clear in the reviewed / developed render but MUST
            // be re-obscured for Stream — Layer-2 distribution consent is hard (no person id to clear).
            if face.editorialReveal == true && !face.isHidden {
                addRects.append(face.rect)
                continue
            }
            // Key on the REAL server person id, NOT the per-face review `id`: distribute consent is keyed by
            // `person_id`, so resolving it against the review UUID would never match → every child unknown →
            // fail-closed over-blur. A face with NO person id is a stranger / unidentified / manual face — it is
            // already obscured in the reviewed render, so skip it (`continue`).
            guard let personID = face.personID else { continue }
            if face.isHidden { continue }                    // already blurred in the reviewed render
            let cleared = distributeByPerson[personID] == true
            if !cleared {
                blurredPersonIDs.insert(personID)
                addRects.append(face.rect)
            }
        }

        // All subjects sharing-on → the reviewed copy IS the shared copy (the first end-to-end test case).
        guard !addRects.isEmpty else {
            return Result(jpeg: reviewedJPEG, blurredPersonIDs: [])
        }

        // Add the sharing-off blur on top of the reviewed render, using the SAME obscurer the review path
        // uses. Fail loud if decode/obscure/encode fails (no silent fallback to the un-blurred copy — that
        // would leak a sharing-off child).
        let render = try ImageCodec.decode(reviewedJPEG)
        guard let masked = obscurer.obscure(render, blurring: addRects) else {
            throw StreamSharedCopyError.obscureFailed
        }
        let jpeg = try ImageCodec.encodeJPEG(masked)
        return Result(jpeg: jpeg, blurredPersonIDs: blurredPersonIDs)
    }

    enum StreamSharedCopyError: Error, CustomStringConvertible {
        /// The obscurer returned nil while masking sharing-off subjects — fail loud rather than publish an
        /// under-blurred copy (PROTOCOL.md §11.16 fail-closed).
        case obscureFailed
        var description: String { "StreamSharedCopy: obscurer failed to mask sharing-off subjects (fail-closed)" }
    }
}
