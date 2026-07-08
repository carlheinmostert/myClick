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
    /// The whole-person melt for a SOFTENED (depth-of-field) sealed copy — so the published bytes agree with
    /// the on-screen lens: a consent-excluded subject under DoF is melted WHOLE-BODY, not face-blurred with a
    /// visible sharp body (`ObscureRegionPolicy` / `WholePersonObscurer`).
    let wholePerson: WholePersonObscurer

    init(obscurer: ImageObscuring = SegmentationObscurer(),
         wholePerson: WholePersonObscurer = WholePersonObscurer()) {
        self.obscurer = obscurer
        self.wholePerson = wholePerson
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
    ///   - style: the STYLE the sharing-off re-blur is rendered in (Obscure Styles v2, spec section 7.3
    ///     corollary — the re-blur matches the copy's texture, never a foreign fill). Defaults to the
    ///     factory style for back-compat with any pre-Phase-2 call site.
    /// - Returns: the shared-copy JPEG + the set of person ids it blurred.
    func build(reviewedJPEG: Data, faces: [FaceRecord], distributeByPerson: [UUID: Bool],
               style: ObscureStyle = .factoryDefault, dofApplied: Bool = false) throws -> Result {
        // The SAME fail-closed reblur rule the on-screen lens uses (shared with `DestinationRender`), so the
        // sealed bytes and the lens agree.
        let (addRects, blurredPersonIDs) = DestinationRender.reblurRects(
            faces: faces, distributeByPerson: distributeByPerson)

        // All subjects sharing-on → the reviewed copy IS the shared copy (the first end-to-end test case).
        guard !addRects.isEmpty else {
            return Result(jpeg: reviewedJPEG, blurredPersonIDs: [])
        }

        // Add the sharing-off blur on top of the reviewed render, in the copy's STYLE at develop quality,
        // using the SAME obscurer the review path uses. Fail loud if decode/obscure/encode fails (no silent
        // fallback to the un-blurred copy — that would leak a sharing-off child). The obscure-REGION policy is
        // context-aware (`ObscureRegionPolicy`): under DoF the sharing-off subject is melted WHOLE-BODY so the
        // sealed bytes match the softened lens; in a normal sharp render it stays FACE_FOCUSED.
        let render = try ImageCodec.decode(reviewedJPEG)
        let masked: CGImage?
        switch ObscureRegionPolicy.resolve(sceneSoftened: dofApplied, meltedStranger: false) {
        case .wholeBody:
            masked = wholePerson.obscure(render, faceRects: addRects, style: style, quality: .develop)
        case .faceFocused:
            masked = obscurer.obscure(render, blurring: addRects, style: style, quality: .develop)
        }
        guard let masked else {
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
