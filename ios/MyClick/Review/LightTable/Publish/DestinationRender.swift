import CoreGraphics

/// THE PER-(PHOTO, DESTINATION) RENDER RESOLVER (Obscure Styles v2, Phase 2 — destination lenses).
///
/// Answers the one question the Light Table lens needs: "what does this photo look like AS IT LEAVES to
/// destination X?" It takes the already-reviewed obscured render (strangers + hidden faces already blurred
/// at review time) and ADDS the per-Click consent re-blur (Layer 2 — spec section 7.1) ON TOP, in the SAME
/// style as the rest of the copy (spec section 7.3 corollary: a mosaic photo gains mosaic'd re-blurred
/// faces, never a foreign smudge — one copy, one coherent texture).
///
/// This is the on-device counterpart to the seal-time masking in `StreamSharedCopy` — it uses the SAME
/// fail-closed re-blur rule and the SAME obscurer, so the on-screen lens and the sealed bytes agree. The
/// difference is only that it renders at develop quality in a chosen style; `StreamSharedCopy` delegates its
/// mask math here so the two never drift.
///
/// FAIL-CLOSED (per-Click distribution consent is a hard invariant): a recognised, not-hidden subject whose
/// membership-with-consent in the viewed destination CANNOT be POSITIVELY confirmed is re-blurred. A face
/// that is CLEAR in the reviewed render (a recognised match, not hidden) stays clear ONLY when it carries a
/// REAL server person id that is present in the destination's fresh distribute map with an explicit `true`.
/// Everything else re-blurs: a sharing-off flag, a person id absent from the read (a non-member, or an
/// unread / failed / stale read), OR NO RESOLVABLE PERSON ID AT ALL (the roster / person-id read has not yet
/// landed for THIS photo — the per-photo fail-open this closes). A stale/missing/cold read can only over-blur,
/// so the result never depends on per-photo cache warmth and never shows a non-member to a Click.
struct DestinationRender {

    let obscurer: ImageObscuring

    init(obscurer: ImageObscuring = SegmentationObscurer()) {
        self.obscurer = obscurer
    }

    struct Result {
        /// The outgoing render for this destination: the reviewed render with sharing-off subjects
        /// additionally blurred, in the requested style.
        let image: CGImage
        /// The person ids this resolve re-blurred (sharing-off / unknown) — so a caller can stamp the
        /// face-region sidecar's `blurred` flags to match the pixels (the seal path uses this).
        let reblurredPersonIDs: Set<PersonID>
    }

    /// The face rects to ADD blur for (and the matching person ids), per the fail-closed rule. Pure, so it
    /// is unit-tested with no CoreImage and shared byte-for-byte with the seal path.
    static func reblurRects(faces: [FaceRecord],
                            distributeByPerson: [PersonID: Bool]) -> (rects: [CGRect], personIDs: Set<PersonID>) {
        var ids: Set<PersonID> = []
        var rects: [CGRect] = []
        for face in faces {
            if face.isHidden { continue }               // already blurred in the reviewed render
            if !face.isMatch { continue }               // a stranger / manual face — already obscured in the reviewed render
            // This face is CLEAR in the reviewed render (a recognised, kept subject). It may stay clear ONLY if
            // it is a POSITIVELY-confirmed consented member of THIS destination: a REAL server person id present
            // in the destination's fresh distribute map with an explicit `true`. FAIL-CLOSED — anything we
            // cannot positively confirm is re-blurred:
            //   - NO resolvable person id (personID == nil): a recognised-but-unresolved face — the roster /
            //     person-id read has not yet landed for this photo, so consent cannot be keyed. We CANNOT
            //     confirm membership → re-blur. (Was: this `continue`d, leaving the face clear — the per-photo
            //     fail-open where the SAME non-member showed on a warm photo but obscured on a cold one.)
            //   - person id absent from the map (a non-member, or an unread / failed / stale read) → re-blur.
            //   - flag present but not an explicit `true` (sharing-off) → re-blur.
            // Only an explicit `true` keeps a face clear, so a missing / cold read can only ever OVER-blur —
            // never leak a non-member or a not-yet-confirmed subject to a Click, regardless of cache warmth.
            guard let personID = face.personID, distributeByPerson[personID] == true else {
                if let personID = face.personID { ids.insert(personID) }   // stamp only real ids for the sidecar
                rects.append(face.rect)
                continue
            }
            // explicit true -> a confirmed consented member, stays clear
        }
        return (rects, ids)
    }

    /// Produce the destination's outgoing render. Returns nil ONLY when the obscurer fails — the caller then
    /// bails fail-closed (never shows/persists a clear or under-blurred copy).
    func resolve(reviewed: CGImage, faces: [FaceRecord], distributeByPerson: [PersonID: Bool],
                 style: ObscureStyle, quality: StyleFill.Quality) -> Result? {
        let (rects, ids) = Self.reblurRects(faces: faces, distributeByPerson: distributeByPerson)
        // All subjects sharing-on -> the reviewed copy IS the destination copy (no re-obscure).
        guard !rects.isEmpty else { return Result(image: reviewed, reblurredPersonIDs: []) }
        guard let masked = obscurer.obscure(reviewed, blurring: rects, style: style, quality: quality) else {
            return nil
        }
        return Result(image: masked, reblurredPersonIDs: ids)
    }
}
